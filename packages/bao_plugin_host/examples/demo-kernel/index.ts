import {
  PluginError,
  type KernelEvent,
  type KernelTurn,
  type PluginContext,
} from '@baocode/api';

function sleepWithSignal(ms: number, signal: AbortSignal): Promise<void> {
  if (signal.aborted) {
    return Promise.reject(
      new PluginError('CANCELLED', String(signal.reason ?? 'Turn cancelled')),
    );
  }
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      reject(
        new PluginError('CANCELLED', String(signal.reason ?? 'Turn cancelled')),
      );
    };
    signal.addEventListener('abort', onAbort, { once: true });
  });
}

export async function activate(ctx: PluginContext): Promise<void> {
  ctx.kernels.provide('demo-agent', {
    label: 'Demo Agent',
    icon: 'sparkle',
    description:
      'Reference TypeScript agent kernel plugin running inside BaoCode Bun host.',
    capabilities: {
      supportsImages: false,
      supportsThinking: true,
      supportsTools: true,
      supportsApproval: true,
      supportsQuestions: true,
      supportsHandoff: true,
      supportsCancel: true,
      supportsModelSelection: true,
      supportsModeSelection: true,
      supportsFileEdits: false,
      contextWindow: 200000,
      models: [
        { id: 'demo-pro', label: 'Demo Pro', description: 'Balanced reasoning' },
        { id: 'demo-fast', label: 'Demo Fast', description: 'Low latency' },
      ],
      modes: [
        { id: 'code', label: 'Code', description: 'Act and edit workspace' },
        { id: 'plan', label: 'Plan', description: 'Design before acting' },
      ],
      commands: [
        { name: 'status', description: 'Show injected environment details' },
      ],
    },

    createSession({ cwd, handoff, proxyUrl, proxyToken, settings, session }) {
      let currentSettings: Record<string, unknown> = { ...settings };
      let handoffConsumed = false;

      return {
        async *send(turn: KernelTurn, signal: AbortSignal): AsyncGenerator<KernelEvent, void, void> {
          const startedAt = Date.now();
          const agentName =
            (await ctx.config.get<string>('agentName')) ?? 'DemoAgent';

          yield { type: 'activity', activity: 'waiting' };

          yield {
            type: 'thinking',
            itemId: `think-${turn.id}`,
            text: `Planning turn in cwd=${cwd ?? '(none)'}, handoff=${handoff ? 'present' : 'none'}, proxy=${proxyUrl ? 'configured' : 'none'}`,
            tokens: 18,
          };

          if (signal.aborted) {
            throw new PluginError('CANCELLED', 'Turn cancelled before execution');
          }

          // Slow-turn mode for testing AbortSignal cancellation.
          if (turn.text.includes('[slow]')) {
            yield {
              type: 'text',
              itemId: `msg-${turn.id}`,
              text: 'Starting slow operation...',
            };
            for (let i = 0; i < 40; i++) {
              await sleepWithSignal(50, signal);
              yield {
                type: 'text',
                itemId: `msg-${turn.id}`,
                text: ` step-${i}`,
              };
            }
            yield {
              type: 'done',
              durationMs: Date.now() - startedAt,
            };
            return;
          }

          // Approval suspension mode demonstrating `session.ask(req)`.
          if (turn.text.includes('[approve]')) {
            const toolCallId = `tc-${turn.id}-1`;
            yield {
              type: 'tool_start',
              toolCallId,
              name: 'shell_exec',
              title: 'Run shell command',
              input: { command: 'echo hello-from-demo-kernel' },
            };

            const answer = await session.ask({
              kind: 'approval',
              title: 'Allow shell command?',
              toolName: 'shell_exec',
              command: 'echo hello-from-demo-kernel',
              reason: 'Demo kernel requires user approval before running shell_exec.',
              alwaysAllowLabel: 'Always allow demo shell commands',
            });

            if (answer.approved) {
              yield {
                type: 'tool_end',
                toolCallId,
                output: { stdout: 'hello-from-demo-kernel\n', exitCode: 0 },
              };
              yield {
                type: 'text',
                itemId: `msg-${turn.id}`,
                text: `${agentName}: Command approved (${answer.decision}) and executed.`,
              };
            } else {
              yield {
                type: 'tool_end',
                toolCallId,
                isError: true,
                output: answer.message ?? 'User denied tool execution.',
              };
              yield {
                type: 'text',
                itemId: `msg-${turn.id}`,
                text: `${agentName}: Command denied (${answer.decision ?? 'deny'}): ${answer.message ?? 'aborted'}.`,
              };
            }

            const usage = {
              inputTokens: 42,
              outputTokens: 24,
              contextWindow: 200000,
            };
            yield { type: 'usage', ...usage };
            yield {
              type: 'done',
              durationMs: Date.now() - startedAt,
              usage,
            };
            return;
          }

          // Standard turn demonstrating tool_start/tool_end, handoff continuity,
          // proxyUrl/proxyToken visibility, text streaming, and usage.
          const toolCallId = `tc-${turn.id}-inspect`;
          yield {
            type: 'tool_start',
            toolCallId,
            name: 'inspect_context',
            input: { cwd: cwd ?? null },
          };

          const summary = {
            cwd: cwd ?? null,
            hasHandoff: Boolean(handoff),
            handoffLength: handoff?.length ?? 0,
            hasProxyUrl: Boolean(proxyUrl),
            proxyUrl: proxyUrl ?? null,
            hasProxyToken: Boolean(proxyToken),
            settings: currentSettings,
          };

          yield {
            type: 'tool_end',
            toolCallId,
            output: summary,
          };

          const itemId = `msg-${turn.id}`;
          yield {
            type: 'text',
            itemId,
            text: `${agentName} received "${turn.text}"`,
          };
          if (handoff && !handoffConsumed) {
            handoffConsumed = true;
            const snippet = handoff.replace(/\s+/g, ' ').slice(0, 80);
            yield {
              type: 'text',
              itemId,
              text: ` | handoff="${snippet}"`,
            };
          }
          if (proxyUrl && proxyToken) {
            yield {
              type: 'text',
              itemId,
              text: ` | proxy=${proxyUrl} (tokenLen=${proxyToken.length})`,
            };
          }

          const usage = {
            inputTokens: 64,
            outputTokens: 32,
            cacheReadTokens: 12,
            contextWindow: 200000,
          };
          yield { type: 'usage', ...usage };
          yield { type: 'activity', activity: null };
          yield {
            type: 'done',
            durationMs: Date.now() - startedAt,
            usage,
          };
        },

        updateSettings(nextSettings) {
          currentSettings = { ...currentSettings, ...nextSettings };
        },

        async dispose() {
          await ctx.state.set('lastDisposedSession', session.id);
        },
      };
    },
  });
}
