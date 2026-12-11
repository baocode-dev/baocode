import { describe, expect, test } from 'bun:test';
import type {
  AskRequest,
  AskResponse,
  CreateKernelSessionInput,
  HostDirEntry,
  HostFileStat,
  HostFs,
  HostPlatformInfo,
  HostProcess,
  HostSpawnOptions,
  KernelEvent,
  KernelHostEnv,
  KernelProviderSpec,
  PluginContext,
} from '@baocode/api';
import {
  ANTIGRAVITY_ACP_CAPABILITIES,
  ANTIGRAVITY_ACP_KERNEL_ID,
  activate,
} from './index.ts';
import {
  AcpToolCallState,
  buildAcpPromptBlocks,
  formatAcpToolResult,
  formatHandoffReminder,
  mapAcpToolUse,
  normalizeAcpPath,
  withoutReminders,
} from './acp_mapping.ts';
import { joinTargetPath, resolveAgyTarget } from './acp_session.ts';
import type { JsonObject } from './acp_rpc.ts';
import manifestJson from './plugin.json';

// --- Mock Streaming Pipe & Mock HostProcess / KernelHostEnv -----------------

class MockTextStream implements AsyncIterable<string> {
  private readonly chunks: string[] = [];
  private readonly waiters: Array<(res: IteratorResult<string>) => void> = [];
  private closed = false;

