/**
 * BaoCode Single-Process Bun Plugin Host (`sdk/host.ts`).
 *
 * Responsibilities:
 * - Resolves `@baocode/api` to sibling `api.ts` so plugins need no `node_modules`.
 * - Isolates every plugin execution context via `AsyncLocalStorage`.
 * - Speaks bidirectional NDJSON protocol v1 over stdio.
 * - Enforces credit-based stream backpressure in both directions.
 * - Propagates `cancel` frames to standard `AbortController` / `AbortSignal`.
 * - Executes `models.intercept` onion layers with `next(req)` forwarding back
 *   through the Dart host.
 */

import { AsyncLocalStorage } from 'node:async_hooks';
import * as path from 'node:path';
import { pathToFileURL } from 'node:url';

import * as apiExports from './api.ts';
import {
  PluginError,
  isAbortError,
  type AnthropicSseEvent,
  type AskRequest,
  type AskResponse,
  type HostDirEntry,
  type HostFileStat,
  type HostOs,
  type HostPlatformInfo,
  type HostProcess,
  type HostSpawnOptions,
  type KernelEvent,
  type KernelHostEnv,
  type KernelProviderSpec,
  type KernelSession,
  type KernelTurn,
  type LoopbackAuthOptions,
  type LoopbackAuthResult,
  type ModelInterceptorHandler,
  type ModelInterceptorOptions,
  type ModelNextFn,
  type ModelProviderSpec,
  type ModelRequest,
  type PluginContext,
  type PluginModule,
} from './api.ts';

const PROTOCOL_VERSION = 1;

// Register `@baocode/api` as a runtime virtual module so any plugin anywhere
// on disk can `import ... from '@baocode/api'` without needing node_modules,
// and shares the exact same `PluginError` class reference as the host.
if (typeof Bun !== 'undefined' && typeof Bun.plugin === 'function') {
  await Bun.plugin({
    name: 'baocode-api-virtual-module',
    setup(build) {
      build.module('@baocode/api', () => ({
        exports: { ...apiExports, default: apiExports },
        loader: 'object',
      }));
    },
  });
}

// --- Wire Helpers -----------------------------------------------------------

interface WireError {
  code: string;
  message: string;
  statusCode?: number;
  retryable?: boolean;
  details?: Record<string, unknown>;
}

function serializeFrame(frame: Record<string, unknown>): string {
  try {
    return `${JSON.stringify({ v: PROTOCOL_VERSION, ...frame })}\n`;
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err);
    throw new PluginError(
      'SERIALIZATION_ERROR',
      `Failed to serialize protocol frame "${String(frame.type ?? 'unknown')}": ${detail}`,
    );
  }
}

function writeRawLine(line: string): void {
  try {
    process.stdout.write(line);
  } catch {
    // Stdout pipe may already be closed during host shutdown.
  }
}

function writeFrame(frame: Record<string, unknown>): void {
  writeRawLine(serializeFrame(frame));
}

function writeSafeErrorFrame(
  base: Record<string, unknown>,
  error: unknown,
): void {
  try {
    writeFrame({ ...base, error: serializeError(error) });
  } catch (serErr) {
    const message =
      error instanceof Error ? error.message : String(error ?? serErr);
    writeRawLine(
      `${JSON.stringify({
        v: PROTOCOL_VERSION,
        ...base,
        error: {
          code: 'SERIALIZATION_ERROR',
          message,
        },
      })}\n`,
    );
  }
}

function emitLog(
  level: 'debug' | 'info' | 'warn' | 'error',
  message: string,
  pluginId?: string,
  details?: Record<string, unknown>,
): void {
  try {
    writeFrame({
      type: 'log',
      level,
      message,
      ...(pluginId ? { pluginId } : {}),
      ...(details ? { details } : {}),
    });
  } catch {
    writeRawLine(
      `${JSON.stringify({
        v: PROTOCOL_VERSION,
        type: 'log',
        level,
        message,
        ...(pluginId ? { pluginId } : {}),
      })}\n`,
    );
  }
}

function serializeError(error: unknown): WireError {
  if (error instanceof PluginError) {
    return {
      code: error.code,
      message: error.message,
      ...(error.statusCode !== undefined ? { statusCode: error.statusCode } : {}),
      ...(error.retryable ? { retryable: true } : {}),
      ...(error.details ? { details: error.details } : {}),
    };
  }
  if (isAbortError(error)) {
    const msg = error instanceof Error ? error.message : 'Operation cancelled';
    return { code: 'CANCELLED', message: msg || 'Operation cancelled' };
  }
  if (error instanceof Error) {
    return {
      code: 'PLUGIN_ERROR',
      message: error.message || error.name,
    };
  }
  return {
    code: 'PLUGIN_ERROR',
    message: String(error),
  };
}

function deserializeError(raw: unknown): PluginError {
  if (raw && typeof raw === 'object') {
    const e = raw as Record<string, unknown>;
    return new PluginError(
      typeof e.code === 'string' ? e.code : 'HOST_ERROR',
      typeof e.message === 'string' ? e.message : 'Host call failed',
      {
        statusCode: typeof e.statusCode === 'number' ? e.statusCode : undefined,
        retryable: e.retryable === true,
        details:
          e.details && typeof e.details === 'object'
            ? (e.details as Record<string, unknown>)
            : undefined,
      },
    );
  }
  return new PluginError('HOST_ERROR', String(raw));
}

// Redirect console.* so plugin logging never corrupts stdout NDJSON framing.
function formatConsoleArgs(args: unknown[]): string {
  return args
    .map((a) => {
      if (typeof a === 'string') return a;
      try {
        return JSON.stringify(a);
      } catch {
        return String(a);
      }
    })
    .join(' ');
}

interface AlsStore {
  pluginId: string;
  callId?: string;
  signal?: AbortSignal;
}

const pluginAls = new AsyncLocalStorage<AlsStore>();

console.log = (...args: unknown[]) =>
  emitLog('info', formatConsoleArgs(args), pluginAls.getStore()?.pluginId);
console.info = (...args: unknown[]) =>
  emitLog('info', formatConsoleArgs(args), pluginAls.getStore()?.pluginId);
console.debug = (...args: unknown[]) =>
  emitLog('debug', formatConsoleArgs(args), pluginAls.getStore()?.pluginId);
console.warn = (...args: unknown[]) =>
  emitLog('warn', formatConsoleArgs(args), pluginAls.getStore()?.pluginId);
console.error = (...args: unknown[]) =>
  emitLog('error', formatConsoleArgs(args), pluginAls.getStore()?.pluginId);

// --- Credit Backpressure Primitives -----------------------------------------

class OutboundCreditGate {
  private credits: number;
  private closed = false;
  private closeError?: Error;
  private waiters: Array<{
    resolve: () => void;
    reject: (err: Error) => void;
    cleanup?: () => void;
  }> = [];

  constructor(initialCredit: number) {
    this.credits = Math.max(0, initialCredit);
  }

