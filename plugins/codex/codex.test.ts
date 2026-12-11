import { describe, expect, it } from 'bun:test';

import {
  PluginError,
  type AskRequest,
  type AskResponse,
  type CreateKernelSessionInput,
  type HostFs,
  type HostPlatformInfo,
  type HostProcess,
  type HostSpawnOptions,
  type KernelEvent,
  type KernelHostEnv,
  type KernelProviderSpec,
  type KernelSession,
  type KernelTurn,
  type PluginContext,
} from '@baocode/api';

import manifest from './plugin.json';
import {
  CODEX_CAPABILITIES,
  CODEX_KERNEL_ID,
  activate,
  buildHandoffReminder,
  mapApprovalDecision,
  type JsonRpcMessage,
} from './index.ts';

// --- Mock HostProcess & Mock Codex App-Server -------------------------------

class PushStream implements AsyncIterable<string> {
  private readonly chunks: string[] = [];
  private readonly waiters: Array<(res: IteratorResult<string>) => void> = [];
  private closed = false;

  push(chunk: string): void {
    if (this.closed) return;
    if (this.waiters.length > 0) {
      this.waiters.shift()!({ value: chunk, done: false });
    } else {
      this.chunks.push(chunk);
    }
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter({ value: undefined, done: true });
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<string> {
    return {
      next: (): Promise<IteratorResult<string>> => {
        if (this.chunks.length > 0) {
          return Promise.resolve({ value: this.chunks.shift()!, done: false });
        }
        if (this.closed) {
          return Promise.resolve({ value: undefined, done: true });
        }
        return new Promise((resolve) => {
          this.waiters.push(resolve);
        });
      },
    };
  }
}

interface SpawnCall {
  executable: string;
  args: string[];
  opts?: HostSpawnOptions;
  process: MockCodexProcess;
}

class MockCodexProcess implements HostProcess {
  readonly pid = 4242;
  readonly tempFilePaths: Readonly<Record<string, string>> = {};
  readonly stdoutStream = new PushStream();
  readonly stderrStream = new PushStream();
  readonly stdout: AsyncIterable<string> = this.stdoutStream;
  readonly stderr: AsyncIterable<string> = this.stderrStream;
  readonly exitCode: Promise<number>;

  readonly writtenLines: string[] = [];
  readonly receivedMessages: JsonRpcMessage[] = [];
  stdinClosed = false;
  killedSignals: string[] = [];
  autoExitOnStdinClose = true;
  autoExitOnKill = true;

  private resolveExit!: (code: number) => void;
  private exited = false;
  private readBuffer = '';

  constructor(
    private readonly onMessage?: (
      msg: JsonRpcMessage,
      proc: MockCodexProcess,
    ) => void | Promise<void>,
  ) {
    this.exitCode = new Promise<number>((resolve) => {
      this.resolveExit = resolve;
    });
  }

  async write(data: string): Promise<void> {
    if (this.stdinClosed || this.exited) {
      throw new Error('Mock stdin is closed');
    }
    this.readBuffer += data;
    let idx = this.readBuffer.indexOf('\n');
    while (idx !== -1) {
      const line = this.readBuffer.slice(0, idx).trim();
      this.readBuffer = this.readBuffer.slice(idx + 1);
      if (line) {
        this.writtenLines.push(line);
        const parsed = JSON.parse(line) as JsonRpcMessage;
        this.receivedMessages.push(parsed);
        await this.onMessage?.(parsed, this);
      }
      idx = this.readBuffer.indexOf('\n');
    }
  }

  async closeStdin(): Promise<void> {
    this.stdinClosed = true;
    if (this.autoExitOnStdinClose) {
      this.exit(0);
    }
  }

  async kill(signal = 'SIGTERM'): Promise<void> {
    this.killedSignals.push(signal);
    if (this.autoExitOnKill) {
      this.exit(signal === 'SIGKILL' ? 137 : 143);
    }
  }

  sendJson(message: Record<string, unknown>, splitMidLine = false): void {
    const line = `${JSON.stringify(message)}\n`;
    if (splitMidLine && line.length > 12) {
      const mid = Math.floor(line.length / 2);
      this.stdoutStream.push(line.slice(0, mid));
      this.stdoutStream.push(line.slice(mid));
    } else {
      this.stdoutStream.push(line);
    }
  }

  sendStderr(text: string): void {
    this.stderrStream.push(text);
  }

