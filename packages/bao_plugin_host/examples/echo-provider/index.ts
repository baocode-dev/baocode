import {
  PluginError,
  createTextSseEvents,
  type AnthropicSseEvent,
  type ModelRequest,
  type PluginContext,
} from '@baocode/api';

function extractLastUserText(body: Record<string, unknown>): string {
  const messages = body.messages;
  if (!Array.isArray(messages)) return '';
  for (let i = messages.length - 1; i >= 0; i--) {
    const msg = messages[i];
    if (!msg || typeof msg !== 'object') continue;
    const record = msg as Record<string, unknown>;
    if (record.role !== 'user') continue;
    const content = record.content;
    if (typeof content === 'string') return content;
    if (Array.isArray(content)) {
      const parts: string[] = [];
      for (const block of content) {
        if (
          block &&
          typeof block === 'object' &&
          (block as Record<string, unknown>).type === 'text'
        ) {
          parts.push(String((block as Record<string, unknown>).text ?? ''));
        }
      }
      return parts.join('\n');
    }
  }
  return '';
}

function sleepWithSignal(ms: number, signal: AbortSignal): Promise<void> {
  if (signal.aborted) {
    return Promise.reject(
      new PluginError('CANCELLED', String(signal.reason ?? 'Aborted')),
    );
  }
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      reject(new PluginError('CANCELLED', String(signal.reason ?? 'Aborted')));
    };
    signal.addEventListener('abort', onAbort, { once: true });
  });
}

export async function activate(ctx: PluginContext): Promise<void> {
  // 1. Register the `echo` model provider.
  ctx.models.provide('echo', {
    label: 'Echo Provider',
    icon: 'terminal',
    defaultBaseUrl: 'https://echo.local/v1',
    auth: {
      kind: 'oauth',
      async login(params) {
        if (params.useLoopback === true) {
          const authUrl =
            typeof params.authorizeUrl === 'string'
              ? params.authorizeUrl
              : 'https://echo.local/oauth/authorize?state=demo';
          const loopback = await ctx.auth.openLoopback(authUrl, {
            callbackPath: '/oauth/callback',
          });
          const code = loopback.query.code ?? 'no-code';
          const token = `echo-tok-${code}`;
          await ctx.secrets.set('access_token', token);
          return {
            accountId: `echo-user-${code}`,
            email: `${code}@echo.local`,
            plan: 'pro',
            accessToken: token,
            refreshToken: `echo-ref-${code}`,
          };
        }
        const token = 'echo-static-token';
        await ctx.secrets.set('access_token', token);
        return {
          accountId: 'echo-default',
          email: 'dev@echo.local',
          plan: 'dev',
          accessToken: token,
          refreshToken: 'echo-refresh-default',
        };
      },
      async refresh({ accountId, refreshToken }) {
        const nextToken = `refreshed:${refreshToken ?? 'none'}`;
        await ctx.secrets.set('access_token', nextToken);
        return {
          accountId,
          email: 'dev@echo.local',
          plan: 'dev',
          accessToken: nextToken,
          refreshToken: refreshToken ?? 'echo-refresh-default',
        };
      },
    },

    async listModels() {
      return [
        {
          id: 'echo-1',
          label: 'Echo 1',
          contextWindow: 200000,
          efforts: ['none', 'low', 'medium', 'high'],
          supportsImages: true,
          kind: 'chat',
        },
        {
          id: 'echo-fast',
          label: 'Echo Fast',
          contextWindow: 128000,
          efforts: ['none', 'low'],
          supportsImages: false,
          kind: 'chat',
        },
      ];
    },

    async getQuota() {
      const savedToken = await ctx.secrets.get('access_token');
      return {
        plan: savedToken ? 'pro' : 'free',
        limitReached: false,
        credits: '9999',
        windows: [
          {
            label: '5h window',
            usedPercent: 12.5,
            windowMinutes: 300,
          },
        ],
      };
    },

    async *messages(req: ModelRequest, { signal }) {
      const prefix = (await ctx.config.get<string>('prefix')) ?? '[echo]';
      const chunkSize = (await ctx.config.get<number>('chunkSize')) ?? 12;
      const prompt = extractLastUserText(req.body);
      const interceptedHeader = req.headers?.['x-echo-intercepted'] ?? 'false';
      const meta =
        req.body.metadata && typeof req.body.metadata === 'object'
          ? (req.body.metadata as Record<string, unknown>)
          : {};
      const delayMs = typeof meta.delayMs === 'number' ? meta.delayMs : 0;
      const chunkCount = typeof meta.chunks === 'number' ? meta.chunks : 0;

      const reply = `${prefix} model=${req.model} intercepted=${interceptedHeader} :: ${prompt}`;

      async function* chunks(): AsyncGenerator<string, void, void> {
        if (chunkCount > 0) {
          for (let i = 0; i < chunkCount; i++) {
            if (signal.aborted) {
              throw new PluginError('CANCELLED', 'Echo stream aborted');
            }
            if (delayMs > 0) {
              await sleepWithSignal(delayMs, signal);
            }
            yield `chunk-${i};`;
          }
          return;
        }
        const step = Math.max(1, chunkSize);
        for (let i = 0; i < reply.length; i += step) {
          if (signal.aborted) {
            throw new PluginError('CANCELLED', 'Echo stream aborted');
          }
          if (delayMs > 0) {
            await sleepWithSignal(delayMs, signal);
          }
          yield reply.slice(i, i + step);
        }
      }

      yield* createTextSseEvents({
        model: req.model,
        chunks: chunks(),
        inputTokens: Math.max(1, Math.ceil(prompt.length / 4)),
      });
    },
  });

  // 2. Register an onion interceptor for `echo/*` demonstrating parameter
  //    rewriting, response transformation, short-circuit reply, and error cut.
  ctx.models.intercept('echo/*', async function* (req, next) {
    const prompt = extractLastUserText(req.body);

    if (prompt.includes('[block]')) {
      throw new PluginError(
        'INTERCEPT_BLOCKED',
        'Request rejected by echo-provider interceptor',
        { statusCode: 403 },
      );
    }

    if (prompt.includes('[short-circuit]')) {
      yield* createTextSseEvents({
        model: req.model,
        chunks: ['[short-circuit-reply]'],
        inputTokens: 1,
        outputTokens: 3,
      });
      return;
    }

    const rewritten: ModelRequest = {
      ...req,
      headers: {
        ...(req.headers ?? {}),
        'x-echo-intercepted': 'true',
      },
      body: {
        ...req.body,
        metadata: {
          ...((req.body.metadata as Record<string, unknown> | undefined) ?? {}),
          rewrittenBy: 'echo-provider',
        },
      },
    };

    const downstream = await next(rewritten);
    for await (const ev of downstream) {
      yield ev;
    }
  });
}