  push(chunk: string): void {
    if (this.closed) return;
    const waiter = this.waiters.shift();
    if (waiter) {
      waiter({ value: chunk, done: false });
    } else {
      this.chunks.push(chunk);
    }
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    for (const waiter of this.waiters.splice(0)) {
      waiter({ value: undefined as unknown as string, done: true });
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<string> {
    return {
      next: (): Promise<IteratorResult<string>> => {
        if (this.chunks.length > 0) {
          return Promise.resolve({ value: this.chunks.shift()!, done: false });
        }
        if (this.closed) {
          return Promise.resolve({
            value: undefined as unknown as string,
            done: true,
          });
        }
        return new Promise((resolve) => {
          this.waiters.push(resolve);
        });
      },
    };
  }
}

interface SpawnRecord {
  executable: string;
  args: string[];
  opts?: HostSpawnOptions;
  process: MockHostProcess;
}

class MockHostProcess implements HostProcess {
  readonly pid = 4242;
  readonly tempFilePaths: Readonly<Record<string, string>> = {};
  readonly stdout = new MockTextStream();
  readonly stderr = new MockTextStream();

  readonly stdinLines: string[] = [];
  readonly receivedMessages: JsonObject[] = [];
  readonly killSignals: string[] = [];
  stdinClosed = false;

  private stdinBuf = '';
  private exited = false;
  private resolveExit!: (code: number) => void;
  readonly exitCode: Promise<number>;

  private readonly pendingResponses = new Map<
    number,
    { resolve: (msg: JsonObject) => void }
  >();
  private reverseId = 1000;

  constructor(
    private readonly onClientMessage?: (
      proc: MockHostProcess,
      msg: JsonObject,
    ) => void | Promise<void>,
  ) {
    this.exitCode = new Promise<number>((resolve) => {
      this.resolveExit = resolve;
    });
  }

  async write(data: string): Promise<void> {
    if (this.exited || this.stdinClosed) return;
    this.stdinBuf += data;
    let nl = this.stdinBuf.indexOf('\n');
    while (nl >= 0) {
      const line = this.stdinBuf.slice(0, nl).trim();
      this.stdinBuf = this.stdinBuf.slice(nl + 1);
      if (line.length > 0) {
        this.stdinLines.push(line);
        const msg = JSON.parse(line) as JsonObject;
        this.receivedMessages.push(msg);

        // If this is a response to a reverse RPC sent by our mock server, resolve it.
        if (
          typeof msg.id === 'number' &&
          msg.method === undefined &&
          this.pendingResponses.has(msg.id)
        ) {
          const pending = this.pendingResponses.get(msg.id)!;
          this.pendingResponses.delete(msg.id);
          pending.resolve(msg);
        } else if (this.onClientMessage) {
          // Real stdio pipes return from write() immediately without awaiting
          // the remote child process's response handler.
          void Promise.resolve(this.onClientMessage(this, msg));
        }
      }
      nl = this.stdinBuf.indexOf('\n');
    }
  }

  async closeStdin(): Promise<void> {
    this.stdinClosed = true;
  }

  async kill(signal = 'SIGTERM'): Promise<void> {
    this.killSignals.push(signal);
    this.finish(signal === 'SIGKILL' ? 137 : 143);
  }

  sendJson(message: JsonObject, options?: { splitAt?: number }): void {
    const line = `${JSON.stringify(message)}\n`;
    if (options?.splitAt && options.splitAt > 0 && options.splitAt < line.length) {
      this.stdout.push(line.slice(0, options.splitAt));
      this.stdout.push(line.slice(options.splitAt));
    } else {
      this.stdout.push(line);
    }
  }

  replyResult(id: unknown, result: JsonObject): void {
    this.sendJson({ jsonrpc: '2.0', id, result });
  }

  replyError(id: unknown, code: number, message: string, data?: unknown): void {
    this.sendJson({
      jsonrpc: '2.0',
      id,
      error: { code, message, ...(data !== undefined ? { data } : {}) },
    });
  }

  sendNotification(method: string, params: JsonObject, splitAt?: number): void {
    this.sendJson({ jsonrpc: '2.0', method, params }, { splitAt });
  }

  sendReverseRequest(method: string, params: JsonObject): Promise<JsonObject> {
    const id = ++this.reverseId;
    return new Promise<JsonObject>((resolve) => {
      this.pendingResponses.set(id, { resolve });
      this.sendJson({ jsonrpc: '2.0', id, method, params });
    });
  }

  finish(code = 0): void {
    if (this.exited) return;
    this.exited = true;
    this.stdout.close();
    this.stderr.close();
    this.resolveExit(code);
  }
}

function createMockFs(initialFiles: Record<string, string> = {}): HostFs & {
  files: Map<string, string>;
  dirs: Set<string>;
} {
  const files = new Map<string, string>(Object.entries(initialFiles));
  const dirs = new Set<string>();

  for (const filePath of files.keys()) {
    const parts = filePath.split('/');
    for (let i = 1; i < parts.length; i++) {
      const d = parts.slice(0, i).join('/') || '/';
      dirs.add(d);
    }
  }

  return {
    files,
    dirs,
    async readText(p: string): Promise<string> {
      const content = files.get(p);
      if (content === undefined) throw new Error(`ENOENT: ${p}`);
      return content;
    },
    async writeText(p: string, content: string): Promise<void> {
      files.set(p, content);
    },
    async exists(p: string): Promise<boolean> {
      return files.has(p) || dirs.has(p);
    },
    async listDir(p: string): Promise<HostDirEntry[]> {
      const prefix = p.endsWith('/') ? p : `${p}/`;
      const seen = new Map<string, HostDirEntry>();
      for (const fp of files.keys()) {
        if (!fp.startsWith(prefix)) continue;
        const rest = fp.slice(prefix.length);
        const slash = rest.indexOf('/');
        const name = slash >= 0 ? rest.slice(0, slash) : rest;
        if (!seen.has(name)) {
          seen.set(name, {
            name,
            path: `${prefix}${name}`,
            type: slash >= 0 ? 'directory' : 'file',
          });
        }
      }
      return Array.from(seen.values());
    },
    async stat(p: string): Promise<HostFileStat> {
      if (files.has(p)) {
        return { exists: true, type: 'file', size: files.get(p)!.length };
      }
      if (dirs.has(p)) {
        return { exists: true, type: 'directory' };
      }
      return { exists: false };
    },
    async mkdir(p: string): Promise<void> {
      dirs.add(p);
    },
    async remove(p: string): Promise<void> {
      files.delete(p);
      dirs.delete(p);
    },
  };
}

function createMockHostEnv(options: {
  platform?: HostPlatformInfo;
  whichMap?: Record<string, string | null>;
  files?: Record<string, string>;
  onMessage?: (proc: MockHostProcess, msg: JsonObject) => void | Promise<void>;
  spawnFactory?: (
    executable: string,
    args: string[],
    opts?: HostSpawnOptions,
  ) => MockHostProcess;
}): {
  host: KernelHostEnv;
  spawns: SpawnRecord[];
  fs: ReturnType<typeof createMockFs>;
} {
  const platform: HostPlatformInfo = options.platform ?? {
    os: 'macos',
    isRemote: false,
    homeDir: '/Users/tester',
  };
  const fs = createMockFs(options.files);
  const whichMap = options.whichMap ?? { antigravity: '/usr/local/bin/antigravity' };
  const spawns: SpawnRecord[] = [];

  const host: KernelHostEnv = {
    platform,
    fs,
    async which(executable: string): Promise<string | null> {
      return whichMap[executable] ?? null;
    },
    async spawn(
      executable: string,
      args: string[],
      opts?: HostSpawnOptions,
    ): Promise<HostProcess> {
      const proc = options.spawnFactory
        ? options.spawnFactory(executable, args, opts)
        : new MockHostProcess(options.onMessage);
      spawns.push({ executable, args, opts, process: proc });
      return proc;
    },
  };

  return { host, spawns, fs };
}

async function activateAntigravityPlugin(
  config: Record<string, unknown> = {},
): Promise<{
  kernelId: string;
  spec: KernelProviderSpec;
}> {
  let registeredId = '';
  let registeredSpec: KernelProviderSpec | undefined;

  const ctx: PluginContext = {
    pluginId: 'antigravity-acp',
    version: '0.1.0',
    rootDir: '/plugins/antigravity-acp',
    models: {
      provide: () => () => {},
      intercept: () => () => {},
    },
    kernels: {
      provide(id, spec) {
        registeredId = id;
        registeredSpec = spec;
        return () => {};
      },
    },
    auth: {
      openLoopback: async () => ({ callbackUrl: '', query: {} }),
    },
    secrets: {
      get: async () => null,
      set: async () => {},
      delete: async () => {},
    },
    config: {
      async get<T = unknown>(key?: string): Promise<T | undefined> {
        if (!key) return config as T;
        return config[key] as T | undefined;
      },
    },
    state: {
      get: async () => undefined,
      set: async () => {},
    },
    log: {
      debug: () => {},
      info: () => {},
      warn: () => {},
      error: () => {},
    },
    onDispose: () => {},
  };

  await activate(ctx);
  if (!registeredSpec) throw new Error('Kernel was not registered');
  return { kernelId: registeredId, spec: registeredSpec };
}

async function collectEvents(
  iter: AsyncIterable<KernelEvent> | Promise<AsyncIterable<KernelEvent>>,
): Promise<KernelEvent[]> {
  const events: KernelEvent[] = [];
  for await (const ev of await iter) {
    events.push(ev);
  }
  return events;
}

function makeSessionInput(
  host: KernelHostEnv,
  overrides: Partial<CreateKernelSessionInput> & {
    onAsk?: (req: AskRequest) => Promise<AskResponse>;
  } = {},
): CreateKernelSessionInput {
  return {
    cwd: overrides.cwd ?? '/workspace/repo',
    handoff: overrides.handoff,
    proxyUrl: overrides.proxyUrl,
    proxyToken: overrides.proxyToken,
    settings: overrides.settings ?? {},
    workspaceFolders: overrides.workspaceFolders ?? ['/workspace/repo'],
    resumeSessionId: overrides.resumeSessionId,
    host,
    session: {
      id: 'bao-sess-1',
      ask:
        overrides.onAsk ??
        (async () => ({
          kind: 'approval',
          decision: 'allow_once',
          approved: true,
        })),
    },
  };
}

// --- Tests ------------------------------------------------------------------

describe('antigravity-acp manifest & registration', () => {
  test('plugin.json declares antigravity-acp id and kernel contribution', () => {
    expect(manifestJson.id).toBe('antigravity-acp');
    expect(manifestJson.main).toBe('index.ts');
    expect(manifestJson.contributes.kernels).toEqual(['antigravity-acp']);
  });

  test('activate registers antigravity-acp kernel with Antigravity label and full capabilities', async () => {
    const { kernelId, spec } = await activateAntigravityPlugin();
    expect(kernelId).toBe(ANTIGRAVITY_ACP_KERNEL_ID);
    expect(kernelId).toBe('antigravity-acp');
    expect(spec.label).toBe('Antigravity');
    expect(spec.capabilities).toEqual(ANTIGRAVITY_ACP_CAPABILITIES);
    expect(spec.capabilities?.supportsImages).toBe(true);
    expect(spec.capabilities?.supportsThinking).toBe(true);
    expect(spec.capabilities?.supportsTools).toBe(true);
    expect(spec.capabilities?.supportsApproval).toBe(true);
    expect(spec.capabilities?.supportsQuestions).toBe(true);
    expect(spec.capabilities?.supportsHandoff).toBe(true);
    expect(spec.capabilities?.supportsCancel).toBe(true);
    expect(spec.capabilities?.supportsFileEdits).toBe(true);
    expect(spec.capabilities?.commands?.map((c) => c.name)).toContain('plan');
  });
});

describe('ACP handshake, streaming updates, tools, plan & usage', () => {
  test('full initialize -> session/new -> session/prompt flow with chunked NDJSON, thinking, text, tools, diff, plan, rename & usage', async () => {
    const { spec } = await activateAntigravityPlugin();
    const { host, spawns } = createMockHostEnv({
      onMessage(proc, msg) {
        switch (msg.method) {
          case 'initialize':
            proc.replyResult(msg.id, {
              protocolVersion: 1,
              serverInfo: { name: 'agy', version: '1.6.0' },
            });
            break;
          case 'session/new':
            proc.sendNotification('session/update', {
              sessionId: 'agy-sess-1',
              update: {
                sessionUpdate: 'available_commands_update',
                availableCommands: [{ name: 'plan', description: 'Plan' }],
              },
            });
            proc.replyResult(msg.id, {
              sessionId: 'agy-sess-1',
              modes: { currentModeId: 'default' },
            });
            break;
          case 'session/prompt': {
            const sid = 'agy-sess-1';
            // Thinking streamed across chunk boundary (split mid-JSON line!).
            proc.sendNotification(
              'session/update',
              {
                sessionId: sid,
                update: {
                  sessionUpdate: 'agent_thought_chunk',
                  content: { type: 'text', text: 'Let me inspect ' },
                },
              },
              19,
            );
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'agent_thought_chunk',
                content: { type: 'text', text: 'the repository.' },
              },
            });

            // Plan update.
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'plan',
                entries: [
                  { id: 'p1', content: 'Inspect files', status: 'completed', priority: 'high' },
                  { id: 'p2', content: 'Apply edit', status: 'in_progress' },
                ],
              },
            });

            // Shell command tool with incremental streaming output.
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'tool_call',
                toolCallId: 'tc-bash-1',
                name: 'run_command',
                kind: 'execute',
                title: 'Run tests',
                status: 'in_progress',
                rawInput: { CommandLine: 'bun test', toolSummary: 'Run unit tests' },
              },
            });
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'tool_call_update',
                toolCallId: 'tc-bash-1',
                status: 'in_progress',
                content: [
                  {
                    type: 'content',
                    content: { type: 'text', text: 'Command output:\nrunning...' },
                  },
                ],
              },
            });
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'tool_call_update',
                toolCallId: 'tc-bash-1',
                status: 'completed',
                rawOutput: { exit_code: 0 },
                content: [
                  {
                    type: 'content',
                    content: { type: 'text', text: 'Command output:\nrunning...\nall passed' },
                  },
                ],
              },
            });

            // Edit tool producing a diff -> file_edit + tool_end.
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'tool_call',
                toolCallId: 'tc-edit-1',
                kind: 'edit',
                status: 'in_progress',
                rawInput: { Path: '/workspace/repo/app.ts' },
              },
            });
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'tool_call_update',
                toolCallId: 'tc-edit-1',
                status: 'completed',
                content: [
                  {
                    type: 'diff',
                    path: '/workspace/repo/app.ts',
                    oldText: 'const a = 1;\nconst b = 2;',
                    newText: 'const a = 1;\nconst b = 3;',
                  },
                ],
              },
            });

            // Streamed assistant text chunks.
            proc.sendNotification(
              'session/update',
              {
                sessionId: sid,
                update: {
                  sessionUpdate: 'agent_message_chunk',
                  content: { type: 'text', text: 'Updated ' },
                },
              },
              27,
            );
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'agent_message_chunk',
                content: { type: 'text', text: 'app.ts!' },
              },
            });

            // Session title update with embedded system-reminder stripped.
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'session_info_update',
                title: '<system-reminder>ignore</system-reminder>Fix app constant',
              },
            });

            // Context usage update.
            proc.sendNotification('session/update', {
              sessionId: sid,
              update: {
                sessionUpdate: 'usage_update',
                used: 4200,
                size: 1_000_000,
              },
            });

            proc.replyResult(msg.id, {
              stopReason: 'end_turn',
              usage: {
                inputTokens: 1200,
                outputTokens: 350,
                cachedReadTokens: 800,
                cachedWriteTokens: 50,
                thoughtTokens: 120,
              },
            });
            break;
          }
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        workspaceFolders: ['/workspace/repo', '/workspace/extra'],
      }),
    );

    const events = await collectEvents(
      session.send(
        { id: 't1', text: 'Fix b in app.ts' },
        new AbortController().signal,
      ),
    );

    // Verify spawn args & env.
    expect(spawns).toHaveLength(1);
    expect(spawns[0].executable).toBe('/usr/local/bin/antigravity');
    expect(spawns[0].args).toEqual(['acp', '--disable-telemetry']);
    expect(spawns[0].opts?.cwd).toBe('/workspace/repo');
    expect(spawns[0].opts?.env?.AGY_CLI_DISABLE_AUTO_UPDATE).toBe('true');

    // Verify JSON-RPC handshake order & parameters.
    const methods = spawns[0].process.receivedMessages.map((m) => m.method);
    expect(methods).toEqual(['initialize', 'session/new', 'session/prompt']);
    const newParams = spawns[0].process.receivedMessages[1].params as JsonObject;
    expect(newParams.cwd).toBe('/workspace/repo');
    expect(newParams.additionalDirectories).toEqual(['/workspace/extra']);

    // Verify external session_id event & property surfaced to platform asset store.
    expect(events.find((e) => e.type === 'session_id')).toEqual({
      type: 'session_id',
      sessionId: 'agy-sess-1',
    });
    expect(session.externalSessionId).toBe('agy-sess-1');

    // Verify thinking events share itemId.
    const thinking = events.filter((e) => e.type === 'thinking');
    expect(thinking).toHaveLength(2);
    expect(thinking.map((e) => e.text).join('')).toBe('Let me inspect the repository.');
    expect(thinking[0].itemId).toBe(thinking[1].itemId);

    // Verify plan_written event.
    const plans = events.filter((e) => e.type === 'plan_written');
    expect(plans).toHaveLength(1);
    expect(plans[0].entries).toEqual([
      { id: 'p1', content: 'Inspect files', status: 'completed', priority: 'high' },
      { id: 'p2', content: 'Apply edit', status: 'in_progress' },
    ]);

    // Verify Bash tool_start, tool_input_delta, tool_end.
    const bashStart = events.find(
      (e) => e.type === 'tool_start' && e.toolCallId === 'tc-bash-1',
    );
    expect(bashStart).toMatchObject({
      type: 'tool_start',
      toolCallId: 'tc-bash-1',
      name: 'Bash',
      input: { command: 'bun test', description: 'Run unit tests' },
    });
    const bashDelta = events.find(
      (e) => e.type === 'tool_input_delta' && e.toolCallId === 'tc-bash-1',
    );
    expect(bashDelta).toMatchObject({
      type: 'tool_input_delta',
      toolCallId: 'tc-bash-1',
      outputDelta: 'Command output:\nrunning...',
    });
    const bashEnd = events.find(
      (e) => e.type === 'tool_end' && e.toolCallId === 'tc-bash-1',
    );
    expect(bashEnd).toMatchObject({
      type: 'tool_end',
      toolCallId: 'tc-bash-1',
      isError: false,
      output: { stdout: 'running...\nall passed', stderr: '', exitCode: 0 },
    });

    // Verify file_edit diff event.
    const fileEdit = events.find((e) => e.type === 'file_edit');
    expect(fileEdit).toMatchObject({
      type: 'file_edit',
      path: '/workspace/repo/app.ts',
      kind: 'modified',
      originalContent: 'const a = 1;\nconst b = 2;',
    });
    expect(fileEdit?.type === 'file_edit' && fileEdit.diff).toContain('-const b = 2;');
    expect(fileEdit?.type === 'file_edit' && fileEdit.diff).toContain('+const b = 3;');

    // Verify streamed assistant text.
    const textEvents = events.filter((e) => e.type === 'text');
    expect(textEvents.map((e) => e.text).join('')).toBe('Updated app.ts!');
    expect(textEvents[0].itemId).toBe(textEvents[1].itemId);

    // Verify session_renamed stripped <system-reminder>.
    const renamed = events.find((e) => e.type === 'session_renamed');
    expect(renamed).toEqual({
      type: 'session_renamed',
      title: 'Fix app constant',
      automatic: true,
    });

    // Verify usage & done (no double counting).
    const done = events.find((e) => e.type === 'done');
    expect(done).toMatchObject({
      type: 'done',
      interrupted: false,
      usage: {
        inputTokens: 1200,
        outputTokens: 350,
        cacheReadTokens: 800,
        cacheWriteTokens: 50,
        contextWindow: 1_000_000,
      },
    });

    await session.dispose?.();
    expect(spawns[0].process.stdinClosed).toBe(true);
    expect(spawns[0].process.killSignals).toEqual(['SIGTERM']);
  });

  test('resumes via session/resume, falls back to session/load on -32601, and falls back to session/new if load fails', async () => {
    const { spec } = await activateAntigravityPlugin();

    // Case 1: session/resume returns -32601 -> falls back to session/load and succeeds.
    const { host: hostLoad, spawns: spawnsLoad } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/resume') {
          proc.replyError(msg.id, -32601, 'Method not found');
        } else if (msg.method === 'session/load') {
          proc.replyResult(msg.id, {
            sessionId: (msg.params as JsonObject).sessionId,
            modes: { currentModeId: 'default' },
          });
        } else if (msg.method === 'session/prompt') {
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const s1 = await spec.createSession(
      makeSessionInput(hostLoad, { resumeSessionId: 'prev-agy-42' }),
    );
    await collectEvents(
      s1.send({ id: 't1', text: 'continue' }, new AbortController().signal),
    );
    expect(spawnsLoad[0].process.receivedMessages.map((m) => m.method)).toEqual([
      'initialize',
      'session/resume',
      'session/load',
      'session/prompt',
    ]);
    await s1.dispose?.();

    // Case 2: session/resume returns session-not-found -> falls back to session/new.
    const { host: hostFallback, spawns: spawnsFallback } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/resume') {
          proc.replyError(msg.id, -32000, 'Session not found');
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'fresh-agy-99' });
        } else if (msg.method === 'session/prompt') {
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const s2 = await spec.createSession(
      makeSessionInput(hostFallback, { resumeSessionId: 'missing-id' }),
    );
    await collectEvents(
      s2.send({ id: 't1', text: 'hello again' }, new AbortController().signal),
    );
    expect(
      spawnsFallback[0].process.receivedMessages.map((m) => m.method),
    ).toEqual(['initialize', 'session/resume', 'session/new', 'session/prompt']);
    await s2.dispose?.();
  });
});