  exit(code: number): void {
    if (this.exited) return;
    this.exited = true;
    this.stdoutStream.close();
    this.stderrStream.close();
    this.resolveExit(code);
  }
}

function createMockFs(existingPaths: string[] = []): HostFs {
  const existing = new Set(existingPaths);
  return {
    async readText() {
      throw new Error('Not implemented in mock');
    },
    async writeText() {},
    async exists(targetPath: string) {
      return existing.has(targetPath);
    },
    async listDir() {
      return [];
    },
    async stat(targetPath: string) {
      return { exists: existing.has(targetPath), type: 'file' };
    },
    async mkdir() {},
    async remove() {},
  };
}

function createHarness(options: {
  platform?: HostPlatformInfo;
  whichResult?: string | null;
  existingPaths?: string[];
  config?: Record<string, unknown>;
  cwd?: string;
  handoff?: string;
  proxyUrl?: string;
  proxyToken?: string;
  resumeSessionId?: string;
  settings?: Record<string, unknown>;
  onAsk?: (req: AskRequest) => Promise<AskResponse> | AskResponse;
  onServerMessage?: (
    msg: JsonRpcMessage,
    proc: MockCodexProcess,
    spawnIndex: number,
  ) => void | Promise<void>;
}) {
  const spawnCalls: SpawnCall[] = [];
  const whichCalls: string[] = [];
  const askRequests: AskRequest[] = [];
  let registeredSpec: KernelProviderSpec | null = null;
  let registeredId: string | null = null;

  const platform: HostPlatformInfo = options.platform ?? {
    os: 'macos',
    isRemote: false,
    homeDir: '/Users/dev',
  };

  const host: KernelHostEnv = {
    platform,
    async which(executable: string) {
      whichCalls.push(executable);
      return options.whichResult !== undefined
        ? options.whichResult
        : `/usr/local/bin/${executable}`;
    },
    async spawn(executable: string, args: string[], opts?: HostSpawnOptions) {
      const idx = spawnCalls.length;
      const proc = new MockCodexProcess((msg, p) =>
        options.onServerMessage?.(msg, p, idx),
      );
      spawnCalls.push({ executable, args, opts, process: proc });
      return proc;
    },
    fs: createMockFs(options.existingPaths),
  };

  const ctx: PluginContext = {
    pluginId: 'codex',
    version: '0.1.0',
    rootDir: '/plugins/codex',
    models: {
      provide() {
        return () => {};
      },
      intercept() {
        return () => {};
      },
    },
    kernels: {
      provide(id, spec) {
        registeredId = id;
        registeredSpec = spec;
        return () => {};
      },
    },
    auth: {
      async openLoopback() {
        throw new Error('Unused');
      },
    },
    secrets: {
      async get() {
        return null;
      },
      async set() {},
      async delete() {},
    },
    config: {
      async get<T = unknown>(key?: string) {
        const cfg = options.config ?? {};
        if (key === undefined) return cfg as T;
        return cfg[key] as T;
      },
    },
    state: {
      async get() {
        return undefined;
      },
      async set() {},
    },
    log: {
      debug() {},
      info() {},
      warn() {},
      error() {},
    },
    onDispose() {},
  };

  async function createSession(): Promise<KernelSession> {
    await activate(ctx);
    if (!registeredSpec) throw new Error('Kernel was not registered');
    const input: CreateKernelSessionInput = {
      cwd: options.cwd ?? '/workspace/app',
      handoff: options.handoff,
      proxyUrl: options.proxyUrl,
      proxyToken: options.proxyToken,
      settings: options.settings ?? {},
      workspaceFolders: [options.cwd ?? '/workspace/app'],
      resumeSessionId: options.resumeSessionId,
      session: {
        id: 'bao_sess_1',
        async ask(req) {
          askRequests.push(req);
          if (options.onAsk) {
            return await options.onAsk(req);
          }
          return {
            kind: 'approval',
            decision: 'allow_once',
            approved: true,
          };
        },
      },
      host,
    };
    return await registeredSpec.createSession(input);
  }

  return {
    createSession,
    spawnCalls,
    whichCalls,
    askRequests,
    getRegistered: () => ({ id: registeredId, spec: registeredSpec }),
  };
}

async function collectEvents(
  session: KernelSession,
  turn: KernelTurn,
  signal = new AbortController().signal,
): Promise<KernelEvent[]> {
  const events: KernelEvent[] = [];
  const iterable = await session.send(turn, signal);
  for await (const event of iterable) {
    events.push(event);
  }
  return events;
}

// --- Tests ------------------------------------------------------------------

describe('Codex plugin manifest & registration', () => {
  it('declares id "codex", contributes kernel "codex", and registers full capabilities', async () => {
    expect(manifest.id).toBe('codex');
    expect(manifest.main).toBe('index.ts');
    expect(manifest.contributes.kernels).toEqual(['codex']);

    const harness = createHarness({});
    await harness.createSession();
    const { id, spec } = harness.getRegistered();

    expect(id).toBe(CODEX_KERNEL_ID);
    expect(id).toBe('codex');
    expect(spec?.label).toBe('Codex');
    expect(spec?.icon).toBe('bolt');
    expect(spec?.capabilities).toEqual(CODEX_CAPABILITIES);
    expect(spec?.capabilities?.supportsImages).toBe(true);
    expect(spec?.capabilities?.supportsThinking).toBe(true);
    expect(spec?.capabilities?.supportsTools).toBe(true);
    expect(spec?.capabilities?.supportsApproval).toBe(true);
    expect(spec?.capabilities?.supportsQuestions).toBe(true);
    expect(spec?.capabilities?.supportsHandoff).toBe(true);
    expect(spec?.capabilities?.supportsCancel).toBe(true);
    expect(spec?.capabilities?.supportsFileEdits).toBe(true);
    expect(spec?.capabilities?.contextWindow).toBe(272000);
    expect(spec?.capabilities?.models?.map((m) => m.id)).toEqual([
      'gpt-5.5-codex',
      'gpt-5.5',
      'gpt-5.5-mini',
    ]);
    expect(spec?.capabilities?.modes?.map((m) => m.id)).toEqual([
      'agent',
      'ask',
    ]);
  });
});

describe('Codex app-server conversation, tools, file changes & usage', () => {
  it('completes initialize -> thread/start -> turn/start and maps all Codex notifications accurately', async () => {
    const harness = createHarness({
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: { userAgent: 'codex-test' } });
          return;
        }
        if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_101' } } });
          return;
        }
        if (msg.method === 'turn/start') {
          proc.sendJson({
            id: msg.id,
            result: { turn: { id: 'turn_srv_1', status: 'inProgress' } },
          });
          // Send stray non-JSON stdout noise to verify resilience.
          proc.stdoutStream.push('codex diagnostic banner\n');

          proc.sendJson({
            method: 'turn/started',
            params: { threadId: 'thr_101', turn: { id: 'turn_srv_1' } },
          });
          proc.sendJson({
            method: 'thread/name/updated',
            params: { threadId: 'thr_101', threadName: 'Fix chat input' },
          });
          proc.sendJson({
            method: 'turn/plan/updated',
            params: {
              plan: [
                { step: 'Read target file', status: 'completed' },
                { step: 'Edit and test', status: 'inProgress', priority: 'high' },
              ],
            },
          });

          // Reasoning with multiple summary parts (split across chunks).
          proc.sendJson({
            method: 'item/started',
            params: { item: { id: 'r1', type: 'reasoning', summary: [] } },
          });
          proc.sendJson(
            {
              method: 'item/reasoning/summaryTextDelta',
              params: { itemId: 'r1', summaryIndex: 0, delta: '**Inspecting**' },
            },
            true,
          );
          proc.sendJson({
            method: 'item/reasoning/summaryTextDelta',
            params: { itemId: 'r1', summaryIndex: 1, delta: 'Next step' },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'r1',
                type: 'reasoning',
                summary: ['**Inspecting**', 'Next step'],
              },
            },
          });

          // Read command action -> read tool.
          proc.sendJson({
            method: 'item/started',
            params: {
              item: {
                id: 'cmd_read',
                type: 'commandExecution',
                command: 'sed -n 1,50p lib/main.dart',
                commandActions: [{ type: 'read', path: 'lib/main.dart' }],
                status: 'inProgress',
              },
            },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'cmd_read',
                type: 'commandExecution',
                command: 'sed -n 1,50p lib/main.dart',
                commandActions: [{ type: 'read', path: 'lib/main.dart' }],
                status: 'completed',
                aggregatedOutput: 'void main() {}',
                exitCode: 0,
              },
            },
          });

          // Search command action -> grep tool.
          proc.sendJson({
            method: 'item/started',
            params: {
              item: {
                id: 'cmd_grep',
                type: 'commandExecution',
                command: 'rg -n TODO lib',
                commandActions: [{ type: 'search', query: 'TODO', path: 'lib' }],
                status: 'inProgress',
              },
            },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'cmd_grep',
                type: 'commandExecution',
                command: 'rg -n TODO lib',
                commandActions: [{ type: 'search', query: 'TODO', path: 'lib' }],
                status: 'completed',
                aggregatedOutput: 'lib/a.dart:10:// TODO',
                exitCode: 0,
              },
            },
          });

          // Shell command with streaming outputDelta -> shell_exec terminal.
          proc.sendJson({
            method: 'item/started',
            params: {
              item: {
                id: 'cmd_test',
                type: 'commandExecution',
                command: 'bun test',
                cwd: '/workspace/app',
                commandActions: [{ type: 'unknown', command: 'bun test' }],
                status: 'inProgress',
              },
            },
          });
          proc.sendJson({
            method: 'item/commandExecution/outputDelta',
            params: { itemId: 'cmd_test', delta: 'PASS 1/2\n' },
          });
          proc.sendJson({
            method: 'item/commandExecution/outputDelta',
            params: { itemId: 'cmd_test', delta: 'PASS 2/2\n' },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'cmd_test',
                type: 'commandExecution',
                command: 'bun test',
                status: 'completed',
                exitCode: 0,
              },
            },
          });

          // MCP tool call with progress and completion.
          proc.sendJson({
            method: 'item/started',
            params: {
              item: {
                id: 'mcp_1',
                type: 'mcpToolCall',
                server: 'docs',
                tool: 'search',
                arguments: { q: 'codex' },
                status: 'inProgress',
              },
            },
          });
          proc.sendJson({
            method: 'item/mcpToolCall/progress',
            params: { itemId: 'mcp_1', message: 'Querying docs index...' },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'mcp_1',
                type: 'mcpToolCall',
                server: 'docs',
                tool: 'search',
                status: 'completed',
                result: { hits: 3 },
              },
            },
          });

          // File changes: modified, created, deleted.
          proc.sendJson({
            method: 'item/started',
            params: {
              item: { id: 'fc_1', type: 'fileChange', status: 'inProgress' },
            },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'fc_1',
                type: 'fileChange',
                status: 'completed',
                changes: [
                  {
                    path: 'src/app.ts',
                    kind: { type: 'update' },
                    diff: '@@ -1 +1 @@\n-old\n+new',
                  },
                  {
                    path: 'src/new.ts',
                    kind: { type: 'add' },
                    diff: '+export const x = 1;',
                  },
                  {
                    path: 'src/dead.ts',
                    kind: { type: 'delete' },
                    diff: 'legacy content',
                  },
                ],
              },
            },
          });

          // Streaming agent message (split mid-line).
          proc.sendJson({
            method: 'item/started',
            params: { item: { id: 'msg_1', type: 'agentMessage', text: '' } },
          });
          proc.sendJson(
            {
              method: 'item/agentMessage/delta',
              params: { itemId: 'msg_1', delta: 'All ' },
            },
            true,
          );
          proc.sendJson({
            method: 'item/agentMessage/delta',
            params: { itemId: 'msg_1', delta: 'done!' },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: { id: 'msg_1', type: 'agentMessage', text: 'All done!' },
            },
          });

          // Usage with cachedInputTokens included in inputTokens (no double count).
          proc.sendJson({
            method: 'thread/tokenUsage/updated',
            params: {
              threadId: 'thr_101',
              tokenUsage: {
                modelContextWindow: 272000,
                last: {
                  inputTokens: 1000,
                  cachedInputTokens: 400,
                  outputTokens: 250,
                  totalTokens: 1250,
                },
              },
            },
          });

          proc.sendJson({
            method: 'turn/completed',
            params: {
              threadId: 'thr_101',
              turn: { id: 'turn_srv_1', status: 'completed' },
            },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(session, {
      id: 't1',
      text: 'Fix the chat input',
      notes: ['Remember to run tests'],
      images: [{ mediaType: 'image/png', base64Data: 'QUJD' }],
    });

    // Verify spawn call strictly used host.which + host.spawn.
    expect(harness.whichCalls).toEqual(['codex']);
    expect(harness.spawnCalls).toHaveLength(1);
    expect(harness.spawnCalls[0].executable).toBe('/usr/local/bin/codex');
    expect(harness.spawnCalls[0].args).toEqual(['app-server']);
    expect(harness.spawnCalls[0].opts?.cwd).toBe('/workspace/app');

    // Verify wire protocol sequence.
    const sent = harness.spawnCalls[0].process.receivedMessages;
    expect(sent.map((m) => m.method)).toEqual([
      'initialize',
      'initialized',
      'thread/start',
      'turn/start',
    ]);
    // Ensure `initialized` notification omits `params` for strict codex-rs compat.
    expect(sent[1].params).toBeUndefined();

    // Verify turn/start included user text, note, and image data URL.
    const turnParams = sent[3].params as Record<string, unknown>;
    expect(turnParams.threadId).toBe('thr_101');
    expect(turnParams.input).toEqual([
      { type: 'text', text: 'Fix the chat input' },
      { type: 'text', text: 'Remember to run tests' },
      { type: 'image', url: 'data:image/png;base64,QUJD' },
    ]);

    // Verify external session id surfaced via event and getter.
    expect(session.externalSessionId).toBe('thr_101');
    expect(events[0]).toEqual({ type: 'session_id', sessionId: 'thr_101' });

    // Verify session rename & plan written.
    expect(events).toContainEqual({
      type: 'session_renamed',
      title: 'Fix chat input',
      automatic: true,
    });
    expect(events).toContainEqual({
      type: 'plan_written',
      entries: [
        { content: 'Read target file', status: 'completed' },
        { content: 'Edit and test', status: 'in_progress', priority: 'high' },
      ],
    });

    // Verify reasoning summary separation across summaryIndex changes.
    const thinkingTexts = events
      .filter((e) => e.type === 'thinking')
      .map((e) => e.text);
    expect(thinkingTexts).toEqual(['**Inspecting**', '\n\nNext step']);

    // Verify read, grep, shell_exec (with streaming outputDelta), and mcpToolCall.
    expect(events).toContainEqual({
      type: 'tool_start',
      toolCallId: 'cmd_read',
      name: 'read',
      title: 'main.dart',
      input: { path: 'lib/main.dart', command: 'sed -n 1,50p lib/main.dart' },
    });
    expect(events).toContainEqual({
      type: 'tool_start',
      toolCallId: 'cmd_grep',
      name: 'grep',
      title: 'TODO',
      input: { query: 'TODO', path: 'lib', command: 'rg -n TODO lib' },
    });
    expect(events).toContainEqual({
      type: 'tool_input_delta',
      toolCallId: 'cmd_test',
      outputDelta: 'PASS 1/2\n',
    });
    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'cmd_test',
      output: { stdout: 'PASS 1/2\nPASS 2/2\n', exitCode: 0 },
      isError: false,
      metadata: { status: 'completed', exitCode: 0 },
    });
    expect(events).toContainEqual({
      type: 'tool_start',
      toolCallId: 'mcp_1',
      name: 'mcp:docs/search',
      title: 'docs/search',
      input: { q: 'codex' },
    });
    expect(events).toContainEqual({
      type: 'tool_input_delta',
      toolCallId: 'mcp_1',
      outputDelta: 'Querying docs index...\n',
    });
    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'mcp_1',
      output: { hits: 3 },
      isError: false,
      metadata: { server: 'docs', tool: 'search', status: 'completed' },
    });

    // Verify file edits (modified, created, deleted with originalContent).
    expect(events).toContainEqual({
      type: 'file_edit',
      path: 'src/app.ts',
      kind: 'modified',
      diff: '@@ -1 +1 @@\n-old\n+new',
    });
    expect(events).toContainEqual({
      type: 'file_edit',
      path: 'src/new.ts',
      kind: 'created',
      diff: '+export const x = 1;',
    });
    expect(events).toContainEqual({
      type: 'file_edit',
      path: 'src/dead.ts',
      kind: 'deleted',
      diff: 'legacy content',
      originalContent: 'legacy content',
    });

    // Verify text chunks (not duplicated by item/completed).
    const textChunks = events
      .filter((e) => e.type === 'text')
      .map((e) => e.text);
    expect(textChunks).toEqual(['All ', 'done!']);

    // Verify token usage math (600 + 400 + 250 = 1250, no double counting).
    expect(events).toContainEqual({
      type: 'usage',
      inputTokens: 600,
      outputTokens: 250,
      cacheReadTokens: 400,
      contextWindow: 272000,
    });

    const done = events[events.length - 1];
    expect(done.type).toBe('done');
    if (done.type === 'done') {
      expect(done.interrupted).toBe(false);
      expect(done.usage?.inputTokens).toBe(600);
    }

    await session.dispose?.();
  });
});

