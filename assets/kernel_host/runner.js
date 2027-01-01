// @bun
// host/src/runner.ts
import { existsSync } from "fs";
import { dirname, isAbsolute, join, resolve } from "path";
import process2 from "process";
import { fileURLToPath, pathToFileURL } from "url";

// sdk/src/process.ts
import { dlopen, FFIType } from "bun:ffi";
var WIN32_TASKKILL_TIMEOUT_MS = 4000;
var DEFAULT_GRACE_MS = 1500;
var FORCE_EXIT_WAIT_MS = 500;
var TRACKED_PROCESSES_KEY = Symbol.for("baocode.kernel.trackedProcesses");
var trackedProcesses = (() => {
  const g = globalThis;
  const existing = g[TRACKED_PROCESSES_KEY];
  if (existing instanceof Map) {
    return existing;
  }
  const map = new Map;
  g[TRACKED_PROCESSES_KEY] = map;
  return map;
})();
var posixPgrpAttempted = false;
var posixPgrpLib = null;
var cachedOwnPgid = null;
function loadPosixPgrpLib() {
  if (process.platform === "win32")
    return null;
  if (posixPgrpAttempted)
    return posixPgrpLib;
  posixPgrpAttempted = true;
  const candidates = process.platform === "darwin" ? ["libSystem.B.dylib"] : ["libc.so.6", "libc.musl-x86_64.so.1", "libc.musl-aarch64.so.1", null];
  for (const name of candidates) {
    try {
      const lib = dlopen(name, {
        setpgid: { args: [FFIType.i32, FFIType.i32], returns: FFIType.i32 },
        getpgrp: { args: [], returns: FFIType.i32 }
      });
      posixPgrpLib = {
        setpgid: (p, g) => lib.symbols.setpgid(p, g),
        getpgrp: () => lib.symbols.getpgrp()
      };
      return posixPgrpLib;
    } catch {}
  }
  return null;
}
function getOwnProcessGroupId() {
  if (process.platform === "win32")
    return null;
  const lib = loadPosixPgrpLib();
  if (!lib)
    return cachedOwnPgid;
  try {
    const pgid = lib.getpgrp();
    if (pgid > 1) {
      cachedOwnPgid = pgid;
      return pgid;
    }
  } catch {}
  return cachedOwnPgid;
}
function enterOwnProcessGroup() {
  if (process.platform === "win32")
    return null;
  const lib = loadPosixPgrpLib();
  if (!lib)
    return null;
  try {
    const before = lib.getpgrp();
    if (before === process.pid) {
      cachedOwnPgid = before;
      return before;
    }
    const rc = lib.setpgid(0, 0);
    const after = lib.getpgrp();
    if (rc === 0 || after === process.pid) {
      cachedOwnPgid = after > 1 ? after : process.pid;
      return cachedOwnPgid;
    }
    if (before > 1)
      cachedOwnPgid = before;
  } catch {}
  return null;
}
function isSafeExternalPgid(pgid, ownPgid = getOwnProcessGroupId()) {
  if (process.platform === "win32")
    return false;
  if (!Number.isInteger(pgid) || pgid <= 1)
    return false;
  if (pgid === process.pid)
    return false;
  if (process.ppid > 1 && pgid === process.ppid)
    return false;
  if (ownPgid === null || !Number.isInteger(ownPgid) || ownPgid <= 1 || pgid === ownPgid) {
    return false;
  }
  return true;
}
function isSinglePidAlive(pid) {
  if (process.platform === "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    const code = err?.code;
    return code === "EPERM";
  }
}
function hasSubprocessExited(proc) {
  return proc.exitCode !== null || proc.signalCode !== null;
}
function killProcessGroupSafe(pgid, signal = "SIGTERM") {
  if (!isSafeExternalPgid(pgid))
    return false;
  try {
    process.kill(-pgid, signal);
    return true;
  } catch {
    return false;
  }
}
function isProcessGroupAlive(pgid) {
  if (!isSafeExternalPgid(pgid))
    return false;
  try {
    process.kill(-pgid, 0);
    return true;
  } catch (err) {
    const code = err?.code;
    return code === "EPERM";
  }
}
async function settledWithin(promise, ms) {
  if (ms <= 0)
    return false;
  let timer;
  try {
    return await Promise.race([
      promise.then(() => true, () => true),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve(false), ms);
        timer.unref?.();
      })
    ]);
  } finally {
    if (timer !== undefined)
      clearTimeout(timer);
  }
}
async function killWindowsProcessTree(pid, timeoutMs = WIN32_TASKKILL_TIMEOUT_MS) {
  if (process.platform !== "win32" || !Number.isInteger(pid) || pid <= 1) {
    return false;
  }
  try {
    const killer = Bun.spawn(["taskkill", "/pid", String(pid), "/T", "/F"], {
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
      windowsHide: true
    });
    const settled = await settledWithin(killer.exited, timeoutMs);
    if (!settled) {
      try {
        killer.kill();
      } catch {}
      return false;
    }
    return await killer.exited.catch(() => -1) === 0;
  } catch {
    return false;
  }
}
function listPosixDescendantsSync(rootPid) {
  if (process.platform === "win32" || !Number.isInteger(rootPid) || rootPid <= 1) {
    return [];
  }
  try {
    const res = Bun.spawnSync(["ps", "-eo", "pid=,ppid="], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "ignore"
    });
    if (res.exitCode !== 0)
      return [];
    const text = new TextDecoder().decode(res.stdout);
    const childrenByParent = new Map;
    for (const rawLine of text.split(`
`)) {
      const line = rawLine.trim();
      if (!line)
        continue;
      const parts = line.split(/\s+/);
      if (parts.length < 2)
        continue;
      const child = Number.parseInt(parts[0], 10);
      const parent = Number.parseInt(parts[1], 10);
      if (!Number.isInteger(child) || !Number.isInteger(parent) || child <= 1 || child === process.pid) {
        continue;
      }
      const list = childrenByParent.get(parent);
      if (list)
        list.push(child);
      else
        childrenByParent.set(parent, [child]);
    }
    const out = [];
    const visited = new Set([rootPid]);
    const queue = [rootPid];
    for (let head = 0;head < queue.length; head++) {
      const cur = queue[head];
      const children = childrenByParent.get(cur);
      if (!children)
        continue;
      for (const child of children) {
        if (!visited.has(child)) {
          visited.add(child);
          out.push(child);
          queue.push(child);
        }
      }
    }
    return out;
  } catch {
    return [];
  }
}
async function terminateProcessTree(proc, opts) {
  const pid = proc.pid;
  const candidate = trackedProcesses.get(pid);
  const record = candidate?.proc === proc ? candidate : undefined;
  const graceMs = opts?.graceMs ?? DEFAULT_GRACE_MS;
  const force = opts?.force === true;
  const detached = opts?.detached ?? record?.detached ?? process.platform !== "win32";
  const alreadyExited = hasSubprocessExited(proc) || record?.exited === true;
  if (alreadyExited && !record) {
    return true;
  }
  if (alreadyExited && record) {
    if (process.platform === "win32") {
      trackedProcesses.delete(pid);
      return true;
    }
    if (detached && isSafeExternalPgid(pid) && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, force ? "SIGKILL" : "SIGTERM");
      if (!force) {
        const deadline = Date.now() + Math.min(graceMs, 400);
        while (Date.now() < deadline && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
          await Bun.sleep(25);
        }
        if (!isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
          killProcessGroupSafe(pid, "SIGKILL");
        }
      }
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return true;
  }
  const closeStdinQuietly = () => {
    if (opts?.closeStdin) {
      try {
        Promise.resolve(opts.closeStdin()).catch(() => {});
      } catch {}
      return;
    }
    const stdin = proc.stdin;
    if (stdin && typeof stdin !== "number" && typeof stdin.end === "function") {
      try {
        Promise.resolve(stdin.end()).catch(() => {});
      } catch {}
    }
  };
  if (process.platform === "win32") {
    const killed = await killWindowsProcessTree(pid);
    closeStdinQuietly();
    let dead = killed && await settledWithin(proc.exited, graceMs);
    if (!dead && !hasSubprocessExited(proc)) {
      try {
        proc.kill();
      } catch {}
      dead = await settledWithin(proc.exited, graceMs);
    }
    if (trackedProcesses.get(pid) === record) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }
  closeStdinQuietly();
  const useGroupKill = detached && isSafeExternalPgid(pid);
  const initialSignal = force ? "SIGKILL" : "SIGTERM";
  const preDescendants = useGroupKill ? [] : listPosixDescendantsSync(pid);
  for (let i = preDescendants.length - 1;i >= 0; i--) {
    try {
      process.kill(preDescendants[i], initialSignal);
    } catch {}
  }
  if (useGroupKill) {
    killProcessGroupSafe(pid, initialSignal);
  }
  try {
    proc.kill(initialSignal);
  } catch {}
  if (force) {
    const dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    const canKillGroup = useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
    if (canKillGroup) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (trackedProcesses.get(pid) === record && (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))) {
      trackedProcesses.delete(pid);
    }
    return dead;
  }
  let dead = await settledWithin(proc.exited, graceMs);
  if (dead && useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
    const deadline = Date.now() + Math.min(graceMs, 400);
    while (Date.now() < deadline && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      await Bun.sleep(25);
    }
  }
  const groupSurvivors = useGroupKill && (!dead || !isSinglePidAlive(pid)) && isProcessGroupAlive(pid);
  const remainingDescendants = useGroupKill || dead ? [] : listPosixDescendantsSync(pid);
  if (!dead || groupSurvivors || remainingDescendants.length > 0) {
    for (let i = remainingDescendants.length - 1;i >= 0; i--) {
      try {
        process.kill(remainingDescendants[i], "SIGKILL");
      } catch {}
    }
    if (!dead) {
      for (let i = preDescendants.length - 1;i >= 0; i--) {
        try {
          process.kill(preDescendants[i], "SIGKILL");
        } catch {}
      }
    }
    if (groupSurvivors) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    if (!dead) {
      try {
        proc.kill("SIGKILL");
      } catch {}
      dead = await settledWithin(proc.exited, FORCE_EXIT_WAIT_MS);
    }
  }
  if (trackedProcesses.get(pid) === record && (!useGroupKill || isSinglePidAlive(pid) || !isProcessGroupAlive(pid))) {
    trackedProcesses.delete(pid);
  }
  return dead;
}
function killProcessTreeSync(pid, opts) {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid)
    return;
  const leaderExited = opts?.leaderExited === true;
  if (process.platform === "win32") {
    if (leaderExited)
      return;
    try {
      Bun.spawnSync(["taskkill", "/pid", String(pid), "/T", "/F"], {
        stdin: "ignore",
        stdout: "ignore",
        stderr: "ignore",
        windowsHide: true
      });
    } catch {
      try {
        process.kill(pid);
      } catch {}
    }
    return;
  }
  const detached = opts?.detached ?? true;
  const useGroupKill = detached && isSafeExternalPgid(pid);
  if (leaderExited) {
    if (useGroupKill && !isSinglePidAlive(pid) && isProcessGroupAlive(pid)) {
      killProcessGroupSafe(pid, "SIGKILL");
    }
    return;
  }
  if (useGroupKill) {
    killProcessGroupSafe(pid, "SIGKILL");
  } else {
    for (const desc of listPosixDescendantsSync(pid).reverse()) {
      try {
        process.kill(desc, "SIGKILL");
      } catch {}
    }
  }
  try {
    process.kill(pid, "SIGKILL");
  } catch {}
}
async function terminateAllTrackedProcesses(graceMs = DEFAULT_GRACE_MS) {
  const records = [...trackedProcesses.values()];
  if (records.length === 0)
    return;
  await Promise.allSettled(records.map(async (record) => {
    await terminateProcessTree(record.proc, {
      graceMs,
      detached: record.detached
    });
  }));
}
function killAllTrackedProcessesSync() {
  const records = [...trackedProcesses.values()];
  trackedProcesses.clear();
  for (const record of records) {
    const leaderExited = record.exited || hasSubprocessExited(record.proc);
    if (leaderExited) {
      if (process.platform !== "win32" && record.detached && !isSinglePidAlive(record.pid) && isProcessGroupAlive(record.pid)) {
        killProcessTreeSync(record.pid, { detached: true, leaderExited: true });
      }
      continue;
    }
    killProcessTreeSync(record.pid, { detached: record.detached });
  }
}