describe('Reverse RPC permission approval & elicitation questions', () => {
  test('session/request_permission suspends on session.ask, handles allow_once, allow_always rule caching, and deny', async () => {
    const { spec } = await activateAntigravityPlugin();
    const askLog: AskRequest[] = [];
    const decisions: AskResponse[] = [
      { kind: 'approval', decision: 'allow_once', approved: true },
      { kind: 'approval', decision: 'allow_always', approved: true },
      { kind: 'approval', decision: 'deny', approved: false, message: 'No rm' },
    ];
    const outcomes: JsonObject[] = [];

    const { host } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'perm-sess' });
        } else if (msg.method === 'session/prompt') {
          const opts = [
            { optionId: 'opt-once', name: 'Allow once', kind: 'allow_once' },
            { optionId: 'opt-always', name: 'Always allow', kind: 'allow_always' },
            { optionId: 'opt-reject', name: 'Reject', kind: 'reject_once' },
          ];

          // 1. Read-only tool -> auto-allowed without calling session.ask.
          const rRead = await proc.sendReverseRequest(
            'session/request_permission',
            {
              sessionId: 'perm-sess',
              options: opts,
              toolCall: {
                toolCallId: 'tc-read',
                kind: 'read',
                rawInput: { Path: '/workspace/repo/README.md' },
              },
            },
          );
          outcomes.push(rRead.result as JsonObject);

          // 2. First command -> allow_once.
          const r1 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'perm-sess',
            options: opts,
            toolCall: {
              toolCallId: 'tc-cmd-1',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'echo hi', toolSummary: 'Say hi' },
            },
          });
          outcomes.push(r1.result as JsonObject);

          // 3. Second command -> allow_always.
          const r2 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'perm-sess',
            options: opts,
            toolCall: {
              toolCallId: 'tc-cmd-2',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'git status' },
            },
          });
          outcomes.push(r2.result as JsonObject);

          // 4. Repeat of 'git status' -> auto-allowed via session rule!
          const r2Repeat = await proc.sendReverseRequest(
            'session/request_permission',
            {
              sessionId: 'perm-sess',
              options: opts,
              toolCall: {
                toolCallId: 'tc-cmd-3',
                name: 'run_command',
                kind: 'execute',
                rawInput: { CommandLine: 'git status' },
              },
            },
          );
          outcomes.push(r2Repeat.result as JsonObject);

          // 5. Dangerous command -> deny.
          const r3 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'perm-sess',
            options: opts,
            toolCall: {
              toolCallId: 'tc-cmd-4',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'rm -rf /tmp/x' },
            },
          });
          outcomes.push(r3.result as JsonObject);

          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        async onAsk(req) {
          askLog.push(req);
          return decisions.shift()!;
        },
      }),
    );

    const events = await collectEvents(
      session.send({ id: 't-perm', text: 'run commands' }, new AbortController().signal),
    );

    // Only 3 prompts should have reached the user (read & repeated git status auto-allowed).
    expect(askLog).toHaveLength(3);
    expect(askLog[0]).toMatchObject({
      kind: 'approval',
      toolName: 'Bash',
      command: 'echo hi',
    });
    expect(askLog[1].command).toBe('git status');
    expect(askLog[2].command).toBe('rm -rf /tmp/x');

    expect(outcomes).toEqual([
      { outcome: { outcome: 'selected', optionId: 'opt-once' } },
      { outcome: { outcome: 'selected', optionId: 'opt-once' } },
      { outcome: { outcome: 'selected', optionId: 'opt-always' } },
      { outcome: { outcome: 'selected', optionId: 'opt-once' } },
      { outcome: { outcome: 'selected', optionId: 'opt-reject' } },
    ]);

    // Denied call without a follow-up update is still settled with denied metadata.
    const deniedEnd = events.find(
      (e) => e.type === 'tool_end' && e.toolCallId === 'tc-cmd-4',
    );
    expect(deniedEnd).toMatchObject({
      type: 'tool_end',
      toolCallId: 'tc-cmd-4',
      isError: true,
      metadata: { denied: true },
    });

    await session.dispose?.();
  });

  test('interaction_* permission request and elicitation/create map to session.ask question flow', async () => {
    const { spec } = await activateAntigravityPlugin();
    const askLog: AskRequest[] = [];
    let interactionReply: JsonObject | undefined;
    let elicitReply: JsonObject | undefined;
    let unknownReply: JsonObject | undefined;

    const { host } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'q-sess' });
        } else if (msg.method === 'session/prompt') {
          const rInt = await proc.sendReverseRequest(
            'session/request_permission',
            {
              sessionId: 'q-sess',
              options: [
                { optionId: 'ans-a', name: 'Option A' },
                { optionId: 'ans-b', name: 'Option B' },
              ],
              toolCall: {
                toolCallId: 'interaction_7',
                title: 'Pick a branch strategy',
              },
            },
          );
          interactionReply = rInt.result as JsonObject;

          const rElicit = await proc.sendReverseRequest('elicitation/create', {
            toolCallId: 'call-ask-1',
            requestedSchema: {
              type: 'object',
              properties: {
                q1: {
                  type: 'array',
                  title: 'Which colors?',
                  items: {
                    anyOf: [
                      { const: '1', title: 'Red' },
                      { const: '2', title: 'Blue' },
                    ],
                  },
                },
                q1_other: { type: 'string', title: 'Other' },
                q2: {
                  type: 'string',
                  title: 'Which size?',
                  oneOf: [
                    { const: 's', title: 'Small' },
                    { const: 'l', title: 'Large' },
                  ],
                },
              },
            },
          });
          elicitReply = rElicit.result as JsonObject;

          unknownReply = await proc.sendReverseRequest('unknown/method', {});

          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        async onAsk(req) {
          askLog.push(req);
          if (askLog.length === 1) {
            return { kind: 'question', picks: [['Option B']], skipped: false };
          }
          return {
            kind: 'question',
            picks: [['Red', 'Teal'], ['Large']],
            skipped: false,
          };
        },
      }),
    );

    await collectEvents(
      session.send({ id: 't-q', text: 'ask me' }, new AbortController().signal),
    );

    expect(askLog).toHaveLength(2);
    expect(askLog[0].kind).toBe('question');
    expect(interactionReply).toEqual({
      outcome: { outcome: 'selected', optionId: 'ans-b' },
    });

    expect(askLog[1].kind).toBe('question');
    expect(askLog[1].questions).toHaveLength(2);
    expect(elicitReply).toEqual({
      action: 'accept',
      content: {
        q1: ['1'],
        q1_other: 'Teal',
        q2: 'l',
      },
    });

    expect((unknownReply?.error as JsonObject)?.code).toBe(-32601);
    await session.dispose?.();
  });
});