  acquire(signal: AbortSignal): Promise<void> {
    if (signal.aborted) {
      return Promise.reject(
        new PluginError('CANCELLED', String(signal.reason ?? 'Cancelled')),
      );
    }
    if (this.closed) {
      return Promise.reject(
        this.closeError ?? new PluginError('CANCELLED', 'Stream closed'),
      );
    }
    if (this.credits > 0) {
      this.credits--;
      return Promise.resolve();
    }
    return new Promise<void>((resolve, reject) => {
      const waiter: {
        resolve: () => void;
        reject: (err: Error) => void;
        cleanup?: () => void;
      } = { resolve, reject };
      const onAbort = () => {
        const idx = this.waiters.indexOf(waiter);
        if (idx >= 0) this.waiters.splice(idx, 1);
        reject(
          new PluginError('CANCELLED', String(signal.reason ?? 'Cancelled')),
        );
      };
      signal.addEventListener('abort', onAbort, { once: true });
      waiter.cleanup = () => signal.removeEventListener('abort', onAbort);
      this.waiters.push(waiter);
    });
  }

  grant(n: number): void {
    if (this.closed || n <= 0) return;
    this.credits += n;
    while (this.credits > 0 && this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      waiter.cleanup?.();
      this.credits--;
      waiter.resolve();
    }
  }

  close(error?: Error): void {
    if (this.closed) return;
    this.closed = true;
    this.closeError = error;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.cleanup?.();
      waiter.reject(error ?? new PluginError('CANCELLED', 'Stream closed'));
    }
  }
}

class InboundForwardStream implements AsyncIterable<AnthropicSseEvent> {
  private readonly queue: AnthropicSseEvent[] = [];
  private readonly waiters: Array<{
    resolve: (res: IteratorResult<AnthropicSseEvent>) => void;
    reject: (err: Error) => void;
  }> = [];
  private ended = false;
  private endError?: Error;
  private consumed = 0;
  private readonly watermark: number;
  private closedByConsumer = false;

  constructor(
    private readonly id: string,
    private readonly callId: string,
    windowSize: number,
    private readonly signal: AbortSignal,
    private readonly onCleanup: () => void,
  ) {
    this.watermark = Math.max(1, Math.floor(windowSize / 2));
    this.signal.addEventListener(
      'abort',
      () => {
        this.fail(
          new PluginError(
            'CANCELLED',
            String(this.signal.reason ?? 'Cancelled'),
          ),
        );
      },
      { once: true },
    );
  }

  push(data: unknown): void {
    if (this.ended || this.closedByConsumer) return;
    const event = normalizeSseEvent(data);
    if (this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      this.recordConsumed();
      waiter.resolve({ value: event, done: false });
    } else {
      this.queue.push(event);
    }
  }

  end(): void {
    if (this.ended) return;
    this.ended = true;
    this.onCleanup();
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.resolve({ value: undefined, done: true });
    }
  }

  fail(error: Error): void {
    if (this.ended) return;
    this.ended = true;
    this.endError = error;
    this.onCleanup();
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.reject(error);
    }
  }

  private recordConsumed(): void {
    if (this.ended || this.closedByConsumer) return;
    this.consumed++;
    if (this.consumed >= this.watermark) {
      const credits = this.consumed;
      this.consumed = 0;
      writeFrame({ type: 'stream_credit', id: this.id, credits });
    }
  }

  cancelIfOpen(): void {
    if (!this.ended && !this.closedByConsumer) {
      this.closedByConsumer = true;
      this.ended = true;
      this.onCleanup();
      writeFrame({
        type: 'cancel',
        id: this.id,
        reason: 'Interceptor finished without consuming forward stream',
      });
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<AnthropicSseEvent> {
    return {
      next: (): Promise<IteratorResult<AnthropicSseEvent>> => {
        if (this.queue.length > 0) {
          const value = this.queue.shift()!;
          this.recordConsumed();
          return Promise.resolve({ value, done: false });
        }
        if (this.ended) {
          if (this.endError) {
            return Promise.reject(this.endError);
          }
          return Promise.resolve({ value: undefined, done: true });
        }
        if (this.signal.aborted) {
          return Promise.reject(
            new PluginError(
              'CANCELLED',
              String(this.signal.reason ?? 'Cancelled'),
            ),
          );
        }
        return new Promise((resolve, reject) => {
          this.waiters.push({ resolve, reject });
        });
      },
      return: (): Promise<IteratorResult<AnthropicSseEvent>> => {
        if (!this.ended && !this.closedByConsumer) {
          this.closedByConsumer = true;
          this.ended = true;
          this.onCleanup();
          writeFrame({
            type: 'cancel',
            id: this.id,
            reason: 'Interceptor closed forward stream early',
          });
        }
        return Promise.resolve({ value: undefined, done: true });
      },
    };
  }
}

function normalizeSseEvent(raw: unknown): AnthropicSseEvent {
  if (raw && typeof raw === 'object') {
    const obj = raw as Record<string, unknown>;
    const data =
      obj.data && typeof obj.data === 'object'
        ? (obj.data as Record<string, unknown>)
        : {};
    const event =
      typeof obj.event === 'string' && obj.event.length > 0
        ? obj.event
        : typeof data.type === 'string'
          ? data.type
          : 'message';
    return { event, data };
  }
  return { event: 'message', data: { value: raw } };
}

class AsyncPushQueue<T> implements AsyncIterable<T> {
  private readonly queue: T[] = [];
  private readonly waiters: Array<{
    resolve: (res: IteratorResult<T>) => void;
    reject: (err: Error) => void;
  }> = [];
  private ended = false;
  private endError?: Error;

  push(value: T): void {
    if (this.ended) return;
    if (this.waiters.length > 0) {
      const waiter = this.waiters.shift()!;
      waiter.resolve({ value, done: false });
    } else {
      this.queue.push(value);
    }
  }

  end(): void {
    if (this.ended) return;
    this.ended = true;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.resolve({ value: undefined, done: true });
    }
  }

  fail(error: Error): void {
    if (this.ended) return;
    this.ended = true;
    this.endError = error;
    const pending = this.waiters.splice(0);
    for (const waiter of pending) {
      waiter.reject(error);
    }
  }

  [Symbol.asyncIterator](): AsyncIterator<T> {
    return {
      next: (): Promise<IteratorResult<T>> => {
        if (this.queue.length > 0) {
          const value = this.queue.shift()!;
          return Promise.resolve({ value, done: false });
        }
        if (this.ended) {
          if (this.endError) {
            return Promise.reject(this.endError);
          }
          return Promise.resolve({ value: undefined, done: true });
        }
        return new Promise((resolve, reject) => {
          this.waiters.push({ resolve, reject });
        });
      },
      return: (): Promise<IteratorResult<T>> => {
        return Promise.resolve({ value: undefined, done: true });
      },
    };
  }
}

// --- Host State & Registries ------------------------------------------------

interface LoadedPlugin {
  id: string;
  version: string;
  rootDir: string;
  entryPath: string;
  module: PluginModule;
  disposers: Array<() => void | Promise<void>>;
  ownedRegistrations: Array<() => void>;
}

