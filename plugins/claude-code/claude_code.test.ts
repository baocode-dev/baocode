import { describe, expect, test } from 'bun:test';
import {
  PluginError,
  type AskRequest,
  type AskResponse,
  type CreateKernelSessionInput,
  type HostDirEntry,
  type HostFileStat,
  type HostPlatformInfo,
  type HostProcess,
  type HostSpawnOptions,
  type KernelEvent,
  type KernelHostEnv,
  type KernelProviderSpec,
  type PluginContext,
} from '@baocode/api';
import manifest from './plugin.json';
import {
  ASK_ENDED_NOTE,
  ASK_MODE_NOTE,
  CLAUDE_CODE_CAPABILITIES,
  CLAUDE_CODE_KERNEL_ID,
  CLAUDE_ENV,
  ClaudeStreamTranslator,
  ControlChannel,
  NdjsonLineParser,
  activate,
  buildClaudeLaunchSpec,
  createClaudeCodeSession,
  describePermissionRules,
  isPlanPath,
  type ClaudeSessionConfig,
} from './index.ts';

// --- In-Memory Fake HostProcess & KernelHostEnv -----------------------------

class PushStream<T> implements AsyncIterable<T> {
  private readonly buffer: T[] = [];
  private readonly waiters: Array<(res: IteratorResult<T>) => void> = [];
  private ended = false;

  push(value: T): void {
    if (this.ended) return;
    const waiter = this.waiters.shift();
    if (waiter) {
      waiter({ value, done: false });
    } else {
      this.buffer.push(value);
    }
  }