describe('Handoff Markdown injection, slash commands & images', () => {
  test('injects handoffMarkdown once on first turn as <system-reminder>, supports images, and does not repeat on turn 2', async () => {
    const { spec } = await activateAntigravityPlugin();
    const receivedPrompts: JsonObject[][] = [];

    const { host } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'handoff-sess' });
        } else if (msg.method === 'session/prompt') {
          receivedPrompts.push(
            (msg.params as JsonObject).prompt as JsonObject[],
          );
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        handoff:
          '# Conversation Handoff Transcript\n\n## [1] User\nFix login bug\n\n## [2] Assistant\nFound root cause in auth.ts.',
      }),
    );

    await collectEvents(
      session.send(
        {
          id: 't1',
          text: 'Now write the fix',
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

    await collectEvents(
      session.send({ id: 't2', text: 'Run tests next' }, new AbortController().signal),
    );

    expect(receivedPrompts).toHaveLength(2);

    // Turn 1: handoff <system-reminder>, user text, image block.
    expect(receivedPrompts[0]).toHaveLength(3);
    expect(receivedPrompts[0][0].type).toBe('text');
    expect(String(receivedPrompts[0][0].text)).toStartWith('<system-reminder>');
    expect(String(receivedPrompts[0][0].text)).toContain(
      'Found root cause in auth.ts.',
    );
    expect(receivedPrompts[0][1]).toEqual({
      type: 'text',
      text: 'Now write the fix',
    });
    expect(receivedPrompts[0][2]).toEqual({
      type: 'image',
      mimeType: 'image/png',
      data: 'iVBORw0KGgo=',
    });

    // Turn 2: handoff must NOT be injected a second time.
    expect(receivedPrompts[1]).toEqual([
      { type: 'text', text: 'Run tests next' },
    ]);

    await session.dispose?.();
  });

  test('buildAcpPromptBlocks places slash commands first and strips synthetic reminders on /compact', () => {
    const reminder = formatHandoffReminder('Prior context from Codex');
    expect(reminder).toStartWith('<system-reminder>');
    expect(reminder).toEndWith('</system-reminder>');

    // Already wrapped handoff is not double-wrapped.
    expect(formatHandoffReminder(reminder)).toBe(reminder);

    const planBlocks = buildAcpPromptBlocks(
      {
        id: 't-plan',
        text: '/plan refactor parser',
        notes: ['<system-reminder>extra note</system-reminder>'],
      },
      reminder,
    );
    expect(planBlocks[0]).toEqual({ type: 'text', text: '/plan refactor parser' });
    expect(String(planBlocks[1].text)).toContain('Prior context from Codex');
    expect(String(planBlocks[2].text)).toContain('extra note');

    const compactBlocks = buildAcpPromptBlocks(
      {
        id: 't-compact',
        text: '/compact focus on API',
        notes: ['<system-reminder>drop me</system-reminder>'],
      },
      reminder,
    );
    expect(compactBlocks).toEqual([{ type: 'text', text: '/compact focus on API' }]);
  });
});