// host/src/runner.ts
var rawStdoutWrite = process2.stdout.write.bind(process2.stdout);
var rawStderrWrite = process2.stderr.write.bind(process2.stderr);
function writeStderr(chunk) {
  try {
    return rawStderrWrite(chunk);
  } catch {
    return false;
  }
}
var redirectStdout = (chunk, encodingOrCb, cb) => {
  if (typeof encodingOrCb === "function") {
    return rawStderrWrite(chunk, encodingOrCb);
  }
  if (encodingOrCb !== undefined) {
    return rawStderrWrite(chunk, encodingOrCb, cb);
  }
  return rawStderrWrite(chunk);
};
process2.stdout.write = redirectStdout;
var stderrLog = console.error.bind(console);
console.log = (...args) => stderrLog(...args);
console.info = (...args) => stderrLog(...args);
console.debug = (...args) => stderrLog(...args);
console.warn = (...args) => stderrLog(...args);
var RPC_PARSE_ERROR = -32700;
var RPC_INVALID_REQUEST = -32600;
var RPC_METHOD_NOT_FOUND = -32601;
var RPC_INVALID_PARAMS = -32602;
var RPC_INTERNAL_ERROR = -32603;
var RPC_SERVER_NOT_INITIALIZED = -32002;
var RPC_REQUEST_CANCELLED = -32800;
var HOST_REQUEST_TIMEOUT_MS = 30000;
var HOST_LOOPBACK_TIMEOUT_MS = 60000;
var HOST_LONG_REQUEST_TIMEOUT_MS = 15 * 60000;
var HOST_MCP_TIMEOUT_MS = 11 * 60000;