  end(): void {
    if (this.ended) return;
    this.ended = true;
    while (this.waiters.length > 0) {
      this.waiters.shift()!({ value: undefined as unknown as T, done: true });
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<T> {
    return {
      next: () => {
        if (this.buffer.length > 0) {
          return Promise.resolve({ value: this.buffer.shift()!, done: false });
        }
        if (this.ended) {
          return Promise.resolve({ value: undefined as unknown as T, done: true });
        }
        return new Promise((resolve) => {
          this.waiters.push(resolve);
        });
      },
    };
  }
}

class FakeClaudeProcess implements HostProcess {
  readonly pid: number;
  readonly tempFilePaths: Readonly<Record<string, string>>;
  readonly stdoutStream = new PushStream<string>();
  readonly stderrStream = new PushStream<string>();
  readonly stdout: AsyncIterable<string> = this.stdoutStream;
  readonly stderr: AsyncIterable<string> = this.stderrStream;
  readonly exitCode: Promise<number>;

  readonly writtenLines: string[] = [];
  readonly writtenMessages: Record<string, unknown>[] = [];
  readonly killSignals: string[] = [];
  stdinClosed = false;

  private resolveExit!: (code: number) => void;
  private exited = false;
  private readonly onMessage?: (
    msg: Record<string, unknown>,
    proc: FakeClaudeProcess,
  ) => void;
  private readonly onKill?: (signal: string, proc: FakeClaudeProcess) => void;

  constructor(options: {
    pid?: number;
    tempFiles?: Record<string, string>;
    onMessage?: (
      msg: Record<string, unknown>,
      proc: FakeClaudeProcess,
    ) => void;
    onKill?: (signal: string, proc: FakeClaudeProcess) => void;
  }) {
    this.pid = options.pid ?? 42001;
    const paths: Record<string, string> = {};
    for (const key of Object.keys(options.tempFiles ?? {})) {
      paths[key] = `/tmp/baocode-fake-${this.pid}/${key}`;
    }
    this.tempFilePaths = Object.freeze(paths);
    this.onMessage = options.onMessage;
    this.onKill = options.onKill;
    this.exitCode = new Promise<number>((resolve) => {
      this.resolveExit = resolve;
    });
  }

  async write(data: string): Promise<void> {
    if (this.stdinClosed || this.exited) {
      throw new Error('Process stdin is closed');
    }
    for (const rawLine of data.split('\n')) {
      const trimmed = rawLine.trim();
      if (!trimmed) continue;
      this.writtenLines.push(trimmed);
      const parsed = JSON.parse(trimmed) as Record<string, unknown>;
      this.writtenMessages.push(parsed);
      queueMicrotask(() => {
        this.onMessage?.(parsed, this);
      });
    }
  }

  async closeStdin(): Promise<void> {
    this.stdinClosed = true;
  }

  async kill(signal = 'SIGTERM'): Promise<void> {
    this.killSignals.push(signal);
    if (this.onKill) {
      this.onKill(signal, this);
    } else {
      this.finish(signal === 'SIGKILL' ? 137 : 143);
    }
  }

  emitJson(obj: Record<string, unknown>): void {
    this.stdoutStream.push(`${JSON.stringify(obj)}\n`);
  }

  emitRawStdout(chunk: string): void {
    this.stdoutStream.push(chunk);
  }

  emitStderr(chunk: string): void {
    this.stderrStream.push(chunk);
  }

  respondControl(
    requestId: string,
    payload: Record<string, unknown> = {},
  ): void {
    this.emitJson({
      type: 'control_response',
      response: {
        subtype: 'success',
        request_id: requestId,
        response: payload,
      },
    });
  }

  finish(code = 0): void {
    if (this.exited) return;
    this.exited = true;
    this.stdoutStream.end();
    this.stderrStream.end();
    this.resolveExit(code);
  }
}

interface SpawnRecord {
  executable: string;
  args: string[];
  opts?: HostSpawnOptions;
  proc: FakeClaudeProcess;
}

function createMockHostEnv(options: {
  platform?: HostPlatformInfo;
  whichMap?: Record<string, string | null>;
  files?: Record<string, string>;
  onSpawn: (
    executable: string,
    args: string[],
    opts: HostSpawnOptions | undefined,
    index: number,
  ) => FakeClaudeProcess;
}): {
  host: KernelHostEnv;
  spawns: SpawnRecord[];
  whichCalls: string[];
  fsReads: string[];
} {
  const platform: HostPlatformInfo = options.platform ?? {
    os: 'macos',
    isRemote: false,
    homeDir: '/Users/tester',
  };
  const files = new Map<string, string>(Object.entries(options.files ?? {}));
  const spawns: SpawnRecord[] = [];
  const whichCalls: string[] = [];
  const fsReads: string[] = [];

  const host: KernelHostEnv = {
    platform,
    async which(executable: string): Promise<string | null> {
      whichCalls.push(executable);
      if (options.whichMap && executable in options.whichMap) {
        return options.whichMap[executable] ?? null;
      }
      return platform.os === 'windows'
        ? `C:\\Users\\tester\\.local\\bin\\${executable}.exe`
        : `/usr/local/bin/${executable}`;
    },
    async spawn(
      executable: string,
      args: string[],
      opts?: HostSpawnOptions,
    ): Promise<HostProcess> {
      const proc = options.onSpawn(executable, args, opts, spawns.length);
      spawns.push({ executable, args: [...args], opts, proc });
      return proc;
    },
    fs: {
      async readText(path: string): Promise<string> {
        fsReads.push(path);
        const content = files.get(path);
        if (content === undefined) {
          throw new PluginError('ENOENT', `File not found: ${path}`);
        }
        return content;
      },
      async writeText(path: string, content: string): Promise<void> {
        files.set(path, content);
      },
      async exists(path: string): Promise<boolean> {
        return files.has(path);
      },
      async listDir(_path: string): Promise<HostDirEntry[]> {
        return [];
      },
      async stat(path: string): Promise<HostFileStat> {
        const content = files.get(path);
        return content !== undefined
          ? { exists: true, type: 'file', size: content.length }
          : { exists: false };
      },
      async mkdir(_path: string): Promise<void> {},
      async remove(path: string): Promise<void> {
        files.delete(path);
      },
    },
  };

  return { host, spawns, whichCalls, fsReads };
}

function createMockPluginContext(
  configValues: Record<string, unknown> = {},
): {
  ctx: PluginContext;
  registeredKernels: Map<string, KernelProviderSpec>;
  logs: Array<{ level: string; message: string }>;
} {
  const registeredKernels = new Map<string, KernelProviderSpec>();
  const logs: Array<{ level: string; message: string }> = [];
  const state = new Map<string, unknown>();

  const ctx: PluginContext = {
    pluginId: 'claude-code',
    version: '0.1.0',
    rootDir: '/plugins/claude-code',
    models: {
      provide: () => () => {},
      intercept: () => () => {},
    },
    kernels: {
      provide(id, spec) {
        registeredKernels.set(id, spec);
        return () => {
          registeredKernels.delete(id);
        };
      },
    },
    auth: {
      async openLoopback() {
        throw new Error('not used');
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
      async get<T = unknown>(key?: string): Promise<T | undefined> {
        if (key === undefined) return configValues as T;
        return configValues[key] as T | undefined;
      },
    },
    state: {
      async get<T = unknown>(key: string): Promise<T | undefined> {
        return state.get(key) as T | undefined;
      },
      async set<T = unknown>(key: string, value: T | null): Promise<void> {
        if (value === null) state.delete(key);
        else state.set(key, value);
      },
    },
    log: {
      debug: (message) => logs.push({ level: 'debug', message }),
      info: (message) => logs.push({ level: 'info', message }),
      warn: (message) => logs.push({ level: 'warn', message }),
      error: (message) => logs.push({ level: 'error', message }),
    },
    onDispose() {},
  };

  return { ctx, registeredKernels, logs };
}

async function collectEvents(
  iterable: AsyncIterable<KernelEvent>,
): Promise<KernelEvent[]> {
  const out: KernelEvent[] = [];
  for await (const ev of iterable) {
    out.push(ev);
  }
  return out;
}

function makeSessionInput(
  host: KernelHostEnv,
  overrides: Partial<CreateKernelSessionInput> = {},
): CreateKernelSessionInput {
  return {
    cwd: '/Users/tester/project',
    settings: {},
    workspaceFolders: ['/Users/tester/project'],
    session: {
      id: 'sess-host-1',
      async ask(_req: AskRequest): Promise<AskResponse> {
        return { kind: 'approval', decision: 'allow_once', approved: true };
      },
    },
    host,
    ...overrides,
  };
}

// --- Tests ------------------------------------------------------------------

describe('plugin manifest & activation', () => {
  test('plugin.json declares claude-code kernel id and entry', () => {
    expect(manifest.id).toBe('claude-code');
    expect(manifest.main).toBe('index.ts');
    expect(manifest.contributes.kernels).toEqual(['claude-code']);
  });

  test('activate registers claude-code kernel with full capabilities', async () => {
    const { ctx, registeredKernels } = createMockPluginContext();
    await activate(ctx);

    const spec = registeredKernels.get(CLAUDE_CODE_KERNEL_ID);
    expect(spec).toBeDefined();
    expect(spec!.label).toBe('Claude Code');
    expect(spec!.capabilities).toEqual(CLAUDE_CODE_CAPABILITIES);
    expect(spec!.capabilities?.supportsImages).toBe(true);
    expect(spec!.capabilities?.supportsThinking).toBe(true);
    expect(spec!.capabilities?.supportsTools).toBe(true);
    expect(spec!.capabilities?.supportsApproval).toBe(true);
    expect(spec!.capabilities?.supportsQuestions).toBe(true);
    expect(spec!.capabilities?.supportsHandoff).toBe(true);
    expect(spec!.capabilities?.supportsCancel).toBe(true);
    expect(spec!.capabilities?.supportsModelSelection).toBe(true);
    expect(spec!.capabilities?.supportsModeSelection).toBe(true);
    expect(spec!.capabilities?.supportsPermissionSelection).toBe(true);
    expect(spec!.capabilities?.supportsFileEdits).toBe(true);
    expect(spec!.capabilities?.models?.length).toBeGreaterThanOrEqual(4);
    expect(spec!.capabilities?.modes?.map((m) => m.id)).toEqual([
      'agent',
      'ask',
      'plan',
    ]);
    expect(spec!.capabilities?.permissions?.map((p) => p.id)).toEqual([
      'default',
      'acceptEdits',
      'auto',
      'dontAsk',
      'bypassPermissions',
    ]);
  });
});

describe('protocol helpers & launch spec security', () => {
  test('injects proxyUrl/proxyToken into env and 0600 tempFiles without leaking token in args', () => {
    const spec = buildClaudeLaunchSpec({
      cwd: '/work/repo',
      model: 'sonnet',
      mode: 'agent',
      permission: 'bypassPermissions',
      effort: 'high',
      resumeSessionId: 'prev-sess-9',
      workspaceFolders: ['/work/repo', '/work/shared'],
      proxyUrl: 'http://127.0.0.1:48123/p/openrouter',
      proxyToken: 'super-secret-proxy-token-xyz',
      persist: false,
      appendSystemPrompt: true,
    });

    // Core stream-json flags present.
    expect(spec.args).toContain('--output-format');
    expect(spec.args).toContain('--input-format');
    expect(spec.args).toContain('--verbose');
    expect(spec.args).toContain('--include-partial-messages');
    expect(spec.args).toContain('--permission-prompt-tool');
    expect(spec.args).toContain('--model');
    expect(spec.args).toContain('sonnet');
    expect(spec.args).toContain('--effort');
    expect(spec.args).toContain('high');
    expect(spec.args).toContain('--resume');
    expect(spec.args).toContain('prev-sess-9');
    expect(spec.args).toContain('--add-dir');
    expect(spec.args).toContain('/work/shared');
    expect(spec.args).not.toContain('/work/repo'); // cwd is not duplicated in --add-dir
    expect(spec.args).toContain('--no-session-persistence');

    // bypassPermissions maps to acceptEdits for CLI safety (root-safe).
    const pmIdx = spec.args.indexOf('--permission-mode');
    expect(spec.args[pmIdx + 1]).toBe('acceptEdits');

    // Secrets NEVER appear in command-line args.
    expect(spec.args.join(' ')).not.toContain('super-secret-proxy-token-xyz');
    expect(spec.args).toContain('--settings');
    expect(spec.args).toContain('${tempFile:settings.json}');
    expect(spec.args).toContain('--append-system-prompt-file');
    expect(spec.args).toContain('${tempFile:system-prompt.txt}');

    // Env and settings.json tempFile both carry proxy URL + auth token & loopback NO_PROXY.
    expect(spec.env[CLAUDE_ENV.baseUrl]).toBe(
      'http://127.0.0.1:48123/p/openrouter',
    );
    expect(spec.env[CLAUDE_ENV.authToken]).toBe('super-secret-proxy-token-xyz');
    expect(spec.env[CLAUDE_ENV.apiKey]).toBe('');
    expect(spec.env.NO_PROXY).toBe('127.0.0.1,localhost');
    expect(spec.env[CLAUDE_ENV.entrypoint]).toBeUndefined();

    const parsedSettings = JSON.parse(spec.tempFiles['settings.json']) as {
      env: Record<string, string>;
    };
    expect(parsedSettings.env[CLAUDE_ENV.baseUrl]).toBe(
      'http://127.0.0.1:48123/p/openrouter',
    );
    expect(parsedSettings.env[CLAUDE_ENV.authToken]).toBe(
      'super-secret-proxy-token-xyz',
    );
    expect(parsedSettings.env[CLAUDE_ENV.apiKey]).toBe('');
    expect(parsedSettings.env[CLAUDE_ENV.additionalDirsClaudeMd]).toBe('1');
    expect(spec.tempFiles['system-prompt.txt']).toContain('<citing_code>');
  });

  test('sets CLAUDE_CODE_ENTRYPOINT=baocode when running without proxy override', () => {
    const spec = buildClaudeLaunchSpec({
      cwd: '/work/repo',
      mode: 'agent',
      permission: 'default',
      workspaceFolders: [],
      appendSystemPrompt: false,
    });

    expect(spec.env[CLAUDE_ENV.entrypoint]).toBe('baocode');
    expect(spec.env[CLAUDE_ENV.baseUrl]).toBeUndefined();
    expect(spec.tempFiles['system-prompt.txt']).toBeUndefined();
    expect(spec.args).not.toContain('--model');
  });

  test('NdjsonLineParser splits arbitrary UTF-8 chunks, CRLF, and preserves non-JSON noise', () => {
    const parser = new NdjsonLineParser();
    const a = parser.push('warning: noisy banner\r\n{"type":"sys');
    expect(a.messages).toEqual([]);
    expect(a.nonJsonLines).toEqual(['warning: noisy banner']);

    const b = parser.push('tem","subtype":"init"}\n{"type":"result"');
    expect(b.messages).toEqual([{ type: 'system', subtype: 'init' }]);

    const c = parser.flush();
    expect(c.messages).toEqual([]);
    expect(c.nonJsonLines).toEqual(['{"type":"result"']);
  });

  test('isPlanPath and describePermissionRules match Claude Code conventions', () => {
    expect(isPlanPath('/Users/me/.claude/plans/refactor.md')).toBe(true);
    expect(isPlanPath('C:\\Users\\me\\.claude\\plans\\plan.md')).toBe(true);
    expect(isPlanPath('/Users/me/project/src/app.ts')).toBe(false);

    expect(
      describePermissionRules([
        {
          type: 'addRules',
          rules: [{ toolName: 'Bash', ruleContent: 'npm test' }],
        },
        { type: 'setMode', mode: 'acceptEdits' },
      ]),
    ).toBe('Always allow Bash(npm test), accept edits for this session');
  });

  test('ControlChannel correlates request_id, refuses errors, and fails pending on exit', async () => {
    const sent: Record<string, unknown>[] = [];
    const ch = new ControlChannel((msg) => {
      sent.push(msg);
    });

    const p1 = ch.request('initialize', { promptSuggestions: false });
    const req1Id = sent[0].request_id as string;
    expect(ch.pendingCount).toBe(1);

    expect(
      ch.receive({
        type: 'control_response',
        response: {
          subtype: 'success',
          request_id: req1Id,
          response: { ok: true },
        },
      }),
    ).toBe(true);
    expect(await p1).toEqual({ ok: true });

    const p2 = ch.request('set_model', { model: 'opus' });
    ch.failAll('process exited');
    await expect(p2).rejects.toThrow('set_model: process exited');
    expect(ch.pendingCount).toBe(0);
  });
});

describe('ClaudeCodeSession end-to-end protocol streaming', () => {
  test('streams thinking, text, tool_start, tool_input_delta, tool_end, file_edit, plan_written, usage, session_renamed, and done', async () => {
    const { ctx } = createMockPluginContext();
    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              const req = msg.request as Record<string, unknown>;
              if (req.subtype === 'initialize') {
                proc.respondControl(msg.request_id as string, {
                  models: [{ value: 'opus', displayName: 'Opus' }],
                });
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'system',
                subtype: 'init',
                session_id: 'cc-sess-001',
                model: 'claude-sonnet-4-6',
                permissionMode: 'default',
              });
              proc.emitJson({
                type: 'system',
                subtype: 'session_title_changed',
                title: 'Refactor auth module',
                automatic: true,
              });
              // Thinking stream split across chunks
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'message_start',
                  message: {
                    id: 'msg_1',
                    usage: { input_tokens: 100, cache_read_input_tokens: 50 },
                  },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_start',
                  index: 0,
                  content_block: { type: 'thinking', thinking: '' },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 0,
                  delta: { type: 'thinking_delta', thinking: 'Checking auth ' },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 0,
                  delta: { type: 'thinking_delta', thinking: 'files now.' },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: { type: 'content_block_stop', index: 0 },
              });
              // Tool call with incremental input_json_delta
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_start',
                  index: 1,
                  content_block: {
                    type: 'tool_use',
                    id: 'toolu_edit_1',
                    name: 'Edit',
                    input: {},
                  },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 1,
                  delta: {
                    type: 'input_json_delta',
                    partial_json: '{"file_path":"/Users/tester/project/a.ts",',
                  },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 1,
                  delta: {
                    type: 'input_json_delta',
                    partial_json: '"old_string":"old","new_string":"new"}',
                  },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: { type: 'content_block_stop', index: 1 },
              });
              // Subagent noise with parent_tool_use_id should be ignored
              proc.emitJson({
                type: 'stream_event',
                parent_tool_use_id: 'toolu_subagent_x',
                event: {
                  type: 'content_block_delta',
                  index: 0,
                  delta: { type: 'text_delta', text: 'SHOULD_NOT_LEAK' },
                },
              });
              // Text stream with leading whitespace buffered
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_start',
                  index: 2,
                  content_block: { type: 'text', text: '' },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 2,
                  delta: { type: 'text_delta', text: '\n\n' },
                },
              });
              // Split one JSON line across two raw stdout chunks
              const textDeltaLine = JSON.stringify({
                type: 'stream_event',
                event: {
                  type: 'content_block_delta',
                  index: 2,
                  delta: { type: 'text_delta', text: 'Updated a.ts!' },
                },
              });
              proc.emitRawStdout(textDeltaLine.slice(0, 25));
              proc.emitRawStdout(`${textDeltaLine.slice(25)}\n`);
              proc.emitJson({
                type: 'stream_event',
                event: {
                  type: 'message_delta',
                  delta: { stop_reason: 'tool_use' },
                  usage: { output_tokens: 45 },
                },
              });
              proc.emitJson({
                type: 'stream_event',
                event: { type: 'message_stop' },
              });
              // Whole assistant arrives afterwards: must NOT duplicate already streamed text/thinking
              proc.emitJson({
                type: 'assistant',
                message: {
                  id: 'msg_1',
                  role: 'assistant',
                  content: [
                    { type: 'thinking', thinking: 'Checking auth files now.' },
                    {
                      type: 'tool_use',
                      id: 'toolu_edit_1',
                      name: 'Edit',
                      input: {
                        file_path: '/Users/tester/project/a.ts',
                        old_string: 'old',
                        new_string: 'new',
                      },
                    },
                    { type: 'text', text: '\n\nUpdated a.ts!' },
                  ],
                },
              });
              // Tool result with structuredPatch -> tool_end + file_edit
              proc.emitJson({
                type: 'user',
                message: {
                  role: 'user',
                  content: [
                    {
                      type: 'tool_result',
                      tool_use_id: 'toolu_edit_1',
                      content: 'File updated.',
                    },
                  ],
                },
                tool_use_result: {
                  filePath: '/Users/tester/project/a.ts',
                  originalFile: 'const x = "old";\n',
                  structuredPatch: [
                    {
                      oldStart: 1,
                      oldLines: 1,
                      newStart: 1,
                      newLines: 1,
                      lines: ['-const x = "old";', '+const x = "new";'],
                    },
                  ],
                },
              });
              // Plan file write -> plan_written (not file_edit)
              proc.emitJson({
                type: 'assistant',
                message: {
                  id: 'msg_2',
                  role: 'assistant',
                  content: [
                    {
                      type: 'tool_use',
                      id: 'toolu_plan_1',
                      name: 'Write',
                      input: {
                        file_path: '/Users/tester/.claude/plans/auth-plan.md',
                        content: '# Plan\n1. Step one',
                      },
                    },
                  ],
                },
              });
              proc.emitJson({
                type: 'user',
                message: {
                  role: 'user',
                  content: [
                    {
                      type: 'tool_result',
                      tool_use_id: 'toolu_plan_1',
                      content: 'Wrote plan.',
                    },
                  ],
                },
                tool_use_result: {
                  type: 'create',
                  filePath: '/Users/tester/.claude/plans/auth-plan.md',
                  content: '# Plan\n1. Step one',
                },
              });
              // Compacting activity transition
              proc.emitJson({
                type: 'system',
                subtype: 'status',
                status: 'compacting',
              });
              proc.emitJson({
                type: 'system',
                subtype: 'compact_boundary',
              });
              // Result with usage, cost, contextWindow
              proc.emitJson({
                type: 'result',
                subtype: 'success',
                is_error: false,
                duration_ms: 820,
                total_cost_usd: 0.015,
                usage: {
                  input_tokens: 120,
                  output_tokens: 60,
                  cache_read_input_tokens: 50,
                  cache_creation_input_tokens: 10,
                },
                modelUsage: {
                  'claude-sonnet-4-6': { contextWindow: 200000 },
                },
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host));
    const events = await collectEvents(
      session.send(
        { id: 't1', text: 'Update a.ts' },
        new AbortController().signal,
      ),
    );

    expect(spawns.length).toBe(1);
    expect(session.observedSessionId).toBe('cc-sess-001');
    expect(session.externalSessionId).toBe('cc-sess-001');

    // External session ID surfaced once for BaoCode asset store kernelSessionRefs
    const sessionIdEvents = events.filter(
      (e): e is Extract<KernelEvent, { type: 'session_id' }> =>
        e.type === 'session_id',
    );
    expect(sessionIdEvents).toEqual([
      { type: 'session_id', sessionId: 'cc-sess-001' },
    ]);

    // Session renamed
    expect(events).toContainEqual({
      type: 'session_renamed',
      title: 'Refactor auth module',
      automatic: true,
    });

    // Thinking streamed once (not duplicated by assistant message)
    const thinkingTexts = events
      .filter((e): e is Extract<KernelEvent, { type: 'thinking' }> => e.type === 'thinking')
      .map((e) => e.text)
      .join('');
    expect(thinkingTexts).toBe('Checking auth files now.');

    // Text streamed once with buffered leading whitespace preserved when non-blank arrived,
    // and subagent text excluded
    const assistantTexts = events
      .filter((e): e is Extract<KernelEvent, { type: 'text' }> => e.type === 'text')
      .map((e) => e.text)
      .join('');
    expect(assistantTexts).toBe('\n\nUpdated a.ts!');
    expect(assistantTexts).not.toContain('SHOULD_NOT_LEAK');

    // tool_start + tool_input_delta + tool_end
    const editStart = events.find(
      (e) => e.type === 'tool_start' && e.toolCallId === 'toolu_edit_1',
    );
    expect(editStart).toBeDefined();

    const inputDeltas = events.filter(
      (e): e is Extract<KernelEvent, { type: 'tool_input_delta' }> =>
        e.type === 'tool_input_delta' && e.toolCallId === 'toolu_edit_1',
    );
    expect(inputDeltas.length).toBeGreaterThanOrEqual(2);
    expect(inputDeltas.some((d) => d.input?.file_path === '/Users/tester/project/a.ts')).toBe(
      true,
    );

    const editEnd = events.find(
      (e) => e.type === 'tool_end' && e.toolCallId === 'toolu_edit_1',
    );
    expect(editEnd).toEqual({
      type: 'tool_end',
      toolCallId: 'toolu_edit_1',
      output: 'File updated.',
      isError: false,
      metadata: { toolName: 'Edit' },
    });

    // file_edit emitted for a.ts with unified diff + originalContent
    const fileEdits = events.filter(
      (e): e is Extract<KernelEvent, { type: 'file_edit' }> =>
        e.type === 'file_edit',
    );
    expect(fileEdits).toHaveLength(1);
    expect(fileEdits[0]).toEqual({
      type: 'file_edit',
      path: '/Users/tester/project/a.ts',
      kind: 'modified',
      diff: '@@ -1,1 +1,1 @@\n-const x = "old";\n+const x = "new";',
      originalContent: 'const x = "old";\n',
    });

    // plan_written emitted for plan file instead of file_edit
    expect(events).toContainEqual({
      type: 'plan_written',
      path: '/Users/tester/.claude/plans/auth-plan.md',
    });

    // Activity transitions included waiting & compacting
    const activities = events
      .filter((e): e is Extract<KernelEvent, { type: 'activity' }> => e.type === 'activity')
      .map((e) => e.activity);
    expect(activities).toContain('waiting');
    expect(activities).toContain('compacting');

    // Final done event carries usage, cost, contextWindow, durationMs
    const done = events.at(-1);
    expect(done).toEqual({
      type: 'done',
      interrupted: false,
      durationMs: 820,
      usage: {
        inputTokens: 120,
        outputTokens: 60,
        cacheReadTokens: 50,
        cacheWriteTokens: 10,
        costUsd: 0.015,
        contextWindow: 200000,
      },
    });

    await session.dispose();
  });
});

