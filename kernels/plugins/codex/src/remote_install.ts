import { createHash, randomUUID } from "node:crypto";
import { createReadStream, existsSync, renameSync } from "node:fs";
import { chmod, mkdir, open, readFile, stat, unlink } from "node:fs/promises";
import { dirname, join } from "node:path";
import { createGunzip } from "node:zlib";
import type { KernelHostContext } from "@baocode/kernel-sdk";
import { clearDefaultModeRequestUserInputArgCache } from "./connection.ts";
import { codexClientRegistry, normalizeComparePath } from "./shared_contracts.ts";

const REGISTRY = "https://registry.npmjs.org/@openai/codex/";
const MAX_METADATA_BYTES = 1 * 1024 * 1024;
// Real @openai/codex platform tarballs are ~148–166 MB compressed and ~389–436 MB unpacked.
export const MAX_ARCHIVE_BYTES = 320 * 1024 * 1024;
export const MAX_EXTRACTED_BYTES = 1024 * 1024 * 1024;
const MAX_TAR_PATH_BYTES = 64 * 1024;

function abortable<T>(promise: Promise<T>, signal: AbortSignal): Promise<T> {
  if (signal.aborted) return Promise.reject(signal.reason ?? new Error("Aborted"));
  return new Promise<T>((resolve, reject) => {
    const onAbort = () => reject(signal.reason ?? new Error("Aborted"));
    signal.addEventListener("abort", onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener("abort", onAbort);
        resolve(value);
      },
      (err) => {
        signal.removeEventListener("abort", onAbort);
        reject(err);
      },
    );
  });
}

// Remote ServerPlugins resolves a relative destination under its asset root.
// Never ask the host to write into a managed executable directory directly.
async function uploaded<T>(
  ctx: KernelHostContext,
  signal: AbortSignal,
  suffix: string,
  consume: (path: string) => Promise<T>,
  sha512?: string,
): Promise<T> {
  signal.throwIfAborted();
  const name = randomUUID() + (sha512 ? ".tgz" : ".json");
  const { path } = await abortable(
    ctx.downloadAsset({
      url: REGISTRY + suffix,
      destPath: "codex/" + name,
      allowedPrefixes: [REGISTRY],
      sha512,
    }),
    signal,
  );
  try {
    signal.throwIfAborted();
    const size = (await stat(path)).size;
    const maxSize = sha512 ? MAX_ARCHIVE_BYTES : MAX_METADATA_BYTES;
    if (!size || size > maxSize) throw Error("Invalid Codex asset size");
    if (sha512) {
      const hash = createHash("sha512");
      for await (const part of createReadStream(path)) {
        signal.throwIfAborted();
        hash.update(part);
      }
      if (hash.digest("hex") !== sha512) throw Error("Codex package integrity check failed");
    }
    return await consume(path);
  } finally {
    await unlink(path).catch(() => {});
  }
}

async function metadata(ctx: KernelHostContext, signal: AbortSignal, tag: string) {
  return uploaded(ctx, signal, tag, async (path) => {
    const meta = JSON.parse(await readFile(path, "utf8"));
    if (meta?.name !== "@openai/codex" || typeof meta.version !== "string")
      throw Error("Invalid Codex metadata");
    return meta as { version: string; dist?: { tarball?: string; integrity?: string } };
  });
}

export async function remoteVersion(ctx: KernelHostContext, signal: AbortSignal) {
  const { version } = await metadata(ctx, signal, "latest");
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw Error("Invalid stable Codex version");
  return version;
}

function readTarString(buf: Buffer, offset: number, length: number): string {
  const end = buf.indexOf(0, offset);
  const sliceEnd = end === -1 || end > offset + length ? offset + length : end;
  return buf.subarray(offset, sliceEnd).toString("utf8");
}