interface RegisteredModelProvider {
  id: string;
  pluginId: string;
  spec: ModelProviderSpec;
}

interface RegisteredModelInterceptor {
  id: string;
  pluginId: string;
  pattern: string;
  priority: number;
  handler: ModelInterceptorHandler;
}

interface RegisteredKernel {
  id: string;
  pluginId: string;
  spec: KernelProviderSpec;
}

interface ActiveKernelSession {
  sessionId: string;
  kernelId: string;
  pluginId: string;
  session: KernelSession;
  activeTurns: Map<string, AbortController>;
}

interface PendingHostCall {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
}

interface ActiveOutboundStream {
  id: string;
  callId: string;
  pluginId: string;
  gate: OutboundCreditGate;
  controller: AbortController;
}

interface ActiveHostProcessState {
  procId: string;
  sessionId: string;
  pluginId: string;
  stdout: AsyncPushQueue<string>;
  stderr: AsyncPushQueue<string>;
  resolveExit: (code: number) => void;
  exited: boolean;
}

let seqCounter = 0;
function nextLocalId(prefix: string): string {
  seqCounter += 1;
  return `${prefix}-${seqCounter}`;
}

const loadedPlugins = new Map<string, LoadedPlugin>();
const modelProviders = new Map<string, RegisteredModelProvider>();
const modelInterceptors = new Map<string, RegisteredModelInterceptor>();
const kernels = new Map<string, RegisteredKernel>();
const kernelSessions = new Map<string, ActiveKernelSession>();
const activeHostProcesses = new Map<string, ActiveHostProcessState>();

const pendingHostCalls = new Map<string, PendingHostCall>();
const activeOutboundStreams = new Map<string, ActiveOutboundStream>();
const inboundForwardStreams = new Map<string, InboundForwardStream>();
const abortControllersById = new Map<string, AbortController>();
const abortControllersByCallId = new Map<string, Set<AbortController>>();

function trackAbortController(
  id: string,
  callId: string,
  controller: AbortController,
): () => void {
  abortControllersById.set(id, controller);
  let bucket = abortControllersByCallId.get(callId);
  if (!bucket) {
    bucket = new Set();
    abortControllersByCallId.set(callId, bucket);
  }
  bucket.add(controller);

  return () => {
    abortControllersById.delete(id);
    const current = abortControllersByCallId.get(callId);
    if (current) {
      current.delete(controller);
      if (current.size === 0) {
        abortControllersByCallId.delete(callId);
      }
    }
  };
}

function sendHostCall(
  ownerPluginId: string,
  method: string,
  params: Record<string, unknown>,
  signal?: AbortSignal,
): Promise<unknown> {
  const store = pluginAls.getStore();
  if (store && store.pluginId !== ownerPluginId) {
    return Promise.reject(
      new PluginError(
        'PLUGIN_ISOLATION_VIOLATION',
        `Context belonging to "${ownerPluginId}" cannot be invoked from plugin "${store.pluginId}".`,
      ),
    );
  }
  if (signal?.aborted) {
    return Promise.reject(
      new PluginError('CANCELLED', String(signal.reason ?? 'Cancelled')),
    );
  }

  const id = nextLocalId('hcall');
  const callId = store?.callId;

  return new Promise<unknown>((resolve, reject) => {
    let settled = false;
    const onAbort = () => {
      if (settled) return;
      settled = true;
      pendingHostCalls.delete(id);
      writeFrame({
        type: 'cancel',
        id,
        ...(callId ? { callId } : {}),
        reason: String(signal?.reason ?? 'Cancelled'),
      });
      reject(
        new PluginError('CANCELLED', String(signal?.reason ?? 'Cancelled')),
      );
    };
    signal?.addEventListener('abort', onAbort, { once: true });

    pendingHostCalls.set(id, {
      resolve: (value) => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener('abort', onAbort);
        resolve(value);
      },
      reject: (err) => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener('abort', onAbort);
        reject(err);
      },
    });

    try {
      writeFrame({
        type: 'host_call',
        id,
        pluginId: ownerPluginId,
        method,
        params,
        ...(callId ? { callId } : {}),
      });
    } catch (err) {
      if (!settled) {
        settled = true;
        signal?.removeEventListener('abort', onAbort);
        pendingHostCalls.delete(id);
        reject(err instanceof Error ? err : new PluginError('SERIALIZATION_ERROR', String(err)));
      }
    }
  });
}

// --- Plugin Context Builder (Zero subscriptions.push Boilerplate) -----------