describe('control_request approval, question, elicitation, and permission modes', () => {
  test('suspends on can_use_tool -> session.ask -> writes allow_always with updatedPermissions and handles deny', async () => {
    const { ctx } = createMockPluginContext();
    const askLog: AskRequest[] = [];
    const controlResponses: Record<string, unknown>[] = [];
    let askTurn = 0;

    const { host } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'control_response') {
              const resp = msg.response as Record<string, unknown>;
              controlResponses.push(resp);
              const payload = resp.response as Record<string, unknown>;
              if (resp.request_id === 'perm-1') {
                // Approved bash -> emit tool_result then ask for second tool (which will be denied)
                proc.emitJson({
                  type: 'user',
                  message: {
                    role: 'user',
                    content: [
                      {
                        type: 'tool_result',
                        tool_use_id: 'toolu_bash_1',
                        content: 'tests passed',
                      },
                    ],
                  },
                  tool_use_result: { stdout: 'tests passed\n', stderr: '' },
                });
                proc.emitJson({
                  type: 'assistant',
                  message: {
                    id: 'msg_perm_2',
                    content: [
                      {
                        type: 'tool_use',
                        id: 'toolu_bash_2',
                        name: 'Bash',
                        input: { command: 'rm -rf /tmp/demo' },
                      },
                    ],
                  },
                });
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'perm-2',
                  request: {
                    subtype: 'can_use_tool',
                    tool_name: 'Bash',
                    tool_use_id: 'toolu_bash_2',
                    input: { command: 'rm -rf /tmp/demo' },
                  },
                });
              } else if (resp.request_id === 'perm-2') {
                proc.emitJson({
                  type: 'user',
                  message: {
                    role: 'user',
                    content: [
                      {
                        type: 'tool_result',
                        tool_use_id: 'toolu_bash_2',
                        content: String(payload.message ?? 'denied'),
                        is_error: true,
                      },
                    ],
                  },
                });
                proc.emitJson({
                  type: 'result',
                  subtype: 'success',
                  is_error: false,
                });
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'assistant',
                message: {
                  id: 'msg_perm_1',
                  content: [
                    {
                      type: 'tool_use',
                      id: 'toolu_bash_1',
                      name: 'Bash',
                      input: {
                        command: 'bun test',
                        description: 'Run unit tests',
                      },
                    },
                  ],
                },
              });
              proc.emitJson({
                type: 'control_request',
                request_id: 'perm-1',
                request: {
                  subtype: 'can_use_tool',
                  tool_name: 'Bash',
                  tool_use_id: 'toolu_bash_1',
                  input: { command: 'bun test', description: 'Run unit tests' },
                  decision_reason: '\x1B[33mRequires shell permission\x1B[0m',
                  permission_suggestions: [
                    {
                      type: 'addRules',
                      rules: [{ toolName: 'Bash', ruleContent: 'bun test' }],
                    },
                  ],
                },
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        session: {
          id: 'sess-approval',
          async ask(req: AskRequest): Promise<AskResponse> {
            askLog.push(req);
            askTurn++;
            if (askTurn === 1) {
              return {
                kind: 'approval',
                decision: 'allow_always',
                approved: true,
              };
            }
            return {
              kind: 'approval',
              decision: 'deny',
              approved: false,
              message: 'Do not delete files',
            };
          },
        },
      }),
    );

    const events = await collectEvents(
      session.send({ id: 't-perm', text: 'Run tests' }, new AbortController().signal),
    );

    expect(askLog).toHaveLength(2);
    expect(askLog[0]).toMatchObject({
      kind: 'approval',
      title: 'Run this command?',
      toolName: 'Bash',
      command: 'bun test',
      reason: 'Requires shell permission',
      alwaysAllowLabel: 'Always allow Bash(bun test)',
    });

    expect(controlResponses[0]).toEqual({
      subtype: 'success',
      request_id: 'perm-1',
      response: {
        behavior: 'allow',
        updatedInput: { command: 'bun test', description: 'Run unit tests' },
        updatedPermissions: [
          {
            type: 'addRules',
            rules: [{ toolName: 'Bash', ruleContent: 'bun test' }],
          },
        ],
      },
    });

    expect(controlResponses[1]).toEqual({
      subtype: 'success',
      request_id: 'perm-2',
      response: {
        behavior: 'deny',
        message: 'Do not delete files',
      },
    });

    // First Bash tool succeeded with structured stdout/stderr
    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'toolu_bash_1',
      output: { stdout: 'tests passed\n', stderr: '' },
      isError: false,
      metadata: { toolName: 'Bash' },
    });

    // Second Bash tool ended with isError: true and metadata.denied: true
    expect(events).toContainEqual({
      type: 'tool_end',
      toolCallId: 'toolu_bash_2',
      output: 'Do not delete files',
      isError: true,
      metadata: { denied: true, toolName: 'Bash' },
    });

    await session.dispose();
  });

  test('handles AskUserQuestion, ExitPlanMode via host.fs, elicitation, hook_callback, and control_cancel_request', async () => {
    const { ctx } = createMockPluginContext();
    const askLog: AskRequest[] = [];
    const controlResponses: Record<string, unknown>[] = [];
    let releaseCancelledAsk!: (res: AskResponse) => void;

    const { host, fsReads } = createMockHostEnv({
      files: {
        '/Users/tester/.claude/plans/my-plan.md': '# Loaded Plan\n- Step A',
      },
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'control_response') {
              const resp = msg.response as Record<string, unknown>;
              controlResponses.push(resp);
              if (resp.request_id === 'q-1') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'plan-1',
                  request: {
                    subtype: 'can_use_tool',
                    tool_name: 'ExitPlanMode',
                    input: {
                      planFilePath: '/Users/tester/.claude/plans/my-plan.md',
                    },
                  },
                });
              } else if (resp.request_id === 'plan-1') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'elic-1',
                  request: {
                    subtype: 'elicitation',
                    mcp_server_name: 'linear',
                    message: 'Pick team',
                    requested_schema: {
                      type: 'object',
                      required: ['team'],
                      properties: {
                        team: {
                          type: 'string',
                          title: 'Team',
                          enum: ['eng', 'ops'],
                          enumNames: ['Engineering', 'Operations'],
                        },
                      },
                    },
                  },
                });
              } else if (resp.request_id === 'elic-1') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'hook-1',
                  request: { subtype: 'hook_callback', callback_id: 'cb' },
                });
              } else if (resp.request_id === 'hook-1') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'unknown-1',
                  request: { subtype: 'future_unsupported' },
                });
              } else if (resp.request_id === 'unknown-1') {
                // Send a control request then immediately cancel it before ask resolves
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'cancel-me',
                  request: {
                    subtype: 'can_use_tool',
                    tool_name: 'Write',
                    input: { file_path: '/tmp/x', content: 'hi' },
                  },
                });
                setTimeout(() => {
                  proc.emitJson({
                    type: 'control_cancel_request',
                    request_id: 'cancel-me',
                  });
                  releaseCancelledAsk({
                    kind: 'approval',
                    decision: 'allow_once',
                    approved: true,
                  });
                  setTimeout(() => {
                    proc.emitJson({
                      type: 'result',
                      subtype: 'success',
                      is_error: false,
                    });
                  }, 15);
                }, 10);
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'control_request',
                request_id: 'q-1',
                request: {
                  subtype: 'can_use_tool',
                  tool_name: 'AskUserQuestion',
                  input: {
                    questions: [
                      {
                        question: 'Which framework?',
                        header: 'Stack',
                        multiSelect: false,
                        options: [
                          { label: 'Bun', description: 'Fast JS runtime' },
                          { label: 'Deno', description: 'Secure runtime' },
                        ],
                      },
                    ],
                  },
                },
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        session: {
          id: 'sess-q',
          async ask(req: AskRequest): Promise<AskResponse> {
            askLog.push(req);
            if (req.toolName === 'AskUserQuestion') {
              return { kind: 'question', picks: [['Bun']], skipped: false };
            }
            if (req.toolName === 'ExitPlanMode') {
              return { kind: 'approval', decision: 'allow_once', approved: true };
            }
            if (req.toolName === 'mcp__linear') {
              return { kind: 'question', picks: [['Engineering']], skipped: false };
            }
            return new Promise<AskResponse>((resolve) => {
              releaseCancelledAsk = resolve;
            });
          },
        },
      }),
    );

    const events = await collectEvents(
      session.send({ id: 't-q', text: 'Plan it' }, new AbortController().signal),
    );

    // ExitPlanMode read the plan via host.fs.readText (location-transparent!)
    expect(fsReads).toContain('/Users/tester/.claude/plans/my-plan.md');
    expect(events).toContainEqual({
      type: 'plan_written',
      path: '/Users/tester/.claude/plans/my-plan.md',
    });

    const planAsk = askLog.find((a) => a.toolName === 'ExitPlanMode');
    expect(planAsk?.previewText).toBe('# Loaded Plan\n- Step A');

    // AskUserQuestion response mapped question prompt -> selected option
    const qResp = controlResponses.find((r) => r.request_id === 'q-1');
    expect((qResp?.response as Record<string, unknown>).updatedInput).toEqual({
      questions: [
        {
          question: 'Which framework?',
          header: 'Stack',
          multiSelect: false,
          options: [
            { label: 'Bun', description: 'Fast JS runtime' },
            { label: 'Deno', description: 'Secure runtime' },
          ],
        },
      ],
      answers: { 'Which framework?': 'Bun' },
    });

    // Elicitation mapped enumNames label -> underlying enum value
    const elicResp = controlResponses.find((r) => r.request_id === 'elic-1');
    expect(elicResp?.response).toEqual({
      action: 'accept',
      content: { team: 'eng' },
    });

    // Hook callback returned empty success; unknown subtype returned error
    expect(controlResponses.find((r) => r.request_id === 'hook-1')).toEqual({
      subtype: 'success',
      request_id: 'hook-1',
      response: {},
    });
    expect(controlResponses.find((r) => r.request_id === 'unknown-1')).toEqual({
      subtype: 'error',
      request_id: 'unknown-1',
      error: 'Not supported by this client',
    });

    // Cancelled control_request did NOT emit a stale control_response!
    expect(
      controlResponses.find((r) => r.request_id === 'cancel-me'),
    ).toBeUndefined();

    await session.dispose();
  });

  test('dontAsk auto-denies tools and bypassPermissions auto-allows unrestricted tools while still prompting matched_ask_rule', async () => {
    const { ctx } = createMockPluginContext();
    const asked: string[] = [];
    const responses: Record<string, unknown>[] = [];

    const { host } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'control_response') {
              const resp = msg.response as Record<string, unknown>;
              responses.push(resp);
              if (resp.request_id === 'bypass-auto') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'bypass-rule',
                  request: {
                    subtype: 'can_use_tool',
                    tool_name: 'Bash',
                    input: { command: 'git push --force' },
                    matched_ask_rule: 'Bash(git push*)',
                  },
                });
              } else if (resp.request_id === 'bypass-rule') {
                proc.emitJson({ type: 'result', subtype: 'success' });
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'control_request',
                request_id: 'bypass-auto',
                request: {
                  subtype: 'can_use_tool',
                  tool_name: 'Bash',
                  input: { command: 'ls' },
                },
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        settings: { permission: 'bypassPermissions' },
        session: {
          id: 'sess-bypass',
          async ask(req: AskRequest): Promise<AskResponse> {
            asked.push(`${req.toolName}:${req.command ?? ''}`);
            return { kind: 'approval', decision: 'deny', approved: false };
          },
        },
      }),
    );

    await collectEvents(
      session.send({ id: 't-bypass', text: 'go' }, new AbortController().signal),
    );

    expect(asked).toEqual(['Bash:git push --force']);
    expect(
      (responses.find((r) => r.request_id === 'bypass-auto')?.response as Record<string, unknown>)
        .behavior,
    ).toBe('allow');
    expect(
      (responses.find((r) => r.request_id === 'bypass-rule')?.response as Record<string, unknown>)
        .behavior,
    ).toBe('deny');

    await session.dispose();
  });

  test('dontAsk mode auto-denies tools without calling session.ask but still prompts AskUserQuestion', async () => {
    const { ctx } = createMockPluginContext();
    const askedTools: string[] = [];
    const responses: Record<string, unknown>[] = [];

    const { host } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'control_response') {
              const resp = msg.response as Record<string, unknown>;
              responses.push(resp);
              if (resp.request_id === 'dontask-bash') {
                proc.emitJson({
                  type: 'control_request',
                  request_id: 'dontask-question',
                  request: {
                    subtype: 'can_use_tool',
                    tool_name: 'AskUserQuestion',
                    input: {
                      questions: [
                        {
                          question: 'Proceed?',
                          options: [{ label: 'Yes' }, { label: 'No' }],
                        },
                      ],
                    },
                  },
                });
              } else if (resp.request_id === 'dontask-question') {
                proc.emitJson({ type: 'result', subtype: 'success' });
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'control_request',
                request_id: 'dontask-bash',
                request: {
                  subtype: 'can_use_tool',
                  tool_name: 'Bash',
                  input: { command: 'echo hi' },
                },
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        settings: { permission: 'dontAsk' },
        session: {
          id: 'sess-dontask',
          async ask(req: AskRequest): Promise<AskResponse> {
            askedTools.push(req.toolName ?? '');
            return { kind: 'question', picks: [['Yes']], skipped: false };
          },
        },
      }),
    );

    await collectEvents(
      session.send({ id: 't-da', text: 'test' }, new AbortController().signal),
    );

    expect(askedTools).toEqual(['AskUserQuestion']);
    expect(
      (responses.find((r) => r.request_id === 'dontask-bash')?.response as Record<string, unknown>)
        .behavior,
    ).toBe('deny');
    expect(
      (responses.find((r) => r.request_id === 'dontask-question')?.response as Record<string, unknown>)
        .behavior,
    ).toBe('allow');

    await session.dispose();
  });

  test('plan mode enters plan via set_permission_mode after initialize and exposes resumeSessionId eagerly', async () => {
    const { ctx } = createMockPluginContext();
    const controlSubtypes: Array<{ subtype: string; mode?: string }> = [];

    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              const req = msg.request as Record<string, unknown>;
              controlSubtypes.push({
                subtype: String(req.subtype),
                ...(typeof req.mode === 'string' ? { mode: req.mode } : {}),
              });
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({ type: 'result', subtype: 'success' });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        resumeSessionId: 'resume-eager-123',
        settings: { mode: 'plan', permission: 'default' },
      }),
    );

    // Eagerly available upon creation for host session handle metadata
    expect(session.externalSessionId).toBe('resume-eager-123');

    await collectEvents(
      session.send({ id: 't-plan', text: 'Draft plan' }, new AbortController().signal),
    );

    expect(spawns[0].args).toContain('--resume');
    expect(spawns[0].args).toContain('resume-eager-123');
    expect(controlSubtypes).toEqual([
      { subtype: 'initialize' },
      { subtype: 'set_permission_mode', mode: 'plan' },
    ]);

    await session.dispose();
  });
});