describe('Codex approval & user input suspension (session.ask)', () => {
  it('suspends on commandExecution and fileChange approvals and maps allow_once / allow_always / deny', async () => {
    const serverDecisions: Array<{ id: unknown; decision: unknown }> = [];
    const answers: AskResponse[] = [
      { kind: 'approval', decision: 'allow_once', approved: true },
      { kind: 'approval', decision: 'allow_always', approved: true },
      { kind: 'approval', decision: 'deny', approved: false },
    ];
    let answerIdx = 0;

    const harness = createHarness({
      onAsk() {
        return answers[answerIdx++];
      },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_appr' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({
            id: msg.id,
            result: { turn: { id: 'turn_a1', status: 'inProgress' } },
          });
          proc.sendJson({
            id: 'srv_cmd_1',
            method: 'item/commandExecution/requestApproval',
            params: {
              threadId: 'thr_appr',
              turnId: 'turn_a1',
              itemId: 'cmd_1',
              command: 'rm -rf dist && bun build',
              reason: 'Clean build output',
            },
          });
        } else if (!msg.method && msg.id === 'srv_cmd_1') {
          serverDecisions.push({
            id: msg.id,
            decision: (msg.result as Record<string, unknown>)?.decision,
          });
          // Ask for file change approval next.
          proc.sendJson({
            id: 'srv_fc_2',
            method: 'item/fileChange/requestApproval',
            params: {
              itemId: 'fc_2',
              path: 'src/index.ts',
              diff: '@@ -1 +1 @@\n-a\n+b',
              reason: 'Apply patch to src/index.ts',
            },
          });
        } else if (!msg.method && msg.id === 'srv_fc_2') {
          serverDecisions.push({
            id: msg.id,
            decision: (msg.result as Record<string, unknown>)?.decision,
          });
          // Ask one more command approval which user denies.
          proc.sendJson({
            id: 'srv_cmd_3',
            method: 'item/commandExecution/requestApproval',
            params: {
              itemId: 'cmd_3',
              command: ['git', 'push', '--force'],
              reason: 'Force push branch',
            },
          });
        } else if (!msg.method && msg.id === 'srv_cmd_3') {
          serverDecisions.push({
            id: msg.id,
            decision: (msg.result as Record<string, unknown>)?.decision,
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'cmd_3',
                type: 'commandExecution',
                command: 'git push --force',
                status: 'declined',
              },
            },
          });
          proc.sendJson({
            method: 'turn/completed',
            params: {
              threadId: 'thr_appr',
              turn: { id: 'turn_a1', status: 'completed' },
            },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(session, {
      id: 't_appr',
      text: 'Build and deploy',
    });

    expect(harness.askRequests).toHaveLength(3);
    expect(harness.askRequests[0]).toMatchObject({
      kind: 'approval',
      title: 'Run command',
      toolName: 'commandExecution',
      command: 'rm -rf dist && bun build',
      reason: 'Clean build output',
      alwaysAllowLabel: 'Approve for this session',
    });
    expect(harness.askRequests[1]).toMatchObject({
      kind: 'approval',
      title: 'Apply changes',
      toolName: 'fileChange',
      diffPath: 'src/index.ts',
      previewText: '@@ -1 +1 @@\n-a\n+b',
      reason: 'Apply patch to src/index.ts',
    });
    expect(harness.askRequests[2]).toMatchObject({
      kind: 'approval',
      command: 'git push --force',
    });

    expect(serverDecisions).toEqual([
      { id: 'srv_cmd_1', decision: 'accept' },
      { id: 'srv_fc_2', decision: 'acceptForSession' },
      { id: 'srv_cmd_3', decision: 'decline' },
    ]);

    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'cmd_3',
      output: { stdout: '' },
      isError: true,
      metadata: { status: 'declined', denied: true },
    });

    expect(
      mapApprovalDecision({ kind: 'approval', decision: 'allow_always', approved: true }, true),
    ).toBe('approved_for_session');

    await session.dispose?.();
  });

  it('handles item/tool/requestUserInput and rejects unsupported server requests with -32601', async () => {
    let questionResult: Record<string, unknown> | undefined;
    let unknownError: Record<string, unknown> | undefined;

    const harness = createHarness({
      onAsk(req) {
        expect(req.kind).toBe('question');
        return {
          kind: 'question',
          picks: [['TypeScript']],
          skipped: false,
        };
      },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_q' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_q1' } } });
          proc.sendJson({
            id: 'srv_unknown',
            method: 'unknown/serverMethod',
            params: {},
          });
          proc.sendJson({
            id: 'srv_q1',
            method: 'item/tool/requestUserInput',
            params: {
              questions: [
                {
                  id: 'lang',
                  header: 'Language',
                  question: 'Which language?',
                  options: [{ label: 'TypeScript' }, { label: 'Dart' }],
                },
              ],
            },
          });
        } else if (!msg.method && msg.id === 'srv_unknown') {
          unknownError = msg.error as unknown as Record<string, unknown>;
        } else if (!msg.method && msg.id === 'srv_q1') {
          questionResult = msg.result as Record<string, unknown>;
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_q1', status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    await collectEvents(session, { id: 'tq', text: 'Scaffold project' });

    expect(unknownError?.code).toBe(-32601);
    expect(questionResult).toEqual({
      answers: { lang: { answers: ['TypeScript'] } },
    });

    await session.dispose?.();
  });
});