function createPluginContext(plugin: LoadedPlugin): PluginContext {
  const pluginId = plugin.id;

  const ctx: PluginContext = {
    pluginId,
    version: plugin.version,
    rootDir: plugin.rootDir,

    models: {
      provide(id: string, spec: ModelProviderSpec) {
        if (!id || typeof id !== 'string') {
          throw new PluginError('INVALID_ID', 'Model provider id must be non-empty.');
        }
        modelProviders.set(id, { id, pluginId, spec });
        writeFrame({
          type: 'register',
          pluginId,
          kind: 'model_provider',
          registrationId: id,
          spec: {
            label: spec.label || id,
            ...(spec.icon ? { icon: spec.icon } : {}),
            supportsAuth: Boolean(spec.auth),
            ...(spec.auth?.kind ? { authKind: spec.auth.kind } : {}),
            supportsQuota: typeof spec.getQuota === 'function',
            supportsListModels: typeof spec.listModels === 'function',
            ...(spec.defaultBaseUrl ? { defaultBaseUrl: spec.defaultBaseUrl } : {}),
            ...(spec.metadata ? { metadata: spec.metadata } : {}),
          },
        });

        let disposed = false;
        const unregister = () => {
          if (disposed) return;
          disposed = true;
          const existing = modelProviders.get(id);
          if (existing?.pluginId === pluginId) {
            modelProviders.delete(id);
            writeFrame({
              type: 'unregister',
              pluginId,
              kind: 'model_provider',
              registrationId: id,
            });
          }
        };
        plugin.ownedRegistrations.push(unregister);
        return unregister;
      },

      intercept(
        pattern: string,
        handler: ModelInterceptorHandler,
        options?: ModelInterceptorOptions,
      ) {
        const regId = `${pluginId}:intercept:${nextLocalId('icreg')}`;
        const priority = options?.priority ?? 0;
        modelInterceptors.set(regId, {
          id: regId,
          pluginId,
          pattern: pattern || '*',
          priority,
          handler,
        });
        writeFrame({
          type: 'register',
          pluginId,
          kind: 'model_interceptor',
          registrationId: regId,
          spec: {
            pattern: pattern || '*',
            priority,
          },
        });

        let disposed = false;
        const unregister = () => {
          if (disposed) return;
          disposed = true;
          if (modelInterceptors.delete(regId)) {
            writeFrame({
              type: 'unregister',
              pluginId,
              kind: 'model_interceptor',
              registrationId: regId,
            });
          }
        };
        plugin.ownedRegistrations.push(unregister);
        return unregister;
      },
    },

    kernels: {
      provide(id: string, spec: KernelProviderSpec) {
        if (!id || typeof id !== 'string') {
          throw new PluginError('INVALID_ID', 'Kernel id must be non-empty.');
        }
        kernels.set(id, { id, pluginId, spec });
        writeFrame({
          type: 'register',
          pluginId,
          kind: 'kernel',
          registrationId: id,
          spec: {
            label: spec.label || id,
            ...(spec.icon ? { icon: spec.icon } : {}),
            ...(spec.description ? { description: spec.description } : {}),
            ...(spec.capabilities ? { capabilities: spec.capabilities } : {}),
            ...(spec.metadata ? { metadata: spec.metadata } : {}),
          },
        });

        let disposed = false;
        const unregister = () => {
          if (disposed) return;
          disposed = true;
          const existing = kernels.get(id);
          if (existing?.pluginId === pluginId) {
            kernels.delete(id);
            writeFrame({
              type: 'unregister',
              pluginId,
              kind: 'kernel',
              registrationId: id,
            });
          }
        };
        plugin.ownedRegistrations.push(unregister);
        return unregister;
      },
    },

    auth: {
      async openLoopback(
        url: string,
        options?: LoopbackAuthOptions,
      ): Promise<LoopbackAuthResult> {
        const res = await sendHostCall(pluginId, 'auth.openLoopback', {
          url,
          ...(options?.callbackPath ? { callbackPath: options.callbackPath } : {}),
          ...(options?.port !== undefined ? { port: options.port } : {}),
          ...(options?.timeoutMs !== undefined
            ? { timeoutMs: options.timeoutMs }
            : {}),
        });
        return res as LoopbackAuthResult;
      },
    },

    secrets: {
      async get(key: string): Promise<string | null> {
        const val = await sendHostCall(pluginId, 'secrets.get', { key });
        return typeof val === 'string' ? val : null;
      },
      async set(key: string, value: string): Promise<void> {
        await sendHostCall(pluginId, 'secrets.set', { key, value });
      },
      async delete(key: string): Promise<void> {
        await sendHostCall(pluginId, 'secrets.delete', { key });
      },
    },

    config: {
      async get<T = unknown>(key?: string): Promise<T | undefined> {
        const val = await sendHostCall(pluginId, 'config.get', {
          ...(key !== undefined ? { key } : {}),
        });
        return (val === null ? undefined : val) as T | undefined;
      },
    },

    state: {
      async get<T = unknown>(key: string): Promise<T | undefined> {
        const val = await sendHostCall(pluginId, 'state.get', { key });
        return (val === null ? undefined : val) as T | undefined;
      },
      async set<T = unknown>(key: string, value: T | null): Promise<void> {
        await sendHostCall(pluginId, 'state.set', { key, value });
      },
    },

    log: {
      debug: (message, details) => emitLog('debug', message, pluginId, details),
      info: (message, details) => emitLog('info', message, pluginId, details),
      warn: (message, details) => emitLog('warn', message, pluginId, details),
      error: (message, details) => emitLog('error', message, pluginId, details),
    },

    onDispose(cleanup) {
      plugin.disposers.push(cleanup);
    },
  };

  return ctx;
}

// --- Plugin Loading & Unloading ---------------------------------------------

interface LoadPluginSpec {
  id: string;
  name: string;
  version: string;
  rootDir: string;
  entryPath: string;
  config?: Record<string, unknown>;
}

async function loadPlugin(spec: LoadPluginSpec): Promise<void> {
  if (loadedPlugins.has(spec.id)) {
    await unloadPlugin(spec.id);
  }
  const moduleUrl = pathToFileURL(path.resolve(spec.entryPath)).href;
  const imported = (await import(moduleUrl)) as Partial<PluginModule>;
  if (typeof imported.activate !== 'function') {
    throw new PluginError(
      'INVALID_PLUGIN_ENTRY',
      `Plugin "${spec.id}" (${spec.entryPath}) does not export activate(ctx).`,
    );
  }

  const record: LoadedPlugin = {
    id: spec.id,
    version: spec.version,
    rootDir: spec.rootDir,
    entryPath: spec.entryPath,
    module: imported as PluginModule,
    disposers: [],
    ownedRegistrations: [],
  };
  loadedPlugins.set(spec.id, record);

  const ctx = createPluginContext(record);
  try {
    await pluginAls.run({ pluginId: spec.id }, () => record.module.activate(ctx));
  } catch (err) {
    await unloadPlugin(spec.id);
    throw err;
  }
}

function finishHostProcessesForSession(sessionId: string): void {
  for (const [procId, state] of activeHostProcesses) {
    if (state.sessionId === sessionId) {
      activeHostProcesses.delete(procId);
      if (!state.exited) {
        state.exited = true;
        state.stdout.end();
        state.stderr.end();
        state.resolveExit(-1);
      }
    }
  }
}

function finishHostProcessesForPlugin(pluginId: string): void {
  for (const [procId, state] of activeHostProcesses) {
    if (state.pluginId === pluginId) {
      activeHostProcesses.delete(procId);
      if (!state.exited) {
        state.exited = true;
        state.stdout.end();
        state.stderr.end();
        state.resolveExit(-1);
      }
    }
  }
}

function parseHostPlatform(raw: unknown): HostPlatformInfo {
  const fallbackOs: HostOs =
    process.platform === 'darwin'
      ? 'macos'
      : process.platform === 'win32'
        ? 'windows'
        : 'linux';
  if (raw && typeof raw === 'object') {
    const obj = raw as Record<string, unknown>;
    const osRaw = typeof obj.os === 'string' ? obj.os : fallbackOs;
    const os: HostOs =
      osRaw === 'macos' || osRaw === 'linux' || osRaw === 'windows'
        ? osRaw
        : fallbackOs;
    return Object.freeze({
      os,
      isRemote: obj.isRemote === true,
      ...(typeof obj.hostId === 'string' && obj.hostId.length > 0
        ? { hostId: obj.hostId }
        : {}),
      ...(typeof obj.homeDir === 'string' && obj.homeDir.length > 0
        ? { homeDir: obj.homeDir }
        : {}),
    });
  }
  const homeDir = process.env.HOME ?? process.env.USERPROFILE;
  return Object.freeze({
    os: fallbackOs,
    isRemote: false,
    ...(homeDir ? { homeDir } : {}),
  });
}