describe('cross-kernel handoff, images, Ask mode, and updateSettings', () => {
  test('injects handoffMarkdown once on first turn, encodes images, handles Ask mode, and sends control requests on updateSettings', async () => {
    const { ctx } = createMockPluginContext();
    const receivedUsers: Record<string, unknown>[] = [];
    const receivedControls: Record<string, unknown>[] = [];

    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              receivedControls.push(msg.request as Record<string, unknown>);
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'user') {
              receivedUsers.push(msg);
              proc.emitJson({
                type: 'system',
                subtype: 'init',
                session_id: 'cc-handoff-77',
              });
              proc.emitJson({
                type: 'assistant',
                message: {
                  id: `msg_${receivedUsers.length}`,
                  content: [{ type: 'text', text: `Reply ${receivedUsers.length}` }],
                },
              });
              proc.emitJson({
                type: 'result',
                subtype: 'success',
                total_cost_usd: receivedUsers.length * 0.01,
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        handoff: '# Prior Conversation\n## [1] User\nFix bug #42',
        settings: { mode: 'ask', permission: 'default', model: 'sonnet' },
      }),
    );

    // Turn 1: has handoff + image + ask mode reminder + prompt last
    const t1Events = await collectEvents(
      session.send(
        {
          id: 'turn-1',
          text: 'Continue from here',
          notes: ['<system-reminder>Extra note</system-reminder>'],
          images: [
            {
              mediaType: 'image/png',
              base64Data: 'iVBORw0KGgo=',
              name: 'screen.png',
            },
          ],
        },
        new AbortController().signal,
      ),
    );
    expect(t1Events.some((e) => e.type === 'text' && e.text === 'Reply 1')).toBe(
      true,
    );

    const turn1Content = (
      (receivedUsers[0].message as Record<string, unknown>).content as Array<
        Record<string, unknown>
      >
    );
    expect(turn1Content[0]).toEqual({
      type: 'text',
      text: '[Image #1: screen.png]',
    });
    expect(turn1Content[1]).toEqual({
      type: 'image',
      source: {
        type: 'base64',
        media_type: 'image/png',
        data: 'iVBORw0KGgo=',
      },
    });
    expect(String(turn1Content[2].text)).toContain('<system-reminder>');
    expect(String(turn1Content[2].text)).toContain('Fix bug #42');
    expect(turn1Content[3]).toEqual({
      type: 'text',
      text: '<system-reminder>Extra note</system-reminder>',
    });
    expect(turn1Content[4]).toEqual({ type: 'text', text: ASK_MODE_NOTE });
    expect(turn1Content[5]).toEqual({
      type: 'text',
      text: 'Continue from here',
    });

    // Update settings dynamically -> control requests sent to running CLI
    await session.updateSettings({
      model: 'opus',
      mode: 'agent',
      permission: 'acceptEdits',
      effort: 'high',
    });
    expect(receivedControls).toContainEqual({
      subtype: 'set_model',
      model: 'opus',
    });
    expect(receivedControls).toContainEqual({
      subtype: 'set_permission_mode',
      mode: 'acceptEdits',
    });
    expect(receivedControls).toContainEqual({
      subtype: 'apply_flag_settings',
      settings: { alwaysThinkingEnabled: true, effortLevel: 'high' },
    });

    // Turn 2: reuses SAME process, handoff NOT re-sent, ASK_ENDED_NOTE injected once,
    // and per-turn cost delta is computed cleanly (0.02 - 0.01 = 0.01).
    const t2Events = await collectEvents(
      session.send(
        { id: 'turn-2', text: 'Now edit the file' },
        new AbortController().signal,
      ),
    );
    expect(spawns).toHaveLength(1);
    expect(receivedUsers[1].session_id).toBe('cc-handoff-77');
    const turn2Content = (
      (receivedUsers[1].message as Record<string, unknown>).content as Array<
        Record<string, unknown>
      >
    );
    expect(turn2Content).toEqual([
      { type: 'text', text: ASK_ENDED_NOTE },
      { type: 'text', text: 'Now edit the file' },
    ]);

    const t2Done = t2Events.find(
      (e): e is Extract<KernelEvent, { type: 'done' }> => e.type === 'done',
    );
    expect(t2Done?.usage?.costUsd).toBeCloseTo(0.01, 6);

    await session.dispose();
  });
});