describe('Codex cancellation (AbortSignal) & dispose lifecycle', () => {
  it('sends turn/interrupt when AbortSignal fires and settles running tools as interrupted', async () => {
    const controller = new AbortController();
    let interruptParams: Record<string, unknown> | undefined;

    const harness = createHarness({
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_c' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_c1' } } });
          proc.sendJson({
            method: 'turn/started',
            params: { turn: { id: 'turn_c1' } },
          });
          proc.sendJson({
            method: 'item/started',
            params: {
              item: {
                id: 'cmd_long',
                type: 'commandExecution',
                command: 'sleep 60',
                status: 'inProgress',
              },
            },
          });
          setTimeout(() => controller.abort('User clicked stop'), 15);
        } else if (msg.method === 'turn/interrupt') {
          interruptParams = msg.params;
          proc.sendJson({ id: msg.id, result: {} });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_c1', status: 'interrupted' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(
      session,
      { id: 'tc1', text: 'Run long task' },
      controller.signal,
    );

    expect(interruptParams).toEqual({
      threadId: 'thr_c',
      turnId: 'turn_c1',
    });
    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'cmd_long',
      output: { stdout: '' },
      isError: true,
      metadata: { interrupted: true },
    });
    const done = events[events.length - 1];
    expect(done.type).toBe('done');
    if (done.type === 'done') {
      expect(done.interrupted).toBe(true);
    }

    await session.dispose?.();
  });

  it('settles cleanly after interruptGraceMs if server ignores turn/interrupt', async () => {
    const controller = new AbortController();

    const harness = createHarness({
      config: { interruptGraceMs: 40 },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_hang' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_h1' } } });
          setTimeout(() => controller.abort('Force stop'), 10);
        }
        // Intentionally never respond to turn/interrupt or emit turn/completed.
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(
      session,
      { id: 'th1', text: 'Hang' },
      controller.signal,
    );

    const done = events[events.length - 1];
    expect(done.type).toBe('done');
    if (done.type === 'done') {
      expect(done.interrupted).toBe(true);
    }

    await session.dispose?.();
  });

  it('dispose() closes stdin and sends SIGTERM if child process does not exit on EOF', async () => {
    const harness = createHarness({
      onServerMessage(msg, proc) {
        proc.autoExitOnStdinClose = false;
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_d' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_d1' } } });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_d1', status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    await collectEvents(session, { id: 'td1', text: 'Hi' });
    const proc = harness.spawnCalls[0].process;

    await session.dispose?.();

    expect(proc.stdinClosed).toBe(true);
    expect(proc.killedSignals).toContain('SIGTERM');
  });
});