describe('AbortSignal cancellation, cancel grace kill & live settings', () => {
  test('AbortSignal sends session/cancel, cancels pending session.ask, and completes turn as interrupted', async () => {
    const { spec } = await activateAntigravityPlugin();
    let cancelReceived = false;
    let permResult: JsonObject | undefined;
    let promptMsgId: unknown;

    const { host } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'cancel-sess' });
        } else if (msg.method === 'session/prompt') {
          promptMsgId = msg.id;
          // Hang waiting on a reverse permission request.
          const r = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'cancel-sess',
            options: [{ optionId: 'allow', kind: 'allow_once' }],
            toolCall: {
              toolCallId: 'tc-hang',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'sleep 99' },
            },
          });
          permResult = r.result as JsonObject;
        } else if (msg.method === 'session/cancel') {
          cancelReceived = true;
          proc.replyResult(promptMsgId, { stopReason: 'cancelled' });
        }
      },
    });

    const controller = new AbortController();
    const session = await spec.createSession(
      makeSessionInput(host, {
        onAsk() {
          // Trigger abort while suspended in session.ask!
          setTimeout(() => controller.abort('User clicked stop'), 15);
          return new Promise<AskResponse>(() => {
            // Never resolves — abort must unblock immediately.
          });
        },
      }),
    );

    const events = await collectEvents(
      session.send({ id: 't-cancel', text: 'long task' }, controller.signal),
    );

    expect(cancelReceived).toBe(true);
    expect(permResult).toEqual({ outcome: { outcome: 'cancelled' } });
    const done = events.find((e) => e.type === 'done');
    expect(done).toMatchObject({ type: 'done', interrupted: true });

    await session.dispose?.();
  });

  test('kills unresponsive ACP process after cancelGraceMs and recovers cleanly on next turn', async () => {
    const { spec } = await activateAntigravityPlugin({ cancelGraceMs: 40 });
    let turnNumber = 0;

    const { host, spawns } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: `sess-${spawns.length}` });
        } else if (msg.method === 'session/resume') {
          proc.replyResult(msg.id, { sessionId: (msg.params as JsonObject).sessionId });
        } else if (msg.method === 'session/prompt') {
          turnNumber++;
          if (turnNumber === 1) {
            // Deliberately ignore session/cancel to exercise grace timer kill!
            return;
          }
          proc.sendNotification('session/update', {
            sessionId: (msg.params as JsonObject).sessionId,
            update: {
              sessionUpdate: 'agent_message_chunk',
              content: { type: 'text', text: 'Recovered!' },
            },
          });
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(makeSessionInput(host));
    const ctrl1 = new AbortController();
    setTimeout(() => ctrl1.abort('stuck'), 15);

    const events1 = await collectEvents(
      session.send({ id: 't-stuck', text: 'hang' }, ctrl1.signal),
    );
    expect(events1.find((e) => e.type === 'done')).toMatchObject({
      type: 'done',
      interrupted: true,
    });
    expect(spawns[0].process.killSignals).toContain('SIGTERM');

    // Second turn must spawn a fresh process and succeed.
    const events2 = await collectEvents(
      session.send({ id: 't-recover', text: 'hello' }, new AbortController().signal),
    );
    expect(spawns).toHaveLength(2);
    expect(events2.filter((e) => e.type === 'text').map((e) => e.text).join('')).toBe(
      'Recovered!',
    );
    expect(events2.find((e) => e.type === 'done')).toMatchObject({
      type: 'done',
      interrupted: false,
    });

    await session.dispose?.();
  });

  test('updateSettings pushes session/set_config_option and session/set_mode live', async () => {
    const { spec } = await activateAntigravityPlugin();
    const configCalls: JsonObject[] = [];
    const modeCalls: JsonObject[] = [];

    const { host } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, {
            sessionId: 'set-sess',
            modes: { currentModeId: 'default' },
          });
        } else if (msg.method === 'session/set_config_option') {
          configCalls.push(msg.params as JsonObject);
          proc.replyResult(msg.id, {});
        } else if (msg.method === 'session/set_mode') {
          modeCalls.push(msg.params as JsonObject);
          proc.replyResult(msg.id, {});
        } else if (msg.method === 'session/prompt') {
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        settings: { model: 'gemini-2.5-pro', mode: 'default' },
      }),
    );

    await collectEvents(
      session.send({ id: 't1', text: 'init' }, new AbortController().signal),
    );

    await session.updateSettings?.({
      model: 'gemini-2.5-flash',
      effort: 'high',
      mode: 'plan',
    });

    expect(configCalls).toEqual([
      { sessionId: 'set-sess', configId: 'model', value: 'gemini-2.5-pro' },
      { sessionId: 'set-sess', configId: 'model', value: 'gemini-2.5-flash' },
      { sessionId: 'set-sess', configId: 'thought_level', value: 'high' },
    ]);
    expect(modeCalls).toEqual([{ sessionId: 'set-sess', modeId: 'plan' }]);

    await session.dispose?.();
  });
});