describe('AbortSignal cancellation, timeout kill, crash recovery, and dispose', () => {
  test('pre-aborted AbortSignal throws CANCELLED before spawning', async () => {
    const { ctx } = createMockPluginContext();
    const { host, spawns } = createMockHostEnv({
      onSpawn: () => new FakeClaudeProcess({}),
    });
    const session = createClaudeCodeSession(ctx, makeSessionInput(host));

    const ctrl = new AbortController();
    ctrl.abort('User aborted early');

    await expect(
      collectEvents(session.send({ id: 't0', text: 'hi' }, ctrl.signal)),
    ).rejects.toThrow(PluginError);
    expect(spawns).toHaveLength(0);
  });

  test('cooperative CLI handles interrupt control_request without proc.kill and stays reusable', async () => {
    const { ctx } = createMockPluginContext();
    let interrupts = 0;

    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              const req = msg.request as Record<string, unknown>;
              proc.respondControl(msg.request_id as string);
              if (req.subtype === 'interrupt') {
                interrupts++;
                proc.emitJson({
                  type: 'result',
                  subtype: 'error_during_execution',
                  is_error: false,
                });
              }
              return;
            }
            if (msg.type === 'user') {
              const uuid = msg.uuid as string;
              if (uuid === 'turn-cancel') {
                proc.emitJson({
                  type: 'stream_event',
                  event: { type: 'message_start', message: { id: 'm_slow' } },
                });
                proc.emitJson({
                  type: 'stream_event',
                  event: {
                    type: 'content_block_start',
                    index: 0,
                    content_block: { type: 'text', text: '' },
                  },
                });
                proc.emitJson({
                  type: 'stream_event',
                  event: {
                    type: 'content_block_delta',
                    index: 0,
                    delta: { type: 'text_delta', text: 'Working...' },
                  },
                });
              } else {
                proc.emitJson({
                  type: 'assistant',
                  message: {
                    id: 'm_after',
                    content: [{ type: 'text', text: 'Recovered on same proc!' }],
                  },
                });
                proc.emitJson({ type: 'result', subtype: 'success' });
              }
            }
          },
        }),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host), {
      interruptTimeoutMs: 250,
    });

    const ctrl = new AbortController();
    const collected: KernelEvent[] = [];
    for await (const ev of session.send(
      { id: 'turn-cancel', text: 'Slow task' },
      ctrl.signal,
    )) {
      collected.push(ev);
      if (ev.type === 'text') {
        ctrl.abort('User clicked stop');
      }
    }

    expect(interrupts).toBe(1);
    expect(spawns[0].proc.killSignals).toEqual([]);
    expect(collected.at(-1)).toMatchObject({
      type: 'done',
      interrupted: true,
    });

    // Next turn reuses the exact same process
    const turn2 = await collectEvents(
      session.send({ id: 'turn-2', text: 'Next' }, new AbortController().signal),
    );
    expect(spawns).toHaveLength(1);
    expect(
      turn2.some(
        (e) => e.type === 'text' && e.text === 'Recovered on same proc!',
      ),
    ).toBe(true);

    await session.dispose();
  });

  test('hanging CLI ignores interrupt -> watchdog kills process after timeout and next turn resumes with --resume', async () => {
    const { ctx } = createMockPluginContext();
    let interrupts = 0;

    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts, spawnIdx) =>
        new FakeClaudeProcess({
          pid: 5000 + spawnIdx,
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              const req = msg.request as Record<string, unknown>;
              if (req.subtype === 'initialize') {
                proc.respondControl(msg.request_id as string);
              } else if (req.subtype === 'interrupt') {
                interrupts++;
                // Intentionally ignore interrupt (hung CLI!)
              }
              return;
            }
            if (msg.type === 'user') {
              if (spawnIdx === 0) {
                proc.emitJson({
                  type: 'system',
                  subtype: 'init',
                  session_id: 'cc-hung-99',
                });
                proc.emitJson({
                  type: 'assistant',
                  message: {
                    id: 'm_hung',
                    content: [{ type: 'text', text: 'Starting hang...' }],
                  },
                });
              } else {
                proc.emitJson({
                  type: 'assistant',
                  message: {
                    id: 'm_resumed',
                    content: [{ type: 'text', text: 'Resumed cleanly!' }],
                  },
                });
                proc.emitJson({ type: 'result', subtype: 'success' });
              }
            }
          },
        }),
    });

    const configOverrides: Partial<ClaudeSessionConfig> = {
      interruptTimeoutMs: 60,
      disposeKillTimeoutMs: 50,
    };
    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host),
      configOverrides,
    );

    const ctrl = new AbortController();
    const events: KernelEvent[] = [];
    for await (const ev of session.send(
      { id: 't-hang', text: 'Hang now' },
      ctrl.signal,
    )) {
      events.push(ev);
      if (ev.type === 'text') {
        ctrl.abort('Stop hung turn');
      }
    }

    expect(interrupts).toBe(1);
    expect(spawns[0].proc.killSignals).toContain('SIGTERM');
    expect(events.at(-1)).toMatchObject({ type: 'done', interrupted: true });

    // Next turn respawns with `--resume cc-hung-99`
    const turn2 = await collectEvents(
      session.send({ id: 't-resume', text: 'Continue' }, new AbortController().signal),
    );
    expect(spawns).toHaveLength(2);
    expect(spawns[1].args).toContain('--resume');
    expect(spawns[1].args).toContain('cc-hung-99');
    expect(
      turn2.some((e) => e.type === 'text' && e.text === 'Resumed cleanly!'),
    ).toBe(true);

    await session.dispose();
    // Dispose is idempotent and closes stdin + kills active process
    expect(spawns[1].proc.stdinClosed).toBe(true);
    expect(spawns[1].proc.killSignals).toContain('SIGTERM');
    await session.dispose();
  });

  test('mid-turn unexpected process exit emits error event with stderr diagnostics and interrupted done', async () => {
    const { ctx } = createMockPluginContext();
    const { host } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'user') {
              proc.emitStderr('Fatal: segmentation fault\n');
              proc.finish(139);
            }
          },
        }),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host));
    const events = await collectEvents(
      session.send({ id: 't-crash', text: 'boom' }, new AbortController().signal),
    );

    const errEv = events.find(
      (e): e is Extract<KernelEvent, { type: 'error' }> => e.type === 'error',
    );
    expect(errEv).toBeDefined();
    expect(errEv?.code).toBe('PROCESS_EXITED');
    expect(errEv?.recoverable).toBe(false);
    expect(errEv?.message).toContain('segmentation fault');
    expect(events.at(-1)).toMatchObject({ type: 'done', interrupted: true });
  });

  test('aborting while session.ask is suspended sends interrupt and terminates hung process on timeout', async () => {
    const { ctx } = createMockPluginContext();
    let interruptCount = 0;

    const { host, spawns } = createMockHostEnv({
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              const req = msg.request as Record<string, unknown>;
              if (req.subtype === 'initialize') {
                proc.respondControl(msg.request_id as string);
              } else if (req.subtype === 'interrupt') {
                interruptCount++;
              }
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'control_request',
                request_id: 'perm-stuck',
                request: {
                  subtype: 'can_use_tool',
                  tool_name: 'Bash',
                  input: { command: 'sleep 100' },
                },
              });
            }
          },
        }),
    });

    const ctrl = new AbortController();
    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        session: {
          id: 'sess-abort-ask',
          ask(): Promise<AskResponse> {
            // Abort while ask is suspended without ever resolving ask
            queueMicrotask(() => ctrl.abort('Cancelled while waiting approval'));
            return new Promise<AskResponse>(() => {});
          },
        },
      }),
      { interruptTimeoutMs: 50, disposeKillTimeoutMs: 50 },
    );

    const events = await collectEvents(
      session.send({ id: 't-ask-abort', text: 'run' }, ctrl.signal),
    );
    expect(interruptCount).toBe(1);
    expect(spawns[0].proc.killSignals).toContain('SIGTERM');
    expect(events.at(-1)).toMatchObject({ type: 'done', interrupted: true });
    await session.dispose();
  });
});