function readTarSize(buf: Buffer): number {
  const first = buf[124]!;
  // GNU base-256 encoding when the high bit is set.
  if ((first & 0x80) !== 0) {
    let size = BigInt(first & 0x7f);
    for (let i = 125; i < 136; i++) size = (size << 8n) | BigInt(buf[i]!);
    if (size < 0n || size > BigInt(MAX_EXTRACTED_BYTES)) {
      throw Error("Codex archive entry too large");
    }
    return Number(size);
  }
  const raw = readTarString(buf, 124, 12).trim();
  if (!raw) return 0;
  if (!/^[0-7]+$/.test(raw)) throw Error("Invalid Codex tar entry size");
  const parsed = Number.parseInt(raw, 8);
  if (!Number.isSafeInteger(parsed) || parsed < 0 || parsed > MAX_EXTRACTED_BYTES) {
    throw Error("Codex archive entry too large");
  }
  return parsed;
}

function parsePaxPath(data: Buffer): string | undefined {
  let offset = 0;
  while (offset < data.length) {
    const space = data.indexOf(0x20, offset);
    if (space === -1) break;
    const lenStr = data.subarray(offset, space).toString("ascii");
    const len = Number.parseInt(lenStr, 10);
    if (!Number.isInteger(len) || len <= 0 || offset + len > data.length) break;
    const record = data.subarray(space + 1, offset + len - 1).toString("utf8");
    const eq = record.indexOf("=");
    if (eq > 0 && record.slice(0, eq) === "path") return record.slice(eq + 1);
    offset += len;
  }
  return undefined;
}

async function writeFileStream(
  destination: string,
  write: (writeChunk: (chunk: Buffer) => Promise<void>) => Promise<void>,
): Promise<void> {
  // Use FileHandle + explicit `await handle.close()` instead of WriteStream's
  // `"finish"` event so the kernel write FD is guaranteed closed before returning
  // (preventing Linux `ETXTBSY` when a waiting process immediately spawns the binary).
  const handle = await open(destination, "w");
  let closed = false;
  try {
    await write(async (chunk) => {
      let offset = 0;
      while (offset < chunk.length) {
        const { bytesWritten } = await handle.write(chunk, offset, chunk.length - offset);
        if (bytesWritten <= 0) throw new Error("Short write while extracting Codex archive");
        offset += bytesWritten;
      }
    });
    await handle.close();
    closed = true;
  } catch (err) {
    if (!closed) await handle.close().catch(() => {});
    await unlink(destination).catch(() => {});
    throw err;
  }
}

/**
 * Streams a `.tgz` archive directly from disk to disk with bounded memory.
 * Only regular files matching `prefix` are materialized after strict path
 * validation; symlinks, hardlinks, devices and install scripts are ignored or
 * rejected.
 */