describe('Location-transparent SSH remote execution (`isRemote: true`)', () => {
  test('discovers remote managed Antigravity binary via host.fs when host.which returns null, passes remote native cwd & --gemini-dir', async () => {
    const { spec } = await activateAntigravityPlugin();
    const remoteRoot = '/home/dev/.baocode-server/data/antigravity';
    const remoteBin = `${remoteRoot}/bin/1.7.0/antigravity`;
    const remoteHome = `${remoteRoot}/home`;

    const { host, spawns } = createMockHostEnv({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'devbox',
        homeDir: '/home/dev',
      },
      whichMap: { antigravity: null, agy: null },
      files: {
        [`${remoteRoot}/bin/current`]: '1.7.0\n',
        [remoteBin]: '#!/bin/sh\n',
      },
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'remote-sess-1' });
        } else if (msg.method === 'session/prompt') {
          proc.sendNotification('session/update', {
            sessionId: 'remote-sess-1',
            update: {
              sessionUpdate: 'agent_message_chunk',
              content: { type: 'text', text: 'Hello from devbox!' },
            },
          });
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(
      makeSessionInput(host, {
        cwd: '/home/dev/services/api',
        workspaceFolders: ['/home/dev/services/api'],
      }),
    );

    const events = await collectEvents(
      session.send({ id: 't-remote', text: 'check host' }, new AbortController().signal),
    );

    expect(spawns).toHaveLength(1);
    expect(spawns[0].executable).toBe(remoteBin);
    expect(spawns[0].args).toEqual([
      'acp',
      '--disable-telemetry',
      '--gemini-dir',
      remoteHome,
    ]);
    expect(spawns[0].opts?.cwd).toBe('/home/dev/services/api');
    expect(
      events.filter((e) => e.type === 'text').map((e) => e.text).join(''),
    ).toBe('Hello from devbox!');

    await session.dispose?.();
  });

  test('resolves remote PATH binary via host.which on SSH host', async () => {
    const { host } = createMockHostEnv({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'gpu-node',
        homeDir: '/home/ml',
      },
      whichMap: { antigravity: null, agy: '/usr/local/bin/agy' },
    });

    const resolved = await resolveAgyTarget(host, {});
    expect(resolved.executable).toBe('/usr/local/bin/agy');
    expect(resolved.geminiDir).toBeUndefined();
  });

  test('handles Windows target path formatting cleanly without relying on host OS', () => {
    expect(joinTargetPath('windows', 'C:\\Users\\dev', 'AppData', 'antigravity.exe')).toBe(
      'C:\\Users\\dev\\AppData\\antigravity.exe',
    );
    expect(normalizeAcpPath('/E:/Projects/app.ts')).toBe('E:/Projects/app.ts');
    expect(normalizeAcpPath('/Users/dev/app.ts')).toBe('/Users/dev/app.ts');
  });
});