describe('SSH remote mode (isRemote: true) & platform diagnostics', () => {
  test('runs transparently on remote Linux SSH host with reverse-forwarded loopback proxy and remote native paths', async () => {
    const { ctx } = createMockPluginContext();
    const { host, spawns, whichCalls } = createMockHostEnv({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'prod-devbox',
        homeDir: '/home/dev',
      },
      whichMap: { claude: '/home/dev/.local/bin/claude' },
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
              return;
            }
            if (msg.type === 'user') {
              proc.emitJson({
                type: 'system',
                subtype: 'init',
                session_id: 'remote-cc-42',
              });
              proc.emitJson({
                type: 'assistant',
                message: {
                  id: 'm_remote',
                  content: [{ type: 'text', text: 'Running on prod-devbox!' }],
                },
              });
              proc.emitJson({
                type: 'result',
                subtype: 'success',
                is_error: false,
                duration_ms: 120,
              });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(
      ctx,
      makeSessionInput(host, {
        cwd: '/home/dev/services/api',
        workspaceFolders: ['/home/dev/services/api', '/home/dev/services/common'],
        proxyUrl: 'http://127.0.0.1:53901/p/anthropic-custom',
        proxyToken: 'remote-ephemeral-token',
      }),
    );

    const events = await collectEvents(
      session.send(
        { id: 't-remote', text: 'Check service health' },
        new AbortController().signal,
      ),
    );

    expect(whichCalls).toEqual(['claude']);
    expect(spawns).toHaveLength(1);
    expect(spawns[0].executable).toBe('/home/dev/.local/bin/claude');
    expect(spawns[0].opts?.cwd).toBe('/home/dev/services/api');
    expect(spawns[0].args).toContain('/home/dev/services/common');
    expect(spawns[0].args.join(' ')).not.toContain('remote-ephemeral-token');

    const remoteSettings = JSON.parse(
      spawns[0].opts!.tempFiles!['settings.json'],
    ) as { env: Record<string, string> };
    expect(remoteSettings.env[CLAUDE_ENV.baseUrl]).toBe(
      'http://127.0.0.1:53901/p/anthropic-custom',
    );
    expect(remoteSettings.env[CLAUDE_ENV.authToken]).toBe(
      'remote-ephemeral-token',
    );

    expect(
      events.some(
        (e) => e.type === 'text' && e.text === 'Running on prod-devbox!',
      ),
    ).toBe(true);
    expect(session.observedSessionId).toBe('remote-cc-42');

    await session.dispose();
  });

  test('reports remote hostId when claude binary is missing on SSH host', async () => {
    const { ctx } = createMockPluginContext();
    const { host } = createMockHostEnv({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'gpu-node-3',
      },
      whichMap: { claude: null },
      onSpawn: () => new FakeClaudeProcess({}),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host));

    await expect(
      collectEvents(
        session.send({ id: 't-miss', text: 'hi' }, new AbortController().signal),
      ),
    ).rejects.toThrow('gpu-node-3');
  });

  test('surfaces macOS SSH keychain unlock hint when remote macOS CLI fails login without proxy', async () => {
    const { ctx } = createMockPluginContext();
    const { host } = createMockHostEnv({
      platform: {
        os: 'macos',
        isRemote: true,
        hostId: 'mac-studio',
      },
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.emitStderr('Error: Please run claude login to authenticate\n');
              proc.finish(1);
            }
          },
        }),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host));

    await expect(
      collectEvents(
        session.send({ id: 't-auth', text: 'hi' }, new AbortController().signal),
      ),
    ).rejects.toThrow('security unlock-keychain');
  });

  test('explicit executable path checks host.fs.exists instead of host.which', async () => {
    const { ctx } = createMockPluginContext({
      executable: '/opt/custom/bin/claude',
    });
    const { host, whichCalls, spawns } = createMockHostEnv({
      files: { '/opt/custom/bin/claude': '#!/bin/sh' },
      onSpawn: (_exe, _args, opts) =>
        new FakeClaudeProcess({
          tempFiles: opts?.tempFiles,
          onMessage: (msg, proc) => {
            if (msg.type === 'control_request') {
              proc.respondControl(msg.request_id as string);
            } else if (msg.type === 'user') {
              proc.emitJson({ type: 'result', subtype: 'success' });
            }
          },
        }),
    });

    const session = createClaudeCodeSession(ctx, makeSessionInput(host));
    await collectEvents(
      session.send({ id: 't-explicit', text: 'hi' }, new AbortController().signal),
    );
    expect(whichCalls).toEqual([]);
    expect(spawns[0].executable).toBe('/opt/custom/bin/claude');
    await session.dispose();
  });
});