async function extractTarPrefixFromDisk(
  archivePath: string,
  prefix: string,
  root: string,
  signal: AbortSignal,
): Promise<void> {
  const source = createReadStream(archivePath);
  const gunzip = createGunzip();
  source.on("error", (err) => gunzip.destroy(err));
  const onAbort = () => {
    const reason = signal.reason instanceof Error ? signal.reason : new Error("Aborted");
    source.destroy(reason);
    gunzip.destroy(reason);
  };
  signal.addEventListener("abort", onAbort, { once: true });
  source.pipe(gunzip);

  const iterator = gunzip[Symbol.asyncIterator]();
  let carry: Buffer = Buffer.alloc(0);
  let carryOffset = 0;

  async function nextChunk(): Promise<Buffer | null> {
    signal.throwIfAborted();
    if (carryOffset < carry.length) {
      const rest = carry.subarray(carryOffset);
      carry = Buffer.alloc(0);
      carryOffset = 0;
      return rest;
    }
    const step = await iterator.next();
    if (step.done) return null;
    const value = step.value;
    return Buffer.isBuffer(value) ? value : Buffer.from(value);
  }

  async function readExact(count: number, allowEof = false): Promise<Buffer | null> {
    if (count === 0) return Buffer.alloc(0);
    const out = Buffer.allocUnsafe(count);
    let filled = 0;
    while (filled < count) {
      const chunk = await nextChunk();
      if (!chunk) {
        if (allowEof && filled === 0) return null;
        throw Error("Unexpected end of Codex archive");
      }
      const take = Math.min(chunk.length, count - filled);
      chunk.copy(out, filled, 0, take);
      filled += take;
      if (take < chunk.length) {
        carry = chunk;
        carryOffset = take;
      }
    }
    return out;
  }

  async function consumeExact(
    count: number,
    onChunk?: (chunk: Buffer) => Promise<void>,
  ): Promise<void> {
    let remaining = count;
    while (remaining > 0) {
      const chunk = await nextChunk();
      if (!chunk) throw Error("Unexpected end of Codex archive");
      const take = Math.min(chunk.length, remaining);
      if (onChunk) await onChunk(chunk.subarray(0, take));
      remaining -= take;
      if (take < chunk.length) {
        carry = chunk;
        carryOffset = take;
      }
    }
  }

  let total = 0;
  let paxPath: string | undefined;
  let gnuLongName: string | undefined;

  try {
    while (true) {
      const header = await readExact(512, true);
      if (!header) break;
      if (header.every((byte) => byte === 0)) break;

      const typeflag = String.fromCharCode(header[156]!);
      const size = readTarSize(header);
      const padding = (512 - (size % 512)) % 512;

      if (typeflag === "x") {
        if (size > MAX_TAR_PATH_BYTES) throw Error("Codex archive metadata too large");
        const paxData = (await readExact(size))!;
        await consumeExact(padding);
        const parsed = parsePaxPath(paxData);
        if (parsed) paxPath = parsed;
        continue;
      }
      if (typeflag === "g") {
        await consumeExact(size + padding);
        continue;
      }
      if (typeflag === "L") {
        if (size > MAX_TAR_PATH_BYTES) throw Error("Codex archive path too large");
        const nameData = (await readExact(size))!;
        await consumeExact(padding);
        const nul = nameData.indexOf(0);
        gnuLongName = nameData.subarray(0, nul === -1 ? nameData.length : nul).toString("utf8");
        continue;
      }

      const rawName = readTarString(header, 0, 100);
      const ustarPrefix = readTarString(header, 345, 155);
      const name = paxPath ?? gnuLongName ?? (ustarPrefix ? `${ustarPrefix}/${rawName}` : rawName);
      paxPath = undefined;
      gnuLongName = undefined;

      if (!name.startsWith(prefix)) {
        await consumeExact(size + padding);
        continue;
      }

      const relative = name.slice(prefix.length);
      if (typeflag === "5") {
        await consumeExact(size + padding);
        continue;
      }
      if (typeflag !== "0" && typeflag !== "\0") {
        throw Error("Unsafe Codex archive entry type");
      }
      if (
        !relative ||
        !relative
          .split("/")
          .every((segment) => /^[a-zA-Z0-9_.+-]+$/.test(segment) && segment !== "." && segment !== "..")
      ) {
        throw Error("Unsafe Codex archive path");
      }

      total += size;
      if (total > MAX_EXTRACTED_BYTES) throw Error("Codex archive too large");

      const destination = join(root, relative);
      await mkdir(dirname(destination), { recursive: true });
      await writeFileStream(destination, (writeChunk) => consumeExact(size, writeChunk));
      await consumeExact(padding);
      if (/^(bin|codex-path)\//.test(relative) || relative.includes("/bin/")) {
        await chmod(destination, 0o755);
      }
    }
  } finally {
    signal.removeEventListener("abort", onAbort);
    source.destroy();
    gunzip.destroy();
  }
}

/**
 * Acquires the maintenance lock on the managed CLI root, stops any running
 * Codex clients using it to prevent Windows `EPERM`,
 * blocks new spawns while `fn` runs, and clears feature-flag caches afterward.
 */