function createKernelHostEnv(
  pluginId: string,
  sessionId: string,
  platform: HostPlatformInfo,
): KernelHostEnv {
  return {
    platform,

    async which(executable: string): Promise<string | null> {
      const res = await sendHostCall(pluginId, 'env.which', {
        sessionId,
        executable,
      });
      return typeof res === 'string' && res.length > 0 ? res : null;
    },

    async spawn(
      executable: string,
      args: string[],
      opts?: HostSpawnOptions,
    ): Promise<HostProcess> {
      const procId = nextLocalId('proc');
      const stdout = new AsyncPushQueue<string>();
      const stderr = new AsyncPushQueue<string>();
      let resolveExit!: (code: number) => void;
      const exitCode = new Promise<number>((resolve) => {
        resolveExit = resolve;
      });

      const state: ActiveHostProcessState = {
        procId,
        sessionId,
        pluginId,
        stdout,
        stderr,
        resolveExit,
        exited: false,
      };
      activeHostProcesses.set(procId, state);

      let raw: unknown;
      try {
        raw = await sendHostCall(pluginId, 'env.spawn', {
          sessionId,
          procId,
          executable,
          args: Array.isArray(args) ? args.map(String) : [],
          ...(opts?.cwd !== undefined ? { cwd: opts.cwd } : {}),
          ...(opts?.env !== undefined ? { env: opts.env } : {}),
          ...(opts?.tempFiles !== undefined ? { tempFiles: opts.tempFiles } : {}),
        });
      } catch (err) {
        activeHostProcesses.delete(procId);
        if (!state.exited) {
          state.exited = true;
          stdout.end();
          stderr.end();
          resolveExit(-1);
        }
        throw err;
      }

      const info =
        raw && typeof raw === 'object' ? (raw as Record<string, unknown>) : {};
      const pid = typeof info.pid === 'number' ? info.pid : undefined;
      const rawPaths =
        info.tempFilePaths && typeof info.tempFilePaths === 'object'
          ? (info.tempFilePaths as Record<string, unknown>)
          : {};
      const tempFilePaths: Record<string, string> = {};
      for (const [k, v] of Object.entries(rawPaths)) {
        if (typeof v === 'string') {
          tempFilePaths[k] = v;
        }
      }
      const frozenPaths = Object.freeze(tempFilePaths);

      return {
        pid,
        tempFilePaths: frozenPaths,
        stdout,
        stderr,
        exitCode,
        async write(data: string): Promise<void> {
          await sendHostCall(pluginId, 'env.process.write', {
            sessionId,
            procId,
            data,
          });
        },
        async closeStdin(): Promise<void> {
          await sendHostCall(pluginId, 'env.process.closeStdin', {
            sessionId,
            procId,
          });
        },
        async kill(signal?: string): Promise<void> {
          await sendHostCall(pluginId, 'env.process.kill', {
            sessionId,
            procId,
            ...(signal !== undefined ? { signal } : {}),
          });
        },
      };
    },

    fs: {
      async readText(targetPath: string): Promise<string> {
        const res = await sendHostCall(pluginId, 'env.fs.readText', {
          sessionId,
          path: targetPath,
        });
        return typeof res === 'string' ? res : String(res ?? '');
      },
      async writeText(targetPath: string, content: string): Promise<void> {
        await sendHostCall(pluginId, 'env.fs.writeText', {
          sessionId,
          path: targetPath,
          content,
        });
      },
      async exists(targetPath: string): Promise<boolean> {
        const res = await sendHostCall(pluginId, 'env.fs.exists', {
          sessionId,
          path: targetPath,
        });
        return res === true;
      },
      async listDir(targetPath: string): Promise<HostDirEntry[]> {
        const res = await sendHostCall(pluginId, 'env.fs.listDir', {
          sessionId,
          path: targetPath,
        });
        return Array.isArray(res) ? (res as HostDirEntry[]) : [];
      },
      async stat(targetPath: string): Promise<HostFileStat> {
        const res = await sendHostCall(pluginId, 'env.fs.stat', {
          sessionId,
          path: targetPath,
        });
        return (
          res && typeof res === 'object'
            ? (res as HostFileStat)
            : { exists: false }
        );
      },
      async mkdir(
        targetPath: string,
        opts?: { recursive?: boolean },
      ): Promise<void> {
        await sendHostCall(pluginId, 'env.fs.mkdir', {
          sessionId,
          path: targetPath,
          recursive: opts?.recursive === true,
        });
      },
      async remove(
        targetPath: string,
        opts?: { recursive?: boolean },
      ): Promise<void> {
        await sendHostCall(pluginId, 'env.fs.remove', {
          sessionId,
          path: targetPath,
          recursive: opts?.recursive === true,
        });
      },
    },
  };
}

async function unloadPlugin(pluginId: string): Promise<void> {
  const plugin = loadedPlugins.get(pluginId);
  if (!plugin) return;
  loadedPlugins.delete(pluginId);

  // Abort active streams owned by this plugin.
  for (const [streamId, stream] of activeOutboundStreams) {
    if (stream.pluginId === pluginId) {
      stream.controller.abort('Plugin unloaded');
      stream.gate.close(new PluginError('CANCELLED', 'Plugin unloaded'));
      activeOutboundStreams.delete(streamId);
    }
  }

  // Dispose kernel sessions owned by this plugin.
  for (const [sessionId, entry] of kernelSessions) {
    if (entry.pluginId === pluginId) {
      kernelSessions.delete(sessionId);
      for (const ctrl of entry.activeTurns.values()) {
        ctrl.abort('Plugin unloaded');
      }
      entry.activeTurns.clear();
      try {
        await pluginAls.run({ pluginId }, () => entry.session.dispose?.());
      } catch (err) {
        emitLog('warn', `Error disposing session ${sessionId}: ${err}`, pluginId);
      } finally {
        finishHostProcessesForSession(sessionId);
      }
    }
  }
  finishHostProcessesForPlugin(pluginId);

  // Run registered onDispose hooks in reverse order.
  for (const cleanup of plugin.disposers.reverse()) {
    try {
      await pluginAls.run({ pluginId }, () => cleanup());
    } catch (err) {
      emitLog('warn', `Error in onDispose hook: ${err}`, pluginId);
    }
  }

  // Run optional module deactivate().
  if (typeof plugin.module.deactivate === 'function') {
    try {
      await pluginAls.run({ pluginId }, () => plugin.module.deactivate?.());
    } catch (err) {
      emitLog('warn', `Error in deactivate(): ${err}`, pluginId);
    }
  }

  // Auto-unregister every model provider, interceptor, and kernel owned by ctx.
  for (const unregister of plugin.ownedRegistrations) {
    try {
      unregister();
    } catch {
      // Best effort.
    }
  }
}

// --- Streaming Pump (Credit Backpressure + AbortSignal) ---------------------