describe('Codex handoff, thread/resume, settings & proxy injection', () => {
  it('injects handoffMarkdown wrapped in <system-reminder> only on the first turn', async () => {
    const turnStartInputs: unknown[] = [];

    const harness = createHarness({
      handoff: '# Prior Chat\nUser asked to refactor auth.',
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_ho' } } });
        } else if (msg.method === 'turn/start') {
          turnStartInputs.push(msg.params?.input);
          const turnId = `turn_${turnStartInputs.length}`;
          proc.sendJson({ id: msg.id, result: { turn: { id: turnId } } });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: { id: `m_${turnStartInputs.length}`, type: 'agentMessage', text: 'ok' },
            },
          });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: turnId, status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    const firstEvents = await collectEvents(session, {
      id: 't1',
      text: 'Continue refactoring',
    });
    const secondEvents = await collectEvents(session, {
      id: 't2',
      text: 'Now write tests',
    });

    expect(turnStartInputs).toHaveLength(2);
    expect(turnStartInputs[0]).toEqual([
      {
        type: 'text',
        text: buildHandoffReminder('# Prior Chat\nUser asked to refactor auth.'),
      },
      { type: 'text', text: 'Continue refactoring' },
    ]);
    expect(turnStartInputs[1]).toEqual([
      { type: 'text', text: 'Now write tests' },
    ]);

    // session_id emitted once on first turn, not duplicated on turn 2.
    expect(firstEvents.filter((e) => e.type === 'session_id')).toEqual([
      { type: 'session_id', sessionId: 'thr_ho' },
    ]);
    expect(secondEvents.filter((e) => e.type === 'session_id')).toEqual([]);

    await session.dispose?.();
  });

  it('uses thread/resume when resumeSessionId is provided and falls back to thread/start on error', async () => {
    const methods: string[] = [];

    const harness = createHarness({
      resumeSessionId: 'thr_missing',
      onServerMessage(msg, proc) {
        if (msg.method) methods.push(msg.method);
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/resume') {
          proc.sendJson({
            id: msg.id,
            error: { code: -32000, message: 'Thread not found' },
          });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_fresh' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_1' } } });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_1', status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(session, { id: 't1', text: 'Resume please' });

    expect(methods).toEqual([
      'initialize',
      'initialized',
      'thread/resume',
      'thread/start',
      'turn/start',
    ]);
    expect(session.externalSessionId).toBe('thr_fresh');
    expect(events[0]).toEqual({ type: 'session_id', sessionId: 'thr_fresh' });

    await session.dispose?.();
  });

  it('applies read-only ask mode, updateSettings(), and /new thread reset', async () => {
    const turnParamsList: Array<Record<string, unknown>> = [];
    let threadCount = 0;

    const harness = createHarness({
      settings: { model: 'gpt-5.5', mode: 'ask' },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          threadCount++;
          proc.sendJson({
            id: msg.id,
            result: { thread: { id: `thr_${threadCount}` } },
          });
        } else if (msg.method === 'turn/start') {
          turnParamsList.push(msg.params ?? {});
          proc.sendJson({ id: msg.id, result: { turn: { id: 't_ok' } } });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 't_ok', status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    await collectEvents(session, { id: 't1', text: 'Explain architecture' });

    expect(turnParamsList[0]).toMatchObject({
      model: 'gpt-5.5',
      approvalPolicy: 'never',
      sandboxPolicy: { type: 'readOnly' },
    });

    await session.updateSettings?.({
      model: 'gpt-5.5-mini',
      mode: 'agent',
      permission: 'untrusted',
    });
    await collectEvents(session, { id: 't2', text: 'Now edit' });

    expect(turnParamsList[1]).toMatchObject({
      model: 'gpt-5.5-mini',
      approvalPolicy: 'untrusted',
      sandboxPolicy: { type: 'workspaceWrite' },
    });

    // `/new` starts a brand new thread without respawning codex app-server.
    const newEvents = await collectEvents(session, { id: 't3', text: '/new' });
    expect(harness.spawnCalls).toHaveLength(1);
    expect(session.externalSessionId).toBe('thr_2');
    expect(newEvents).toContainEqual({ type: 'session_id', sessionId: 'thr_2' });

    await session.dispose?.();
  });

  it('injects proxy env safely (BAOCODE_PROXY_* always, OPENAI_* when useProxy is enabled)', async () => {
    const standardHandler = (msg: JsonRpcMessage, proc: MockCodexProcess) => {
      if (msg.method === 'initialize') proc.sendJson({ id: msg.id, result: {} });
      else if (msg.method === 'thread/start')
        proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_p' } } });
      else if (msg.method === 'turn/start') {
        proc.sendJson({ id: msg.id, result: { turn: { id: 'tp1' } } });
        proc.sendJson({
          method: 'turn/completed',
          params: { turn: { id: 'tp1', status: 'completed' } },
        });
      }
    };

    // Default: useProxy = false -> exposes BAOCODE_PROXY_* & NO_PROXY without overriding OPENAI_BASE_URL.
    const hDefault = createHarness({
      proxyUrl: 'http://127.0.0.1:48000/p/openai',
      proxyToken: 'tok_secret',
      onServerMessage: standardHandler,
    });
    const sDefault = await hDefault.createSession();
    await collectEvents(sDefault, { id: 'p1', text: 'hi' });
    const envDefault = hDefault.spawnCalls[0].opts?.env ?? {};
    expect(envDefault.BAOCODE_PROXY_URL).toBe('http://127.0.0.1:48000/p/openai');
    expect(envDefault.BAOCODE_PROXY_TOKEN).toBe('tok_secret');
    expect(envDefault.NO_PROXY).toBe('127.0.0.1,localhost');
    expect(envDefault.OPENAI_BASE_URL).toBeUndefined();
    await sDefault.dispose?.();

    // With useProxy = true -> injects OPENAI_BASE_URL & OPENAI_API_KEY too.
    const hProxy = createHarness({
      config: { useProxy: true },
      proxyUrl: 'http://127.0.0.1:48000/p/openai',
      proxyToken: 'tok_secret',
      onServerMessage: standardHandler,
    });
    const sProxy = await hProxy.createSession();
    await collectEvents(sProxy, { id: 'p2', text: 'hi' });
    const envProxy = hProxy.spawnCalls[0].opts?.env ?? {};
    expect(envProxy.OPENAI_BASE_URL).toBe('http://127.0.0.1:48000/p/openai');
    expect(envProxy.OPENAI_API_KEY).toBe('tok_secret');
    await sProxy.dispose?.();
  });
});