describe('ClaudeStreamTranslator edge cases', () => {
  test('handles Write create diff, MultiEdit fallback diff, and is_error result', () => {
    const tr = new ClaudeStreamTranslator();
    tr.beginTurn();

    tr.translate({
      type: 'assistant',
      message: {
        id: 'm1',
        content: [
          {
            type: 'tool_use',
            id: 'tu_write',
            name: 'Write',
            input: { file_path: '/repo/new.ts', content: 'line1\nline2' },
          },
          {
            type: 'tool_use',
            id: 'tu_multi',
            name: 'MultiEdit',
            input: {
              file_path: '/repo/existing.ts',
              edits: [{ old_string: 'a', new_string: 'b' }],
            },
          },
        ],
      },
    });

    const writeRes = tr.translate({
      type: 'user',
      message: {
        content: [
          { type: 'tool_result', tool_use_id: 'tu_write', content: 'ok' },
        ],
      },
      tool_use_result: {
        type: 'create',
        filePath: '/repo/new.ts',
        content: 'line1\nline2',
      },
    });
    expect(writeRes.events).toContainEqual({
      type: 'file_edit',
      path: '/repo/new.ts',
      kind: 'created',
      diff: '@@ -0,0 +1,2 @@\n+line1\n+line2',
    });

    const multiRes = tr.translate({
      type: 'user',
      message: {
        content: [
          { type: 'tool_result', tool_use_id: 'tu_multi', content: 'ok' },
        ],
      },
    });
    expect(multiRes.events).toContainEqual({
      type: 'file_edit',
      path: '/repo/existing.ts',
      kind: 'modified',
      diff: '@@ -1,1 +1,1 @@\n-a\n+b',
    });

    const errResult = tr.translate({
      type: 'result',
      subtype: 'error_max_turns',
      is_error: true,
      result: 'Maximum turns exceeded',
    });
    expect(errResult.result).toEqual({ isResult: true, interrupted: true });
    expect(errResult.events).toContainEqual({
      type: 'error',
      message: 'Maximum turns exceeded',
      code: 'error_max_turns',
      recoverable: true,
    });
  });
});