export async function withManagedCliMaintenanceLock<T>(
  managedRoot: string,
  fn: () => Promise<T>,
): Promise<T> {
  return codexClientRegistry.withMaintenanceLock({ binaryPath: managedRoot }, async () => {
    const result = await fn();
    clearDefaultModeRequestUserInputArgCache(managedRoot);
    return result;
  });
}

/** Atomically replaces `managedRoot` with `nextDir` under the maintenance lock, rolling back on failure. */
export async function replaceManagedCliDirectory(
  managedRoot: string,
  nextDir: string,
  backupDir: string,
): Promise<{ keepBackup: boolean }> {
  return withManagedCliMaintenanceLock(managedRoot, async () => {
    let keepBackup = false;
    if (existsSync(managedRoot)) renameSync(managedRoot, backupDir);
    try {
      renameSync(nextDir, managedRoot);
      return { keepBackup };
    } catch (err) {
      if (existsSync(backupDir)) {
        keepBackup = true;
        renameSync(backupDir, managedRoot);
        keepBackup = false;
      }
      throw err;
    }
  });
}

async function withExtractionLock<T>(
  managedRoot: string | undefined,
  extractRoot: string,
  fn: () => Promise<T>,
): Promise<T> {
  const normManaged = normalizeComparePath(managedRoot);
  const normExtract = normalizeComparePath(extractRoot);
  if (!normManaged || normManaged === normExtract) {
    return withManagedCliMaintenanceLock(extractRoot, fn);
  }
  const sep = process.platform === "win32" ? "\\" : "/";
  if (normExtract.startsWith(normManaged + sep)) {
    // extractRoot is nested inside managedRoot; locking managedRoot covers both without deadlock.
    return withManagedCliMaintenanceLock(managedRoot!, fn);
  }
  if (normManaged.startsWith(normExtract + sep)) {
    // managedRoot is nested inside extractRoot; locking extractRoot covers both without deadlock.
    return withManagedCliMaintenanceLock(extractRoot, fn);
  }
  // Disjoint paths: lock in canonical order to prevent AB-BA deadlocks across concurrent updates.
  if (normManaged < normExtract) {
    return withManagedCliMaintenanceLock(managedRoot!, () =>
      codexClientRegistry.withMaintenanceLock({ binaryPath: extractRoot }, fn),
    );
  }
  return codexClientRegistry.withMaintenanceLock({ binaryPath: extractRoot }, () =>
    withManagedCliMaintenanceLock(managedRoot!, fn),
  );
}

/** A remote host may have neither npm nor registry access. The official
 * platform package includes native helpers and runs without a node shim. */
export async function stageRemote(ctx: KernelHostContext, root: string, signal: AbortSignal) {
  const cpu = process.arch === "arm64" ? "aarch64" : process.arch === "x64" ? "x86_64" : null;
  const os =
    process.platform === "darwin"
      ? "apple-darwin"
      : process.platform === "linux"
        ? "unknown-linux-musl"
        : process.platform === "win32"
          ? "pc-windows-msvc"
          : null;
  if (!cpu || !os) throw Error("Unsupported Codex platform");
  const version = await remoteVersion(ctx, signal);
  const tag = version + "-" + process.platform + "-" + process.arch;
  const meta = await metadata(ctx, signal, tag);
  const suffix = "-/codex-" + tag + ".tgz";
  const sri = meta.dist?.integrity?.match(/^sha512-([A-Za-z0-9+/]{86}==)$/);
  if (meta.version !== tag || meta.dist?.tarball !== REGISTRY + suffix || !sri)
    throw Error("Unexpected Codex distribution");
  const digest = Buffer.from(sri[1], "base64").toString("hex");
  const prefix = "package/vendor/" + cpu + "-" + os + "/";
  const managedRoot = ctx.pluginDataDir ? join(ctx.pluginDataDir, "codex-cli") : undefined;
  await uploaded(
    ctx,
    signal,
    suffix,
    (path) =>
      withExtractionLock(managedRoot, root, () =>
        extractTarPrefixFromDisk(path, prefix, root, signal),
      ),
    digest,
  );
  return version;
}