class RpcMethodError extends Error {
  code;
  data;
  constructor(code, message, data) {
    super(message);
    this.code = code;
    this.data = data;
    this.name = "RpcMethodError";
  }
}
function parseArgs(argv) {
  let pluginDir = "";
  let entry = "";
  let sdkPath;
  let acpPath;
  for (let i = 0;i < argv.length; i++) {
    const arg = argv[i];
    const next = argv[i + 1];
    switch (arg) {
      case "--plugin":
        if (next === undefined)
          throw new Error("Missing value for --plugin");
        pluginDir = next;
        i++;
        break;
      case "--entry":
        if (next === undefined)
          throw new Error("Missing value for --entry");
        entry = next;
        i++;
        break;
      case "--sdk":
        if (next === undefined)
          throw new Error("Missing value for --sdk");
        sdkPath = next;
        i++;
        break;
      case "--acp":
        if (next === undefined)
          throw new Error("Missing value for --acp");
        acpPath = next;
        i++;
        break;
      default:
        break;
    }
  }
  if (!pluginDir) {
    throw new Error("Required argument --plugin <dir> is missing");
  }
  if (!entry) {
    throw new Error("Required argument --entry <path> is missing");
  }
  return {
    pluginDir: resolve(pluginDir),
    entry,
    sdkPath: sdkPath ? resolve(sdkPath) : undefined,
    acpPath: acpPath ? resolve(acpPath) : undefined
  };
}
function firstExisting(candidates) {
  for (const candidate of candidates) {
    if (candidate && existsSync(candidate)) {
      return resolve(candidate);
    }
  }
  return null;
}
function asRecord(value) {
  if (value && typeof value === "object" && !Array.isArray(value)) {
    return value;
  }
  return {};
}
function asStringMap(value) {
  const out = {};
  for (const [k, v] of Object.entries(asRecord(value))) {
    if (typeof v === "string")
      out[k] = v;
  }
  return out;
}
function asStringArray(value) {
  if (!Array.isArray(value))
    return [];
  return value.filter((item) => typeof item === "string");
}
function compactObject(obj) {
  const out = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined)
      out[k] = v;
  }
  return out;
}
var MAX_PROMPT_FORM_FIELDS = 50;
var FORBIDDEN_PROMPT_FORM_KEYS = new Set([
  "__proto__",
  "constructor",
  "prototype"
]);
var PROMPT_FORM_KEY_CONTROL_CHARS = /[\x00-\x1f\x7f]/;
function isValidLocalizedText(value, requireNonEmpty = false) {
  if (typeof value === "string") {
    return !requireNonEmpty || value.trim().length > 0;
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }
  let hasNonEmpty = false;
  for (const [k, v] of Object.entries(value)) {
    if (k.trim().length === 0 || typeof v !== "string")
      return false;
    if (v.trim().length > 0)
      hasNonEmpty = true;
  }
  return !requireNonEmpty || hasNonEmpty;
}
function sanitizePromptFormOptions(opts) {
  if (!opts || typeof opts !== "object" || Array.isArray(opts)) {
    throw new Error("promptForm requires an options object");
  }
  if (!isValidLocalizedText(opts.title, true)) {
    throw new Error('promptForm requires a non-empty "title"');
  }
  if (opts.message !== undefined && !isValidLocalizedText(opts.message)) {
    throw new Error('promptForm "message" must be a string or locale map');
  }
  if (opts.confirmLabel !== undefined && !isValidLocalizedText(opts.confirmLabel)) {
    throw new Error('promptForm "confirmLabel" must be a string or locale map');
  }
  if (opts.cancelLabel !== undefined && !isValidLocalizedText(opts.cancelLabel)) {
    throw new Error('promptForm "cancelLabel" must be a string or locale map');
  }
  if (!Array.isArray(opts.fields) || opts.fields.length === 0) {
    throw new Error('promptForm requires a non-empty "fields" array');
  }
  if (opts.fields.length > MAX_PROMPT_FORM_FIELDS) {
    throw new Error(`promptForm supports at most ${MAX_PROMPT_FORM_FIELDS} fields`);
  }
  const seenKeys = new Set;
  const sanitizedFields = [];
  for (let i = 0;i < opts.fields.length; i++) {
    const raw = opts.fields[i];
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
      throw new Error(`promptForm field at index ${i} must be an object`);
    }
    const f = raw;
    const key = f.key;
    if (typeof key !== "string" || key.trim().length === 0 || PROMPT_FORM_KEY_CONTROL_CHARS.test(key)) {
      throw new Error(`promptForm field at index ${i} must have a valid non-empty "key"`);
    }
    if (FORBIDDEN_PROMPT_FORM_KEYS.has(key)) {
      throw new Error(`promptForm field key "${key}" is not allowed`);
    }
    if (seenKeys.has(key)) {
      throw new Error(`Duplicate promptForm field key "${key}"`);
    }
    seenKeys.add(key);
    if (!isValidLocalizedText(f.label, true)) {
      throw new Error(`promptForm field "${key}" requires a non-empty "label"`);
    }
    if (f.description !== undefined && !isValidLocalizedText(f.description)) {
      throw new Error(`promptForm field "${key}" description must be a string or locale map`);
    }
    const type = f.type;
    switch (type) {
      case "string": {
        if (f.placeholder !== undefined && !isValidLocalizedText(f.placeholder)) {
          throw new Error(`promptForm field "${key}" placeholder must be a string or locale map`);
        }
        if (f.defaultValue !== undefined && typeof f.defaultValue !== "string") {
          throw new Error(`promptForm string field "${key}" defaultValue must be a string`);
        }
        const secret = f.secret === true;
        const multiline = !secret && f.multiline === true;
        sanitizedFields.push(compactObject({
          key,
          type: "string",
          label: f.label,
          description: f.description,
          placeholder: f.placeholder,
          defaultValue: f.defaultValue,
          required: f.required === true ? true : undefined,
          secret: secret ? true : undefined,
          multiline: multiline ? true : undefined
        }));
        break;
      }
      case "number": {
        if (f.placeholder !== undefined && !isValidLocalizedText(f.placeholder)) {
          throw new Error(`promptForm field "${key}" placeholder must be a string or locale map`);
        }
        if (f.defaultValue !== undefined && (typeof f.defaultValue !== "number" || !Number.isFinite(f.defaultValue))) {
          throw new Error(`promptForm number field "${key}" defaultValue must be a finite number`);
        }
        if (f.min !== undefined && (typeof f.min !== "number" || !Number.isFinite(f.min))) {
          throw new Error(`promptForm number field "${key}" min must be a finite number`);
        }
        if (f.max !== undefined && (typeof f.max !== "number" || !Number.isFinite(f.max))) {
          throw new Error(`promptForm number field "${key}" max must be a finite number`);
        }
        if (typeof f.min === "number" && typeof f.max === "number" && f.min > f.max) {
          throw new Error(`promptForm number field "${key}" min cannot exceed max`);
        }
        sanitizedFields.push(compactObject({
          key,
          type: "number",
          label: f.label,
          description: f.description,
          placeholder: f.placeholder,
          defaultValue: f.defaultValue,
          required: f.required === true ? true : undefined,
          min: f.min,
          max: f.max,
          integer: f.integer === true ? true : undefined
        }));
        break;
      }
      case "boolean": {
        if (f.defaultValue !== undefined && typeof f.defaultValue !== "boolean") {
          throw new Error(`promptForm boolean field "${key}" defaultValue must be a boolean`);
        }
        sanitizedFields.push(compactObject({
          key,
          type: "boolean",
          label: f.label,
          description: f.description,
          defaultValue: f.defaultValue
        }));
        break;
      }
      case "enum": {
        if (!Array.isArray(f.options) || f.options.length === 0) {
          throw new Error(`promptForm enum field "${key}" requires a non-empty "options" array`);
        }
        const seenValues = new Set;
        const options = [];
        for (let j = 0;j < f.options.length; j++) {
          const opt = f.options[j];
          if (!opt || typeof opt !== "object" || Array.isArray(opt)) {
            throw new Error(`promptForm enum field "${key}" option at index ${j} must be an object`);
          }
          const rec = opt;
          if (typeof rec.value !== "string" || rec.value.length === 0) {
            throw new Error(`promptForm enum field "${key}" option at index ${j} requires a non-empty string "value"`);
          }
          if (seenValues.has(rec.value)) {
            throw new Error(`promptForm enum field "${key}" has duplicate option value "${rec.value}"`);
          }
          seenValues.add(rec.value);
          if (!isValidLocalizedText(rec.label, true)) {
            throw new Error(`promptForm enum field "${key}" option "${rec.value}" requires a non-empty "label"`);
          }
          options.push({ value: rec.value, label: rec.label });
        }
        if (f.defaultValue !== undefined && typeof f.defaultValue !== "string") {
          throw new Error(`promptForm enum field "${key}" defaultValue must be a string`);
        }
        sanitizedFields.push(compactObject({
          key,
          type: "enum",
          label: f.label,
          description: f.description,
          options,
          defaultValue: f.defaultValue,
          required: f.required === true ? true : undefined
        }));
        break;
      }
      default:
        throw new Error(`promptForm field "${key}" has unsupported type "${String(type)}"`);
    }
  }
  return {
    payload: compactObject({
      title: opts.title,
      message: opts.message,
      fields: sanitizedFields,
      confirmLabel: opts.confirmLabel,
      cancelLabel: opts.cancelLabel
    }),
    fields: sanitizedFields
  };
}
function parseHostInfo(raw, fallbackPlatform, fallbackArch) {
  const rec = asRecord(raw);
  const hostName = typeof rec.hostName === "string" && rec.hostName.length > 0 ? rec.hostName : undefined;
  return {
    isRemote: rec.isRemote === true,
    ...hostName !== undefined ? { hostName } : {},
    platform: typeof rec.platform === "string" ? rec.platform : fallbackPlatform,
    arch: typeof rec.arch === "string" ? rec.arch : fallbackArch
  };
}
function parseMcpServers(raw) {
  if (!Array.isArray(raw))
    return [];
  const out = [];
  for (const item of raw) {
    if (!item || typeof item !== "object" || Array.isArray(item))
      continue;
    const rec = item;
    if (typeof rec.name !== "string" || rec.name.length === 0 || rec.type !== "http" || typeof rec.url !== "string" || rec.url.length === 0) {
      continue;
    }
    const headers = rec.headers && typeof rec.headers === "object" && !Array.isArray(rec.headers) ? asStringMap(rec.headers) : undefined;
    out.push({
      name: rec.name,
      type: "http",
      url: rec.url,
      ...headers !== undefined ? { headers } : {}
    });
  }
  return out;
}
function parseForeignBrief(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw))
    return;
  const rec = raw;
  const files = [];
  if (Array.isArray(rec.files)) {
    for (const entry of rec.files) {
      if (!entry || typeof entry !== "object" || Array.isArray(entry))
        continue;
      const f = entry;
      if (typeof f.path === "string" && typeof f.text === "string") {
        files.push({
          path: f.path,
          type: typeof f.type === "string" ? f.type : "",
          text: f.text
        });
      }
    }
  }
  const skills = [];
  if (Array.isArray(rec.skills)) {
    for (const entry of rec.skills) {
      if (!entry || typeof entry !== "object" || Array.isArray(entry))
        continue;
      const s = entry;
      if (typeof s.name === "string" && typeof s.text === "string") {
        skills.push({
          name: s.name,
          text: s.text,
          ...typeof s.description === "string" ? { description: s.description } : {},
          ...typeof s.path === "string" ? { path: s.path } : {}
        });
      }
    }
  }
  let commands;
  if (Array.isArray(rec.commands)) {
    commands = [];
    for (const entry of rec.commands) {
      if (!entry || typeof entry !== "object" || Array.isArray(entry))
        continue;
      const c = entry;
      if (typeof c.name === "string" && typeof c.path === "string") {
        commands.push({
          name: c.name,
          path: c.path,
          ...typeof c.description === "string" ? { description: c.description } : {},
          ...typeof c.argumentHint === "string" ? { argumentHint: c.argumentHint } : {},
          ...typeof c.isSkill === "boolean" ? { isSkill: c.isSkill } : {},
          ...typeof c.pluginRoot === "string" ? { pluginRoot: c.pluginRoot } : {}
        });
      }
    }
  }
  return {
    ...typeof rec.systemPrompt === "string" ? { systemPrompt: rec.systemPrompt } : {},
    ...typeof rec.instructions === "string" ? { instructions: rec.instructions } : {},
    ...typeof rec.ownPrompt === "boolean" ? { ownPrompt: rec.ownPrompt } : {},
    ...typeof rec.appendedSystemPrompt === "string" ? { appendedSystemPrompt: rec.appendedSystemPrompt } : {},
    ...typeof rec.text === "string" ? { text: rec.text } : {},
    ...typeof rec.autoMemoryDir === "string" ? { autoMemoryDir: rec.autoMemoryDir } : {},
    files,
    skills,
    ...commands !== undefined ? { commands } : {},
    ...typeof rec.skillsDirectory === "string" ? { skillsDirectory: rec.skillsDirectory } : {},
    ...Array.isArray(rec.directories) ? { directories: asStringArray(rec.directories) } : {},
    ...Array.isArray(rec.readable) ? { readable: asStringArray(rec.readable) } : {},
    ...typeof rec.folderInstructions === "boolean" ? { folderInstructions: rec.folderInstructions } : {}
  };
}
function requireString(params, key) {
  const value = params[key];
  if (typeof value !== "string" || value.length === 0) {
    throw new RpcMethodError(RPC_INVALID_PARAMS, `Missing or invalid string parameter "${key}"`);
  }
  return value;
}
function idKey(id) {
  return `${typeof id}:${String(id)}`;
}
function safeSerialize(value) {
  return JSON.stringify(value);
}
function writeRawFrame(serialized) {
  try {
    rawStdoutWrite(`${serialized}
`);
  } catch (err) {
    writeStderr(`[kernel-host] Failed writing RPC frame: ${String(err)}
`);
  }
}
function writeFrame(message) {
  try {
    writeRawFrame(safeSerialize(message));
  } catch (err) {
    writeStderr(`[kernel-host] Failed serializing RPC frame: ${String(err)}
`);
  }
}
function sendNotification(method, params) {
  const frame = { jsonrpc: "2.0", method };
  if (params !== undefined)
    frame.params = params;
  writeFrame(frame);
}
function sendResult(id, result) {
  let serialized;
  try {
    serialized = safeSerialize({ jsonrpc: "2.0", id, result: result ?? null });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    writeStderr(`[kernel-host] Failed serializing RPC result for ${String(id)}: ${msg}
`);
    sendError(id, RPC_INTERNAL_ERROR, `Failed to serialize RPC result: ${msg}`);
    return;
  }
  writeRawFrame(serialized);
}
function sendError(id, code, message, data) {
  const error = { code, message };
  if (data !== undefined)
    error.data = data;
  try {
    writeRawFrame(safeSerialize({ jsonrpc: "2.0", id, error }));
  } catch {
    writeRawFrame(safeSerialize({ jsonrpc: "2.0", id, error: { code, message } }));
  }
}
function formatError(err) {
  if (err instanceof RpcMethodError) {
    return { code: err.code, message: err.message, data: err.data };
  }
  if (err instanceof Error) {
    return {
      code: RPC_INTERNAL_ERROR,
      message: err.message || err.name,
      data: {
        name: err.name,
        ...err.stack ? { stack: err.stack } : {}
      }
    };
  }
  return { code: RPC_INTERNAL_ERROR, message: String(err) };
}
async function loadPluginModule(entryPath) {
  const mod = await import(pathToFileURL(entryPath).href);
  let candidate = mod?.default ?? mod;
  if (candidate && typeof candidate === "object" && "default" in candidate && typeof candidate.createSession !== "function") {
    candidate = candidate.default;
  }
  if (!candidate || typeof candidate !== "object" || typeof candidate.createSession !== "function") {
    throw new Error(`Plugin entry "${entryPath}" must export an object with a createSession(ctx) function`);
  }
  return candidate;
}
async function main() {
  enterOwnProcessGroup();
  const args = parseArgs(process2.argv.slice(2));
  const runnerDir = dirname(fileURLToPath(import.meta.url));
  const sdkPath = firstExisting([
    args.sdkPath,
    join(runnerDir, "sdk.js"),
    join(runnerDir, "..", "..", "sdk", "src", "index.ts")
  ]);
  const acpPath = firstExisting([
    args.acpPath,
    join(runnerDir, "acp.js"),
    join(runnerDir, "..", "..", "acp", "src", "index.ts")
  ]);
  if (!sdkPath) {
    throw new Error("Could not locate @baocode/kernel-sdk runtime module (pass --sdk <path>)");
  }
  const sdkMod = await import(pathToFileURL(sdkPath).href);
  const sdkExports = { ...sdkMod };
  if (typeof Bun !== "undefined" && typeof Bun.plugin === "function") {
    Bun.plugin({
      name: "baocode-host-builtins",
      setup(build) {
        build.module("@baocode/kernel-sdk", () => ({
          exports: sdkExports,
          loader: "object"
        }));
      }
    });
    if (acpPath) {
      const acpMod = await import(pathToFileURL(acpPath).href);
      const acpExports = { ...acpMod };
      Bun.plugin({
        name: "baocode-host-acp",
        setup(build) {
          build.module("@baocode/kernel-acp", () => ({
            exports: acpExports,
            loader: "object"
          }));
        }
      });
    }
  }
  const PROTOCOL_VERSION = typeof sdkExports.PROTOCOL_VERSION === "number" ? sdkExports.PROTOCOL_VERSION : 2;
  const createSessionEmitter = sdkExports.createSessionEmitter;
  const AccountBalancerCtor = sdkExports.AccountBalancer;
  const accountBalancer = AccountBalancerCtor ? new AccountBalancerCtor : null;
  const resolvedEntry = isAbsolute(args.entry) ? args.entry : resolve(args.pluginDir, args.entry);
  if (!existsSync(resolvedEntry)) {
    throw new Error(`Plugin entry file does not exist: ${resolvedEntry}`);
  }
  const plugin = await loadPluginModule(resolvedEntry);
  let nextHostReqId = 0;
  const pendingHost = new Map;
  const inFlight = new Map;
  const sessions = new Map;
  const configListeners = new Set;
  let shuttingDown = false;
  let teardownPromise = null;
  let initialized = false;
  let initPromise = null;
  let cachedInitResult;
  function buildInitializeResponse(initResult) {
    const capabilities = initResult?.capabilities ?? plugin.capabilities ?? [];
    const response = {
      protocolVersion: PROTOCOL_VERSION,
      capabilities,
      hasCatalog: Boolean(plugin.catalog),
      hasAccounts: Boolean(plugin.accounts)
    };
    if (initResult?.descriptorOverrides) {
      response.descriptorOverrides = initResult.descriptorOverrides;
    }
    return response;
  }
  function requestHost(method, params, timeoutMs = HOST_REQUEST_TIMEOUT_MS) {
    if (shuttingDown) {
      return Promise.reject(new Error("Runner is shutting down"));
    }
    const id = `h-${++nextHostReqId}`;
    return new Promise((resolvePromise, rejectPromise) => {
      let timer;
      if (timeoutMs > 0) {
        timer = setTimeout(() => {
          pendingHost.delete(id);
          rejectPromise(new Error(`Host request "${method}" timed out`));
        }, timeoutMs);
      }
      pendingHost.set(id, {
        resolve: resolvePromise,
        reject: rejectPromise,
        timer
      });
      writeFrame({ jsonrpc: "2.0", id, method, params });
    });
  }
  function rejectPendingHost(reason) {
    for (const [id, pending] of pendingHost) {
      if (pending.timer)
        clearTimeout(pending.timer);
      pending.reject(new Error(reason));
      pendingHost.delete(id);
    }
  }
  function log(level, message, data) {
    const params = { level, message };
    if (data !== undefined)
      params.data = data;
    sendNotification("host/log", params);
  }
  const PROXY_ENV_KEYS = [
    "HTTP_PROXY",
    "http_proxy",
    "HTTPS_PROXY",
    "https_proxy",
    "ALL_PROXY",
    "all_proxy",
    "NO_PROXY",
    "no_proxy"
  ];
  const baseEnv = {
    ...process2.env
  };
  const appliedProxyKeys = new Set;
  function buildMergedEnv(proxyEnv) {
    return {
      ...baseEnv,
      ...proxyEnv
    };
  }
  function applyProxyEnv(nextProxyEnv, resetManaged) {
    const keys = Object.keys(nextProxyEnv);
    if (resetManaged) {
      for (const k of PROXY_ENV_KEYS) {
        delete baseEnv[k];
        delete process2.env[k];
      }
      for (const k of appliedProxyKeys) {
        delete baseEnv[k];
        delete process2.env[k];
      }
      appliedProxyKeys.clear();
    }
    if (resetManaged || keys.length > 0) {
      for (const [k, v] of Object.entries(nextProxyEnv)) {
        appliedProxyKeys.add(k);
        if (v === "") {
          delete process2.env[k];
        } else {
          process2.env[k] = v;
        }
      }
    }
    hostCtx.proxyEnv = nextProxyEnv;
    hostCtx.env = buildMergedEnv(nextProxyEnv);
  }
  const hostCtx = {
    protocolVersion: PROTOCOL_VERSION,
    appVersion: "0.0.0",
    platform: process2.platform,
    arch: process2.arch,
    dataDir: "",
    pluginDataDir: "",
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: buildMergedEnv({}),
    hostInfo: {
      isRemote: false,
      platform: process2.platform,
      arch: process2.arch
    },
    log,
    async openUrl(url) {
      const result = await requestHost("host/openUrl", { url });
      if (typeof result === "boolean")
        return result;
      if (result && typeof result === "object") {
        if ("opened" in result) {
          return Boolean(result.opened);
        }
        if ("ok" in result) {
          return Boolean(result.ok);
        }
      }
      return false;
    },
    async beforeEdit(instanceId, path) {
      await requestHost("host/beforeEdit", { instanceId, path });
    },
    async afterEdit(instanceId, path) {
      await requestHost("host/afterEdit", { instanceId, path });
    },
    onConfigUpdated(cb) {
      configListeners.add(cb);
      return () => {
        configListeners.delete(cb);
      };
    },
    reportActionProgress(actionId, progress, message) {
      const params = { actionId, progress };
      if (message !== undefined)
        params.message = message;
      sendNotification("host/actionProgress", params);
    },
    reportQuotaUpdated(quota) {
      sendNotification("plugin/quotaUpdated", { quota: quota ?? null });
    },
    reportAccountsUpdated(accounts) {
      sendNotification("plugin/accountsUpdated", { accounts: accounts ?? null });
    },
    reportStatusUpdated(status) {
      sendNotification("plugin/statusUpdated", { status });
    },
    reportModelsUpdated(result) {
      sendNotification("plugin/modelsUpdated", { result });
    },
    async promptInput(opts) {
      const result = await requestHost("host/promptInput", compactObject({ ...opts }), HOST_LONG_REQUEST_TIMEOUT_MS);
      if (typeof result === "string")
        return result;
      if (result && typeof result === "object" && "value" in result) {
        const value = result.value;
        return typeof value === "string" ? value : null;
      }
      return null;
    },
    async promptForm(opts) {
      const { payload, fields } = sanitizePromptFormOptions(opts);
      const result = await requestHost("host/promptForm", payload, HOST_LONG_REQUEST_TIMEOUT_MS);
      if (result === null || result === undefined)
        return null;
      const raw = result && typeof result === "object" && !Array.isArray(result) && "values" in result ? result.values : result;
      if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
        return null;
      }
      const src = raw;
      const out = {};
      for (const field of fields) {
        if (!Object.prototype.hasOwnProperty.call(src, field.key))
          continue;
        const val = src[field.key];
        if (field.type === "string" && typeof val === "string") {
          out[field.key] = val;
        } else if (field.type === "number" && typeof val === "number" && Number.isFinite(val)) {
          out[field.key] = val;
        } else if (field.type === "boolean" && typeof val === "boolean") {
          out[field.key] = val;
        } else if (field.type === "enum" && typeof val === "string") {
          out[field.key] = val;
        }
      }
      return out;
    },
    async downloadAsset(opts) {
      const result = await requestHost("host/downloadAsset", compactObject({ ...opts }), HOST_LONG_REQUEST_TIMEOUT_MS);
      const rec = asRecord(result);
      const path = typeof rec.path === "string" ? rec.path : opts.destPath;
      const size = typeof rec.size === "number" ? rec.size : undefined;
      return size !== undefined ? { path, size } : { path };
    },
    async forwardLoopback(remotePort) {
      const result = await requestHost("host/forwardLoopback", { remotePort }, HOST_LOOPBACK_TIMEOUT_MS);
      const rec = asRecord(result);
      if (typeof rec.localPort !== "number" || typeof rec.id !== "string") {
        throw new Error("Invalid host/forwardLoopback response");
      }
      return { localPort: rec.localPort, id: rec.id };
    },
    async closeLoopback(id) {
      await requestHost("host/closeLoopback", { id });
    },
    async modelProxy(options) {
      const prompt = options?.prompt !== false;
      const result = await requestHost("host/modelProxy", prompt ? {} : { prompt: false }, prompt ? HOST_LONG_REQUEST_TIMEOUT_MS : undefined);
      if (result === null || result === undefined)
        return null;
      const rec = asRecord(result);
      const raw = "proxy" in rec ? rec.proxy : result;
      if (raw === null || raw === undefined)
        return null;
      const proxy = asRecord(raw);
      if (typeof proxy.baseUrl !== "string" || proxy.baseUrl.length === 0 || typeof proxy.token !== "string" || proxy.token.length === 0 || !Array.isArray(proxy.providers)) {
        throw new Error("Invalid host/modelProxy response");
      }
      for (const entry of proxy.providers) {
        if (!entry || typeof entry !== "object" || Array.isArray(entry)) {
          throw new Error("Invalid host/modelProxy response");
        }
        const item = entry;
        if (typeof item.id !== "string" || item.id.length === 0 || typeof item.name !== "string" || typeof item.baseUrl !== "string" || item.baseUrl.length === 0 || !Array.isArray(item.models) || !item.models.every((m) => typeof m === "string")) {
          throw new Error("Invalid host/modelProxy response");
        }
      }
      if (proxy.default !== undefined && proxy.default !== null) {
        if (typeof proxy.default !== "object" || Array.isArray(proxy.default)) {
          throw new Error("Invalid host/modelProxy response");
        }
        const def = proxy.default;
        if (typeof def.providerId !== "string" || def.providerId.length === 0 || typeof def.model !== "string" || def.model.length === 0 || typeof def.baseUrl !== "string" || def.baseUrl.length === 0) {
          throw new Error("Invalid host/modelProxy response");
        }
      }
      return proxy;
    },
    async readLocalCredentials() {
      const result = await requestHost("host/readLocalCredentials", {});
      if (result && typeof result === "object" && !Array.isArray(result) && "credentials" in result) {
        const creds = result.credentials;
        return creds && typeof creds === "object" && !Array.isArray(creds) ? creds : null;
      }
      return null;
    },
    async mcpCall(server, message, instanceId) {
      const params = { server, message };
      if (typeof instanceId === "string" && instanceId.length > 0) {
        params.instanceId = instanceId;
      }
      const result = await requestHost("host/mcpCall", params, HOST_MCP_TIMEOUT_MS);
      if (result && typeof result === "object" && !Array.isArray(result) && "response" in result) {
        const response = result.response;
        return response && typeof response === "object" && !Array.isArray(response) ? response : null;
      }
      return null;
    },
    storeNote(instanceId, note, op) {
      sendNotification("host/storeNote", {
        instanceId,
        op: op === "append" ? "append" : "note",
        entry: note
      });
    },
    async readStoreChain(instanceId, options) {
      const params = { instanceId };
      if (options && typeof options.knownLength === "number") {
        params.knownLength = options.knownLength;
        if (options.knownLeaf !== undefined)
          params.knownLeaf = options.knownLeaf;
      }
      const result = await requestHost("host/readStoreChain", params);
      const rec = asRecord(result);
      const chain = Array.isArray(rec.chain) ? rec.chain.filter((entry) => entry && typeof entry === "object" && !Array.isArray(entry)) : [];
      const out = { chain };
      if (rec.unchanged === true)
        out.unchanged = true;
      if (Array.isArray(rec.extras)) {
        out.extras = rec.extras.filter((entry) => entry && typeof entry === "object" && !Array.isArray(entry));
      }
      if (typeof rec.file === "string" || rec.file === null)
        out.file = rec.file;
      if (typeof rec.sessionId === "string" || rec.sessionId === null) {
        out.sessionId = rec.sessionId;
      }
      if (typeof rec.leaf === "string" || rec.leaf === null)
        out.leaf = rec.leaf;
      return out;
    },
    async getSecret(key) {
      const result = await requestHost("host/getSecret", { key });
      if (typeof result === "string")
        return result;
      if (result && typeof result === "object" && "value" in result) {
        const value = result.value;
        return typeof value === "string" ? value : null;
      }
      return null;
    },
    async setSecret(key, value) {
      await requestHost("host/setSecret", { key, value });
    },
    async deleteSecret(key) {
      await requestHost("host/deleteSecret", { key });
    }
  };
  function getSession(params) {
    const instanceId = requireString(params, "instanceId");
    const entry = sessions.get(instanceId);
    if (!entry) {
      throw new RpcMethodError(RPC_INVALID_PARAMS, `Unknown session instanceId "${instanceId}"`);
    }
    return entry;
  }
  async function resolveSessionAccount(opts) {
    if (!plugin.accounts) {
      return { accountId: null };
    }
    const snapshot = await plugin.accounts.list(hostCtx, { refresh: false });
    const strategy = (opts.strategy ?? snapshot.balanceStrategy ?? "manual").trim() || "manual";
    if (plugin.accounts.selectAccount) {
      const custom = await plugin.accounts.selectAccount(hostCtx, {
        ...opts.sessionId !== undefined ? { sessionId: opts.sessionId } : {},
        ...opts.model !== undefined ? { model: opts.model } : {},
        strategy,
        accounts: snapshot.accounts,
        activeAccountId: snapshot.activeAccountId ?? null,
        ...opts.exclude !== undefined ? { exclude: opts.exclude } : {}
      });
      if (custom !== undefined) {
        if (custom === null)
          return { accountId: null, strategy };
        if (typeof custom === "string") {
          return { accountId: custom, strategy };
        }
        return { ...custom, strategy: custom.strategy ?? strategy };
      }
    }
    if (!accountBalancer) {
      return {
        accountId: snapshot.activeAccountId ?? snapshot.accounts[0]?.id ?? null,
        strategy
      };
    }
    const pickOpts = {
      accounts: snapshot.accounts,
      strategy,
      activeAccountId: snapshot.activeAccountId ?? null,
      sessionId: opts.sessionId,
      model: opts.model,
      exclude: opts.exclude
    };
    return opts.take ? accountBalancer.pick(pickOpts) : accountBalancer.peek(pickOpts);
  }
  async function createSessionEntry(instanceId, params) {
    const activeTurns = new Set;
    const emitStream = (message) => {
      sendNotification("session/stream", { instanceId, message });
    };
    const emit = createSessionEmitter((event) => {
      if (event.type === "turnStarted") {
        activeTurns.add(event.turnId);
      } else if (event.type === "turnEnded") {
        activeTurns.delete(event.turnId);
      }
      sendNotification("session/event", { instanceId, event });
    }, (state) => {
      sendNotification("session/state", { instanceId, state });
    }, emitStream);
    const explicitAccountId = typeof params.accountId === "string" && params.accountId.trim().length > 0 ? params.accountId.trim() : undefined;
    const sessionId = typeof params.sessionId === "string" ? params.sessionId : undefined;
    const model = typeof params.model === "string" ? params.model : undefined;
    let resolvedAccountId = explicitAccountId;
    if (resolvedAccountId === undefined && plugin.accounts) {
      try {
        const selected = await resolveSessionAccount({
          sessionId: sessionId ?? instanceId,
          model,
          take: true
        });
        if (selected.accountId) {
          resolvedAccountId = selected.accountId;
        }
      } catch (err) {
        log("warn", `Account selection failed before session/create: ${String(err)}`);
      }
    }
    const sessionCtx = {
      instanceId,
      cwd: typeof params.cwd === "string" ? params.cwd : undefined,
      resume: params.resume && typeof params.resume === "object" ? params.resume : undefined,
      settings: asStringMap(params.settings),
      workspace: params.workspace && typeof params.workspace === "object" ? params.workspace : undefined,
      mcpServers: parseMcpServers(params.mcpServers),
      sdkServers: asStringArray(params.sdkServers),
      brief: parseForeignBrief(params.brief),
      switches: params.switches && typeof params.switches === "object" && !Array.isArray(params.switches) ? params.switches : undefined,
      persist: typeof params.persist === "boolean" ? params.persist : undefined,
      approvesAll: typeof params.approvesAll === "boolean" ? params.approvesAll : undefined,
      autocompact: typeof params.autocompact === "number" ? params.autocompact : undefined,
      permissionMode: typeof params.permissionMode === "string" ? params.permissionMode : undefined,
      effort: typeof params.effort === "string" ? params.effort : undefined,
      fast: typeof params.fast === "string" ? params.fast : undefined,
      thinking: typeof params.thinking === "boolean" ? params.thinking : undefined,
      model,
      ...resolvedAccountId !== undefined ? { accountId: resolvedAccountId } : {},
      sessionId,
      handoffDir: typeof params.handoffDir === "string" ? params.handoffDir : undefined,
      hostInfo: hostCtx.hostInfo,
      host: hostCtx,
      emit,
      emitStream,
      beforeEdit: (path) => hostCtx.beforeEdit(instanceId, path),
      afterEdit: (path) => hostCtx.afterEdit(instanceId, path)
    };
    const session = await plugin.createSession(sessionCtx);
    if (shuttingDown) {
      try {
        await session.dispose?.();
      } catch (err) {
        writeStderr(`[kernel-host] Error disposing session ${instanceId} during shutdown: ${String(err)}
`);
      }
      throw new RpcMethodError(RPC_INTERNAL_ERROR, "Runner is shutting down");
    }
    const entry = {
      instanceId,
      session,
      emit,
      activeTurns,
      createParams: { ...params }
    };
    sessions.set(instanceId, entry);
    return entry;
  }
  async function disposeAllSessions() {
    const entries = [...sessions.values()];
    sessions.clear();
    await Promise.allSettled(entries.map(async (entry) => {
      try {
        await entry.session.dispose?.();
      } catch (err) {
        writeStderr(`[kernel-host] Error disposing session ${entry.instanceId}: ${String(err)}
`);
      }
    }));
  }
  function abortInFlightCalls(excludeSignal) {
    for (const call of inFlight.values()) {
      if (call.controller.signal === excludeSignal)
        continue;
      if (!call.controller.signal.aborted) {
        try {
          call.controller.abort(new Error("Runner shutting down"));
        } catch {}
      }
    }
  }
  function teardown(excludeSignal) {
    if (teardownPromise)
      return teardownPromise;
    shuttingDown = true;
    teardownPromise = (async () => {
      abortInFlightCalls(excludeSignal);
      rejectPendingHost("Runner shutting down");
      await disposeAllSessions();
      try {
        await plugin.shutdown?.();
      } catch (err) {
        writeStderr(`[kernel-host] Error during plugin.shutdown: ${String(err)}
`);
      }
      try {
        await terminateAllTrackedProcesses(1500);
      } catch (err) {
        writeStderr(`[kernel-host] Error sweeping tracked subprocesses: ${String(err)}
`);
      }
    })();
    return teardownPromise;
  }
  async function dispatch(method, rawParams, signal) {
    const params = asRecord(rawParams);
    if (!initialized && method !== "initialize" && method !== "shutdown") {
      throw new RpcMethodError(RPC_SERVER_NOT_INITIALIZED, `Server not initialized: cannot call "${method}" before "initialize"`);
    }
    switch (method) {
      case "initialize": {
        if (params.protocolVersion !== undefined && params.protocolVersion !== 1 && params.protocolVersion !== 2) {
          throw new RpcMethodError(RPC_INVALID_PARAMS, `Unsupported protocolVersion: ${String(params.protocolVersion)}`);
        }
        if (initPromise) {
          const initResult = await initPromise;
          return buildInitializeResponse(initResult);
        }
        if (initialized) {
          return buildInitializeResponse(cachedInitResult);
        }
        hostCtx.protocolVersion = typeof params.protocolVersion === "number" ? params.protocolVersion : PROTOCOL_VERSION;
        if (typeof params.appVersion === "string") {
          hostCtx.appVersion = params.appVersion;
        }
        if (typeof params.platform === "string") {
          hostCtx.platform = params.platform;
        }
        if (typeof params.arch === "string") {
          hostCtx.arch = params.arch;
        }
        if (typeof params.dataDir === "string") {
          hostCtx.dataDir = params.dataDir;
        }
        if (typeof params.pluginDataDir === "string") {
          hostCtx.pluginDataDir = params.pluginDataDir;
        }
        if (typeof params.locale === "string") {
          hostCtx.locale = params.locale;
        }
        hostCtx.config = asRecord(params.config);
        hostCtx.secrets = asStringMap(params.secrets);
        applyProxyEnv(asStringMap(params.proxyEnv), false);
        hostCtx.hostInfo = parseHostInfo(params.hostInfo, hostCtx.platform, hostCtx.arch);
        const pending = (async () => {
          const res = await plugin.initialize?.(hostCtx);
          const initResult = res && typeof res === "object" ? res : undefined;
          cachedInitResult = initResult;
          initialized = true;
          return initResult;
        })();
        initPromise = pending;
        try {
          const initResult = await pending;
          return buildInitializeResponse(initResult);
        } finally {
          if (initPromise === pending) {
            initPromise = null;
          }
        }
      }
      case "shutdown": {
        await teardown(signal);
        setTimeout(() => process2.exit(0), 20);
        return { ok: true };
      }
      case "plugin/checkHealth": {
        if (!plugin.checkHealth) {
          const ready = { status: "ready" };
          return ready;
        }
        return await plugin.checkHealth(hostCtx);
      }
      case "plugin/configUpdated": {
        if ("config" in params)
          hostCtx.config = asRecord(params.config);
        if ("secrets" in params)
          hostCtx.secrets = asStringMap(params.secrets);
        if ("proxyEnv" in params) {
          applyProxyEnv(asStringMap(params.proxyEnv), true);
        }
        const update = {
          config: hostCtx.config,
          secrets: hostCtx.secrets,
          proxyEnv: hostCtx.proxyEnv
        };
        for (const listener of [...configListeners]) {
          try {
            listener(update);
          } catch (err) {
            log("warn", `onConfigUpdated listener failed: ${String(err)}`);
          }
        }
        return { ok: true };
      }
      case "plugin/status": {
        if (!plugin.getStatus) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/status");
        }
        const opts = typeof params.refresh === "boolean" ? { refresh: params.refresh } : undefined;
        return await plugin.getStatus(hostCtx, opts);
      }
      case "plugin/action": {
        if (!plugin.runAction) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/action");
        }
        const actionId = requireString(params, "actionId");
        const actionParams = asRecord(params.params);
        return await plugin.runAction(hostCtx, actionId, actionParams, signal);
      }
      case "plugin/models": {
        if (!plugin.getModels) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/models");
        }
        const opts = typeof params.refresh === "boolean" ? { refresh: params.refresh } : undefined;
        return await plugin.getModels(hostCtx, opts);
      }
      case "plugin/quota": {
        if (!plugin.getQuota) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/quota");
        }
        const opts = typeof params.refresh === "boolean" ? { refresh: params.refresh } : undefined;
        return await plugin.getQuota(hostCtx, opts);
      }
      case "plugin/accounts": {
        if (!plugin.accounts) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/accounts");
        }
        const opts = typeof params.refresh === "boolean" ? { refresh: params.refresh } : undefined;
        return await plugin.accounts.list(hostCtx, opts);
      }
      case "plugin/accountAction": {
        const accounts = plugin.accounts;
        if (!accounts) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/accountAction");
        }
        const action = requireString(params, "action");
        let result;
        switch (action) {
          case "add": {
            if (!accounts.add) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: add");
            }
            result = await accounts.add(hostCtx, asRecord(params.params), signal);
            break;
          }
          case "remove": {
            if (!accounts.remove) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: remove");
            }
            const accountId = requireString(params, "accountId");
            accountBalancer?.forgetAccount(accountId);
            result = await accounts.remove(hostCtx, accountId, signal);
            break;
          }
          case "activate": {
            if (!accounts.activate) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: activate");
            }
            const accountId = requireString(params, "accountId");
            result = await accounts.activate(hostCtx, accountId, signal);
            if (result.ok !== false) {
              accountBalancer?.reset();
            }
            break;
          }
          case "setEnabled": {
            if (!accounts.setEnabled) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: setEnabled");
            }
            const accountId = requireString(params, "accountId");
            const enabled = Boolean(params.enabled);
            if (!enabled)
              accountBalancer?.forgetAccount(accountId);
            result = await accounts.setEnabled(hostCtx, accountId, enabled);
            break;
          }
          case "rename": {
            if (!accounts.rename) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: rename");
            }
            const accountId = requireString(params, "accountId");
            const label = requireString(params, "label");
            result = await accounts.rename(hostCtx, accountId, label);
            break;
          }
          case "reorder": {
            if (!accounts.reorder) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: reorder");
            }
            result = await accounts.reorder(hostCtx, asStringArray(params.order));
            break;
          }
          case "refreshQuota": {
            if (!accounts.refreshQuota) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: refreshQuota");
            }
            const accountId = typeof params.accountId === "string" && params.accountId.trim().length > 0 ? params.accountId.trim() : undefined;
            result = await accounts.refreshQuota(hostCtx, accountId, signal);
            break;
          }
          case "setBalance": {
            if (!accounts.setBalance) {
              throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Account action not supported: setBalance");
            }
            const strategy = requireString(params, "strategy");
            result = await accounts.setBalance(hostCtx, strategy);
            break;
          }
          default:
            throw new RpcMethodError(RPC_INVALID_PARAMS, `Unknown account action: ${action}`);
        }
        return result;
      }
      case "plugin/selectAccount": {
        if (!plugin.accounts) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/selectAccount");
        }
        const sessionId = typeof params.sessionId === "string" ? params.sessionId : undefined;
        const model = typeof params.model === "string" ? params.model : undefined;
        const strategy = typeof params.strategy === "string" ? params.strategy : undefined;
        const exclude = Array.isArray(params.exclude) ? asStringArray(params.exclude) : undefined;
        const peek = params.peek === true;
        return await resolveSessionAccount({
          sessionId,
          model,
          strategy,
          exclude,
          take: !peek
        });
      }
      case "plugin/auxiliaryPrompt": {
        if (!plugin.auxiliaryPrompt) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: plugin/auxiliaryPrompt");
        }
        const prompt = requireString(params, "prompt");
        const auxParams = {
          prompt,
          ...typeof params.systemPrompt === "string" ? { systemPrompt: params.systemPrompt } : {},
          ...typeof params.model === "string" ? { model: params.model } : {},
          ...typeof params.effort === "string" ? { effort: params.effort } : {},
          ...typeof params.maxTokens === "number" ? { maxTokens: params.maxTokens } : {},
          ...typeof params.cwd === "string" ? { cwd: params.cwd } : {}
        };
        return await plugin.auxiliaryPrompt(hostCtx, auxParams, signal);
      }
      case "plugin/forgetSession": {
        const sessionId = requireString(params, "sessionId");
        const remoteSessionId = typeof params.remoteSessionId === "string" ? params.remoteSessionId : undefined;
        await plugin.forgetSession?.(hostCtx, {
          sessionId,
          ...remoteSessionId !== undefined ? { remoteSessionId } : {}
        });
        return { ok: true };
      }
      case "plugin/syncCredentials": {
        if (!plugin.syncCredentials) {
          return { changed: false };
        }
        return await plugin.syncCredentials(hostCtx);
      }
      case "plugin/warm": {
        await plugin.warm?.(hostCtx);
        return { ok: true };
      }
      case "plugin/restoreSwarm": {
        const sessionId = requireString(params, "sessionId");
        const remoteSessionId = typeof params.remoteSessionId === "string" ? params.remoteSessionId : undefined;
        if (!plugin.restoreSwarm)
          return { snapshot: null };
        const snapshot = await plugin.restoreSwarm(hostCtx, {
          sessionId,
          ...remoteSessionId !== undefined ? { remoteSessionId } : {}
        });
        return { snapshot: snapshot ?? null };
      }
      case "plugin/readSwarmTranscript": {
        const conversationId = requireString(params, "conversationId");
        if (!plugin.readSwarmTranscript)
          return { steps: [] };
        const steps = await plugin.readSwarmTranscript(hostCtx, {
          conversationId
        });
        return { steps: Array.isArray(steps) ? steps : [] };
      }
      case "plugin/exportLocalCredentials": {
        if (!plugin.exportLocalCredentials)
          return { credentials: null };
        const credentials = await plugin.exportLocalCredentials(hostCtx);
        return { credentials: credentials ?? null };
      }
      case "catalog/projects": {
        if (!plugin.catalog)
          return { projects: [] };
        const projects = await plugin.catalog.projects(hostCtx);
        return { projects: Array.isArray(projects) ? projects : [] };
      }
      case "catalog/sessionsIn": {
        const cwd = requireString(params, "cwd");
        if (!plugin.catalog)
          return { sessions: [] };
        if (plugin.catalog.sessionsIn) {
          const found = await plugin.catalog.sessionsIn(cwd, hostCtx);
          return { sessions: Array.isArray(found) ? found : [] };
        }
        const projects = await plugin.catalog.projects(hostCtx);
        const match = projects.find((p) => p.path === cwd);
        return { sessions: match?.sessions ?? [] };
      }
      case "catalog/delete": {
        const id = requireString(params, "id");
        const cwd = typeof params.cwd === "string" ? params.cwd : undefined;
        await plugin.catalog?.delete?.(id, hostCtx, cwd);
        return { ok: true };
      }
      case "catalog/moveSessions": {
        const from = requireString(params, "from");
        const to = requireString(params, "to");
        if (!plugin.catalog?.moveSessions)
          return { moved: 0 };
        const moved = await plugin.catalog.moveSessions(from, to, hostCtx);
        return { moved: typeof moved === "number" ? moved : 0 };
      }
      case "session/create": {
        const instanceId = requireString(params, "instanceId");
        const existing = sessions.get(instanceId);
        if (existing) {
          sessions.delete(instanceId);
          await existing.session.dispose?.();
        }
        await createSessionEntry(instanceId, params);
        return { ok: true };
      }
      case "session/prepare": {
        const entry = getSession(params);
        await entry.session.prepare?.(entry.emit);
        return { ok: true };
      }
      case "session/release": {
        const entry = getSession(params);
        await entry.session.release?.();
        return { ok: true };
      }
      case "session/dispose": {
        const instanceId = requireString(params, "instanceId");
        const entry = sessions.get(instanceId);
        if (entry) {
          sessions.delete(instanceId);
          await entry.session.dispose?.();
        }
        return { ok: true };
      }
      case "session/restart": {
        const entry = getSession(params);
        if (entry.session.restart) {
          await entry.session.restart();
        } else {
          sessions.delete(entry.instanceId);
          await entry.session.dispose?.();
          await createSessionEntry(entry.instanceId, entry.createParams);
        }
        return { ok: true };
      }
      case "session/send": {
        const entry = getSession(params);
        const turnRaw = asRecord(params.turn);
        const turnId = requireString(turnRaw, "id");
        const turn = {
          id: turnId,
          text: typeof turnRaw.text === "string" ? turnRaw.text : "",
          mentions: Array.isArray(turnRaw.mentions) ? turnRaw.mentions.filter((m) => typeof m === "string") : undefined,
          images: Array.isArray(turnRaw.images) ? turnRaw.images : undefined,
          now: typeof turnRaw.now === "boolean" ? turnRaw.now : undefined,
          notes: Array.isArray(turnRaw.notes) ? turnRaw.notes.filter((n) => typeof n === "string") : undefined
        };
        try {
          await entry.session.send(turn, entry.emit);
        } catch (err) {
          if (entry.activeTurns.has(turnId)) {
            const msg = err instanceof Error ? err.message : String(err);
            entry.emit.notice(`${turnId}:error`, "error", msg);
            entry.emit.turnEnded(turnId, {
              interrupted: true,
              finishedAt: Date.now()
            });
          }
          throw err;
        }
        return { ok: true };
      }
      case "session/cancel": {
        const entry = getSession(params);
        await entry.session.cancel?.();
        return { ok: true };
      }
      case "session/answer": {
        const entry = getSession(params);
        const requestId = requireString(params, "requestId");
        const answer = asRecord(params.answer);
        await entry.session.answer?.(requestId, answer);
        return { ok: true };
      }
      case "session/select": {
        const entry = getSession(params);
        const kind = requireString(params, "kind");
        if (typeof params.id !== "string") {
          throw new RpcMethodError(RPC_INVALID_PARAMS, 'Missing or invalid string parameter "id"');
        }
        const id = params.id;
        const model = typeof params.model === "string" ? params.model : undefined;
        await entry.session.select?.(kind, id, model);
        return { ok: true };
      }
      case "session/suggestFiles": {
        const entry = getSession(params);
        const query = typeof params.query === "string" ? params.query : "";
        if (!entry.session.suggestFiles)
          return { files: [] };
        const items = await entry.session.suggestFiles(query);
        const files = (Array.isArray(items) ? items : []).map((item) => typeof item === "string" ? item : item?.path).filter((p) => typeof p === "string");
        return { files };
      }
      case "session/loadEarlier": {
        const entry = getSession(params);
        await entry.session.loadEarlier?.();
        return { ok: true };
      }
      case "session/rename": {
        const entry = getSession(params);
        const title = requireString(params, "title");
        await entry.session.rename?.(title);
        return { ok: true };
      }
      case "session/rewind": {
        const entry = getSession(params);
        const itemId = requireString(params, "itemId");
        const index = typeof params.index === "number" ? params.index : 0;
        const turns = typeof params.turns === "number" ? params.turns : 0;
        const lastSeen = typeof params.lastSeen === "string" ? params.lastSeen : undefined;
        if (!entry.session.rewind)
          return { rewound: false };
        const rewound = await entry.session.rewind({
          itemId,
          index,
          turns,
          lastSeen
        });
        return { rewound: Boolean(rewound) };
      }
      case "session/fork": {
        const entry = getSession(params);
        const before = typeof params.before === "string" ? params.before : undefined;
        const title = typeof params.title === "string" ? params.title : "";
        if (!entry.session.fork)
          return { session: null };
        const session = await entry.session.fork({ before, title });
        return { session: session ?? null };
      }
      case "session/revertChanges": {
        const entry = getSession(params);
        const sinceTurn = requireString(params, "sinceTurn");
        await entry.session.revertChanges?.(sinceTurn);
        return { ok: true };
      }
      case "session/stopTask": {
        const entry = getSession(params);
        const taskId = requireString(params, "taskId");
        await entry.session.stopTask?.(taskId);
        return { ok: true };
      }
      case "session/moveToBackground": {
        const entry = getSession(params);
        const toolUseId = requireString(params, "toolUseId");
        await entry.session.moveToBackground?.(toolUseId);
        return { ok: true };
      }
      case "session/cancelQueued": {
        const entry = getSession(params);
        const turnId = requireString(params, "turnId");
        if (!entry.session.cancelQueued)
          return { cancelled: false };
        const cancelled = await entry.session.cancelQueued(turnId);
        return { cancelled: Boolean(cancelled) };
      }
      case "session/sendQueuedNow": {
        const entry = getSession(params);
        const turnId = requireString(params, "turnId");
        await entry.session.sendQueuedNow?.(turnId);
        return { ok: true };
      }
      case "session/moveQueued": {
        const entry = getSession(params);
        const turnId = requireString(params, "turnId");
        const index = typeof params.index === "number" ? params.index : 0;
        await entry.session.moveQueued?.(turnId, index);
        return { ok: true };
      }
      case "session/startBuilding": {
        const entry = getSession(params);
        await entry.session.startBuilding?.();
        return { ok: true };
      }
      case "session/refreshUsage": {
        const entry = getSession(params);
        const force = params.force === true;
        await entry.session.refreshUsage?.(force);
        return { ok: true };
      }
      case "session/mcp": {
        const entry = getSession(params);
        const action = requireString(params, "action");
        const name = typeof params.name === "string" ? params.name : undefined;
        const enabled = typeof params.enabled === "boolean" ? params.enabled : undefined;
        const hostBindingId = "hostBindingId" in params ? requireString(params, "hostBindingId") : undefined;
        if (!entry.session.mcp)
          return { ok: true };
        const request = {
          action,
          name,
          enabled,
          ...hostBindingId !== undefined ? { hostBindingId } : {}
        };
        const result = await entry.session.mcp(request);
        if (action === "authenticate") {
          const url = typeof result === "string" ? result : result && typeof result === "object" && typeof result.url === "string" ? result.url : null;
          return { ok: true, url, result: result ?? null };
        }
        if (Array.isArray(result)) {
          return { ok: true, servers: result, result };
        }
        if (result && typeof result === "object" && "servers" in result && Array.isArray(result.servers)) {
          return {
            ok: true,
            servers: result.servers,
            result
          };
        }
        return { ok: true, result: result ?? null };
      }
      case "session/contextUsage": {
        const entry = getSession(params);
        if (!entry.session.contextUsage)
          return { usage: null };
        const usage = await entry.session.contextUsage();
        return { usage: usage ?? null };
      }
      case "session/rawControl": {
        const entry = getSession(params);
        const subtype = requireString(params, "subtype");
        const request = asRecord(params.request);
        const requestId = typeof params.requestId === "string" ? params.requestId : undefined;
        if (!entry.session.rawControl) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: session/rawControl");
        }
        const response = await entry.session.rawControl(subtype, request, requestId);
        return { response: response ?? null };
      }
      case "session/rawMessage": {
        const entry = getSession(params);
        if (!params.message || typeof params.message !== "object" || Array.isArray(params.message)) {
          throw new RpcMethodError(RPC_INVALID_PARAMS, 'Missing or invalid object parameter "message"');
        }
        if (!entry.session.rawMessage) {
          throw new RpcMethodError(RPC_METHOD_NOT_FOUND, "Method not supported: session/rawMessage");
        }
        await entry.session.rawMessage(params.message);
        return { ok: true };
      }
      case "session/setConfig": {
        const entry = getSession(params);
        const key = requireString(params, "key");
        await entry.session.setConfig?.(key, params.value);
        return { ok: true };
      }
      default:
        throw new RpcMethodError(RPC_METHOD_NOT_FOUND, `Method not found: ${method}`);
    }
  }
  function handleCancel(rawParams) {
    const params = asRecord(rawParams);
    const id = params.id;
    if (typeof id !== "string" && typeof id !== "number")
      return;
    const key = idKey(id);
    const call = inFlight.get(key);
    if (!call || call.cancelled)
      return;
    call.cancelled = true;
    inFlight.delete(key);
    try {
      call.controller.abort(new RpcMethodError(RPC_REQUEST_CANCELLED, "Request cancelled"));
    } catch {}
    sendError(id, RPC_REQUEST_CANCELLED, "Request cancelled");
  }
  async function handleRequest(id, method, params) {
    const key = idKey(id);
    const call = {
      id,
      cancelled: false,
      controller: new AbortController
    };
    inFlight.set(key, call);
    try {
      const result = await dispatch(method, params, call.controller.signal);
      if (!call.cancelled) {
        sendResult(id, result);
      }
    } catch (err) {
      if (!call.cancelled) {
        const formatted = formatError(err);
        sendError(id, formatted.code, formatted.message, formatted.data);
      }
    } finally {
      if (inFlight.get(key) === call) {
        inFlight.delete(key);
      }
    }
  }
  function handleLine(rawLine) {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    if (line.trim().length === 0)
      return;
    let parsed;
    try {
      parsed = JSON.parse(line);
    } catch (err) {
      sendError(null, RPC_PARSE_ERROR, `Parse error: ${String(err)}`);
      return;
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      sendError(null, RPC_INVALID_REQUEST, "Invalid JSON-RPC message");
      return;
    }
    const msg = parsed;
    const method = msg.method;
    const id = msg.id;
    if (typeof method !== "string") {
      if (typeof id !== "string" && typeof id !== "number")
        return;
      const pending = pendingHost.get(String(id));
      if (!pending)
        return;
      pendingHost.delete(String(id));
      if (pending.timer)
        clearTimeout(pending.timer);
      if (msg.error && typeof msg.error === "object") {
        const errObj = msg.error;
        const code = typeof errObj.code === "number" ? errObj.code : RPC_INTERNAL_ERROR;
        const message = typeof errObj.message === "string" ? errObj.message : "Host RPC error";
        pending.reject(new RpcMethodError(code, message, errObj.data));
      } else {
        pending.resolve(msg.result);
      }
      return;
    }
    if (id === undefined || id === null) {
      if (method === "$/cancel") {
        handleCancel(msg.params);
      } else {
        dispatch(method, msg.params, new AbortController().signal).catch((err) => {
          log("warn", `Notification "${method}" failed: ${String(err)}`);
        });
      }
      return;
    }
    if (typeof id !== "string" && typeof id !== "number") {
      sendError(null, RPC_INVALID_REQUEST, "Invalid JSON-RPC id");
      return;
    }
    handleRequest(id, method, msg.params);
  }
  let exitScheduled = false;
  async function handleExitSignal() {
    if (exitScheduled)
      return;
    exitScheduled = true;
    const hardExitTimer = setTimeout(() => {
      killAllTrackedProcessesSync();
      process2.exit(0);
    }, 4000);
    hardExitTimer.unref?.();
    try {
      await teardown();
    } finally {
      clearTimeout(hardExitTimer);
      killAllTrackedProcessesSync();
    }
    process2.exit(0);
  }
  process2.on("SIGTERM", () => {
    handleExitSignal();
  });
  process2.on("SIGINT", () => {
    handleExitSignal();
  });
  process2.on("SIGHUP", () => {
    handleExitSignal();
  });
  process2.on("beforeExit", () => {
    if (!exitScheduled && shuttingDown) {
      killAllTrackedProcessesSync();
    }
  });
  process2.on("exit", () => {
    killAllTrackedProcessesSync();
  });
  process2.on("unhandledRejection", (reason) => {
    const msg = reason instanceof Error ? reason.stack ?? reason.message : String(reason);
    writeStderr(`[kernel-host] Unhandled rejection: ${msg}
`);
    log("error", "Unhandled promise rejection in plugin", { message: msg });
  });
  process2.on("uncaughtException", (err) => {
    const msg = err.stack ?? err.message;
    writeStderr(`[kernel-host] Uncaught exception: ${msg}
`);
    log("error", "Uncaught exception in plugin", { message: msg });
  });
  const decoder = new TextDecoder("utf-8");
  const parts = [];
  let stdinClosed = false;
  const flush = (tail) => {
    if (parts.length === 0)
      return handleLine(tail);
    if (tail.length > 0)
      parts.push(tail);
    handleLine(parts.splice(0).join(""));
  };
  const onStdinEnded = () => {
    if (stdinClosed)
      return;
    stdinClosed = true;
    const tail = decoder.decode();
    if (parts.length > 0 || tail.length > 0)
      flush(tail);
    handleExitSignal();
  };
  process2.stdin.on("data", (chunk) => {
    const text = typeof chunk === "string" ? chunk : decoder.decode(chunk, { stream: true });
    let start = 0;
    let newlineIndex = text.indexOf(`
`);
    while (newlineIndex !== -1) {
      flush(text.slice(start, newlineIndex));
      start = newlineIndex + 1;
      newlineIndex = text.indexOf(`
`, start);
    }
    if (start < text.length)
      parts.push(text.slice(start));
  });
  process2.stdin.on("end", onStdinEnded);
  process2.stdin.on("close", onStdinEnded);
  process2.stdin.resume();
}
main().catch((err) => {
  const msg = err instanceof Error ? err.stack ?? err.message : String(err);
  writeStderr(`[kernel-host] Fatal startup error: ${msg}
`);
  process2.exit(1);
});