describe('Codex SSH remote execution (isRemote: true) & error handling', () => {
  it('runs transparently over SSH remote host with remote native cwd, forwarded proxy, and approvals', async () => {
    const harness = createHarness({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'gpu-devbox',
        homeDir: '/home/ubuntu',
      },
      cwd: '/home/ubuntu/projects/baocode',
      whichResult: '/home/ubuntu/.nvm/bin/codex',
      proxyUrl: 'http://127.0.0.1:51234/p/codex',
      proxyToken: 'remote_tok_999',
      config: { useProxy: true, extraArgs: ['--experimental-json'] },
      onAsk: () => ({
        kind: 'approval',
        decision: 'allow_once',
        approved: true,
      }),
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: { userAgent: 'codex-linux' } });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({
            id: msg.id,
            result: { thread: { id: 'thr_remote_1' } },
          });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_r1' } } });
          proc.sendJson({
            id: 'r_appr_1',
            method: 'item/commandExecution/requestApproval',
            params: {
              itemId: 'rcmd_1',
              command: 'nvidia-smi',
              cwd: '/home/ubuntu/projects/baocode',
              reason: 'Check remote GPU availability',
            },
          });
        } else if (!msg.method && msg.id === 'r_appr_1') {
          expect((msg.result as Record<string, unknown>).decision).toBe('accept');
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'rcmd_1',
                type: 'commandExecution',
                command: 'nvidia-smi',
                status: 'completed',
                aggregatedOutput: 'NVIDIA H100 80GB',
                exitCode: 0,
              },
            },
          });
          proc.sendJson({
            method: 'item/completed',
            params: {
              item: {
                id: 'rmsg_1',
                type: 'agentMessage',
                text: 'Remote GPU is ready.',
              },
            },
          });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_r1', status: 'completed' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    expect(session.metadata).toMatchObject({
      isRemote: true,
      hostId: 'gpu-devbox',
    });

    const events = await collectEvents(session, {
      id: 'tr1',
      text: 'Check GPU status',
    });

    expect(harness.spawnCalls).toHaveLength(1);
    expect(harness.spawnCalls[0].executable).toBe('/home/ubuntu/.nvm/bin/codex');
    expect(harness.spawnCalls[0].args).toEqual([
      'app-server',
      '--experimental-json',
    ]);
    expect(harness.spawnCalls[0].opts?.cwd).toBe('/home/ubuntu/projects/baocode');
    expect(harness.spawnCalls[0].opts?.env).toMatchObject({
      OPENAI_BASE_URL: 'http://127.0.0.1:51234/p/codex',
      OPENAI_API_KEY: 'remote_tok_999',
      NO_PROXY: '127.0.0.1,localhost',
    });

    expect(events).toContainEqual({
      type: 'session_id',
      sessionId: 'thr_remote_1',
    });
    expect(events).toContainEqual({
      type: 'text',
      itemId: 'rmsg_1',
      text: 'Remote GPU is ready.',
    });
    expect(events[events.length - 1].type).toBe('done');

    await session.dispose?.();
  });

  it('falls back to host.fs.exists for explicit executable paths and reports remote host when missing', async () => {
    const hFound = createHarness({
      config: { executable: '/opt/codex/bin/codex' },
      whichResult: null,
      existingPaths: ['/opt/codex/bin/codex'],
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') proc.sendJson({ id: msg.id, result: {} });
        else if (msg.method === 'thread/start')
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_opt' } } });
        else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 't_opt' } } });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 't_opt', status: 'completed' } },
          });
        }
      },
    });
    const sFound = await hFound.createSession();
    await collectEvents(sFound, { id: 'to1', text: 'ping' });
    expect(hFound.spawnCalls[0].executable).toBe('/opt/codex/bin/codex');
    await sFound.dispose?.();

    const hMissing = createHarness({
      platform: { os: 'linux', isRemote: true, hostId: 'prod-box' },
      whichResult: null,
    });
    const sMissing = await hMissing.createSession();
    let caught: unknown;
    try {
      await collectEvents(sMissing, { id: 'tm1', text: 'ping' });
    } catch (err) {
      caught = err;
    }
    expect(caught).toBeInstanceOf(PluginError);
    expect((caught as PluginError).code).toBe('CODEX_NOT_FOUND');
    expect((caught as PluginError).message).toContain('prod-box');
  });

  it('handles mid-turn process crash and auto-resumes thread on next turn', async () => {
    const resumedIds: string[] = [];

    const harness = createHarness({
      onServerMessage(msg, proc, spawnIdx) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_survive' } } });
        } else if (msg.method === 'thread/resume') {
          resumedIds.push(String(msg.params?.threadId ?? ''));
          proc.sendJson({
            id: msg.id,
            result: { thread: { id: String(msg.params?.threadId ?? '') } },
          });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: `turn_${spawnIdx}` } } });
          if (spawnIdx === 0) {
            proc.sendStderr('fatal: out of memory\n');
            setTimeout(() => proc.exit(137), 10);
          } else {
            proc.sendJson({
              method: 'item/completed',
              params: {
                item: { id: 'm_rec', type: 'agentMessage', text: 'Recovered!' },
              },
            });
            proc.sendJson({
              method: 'turn/completed',
              params: { turn: { id: `turn_${spawnIdx}`, status: 'completed' } },
            });
          }
        }
      },
    });

    const session = await harness.createSession();
    const crashEvents = await collectEvents(session, {
      id: 't_crash',
      text: 'Do heavy work',
    });

    const errEvent = crashEvents.find((e) => e.type === 'error');
    expect(errEvent).toBeDefined();
    if (errEvent?.type === 'error') {
      expect(errEvent.code).toBe('CODEX_PROCESS_EXITED');
      expect(errEvent.recoverable).toBe(false);
      expect(errEvent.message).toContain('137');
      expect(errEvent.message).toContain('out of memory');
    }
    const crashDone = crashEvents[crashEvents.length - 1];
    expect(crashDone.type).toBe('done');
    if (crashDone.type === 'done') {
      expect(crashDone.interrupted).toBe(true);
    }

    // Next turn respawns codex app-server and automatically calls thread/resume!
    const recoveryEvents = await collectEvents(session, {
      id: 't_recover',
      text: 'Continue after crash',
    });
    expect(harness.spawnCalls).toHaveLength(2);
    expect(resumedIds).toEqual(['thr_survive']);
    expect(recoveryEvents).toContainEqual({
      type: 'text',
      itemId: 'm_rec',
      text: 'Recovered!',
    });

    await session.dispose?.();
  });

  it('cancelling while suspended on session.ask sends decline and turn/interrupt', async () => {
    const controller = new AbortController();
    let approvalDecision: unknown;
    let interruptedTurn: unknown;

    const harness = createHarness({
      onAsk() {
        return new Promise<AskResponse>((_resolve, reject) => {
          controller.signal.addEventListener(
            'abort',
            () => reject(new PluginError('CANCELLED', 'User cancelled ask')),
            { once: true },
          );
        });
      },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_ask_c' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_ac1' } } });
          proc.sendJson({
            id: 'srv_ask_c1',
            method: 'item/commandExecution/requestApproval',
            params: { itemId: 'c1', command: 'make deploy' },
          });
          setTimeout(() => controller.abort('Cancelled during approval'), 15);
        } else if (!msg.method && msg.id === 'srv_ask_c1') {
          approvalDecision = (msg.result as Record<string, unknown>)?.decision;
        } else if (msg.method === 'turn/interrupt') {
          interruptedTurn = msg.params?.turnId;
          proc.sendJson({ id: msg.id, result: {} });
          proc.sendJson({
            method: 'turn/completed',
            params: { turn: { id: 'turn_ac1', status: 'interrupted' } },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(
      session,
      { id: 'tac1', text: 'Deploy' },
      controller.signal,
    );

    // Wait a microtask for async decline response to flush.
    await new Promise((r) => setTimeout(r, 10));
    expect(approvalDecision).toBe('decline');
    expect(interruptedTurn).toBe('turn_ac1');
    const done = events[events.length - 1];
    expect(done.type).toBe('done');
    if (done.type === 'done') {
      expect(done.interrupted).toBe(true);
    }

    await session.dispose?.();
  });

  it('sends turn/interrupt when turn/start resolves late after AbortSignal already fired', async () => {
    const controller = new AbortController();
    let interrupted: Record<string, unknown> | undefined;

    const harness = createHarness({
      config: { interruptGraceMs: 20 },
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_late' } } });
        } else if (msg.method === 'turn/start') {
          // Abort immediately, respond to turn/start AFTER grace timer expires.
          setTimeout(() => controller.abort('Early abort'), 5);
          setTimeout(() => {
            proc.sendJson({
              id: msg.id,
              result: { turn: { id: 'turn_late_1' } },
            });
          }, 50);
        } else if (msg.method === 'turn/interrupt') {
          interrupted = msg.params;
          proc.sendJson({ id: msg.id, result: {} });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(
      session,
      { id: 'tl1', text: 'Slow turn/start' },
      controller.signal,
    );

    expect(events[events.length - 1]).toMatchObject({
      type: 'done',
      interrupted: true,
    });

    // Wait for late turn/start response to trigger background turn/interrupt.
    await new Promise((r) => setTimeout(r, 60));
    expect(interrupted).toEqual({
      threadId: 'thr_late',
      turnId: 'turn_late_1',
    });

    await session.dispose?.();
  });

  it('handles summaryPartAdded, totalTokens-only usage, and turn/completed failed status', async () => {
    const harness = createHarness({
      onServerMessage(msg, proc) {
        if (msg.method === 'initialize') {
          proc.sendJson({ id: msg.id, result: {} });
        } else if (msg.method === 'thread/start') {
          proc.sendJson({ id: msg.id, result: { thread: { id: 'thr_edge' } } });
        } else if (msg.method === 'turn/start') {
          proc.sendJson({ id: msg.id, result: { turn: { id: 'turn_e1' } } });
          proc.sendJson({
            method: 'item/started',
            params: { item: { id: 'r_edge', type: 'reasoning' } },
          });
          proc.sendJson({
            method: 'item/reasoning/summaryTextDelta',
            params: { itemId: 'r_edge', delta: 'Part A' },
          });
          proc.sendJson({
            method: 'item/reasoning/summaryPartAdded',
            params: { itemId: 'r_edge', summaryIndex: 1 },
          });
          proc.sendJson({
            method: 'item/reasoning/summaryTextDelta',
            params: { itemId: 'r_edge', delta: 'Part B' },
          });
          proc.sendJson({
            method: 'thread/tokenUsage/updated',
            params: {
              tokenUsage: {
                last: { totalTokens: 18400 },
                modelContextWindow: 272000,
              },
            },
          });
          proc.sendJson({
            method: 'turn/completed',
            params: {
              turn: {
                id: 'turn_e1',
                status: 'failed',
                error: { message: 'Rate limit exceeded' },
              },
            },
          });
        }
      },
    });

    const session = await harness.createSession();
    const events = await collectEvents(session, { id: 'te1', text: 'Test edge' });

    expect(
      events.filter((e) => e.type === 'thinking').map((e) => e.text),
    ).toEqual(['Part A', '\n\nPart B']);
    expect(events).toContainEqual({
      type: 'usage',
      inputTokens: 18400,
      outputTokens: 0,
      contextWindow: 272000,
    });
    expect(events).toContainEqual({
      type: 'error',
      message: 'Rate limit exceeded',
      code: 'CODEX_TURN_FAILED',
      recoverable: true,
    });
    expect(events[events.length - 1]).toMatchObject({
      type: 'done',
      interrupted: true,
    });

    await session.dispose?.();
  });
});