async function pumpAsyncIterable<T>(options: {
  streamId: string;
  callId: string;
  pluginId: string;
  initialCredit: number;
  controller: AbortController;
  produce: () => AsyncIterable<T> | Promise<AsyncIterable<T>>;
}): Promise<void> {
  const { streamId, callId, pluginId, initialCredit, controller, produce } =
    options;
  const gate = new OutboundCreditGate(initialCredit);
  const detachAbort = trackAbortController(streamId, callId, controller);
  activeOutboundStreams.set(streamId, {
    id: streamId,
    callId,
    pluginId,
    gate,
    controller,
  });

  let iterator: AsyncIterator<T> | undefined;
  const abortPromise = new Promise<never>((_, reject) => {
    const onAbort = () =>
      reject(
        new PluginError('CANCELLED', String(controller.signal.reason ?? 'Cancelled')),
      );
    if (controller.signal.aborted) {
      onAbort();
    } else {
      controller.signal.addEventListener('abort', onAbort, { once: true });
    }
  });
  // Suppress unhandled rejection if stream completes normally before abort.
  abortPromise.catch(() => {});

  try {
    const iterable = await Promise.race([
      Promise.resolve().then(() =>
        pluginAls.run({ pluginId, callId, signal: controller.signal }, produce),
      ),
      abortPromise,
    ]);
    iterator = iterable[Symbol.asyncIterator]();
    let seq = 0;

    while (true) {
      // Wait for credit BEFORE pulling the next item from the plugin generator.
      await gate.acquire(controller.signal);

      const step = await Promise.race([
        pluginAls.run({ pluginId, callId, signal: controller.signal }, () =>
          iterator!.next(),
        ),
        abortPromise,
      ]);

      if (step.done) break;
      if (controller.signal.aborted) {
        throw new PluginError(
          'CANCELLED',
          String(controller.signal.reason ?? 'Cancelled'),
        );
      }

      writeFrame({
        type: 'stream_chunk',
        id: streamId,
        seq: seq++,
        data: step.value,
      });
    }

    writeFrame({ type: 'stream_end', id: streamId });
  } catch (err) {
    if (iterator && typeof iterator.return === 'function') {
      const RETURN_TIMEOUT_MS = 250;
      const returnPromise = Promise.resolve()
        .then(() =>
          pluginAls.run({ pluginId, callId, signal: controller.signal }, () =>
            iterator!.return?.(),
          ),
        )
        .catch(() => {});
      let returnTimer: ReturnType<typeof setTimeout> | undefined;
      await Promise.race([
        returnPromise,
        new Promise<void>((resolve) => {
          returnTimer = setTimeout(resolve, RETURN_TIMEOUT_MS);
        }),
      ]);
      if (returnTimer !== undefined) clearTimeout(returnTimer);
    }
    writeSafeErrorFrame({ type: 'stream_end', id: streamId }, err);
  } finally {
    gate.close();
    activeOutboundStreams.delete(streamId);
    detachAbort();
  }
}

// --- RPC & Stream Handlers --------------------------------------------------

async function handleRpc(msg: Record<string, unknown>): Promise<void> {
  const id = String(msg.id ?? '');
  const method = String(msg.method ?? '');
  const params =
    msg.params && typeof msg.params === 'object'
      ? (msg.params as Record<string, unknown>)
      : {};
  const callId = typeof msg.callId === 'string' ? msg.callId : id;
  const controller = new AbortController();
  const detach = trackAbortController(id, callId, controller);

  try {
    const result = await dispatchRpc(method, params, callId, controller.signal);
    writeFrame({ type: 'rpc_result', id, result: result ?? null });
  } catch (err) {
    writeSafeErrorFrame({ type: 'rpc_result', id }, err);
  } finally {
    detach();
  }
}

async function dispatchRpc(
  method: string,
  params: Record<string, unknown>,
  callId: string,
  signal: AbortSignal,
): Promise<unknown> {
  switch (method) {
    case 'models.listModels': {
      const providerId = String(params.providerId ?? '');
      const entry = modelProviders.get(providerId);
      if (!entry) {
        throw new PluginError(
          'PROVIDER_NOT_FOUND',
          `Model provider "${providerId}" is not registered.`,
        );
      }
      if (typeof entry.spec.listModels !== 'function') {
        return [];
      }
      return pluginAls.run({ pluginId: entry.pluginId, callId }, () =>
        entry.spec.listModels!(
          {
            accountId:
              typeof params.accountId === 'string' ? params.accountId : undefined,
            apiKey: typeof params.apiKey === 'string' ? params.apiKey : undefined,
            baseUrl:
              typeof params.baseUrl === 'string' ? params.baseUrl : undefined,
          },
          { signal },
        ),
      );
    }

    case 'models.authLogin': {
      const providerId = String(params.providerId ?? '');
      const entry = modelProviders.get(providerId);
      if (!entry || !entry.spec.auth) {
        throw new PluginError(
          'AUTH_NOT_SUPPORTED',
          `Model provider "${providerId}" does not support auth.login.`,
        );
      }
      const loginParams =
        params.params && typeof params.params === 'object'
          ? (params.params as Record<string, unknown>)
          : {};
      return pluginAls.run({ pluginId: entry.pluginId, callId }, () =>
        entry.spec.auth!.login(loginParams, { signal }),
      );
    }

    case 'models.authRefresh': {
      const providerId = String(params.providerId ?? '');
      const entry = modelProviders.get(providerId);
      if (!entry || !entry.spec.auth?.refresh) {
        throw new PluginError(
          'AUTH_NOT_SUPPORTED',
          `Model provider "${providerId}" does not support auth.refresh.`,
        );
      }
      return pluginAls.run({ pluginId: entry.pluginId, callId }, () =>
        entry.spec.auth!.refresh!(
          {
            accountId: String(params.accountId ?? ''),
            refreshToken:
              typeof params.refreshToken === 'string'
                ? params.refreshToken
                : undefined,
            params:
              params.params && typeof params.params === 'object'
                ? (params.params as Record<string, unknown>)
                : undefined,
          },
          { signal },
        ),
      );
    }

    case 'models.getQuota': {
      const providerId = String(params.providerId ?? '');
      const entry = modelProviders.get(providerId);
      if (!entry) {
        throw new PluginError(
          'PROVIDER_NOT_FOUND',
          `Model provider "${providerId}" is not registered.`,
        );
      }
      if (typeof entry.spec.getQuota !== 'function') {
        return null;
      }
      return pluginAls.run({ pluginId: entry.pluginId, callId }, () =>
        entry.spec.getQuota!(
          {
            accountId:
              typeof params.accountId === 'string' ? params.accountId : undefined,
            apiKey: typeof params.apiKey === 'string' ? params.apiKey : undefined,
          },
          { signal },
        ),
      );
    }

    case 'kernels.createSession': {
      const kernelId = String(params.kernelId ?? '');
      const entry = kernels.get(kernelId);
      if (!entry) {
        throw new PluginError(
          'KERNEL_NOT_FOUND',
          `Kernel "${kernelId}" is not registered.`,
        );
      }
      const sessionId =
        typeof params.sessionId === 'string' && params.sessionId.length > 0
          ? params.sessionId
          : nextLocalId(`ksess_${kernelId}`);
      const activeTurns = new Map<string, AbortController>();
      const platform = parseHostPlatform(params.platform);
      const hostEnv = createKernelHostEnv(entry.pluginId, sessionId, platform);

      const sessionBridge = {
        id: sessionId,
        ask: async (req: AskRequest): Promise<AskResponse> => {
          const requestId = nextLocalId('ask');
          const activeTurnSignal =
            pluginAls.getStore()?.signal ??
            Array.from(activeTurns.values()).at(-1)?.signal;
          const result = await sendHostCall(
            entry.pluginId,
            'session.ask',
            {
              ...req,
              sessionId,
              requestId,
              kind: req.kind ?? 'approval',
            },
            activeTurnSignal,
          );
          return result as AskResponse;
        },
      };

      let session: KernelSession;
      try {
        session = await pluginAls.run(
          { pluginId: entry.pluginId, callId },
          () =>
            entry.spec.createSession({
              cwd: typeof params.cwd === 'string' ? params.cwd : undefined,
              handoff:
                typeof params.handoff === 'string' ? params.handoff : undefined,
              proxyUrl:
                typeof params.proxyUrl === 'string'
                  ? params.proxyUrl
                  : undefined,
              proxyToken:
                typeof params.proxyToken === 'string'
                  ? params.proxyToken
                  : undefined,
              settings:
                params.settings && typeof params.settings === 'object'
                  ? (params.settings as Record<string, unknown>)
                  : {},
              workspaceFolders: Array.isArray(params.workspaceFolders)
                ? params.workspaceFolders.map(String)
                : [],
              resumeSessionId:
                typeof params.resumeSessionId === 'string'
                  ? params.resumeSessionId
                  : undefined,
              session: sessionBridge,
              host: hostEnv,
            }),
        );
      } catch (err) {
        finishHostProcessesForSession(sessionId);
        throw err;
      }

      kernelSessions.set(sessionId, {
        sessionId,
        kernelId,
        pluginId: entry.pluginId,
        session,
        activeTurns,
      });

      return {
        sessionId,
        kernelId,
        pluginId: entry.pluginId,
        ...(typeof session.externalSessionId === 'string' &&
        session.externalSessionId.length > 0
          ? { externalSessionId: session.externalSessionId }
          : {}),
        ...(session.metadata && typeof session.metadata === 'object'
          ? { metadata: session.metadata }
          : {}),
      };
    }

    case 'kernels.updateSettings': {
      const sessionId = String(params.sessionId ?? '');
      const active = kernelSessions.get(sessionId);
      if (!active) {
        throw new PluginError(
          'SESSION_NOT_FOUND',
          `Kernel session "${sessionId}" does not exist.`,
        );
      }
      const settings =
        params.settings && typeof params.settings === 'object'
          ? (params.settings as Record<string, unknown>)
          : {};
      await pluginAls.run({ pluginId: active.pluginId, callId }, () =>
        active.session.updateSettings?.(settings),
      );
      return { ok: true };
    }

    case 'kernels.cancelTurn': {
      const sessionId = String(params.sessionId ?? '');
      const turnId = String(params.turnId ?? '');
      const reason =
        typeof params.reason === 'string' ? params.reason : 'Turn cancelled';
      const active = kernelSessions.get(sessionId);
      if (!active) return { cancelled: false };
      const ctrl = active.activeTurns.get(turnId);
      if (ctrl) {
        ctrl.abort(reason);
        return { cancelled: true };
      }
      return { cancelled: false };
    }

    case 'kernels.disposeSession': {
      const sessionId = String(params.sessionId ?? '');
      const active = kernelSessions.get(sessionId);
      if (!active) return { disposed: false };
      kernelSessions.delete(sessionId);
      for (const ctrl of active.activeTurns.values()) {
        ctrl.abort('Session disposed');
      }
      active.activeTurns.clear();
      try {
        await pluginAls.run({ pluginId: active.pluginId, callId }, () =>
          active.session.dispose?.(),
        );
      } finally {
        finishHostProcessesForSession(sessionId);
      }
      return { disposed: true };
    }

    default:
      throw new PluginError('UNKNOWN_METHOD', `Unknown RPC method "${method}".`);
  }
}