describe('Error handling & tool mapping edge cases', () => {
  test('reports AGY_NOT_INSTALLED when CLI cannot be found on target host', async () => {
    const { spec } = await activateAntigravityPlugin();
    const { host } = createMockHostEnv({
      platform: {
        os: 'linux',
        isRemote: true,
        hostId: 'empty-box',
        homeDir: '/home/nobody',
      },
      whichMap: { antigravity: null, agy: null },
      files: {},
    });

    const session = await spec.createSession(makeSessionInput(host));
    const events = await collectEvents(
      session.send({ id: 't-missing', text: 'hi' }, new AbortController().signal),
    );

    const err = events.find((e) => e.type === 'error');
    expect(err).toMatchObject({
      type: 'error',
      code: 'AGY_NOT_INSTALLED',
      recoverable: false,
    });
    expect(err?.type === 'error' && err.message).toContain('empty-box');
    expect(events.find((e) => e.type === 'done')).toMatchObject({
      type: 'done',
      interrupted: true,
    });
  });

  test('surfaces sign-in errors clearly and reports crash stderr', async () => {
    const { spec } = await activateAntigravityPlugin();

    // Sign-in required error.
    const { host: authHost } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyError(msg.id, -32001, 'Authentication required: please sign in');
        }
      },
    });

    const sAuth = await spec.createSession(makeSessionInput(authHost));
    const authEvents = await collectEvents(
      sAuth.send({ id: 't-auth', text: 'hi' }, new AbortController().signal),
    );
    expect(authEvents.find((e) => e.type === 'error')).toMatchObject({
      type: 'error',
      code: 'AGY_SIGN_IN_REQUIRED',
    });

    // Unexpected crash mid-turn includes stderr diagnostics.
    const { host: crashHost } = createMockHostEnv({
      onMessage(proc, msg) {
        if (msg.method === 'initialize') {
          proc.replyResult(msg.id, { protocolVersion: 1 });
        } else if (msg.method === 'session/new') {
          proc.replyResult(msg.id, { sessionId: 'crash-sess' });
        } else if (msg.method === 'session/prompt') {
          proc.stderr.push('fatal: out of memory\n');
          proc.finish(137);
        }
      },
    });

    const sCrash = await spec.createSession(makeSessionInput(crashHost));
    const crashEvents = await collectEvents(
      sCrash.send({ id: 't-crash', text: 'boom' }, new AbortController().signal),
    );
    const crashErr = crashEvents.find((e) => e.type === 'error');
    expect(crashErr).toMatchObject({ type: 'error', code: 'ACP_CLOSED' });
    expect(crashErr?.type === 'error' && crashErr.message).toContain(
      'fatal: out of memory',
    );
  });

  test('maps search_web Sources into Links, failed Bash exit code, update_steps, and call_mcp_tool', () => {
    const searchCall = new AcpToolCallState('c-web');
    searchCall.merge({
      name: 'search_web',
      kind: 'search',
      status: 'completed',
      rawInput: { query: 'bun test' },
      content: [
        {
          type: 'content',
          content: {
            type: 'text',
            text:
              'Bun has a built-in test runner.\n\nSources:\n[1] [bun.sh](https://bun.sh/docs/cli/test)\nNote: Source URLs are HTTP redirects.',
          },
        },
      ],
    });
    expect(mapAcpToolUse(searchCall)).toEqual({
      name: 'WebSearch',
      input: { query: 'bun test' },
    });
    const webRes = formatAcpToolResult(searchCall, 'WebSearch');
    expect(webRes.isError).toBe(false);
    expect(String(webRes.output)).toContain('Links: [{"title":"bun.sh","url":"https://bun.sh/docs/cli/test"}]');

    const failBash = new AcpToolCallState('c-fail');
    failBash.merge({
      kind: 'execute',
      status: 'completed',
      rawInput: { CommandLine: 'false' },
      rawOutput: { exit_code: 2 },
      content: [
        {
          type: 'content',
          content: { type: 'text', text: 'Command output:\npermission denied' },
        },
      ],
    });
    const bashRes = formatAcpToolResult(failBash, 'Bash');
    expect(bashRes.isError).toBe(true);
    expect(bashRes.output).toEqual({
      stdout: 'Exit code 2\npermission denied',
      stderr: '',
      exitCode: 2,
    });

    const mcpCall = new AcpToolCallState('c-mcp');
    mcpCall.merge({
      name: 'call_mcp_tool',
      kind: 'execute',
      rawInput: {
        ServerName: 'baocode',
        ToolName: 'browser_open',
        Arguments: { url: 'https://example.com' },
      },
    });
    expect(mapAcpToolUse(mcpCall)).toEqual({
      name: 'mcp__baocode__browser_open',
      input: { url: 'https://example.com' },
    });

    expect(
      withoutReminders('hello <system-reminder>secret</system-reminder> world'),
    ).toBe('hello  world');
  });

  test('permission modes (bypassPermissions, acceptEdits) and allow_always on Edit auto-approve appropriately', async () => {
    const { spec } = await activateAntigravityPlugin();

    // 1. bypassPermissions never prompts for Bash or Edit.
    let bypassAsks = 0;
    const { host: bypassHost } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') proc.replyResult(msg.id, { protocolVersion: 1 });
        else if (msg.method === 'session/new') proc.replyResult(msg.id, { sessionId: 'bp-1' });
        else if (msg.method === 'session/prompt') {
          const opts = [
            { optionId: 'allow', kind: 'allow_once' },
            { optionId: 'deny', kind: 'reject_once' },
          ];
          const r = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'bp-1',
            options: opts,
            toolCall: {
              toolCallId: 'tc-bp',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'npm test' },
            },
          });
          expect(r.result).toEqual({ outcome: { outcome: 'selected', optionId: 'allow' } });
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });
    const sBypass = await spec.createSession(
      makeSessionInput(bypassHost, {
        settings: { permission: 'bypassPermissions' },
        async onAsk() {
          bypassAsks++;
          return { kind: 'approval', decision: 'deny', approved: false };
        },
      }),
    );
    await collectEvents(
      sBypass.send({ id: 't-bp', text: 'run' }, new AbortController().signal),
    );
    expect(bypassAsks).toBe(0);
    await sBypass.dispose?.();

    // 2. allow_always on first Edit switches session to acceptEdits for subsequent edits,
    //    while Bash still prompts.
    const asks: AskRequest[] = [];
    const { host: editHost } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') proc.replyResult(msg.id, { protocolVersion: 1 });
        else if (msg.method === 'session/new') proc.replyResult(msg.id, { sessionId: 'ed-1' });
        else if (msg.method === 'session/prompt') {
          const opts = [
            { optionId: 'once', kind: 'allow_once' },
            { optionId: 'always', kind: 'allow_always' },
            { optionId: 'reject', kind: 'reject_once' },
          ];
          const r1 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'ed-1',
            options: opts,
            toolCall: {
              toolCallId: 'e1',
              kind: 'edit',
              rawInput: { Path: '/workspace/repo/a.ts', Target: 'x', Replacement: 'y' },
            },
          });
          expect(r1.result).toEqual({ outcome: { outcome: 'selected', optionId: 'always' } });

          // Second edit on a different file auto-approves without prompting!
          const r2 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'ed-1',
            options: opts,
            toolCall: {
              toolCallId: 'e2',
              kind: 'edit',
              rawInput: { Path: '/workspace/repo/b.ts', Target: 'm', Replacement: 'n' },
            },
          });
          expect(r2.result).toEqual({ outcome: { outcome: 'selected', optionId: 'once' } });

          // Bash command still prompts.
          const r3 = await proc.sendReverseRequest('session/request_permission', {
            sessionId: 'ed-1',
            options: opts,
            toolCall: {
              toolCallId: 'b1',
              name: 'run_command',
              kind: 'execute',
              rawInput: { CommandLine: 'ls' },
            },
          });
          expect(r3.result).toEqual({ outcome: { outcome: 'selected', optionId: 'once' } });
          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });
    const sEdit = await spec.createSession(
      makeSessionInput(editHost, {
        async onAsk(req) {
          asks.push(req);
          if (asks.length === 1) {
            return { kind: 'approval', decision: 'allow_always', approved: true };
          }
          return { kind: 'approval', decision: 'allow_once', approved: true };
        },
      }),
    );
    await collectEvents(
      sEdit.send({ id: 't-ed', text: 'edit files' }, new AbortController().signal),
    );
    expect(asks).toHaveLength(2);
    expect(asks[0].toolName).toBe('Edit');
    expect(asks[1].toolName).toBe('Bash');
    await sEdit.dispose?.();
  });

  test('emits Write + file_edit(created), update_steps plan_written, ignores foreign session notifications, and handles skipped/auto elicitation', async () => {
    const { spec } = await activateAntigravityPlugin({ approvesAll: true });
    let elicitResult: JsonObject | undefined;

    const { host } = createMockHostEnv({
      async onMessage(proc, msg) {
        if (msg.method === 'initialize') proc.replyResult(msg.id, { protocolVersion: 1 });
        else if (msg.method === 'session/new') proc.replyResult(msg.id, { sessionId: 'main-s' });
        else if (msg.method === 'session/prompt') {
          // Foreign session notification must be ignored.
          proc.sendNotification('session/update', {
            sessionId: 'other-subagent-session',
            update: {
              sessionUpdate: 'agent_message_chunk',
              content: { type: 'text', text: 'SHOULD NOT APPEAR' },
            },
          });

          // New file creation diff (no oldText).
          proc.sendNotification('session/update', {
            sessionId: 'main-s',
            update: {
              sessionUpdate: 'tool_call',
              toolCallId: 'tc-new-file',
              kind: 'edit',
              status: 'completed',
              content: [
                {
                  type: 'diff',
                  path: '/workspace/repo/created.ts',
                  newText: 'export const created = true;',
                },
              ],
            },
          });

          // update_steps tool call -> TodoWrite + plan_written.
          proc.sendNotification('session/update', {
            sessionId: 'main-s',
            update: {
              sessionUpdate: 'tool_call',
              toolCallId: 'tc-steps',
              name: 'update_steps',
              kind: 'other',
              status: 'completed',
              rawInput: {
                steps: [
                  { title: 'Create file', status: 'done' },
                  { title: 'Verify', status: 'pending' },
                ],
              },
            },
          });

          // Auto-answered elicitation under approvesAll=true.
          const r = await proc.sendReverseRequest('elicitation/create', {
            requestedSchema: {
              type: 'object',
              properties: {
                mode: {
                  type: 'string',
                  title: 'Mode?',
                  oneOf: [
                    { const: 'fast', title: 'Fast' },
                    { const: 'safe', title: 'Safe' },
                  ],
                },
              },
            },
          });
          elicitResult = r.result as JsonObject;

          proc.replyResult(msg.id, { stopReason: 'end_turn' });
        }
      },
    });

    const session = await spec.createSession(makeSessionInput(host));
    const events = await collectEvents(
      session.send({ id: 't-extra', text: 'create' }, new AbortController().signal),
    );

    expect(events.filter((e) => e.type === 'text')).toHaveLength(0);
    expect(
      events.find((e) => e.type === 'tool_start' && e.toolCallId === 'tc-new-file'),
    ).toMatchObject({ name: 'Write' });
    expect(events.find((e) => e.type === 'file_edit')).toMatchObject({
      type: 'file_edit',
      path: '/workspace/repo/created.ts',
      kind: 'created',
      diff: '@@ -0,0 +1,1 @@\n+export const created = true;',
    });
    expect(events.find((e) => e.type === 'plan_written')).toEqual({
      type: 'plan_written',
      entries: [
        { id: 'step-1', content: 'Create file', status: 'completed' },
        { id: 'step-2', content: 'Verify', status: 'pending' },
      ],
    });
    expect(elicitResult).toEqual({
      action: 'accept',
      content: { mode: 'fast' },
    });

    await session.dispose?.();
  });

  test('handles pre-aborted signal, abort during initialize handshake, and host.spawn failure cleanly', async () => {
    const { spec } = await activateAntigravityPlugin();

    // 1. Pre-aborted signal never spawns anything.
    const { host: h0, spawns: s0 } = createMockHostEnv({});
    const sess0 = await spec.createSession(makeSessionInput(h0));
    const preAborted = new AbortController();
    preAborted.abort('already aborted');
    const ev0 = await collectEvents(
      sess0.send({ id: 't0', text: 'noop' }, preAborted.signal),
    );
    expect(s0).toHaveLength(0);
    expect(ev0).toMatchObject([{ type: 'done', interrupted: true }]);

    // 2. Abort during initialize kills the spawned process.
    const ctrl1 = new AbortController();
    const { host: h1, spawns: s1 } = createMockHostEnv({
      onMessage(_proc, msg) {
        if (msg.method === 'initialize') {
          setTimeout(() => ctrl1.abort('cancelled during init'), 10);
        }
      },
    });
    const sess1 = await spec.createSession(makeSessionInput(h1));
    const ev1 = await collectEvents(
      sess1.send({ id: 't1', text: 'init abort' }, ctrl1.signal),
    );
    expect(s1).toHaveLength(1);
    expect(ev1.find((e) => e.type === 'done')).toMatchObject({
      type: 'done',
      interrupted: true,
    });
    await sess1.dispose?.();

    // 3. host.spawn failure surfaces error event + interrupted done cleanly.
    const { host: h2 } = createMockHostEnv({
      spawnFactory() {
        throw new Error('SSH channel closed');
      },
    });
    const sess2 = await spec.createSession(makeSessionInput(h2));
    const ev2 = await collectEvents(
      sess2.send({ id: 't2', text: 'fail spawn' }, new AbortController().signal),
    );
    expect(ev2.find((e) => e.type === 'error')).toMatchObject({
      type: 'error',
      message: 'SSH channel closed',
    });
    expect(ev2.find((e) => e.type === 'done')).toMatchObject({
      type: 'done',
      interrupted: true,
    });
  });
});