function handleStreamOpen(msg: Record<string, unknown>): void {
  const streamId = String(msg.id ?? '');
  const method = String(msg.method ?? '');
  const params =
    msg.params && typeof msg.params === 'object'
      ? (msg.params as Record<string, unknown>)
      : {};
  const initialCredit =
    typeof msg.initialCredit === 'number' && msg.initialCredit > 0
      ? msg.initialCredit
      : 32;
  const callId = typeof msg.callId === 'string' ? msg.callId : streamId;

  if (method === 'models.messages') {
    const request =
      params.request && typeof params.request === 'object'
        ? (params.request as ModelRequest)
        : ({} as ModelRequest);
    const entry = modelProviders.get(request.providerId);
    if (!entry) {
      writeFrame({
        type: 'stream_end',
        id: streamId,
        error: {
          code: 'PROVIDER_NOT_FOUND',
          message: `Model provider "${request.providerId}" is not registered.`,
        },
      });
      return;
    }
    const controller = new AbortController();
    void pumpAsyncIterable<AnthropicSseEvent>({
      streamId,
      callId,
      pluginId: entry.pluginId,
      initialCredit,
      controller,
      produce: () => entry.spec.messages(request, { signal: controller.signal }),
    });
    return;
  }

  if (method === 'kernels.sendTurn') {
    const sessionId = String(params.sessionId ?? '');
    const turn =
      params.turn && typeof params.turn === 'object'
        ? (params.turn as KernelTurn)
        : ({ id: nextLocalId('turn'), text: '' } as KernelTurn);
    const active = kernelSessions.get(sessionId);
    if (!active) {
      writeFrame({
        type: 'stream_end',
        id: streamId,
        error: {
          code: 'SESSION_NOT_FOUND',
          message: `Kernel session "${sessionId}" does not exist.`,
        },
      });
      return;
    }
    const controller = new AbortController();
    active.activeTurns.set(turn.id, controller);
    void pumpAsyncIterable<KernelEvent>({
      streamId,
      callId,
      pluginId: active.pluginId,
      initialCredit,
      controller,
      produce: () => active.session.send(turn, controller.signal),
    }).finally(() => {
      if (active.activeTurns.get(turn.id) === controller) {
        active.activeTurns.delete(turn.id);
      }
    });
    return;
  }

  writeFrame({
    type: 'stream_end',
    id: streamId,
    error: {
      code: 'UNKNOWN_STREAM_METHOD',
      message: `Unknown stream_open method "${method}".`,
    },
  });
}

function handleIntercept(msg: Record<string, unknown>): void {
  const streamId = String(msg.id ?? '');
  const callId = String(msg.callId ?? streamId);
  const interceptorId = String(msg.interceptorId ?? '');
  const initialCredit =
    typeof msg.initialCredit === 'number' && msg.initialCredit > 0
      ? msg.initialCredit
      : 32;
  const originalRequest =
    msg.request && typeof msg.request === 'object'
      ? (msg.request as ModelRequest)
      : ({} as ModelRequest);

  const entry = modelInterceptors.get(interceptorId);
  if (!entry) {
    writeFrame({
      type: 'stream_end',
      id: streamId,
      error: {
        code: 'INTERCEPTOR_NOT_FOUND',
        message: `Model interceptor "${interceptorId}" is not registered.`,
      },
    });
    return;
  }

  const controller = new AbortController();
  const openedForwards: InboundForwardStream[] = [];
  const next: ModelNextFn = async (modifiedReq?: ModelRequest) => {
    if (controller.signal.aborted) {
      throw new PluginError(
        'CANCELLED',
        String(controller.signal.reason ?? 'Cancelled'),
      );
    }
    const fwdId = nextLocalId('fwd');
    const fwdStream = new InboundForwardStream(
      fwdId,
      callId,
      initialCredit,
      controller.signal,
      () => inboundForwardStreams.delete(fwdId),
    );
    openedForwards.push(fwdStream);
    inboundForwardStreams.set(fwdId, fwdStream);
    try {
      writeFrame({
        type: 'forward',
        id: fwdId,
        parentId: streamId,
        callId,
        request: modifiedReq ?? originalRequest,
        initialCredit,
      });
    } catch (err) {
      inboundForwardStreams.delete(fwdId);
      const idx = openedForwards.indexOf(fwdStream);
      if (idx >= 0) openedForwards.splice(idx, 1);
      throw err;
    }
    return fwdStream;
  };

  void pumpAsyncIterable<AnthropicSseEvent>({
    streamId,
    callId,
    pluginId: entry.pluginId,
    initialCredit,
    controller,
    produce: () =>
      entry.handler(originalRequest, next, { signal: controller.signal }),
  }).finally(() => {
    for (const fwd of openedForwards) {
      fwd.cancelIfOpen();
    }
  });
}

function handleCancel(msg: Record<string, unknown>): void {
  const id = typeof msg.id === 'string' && msg.id.length > 0 ? msg.id : undefined;
  const callId =
    typeof msg.callId === 'string' && msg.callId.length > 0
      ? msg.callId
      : undefined;
  const reason = typeof msg.reason === 'string' ? msg.reason : 'Cancelled';

  if (id) {
    const ctrl = abortControllersById.get(id);
    if (ctrl && !ctrl.signal.aborted) {
      ctrl.abort(reason);
    }
    const stream = activeOutboundStreams.get(id);
    if (stream) {
      stream.gate.close(new PluginError('CANCELLED', reason));
    }
  }

  // Only broadcast across a callId group when explicitly cancelling the whole
  // call (no specific stream/rpc id, or id === callId). Targeted per-stream
  // cancels flow strictly downward through parent->child teardown so an
  // interceptor breaking early from one `next()` never aborts itself.
  if (callId && (!id || id === callId)) {
    const bucket = abortControllersByCallId.get(callId);
    if (bucket) {
      for (const ctrl of Array.from(bucket)) {
        if (!ctrl.signal.aborted) {
          ctrl.abort(reason);
        }
      }
    }
  }
}

// --- Top-Level Frame Router -------------------------------------------------

async function handleMessage(msg: Record<string, unknown>): Promise<void> {
  const type = msg.type;
  switch (type) {
    case 'hello':
      writeFrame({
        type: 'hello',
        role: 'bun',
        bunVersion: typeof Bun !== 'undefined' ? Bun.version : process.version,
      });
      return;

    case 'load_plugins': {
      const id = String(msg.id ?? '');
      const plugins = Array.isArray(msg.plugins)
        ? (msg.plugins as LoadPluginSpec[])
        : [];
      try {
        const loaded: string[] = [];
        for (const spec of plugins) {
          await loadPlugin(spec);
          loaded.push(spec.id);
        }
        writeFrame({ type: 'rpc_result', id, result: { loaded } });
      } catch (err) {
        writeSafeErrorFrame({ type: 'rpc_result', id }, err);
      }
      return;
    }

    case 'unload_plugin': {
      const id = String(msg.id ?? '');
      const pluginId = String(msg.pluginId ?? '');
      try {
        await unloadPlugin(pluginId);
        writeFrame({ type: 'rpc_result', id, result: { unloaded: pluginId } });
      } catch (err) {
        writeSafeErrorFrame({ type: 'rpc_result', id }, err);
      }
      return;
    }

    case 'shutdown': {
      const id = String(msg.id ?? '');
      await shutdownAll();
      if (id) {
        writeFrame({ type: 'rpc_result', id, result: { ok: true } });
      }
      process.exit(0);
    }

    case 'rpc':
      void handleRpc(msg);
      return;

    case 'stream_open':
      handleStreamOpen(msg);
      return;

    case 'intercept':
      handleIntercept(msg);
      return;

    case 'stream_credit': {
      const id = String(msg.id ?? '');
      const credits = typeof msg.credits === 'number' ? msg.credits : 0;
      activeOutboundStreams.get(id)?.gate.grant(credits);
      return;
    }

    case 'stream_chunk': {
      const id = String(msg.id ?? '');
      inboundForwardStreams.get(id)?.push(msg.data);
      return;
    }

    case 'stream_end': {
      const id = String(msg.id ?? '');
      const fwd = inboundForwardStreams.get(id);
      if (fwd) {
        if (msg.error) {
          fwd.fail(deserializeError(msg.error));
        } else {
          fwd.end();
        }
      }
      return;
    }

    case 'host_result': {
      const id = String(msg.id ?? '');
      const pending = pendingHostCalls.get(id);
      if (!pending) return;
      pendingHostCalls.delete(id);
      if (msg.error) {
        pending.reject(deserializeError(msg.error));
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    case 'process_event': {
      const procId = String(msg.procId ?? '');
      const state = activeHostProcesses.get(procId);
      if (!state) return;
      const event = String(msg.event ?? '');
      if (event === 'stdout') {
        if (typeof msg.data === 'string' && msg.data.length > 0) {
          state.stdout.push(msg.data);
        }
      } else if (event === 'stderr') {
        if (typeof msg.data === 'string' && msg.data.length > 0) {
          state.stderr.push(msg.data);
        }
      } else if (event === 'exit') {
        if (!state.exited) {
          state.exited = true;
          activeHostProcesses.delete(procId);
          state.stdout.end();
          state.stderr.end();
          state.resolveExit(typeof msg.exitCode === 'number' ? msg.exitCode : -1);
        }
      }
      return;
    }

    case 'cancel':
      handleCancel(msg);
      return;

    default:
      emitLog('warn', `Ignored unknown frame type "${String(type)}"`);
  }
}

let shuttingDown = false;
async function shutdownAll(): Promise<void> {
  if (shuttingDown) return;
  shuttingDown = true;
  const ids = Array.from(loadedPlugins.keys());
  for (const pluginId of ids) {
    await unloadPlugin(pluginId);
  }
}

// --- Stdin NDJSON Loop ------------------------------------------------------

let lineBuffer = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk: string) => {
  lineBuffer += chunk;
  while (true) {
    const nl = lineBuffer.indexOf('\n');
    if (nl < 0) break;
    const line = lineBuffer.slice(0, nl).trim();
    lineBuffer = lineBuffer.slice(nl + 1);
    if (!line) continue;
    try {
      const parsed = JSON.parse(line) as Record<string, unknown>;
      void handleMessage(parsed).catch((err) => {
        emitLog('error', `Unhandled protocol dispatch error: ${err}`);
      });
    } catch (err) {
      emitLog('error', `Malformed NDJSON input frame: ${err}`);
    }
  }
});

process.stdin.on('end', () => {
  void shutdownAll().finally(() => process.exit(0));
});

process.on('SIGTERM', () => {
  void shutdownAll().finally(() => process.exit(0));
});
