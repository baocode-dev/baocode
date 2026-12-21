import { createHash } from "node:crypto";
import {
  chmodSync,
  closeSync,
  constants as fsConstants,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  renameSync,
  statSync,
  unlinkSync,
  utimesSync,
  writeSync,
} from "node:fs";
import path from "node:path";
import type { CredentialSyncResult } from "@baocode/kernel-sdk";
import {
  appHome,
  isLinuxPlatform,
  isMacPlatform,
  isWindowsPlatform,
} from "./release.ts";

/** Outcome of synchronizing Antigravity OAuth credentials. */
export type AgyCredentialSyncResult = CredentialSyncResult;

export const UNCHANGED_CREDENTIAL_SYNC: AgyCredentialSyncResult = Object.freeze({
  changed: false,
  switched: false,
});

/** Snapshot of the local Antigravity OAuth credential identity. */
export interface LocalAgyCredential {
  fingerprint: string;
  email: string | null;
}

/** Marker file written in `<root>` on explicit sign-out. */
export const SIGNED_OUT_MARKER_NAME = ".signed-out";

export const PRIMARY_TOKEN_RELATIVE = "antigravity-cli/antigravity-oauth-token";
export const UNIFIED_TOKEN_RELATIVE =
  "antigravity-cli/antigravity-oauth-token-unified";
export const UNIFIED_SESSION_RELATIVE =
  "antigravity-cli/antigravity-oauth-token-unified-session";
export const COMPANION_TOKEN_RELATIVE = "jetski-standalone-oauth-token";

const KEYCHAIN_MDAT_PATTERN =
  /"mdat"<timedate>=(?:0x[0-9A-Fa-f]+\s+)?"([^"]+)"/;
const SHA256_HEX_PATTERN = /^[0-9a-f]{64}$/;

/**
 * Masks an email address for UI notices (e.g. `alice.smith@gmail.com` ->
 * `al***th@gmail.com`, `bob@gmail.com` -> `b***@gmail.com`,
 * `abcd@gmail.com` -> `a***d@gmail.com`).
 */
export function maskEmail(email: string): string {
  const trimmed = email.trim();
  const at = trimmed.indexOf("@");
  if (at <= 0 || at >= trimmed.length - 1) return trimmed;
  const local = trimmed.slice(0, at);
  const domain = trimmed.slice(at);
  let masked: string;
  if (local.length <= 3) {
    masked = `${local[0]}***`;
  } else if (local.length === 4) {
    masked = `${local[0]}***${local[3]}`;
  } else {
    masked = `${local.slice(0, 2)}***${local.slice(local.length - 2)}`;
  }
  return `${masked}${domain}`;
}

/**
 * Extracts the `email` claim from a JWT `id_token` payload (used by third-party
 * account switchers such as Cockpit Tools that store `id_token` instead of
 * `id_token_email`). Does not verify signatures or retain the token.
 */
export function extractJwtEmail(token: unknown): string | null {
  if (typeof token !== "string") return null;
  const parts = token.trim().split(".");
  if (parts.length < 2 || !parts[1]) return null;
  try {
    const raw = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const padded = raw.padEnd(Math.ceil(raw.length / 4) * 4, "=");
    const json = Buffer.from(padded, "base64").toString("utf8");
    const decoded = JSON.parse(json) as unknown;
    if (decoded && typeof decoded === "object" && !Array.isArray(decoded)) {
      const email = (decoded as Record<string, unknown>).email;
      if (typeof email === "string") {
        const trimmed = email.trim();
        return trimmed.length > 0 ? trimmed : null;
      }
    }
  } catch {
    // Ignore malformed JWT payloads.
  }
  return null;
}

function sha256Hex(data: Uint8Array | Buffer | string): string {
  return createHash("sha256").update(data).digest("hex");
}

/**
 * Parses an Antigravity OAuth token JSON payload into a stable SHA-256
 * fingerprint of `(id_token_email, refresh_token)` and the email when present.
 * Using `(email, refresh_token)` rather than the full blob keeps periodic
 * `access_token` refreshes on the same fingerprint while switching accounts
 * produces a new one.
 */
export function parseAgyCredentialJson(
  bytes: Uint8Array | Buffer,
): LocalAgyCredential {
  try {
    const text = Buffer.from(bytes).toString("utf8");
    const decoded = JSON.parse(text) as unknown;
    if (decoded && typeof decoded === "object" && !Array.isArray(decoded)) {
      const obj = decoded as Record<string, unknown>;
      const rawEmail =
        typeof obj.id_token_email === "string" ? obj.id_token_email.trim() : "";
      const email = rawEmail || extractJwtEmail(obj.id_token) || "";
      const tokenObj = obj.token;
      const refresh =
        tokenObj &&
        typeof tokenObj === "object" &&
        !Array.isArray(tokenObj) &&
        typeof (tokenObj as Record<string, unknown>).refresh_token === "string"
          ? ((tokenObj as Record<string, unknown>).refresh_token as string).trim()
          : "";
      if (email.length > 0 || refresh.length > 0) {
        return {
          fingerprint: sha256Hex(`${email}\n${refresh}`),
          email: email.length > 0 ? email : null,
        };
      }
    }
  } catch {
    // Fall back to hashing raw bytes for non-JSON payloads.
  }
  return { fingerprint: sha256Hex(bytes), email: null };
}

/** Extracts `mdat` from `security find-generic-password` output (without `-w`). */
export function parseMacOsKeychainMdat(output: string): string | null {
  const match = KEYCHAIN_MDAT_PATTERN.exec(output);
  if (!match || !match[1]) return null;
  const value = match[1].replace(/\\000/g, "").trim();
  return value.length > 0 ? value : null;
}

/**
 * Reads macOS Keychain metadata (`mdat`) for `gemini` / `antigravity` without
 * `-w`, avoiding any interactive Keychain prompt.
 */
export async function readMacOsKeychainAgyMetadata(opts?: {
  timeoutMs?: number;
  securityBin?: string;
}): Promise<LocalAgyCredential | null> {
  const timeoutMs = opts?.timeoutMs ?? 2_000;
  const bin = opts?.securityBin ?? "/usr/bin/security";
  try {
    const proc = Bun.spawn(
      [bin, "find-generic-password", "-s", "gemini", "-a", "antigravity"],
      { stdin: "ignore", stdout: "pipe", stderr: "pipe" },
    );
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      try {
        proc.kill("SIGKILL");
      } catch {
        // Ignore.
      }
    }, timeoutMs);
    timer.unref?.();
    try {
      const [stdout, stderr, exitCode] = await Promise.all([
        new Response(proc.stdout).text(),
        new Response(proc.stderr).text(),
        proc.exited,
      ]);
      if (timedOut || exitCode !== 0) return null;
      const mdat = parseMacOsKeychainMdat(`${stdout}\n${stderr}`);
      if (!mdat) return null;
      return { fingerprint: `keychain-mdat:${mdat}`, email: null };
    } finally {
      clearTimeout(timer);
    }
  } catch {
    return null;
  }
}

let cachedAdvapi32:
  | {
      ffi: typeof import("bun:ffi");
      symbols: {
        CredReadW: (
          target: ReturnType<typeof import("bun:ffi").ptr>,
          type: number,
          flags: number,
          out: ReturnType<typeof import("bun:ffi").ptr>,
        ) => number;
        CredFree: (ptr: unknown) => void;
      };
    }
  | null
  | undefined;

async function getAdvapi32() {
  if (cachedAdvapi32 !== undefined) return cachedAdvapi32;
  try {
    const ffi = await import("bun:ffi");
    const lib = ffi.dlopen("advapi32.dll", {
      CredReadW: {
        args: [ffi.FFIType.ptr, ffi.FFIType.u32, ffi.FFIType.u32, ffi.FFIType.ptr],
        returns: ffi.FFIType.i32,
      },
      CredFree: {
        args: [ffi.FFIType.ptr],
        returns: ffi.FFIType.void,
      },
    });
    cachedAdvapi32 = {
      ffi,
      symbols: lib.symbols as unknown as NonNullable<typeof cachedAdvapi32>["symbols"],
    };
  } catch {
    cachedAdvapi32 = null;
  }
  return cachedAdvapi32;
}

/**
 * Reads raw Generic Credential bytes from Windows Credential Manager via
 * `advapi32.dll` `CredReadW` without any prompt or subprocess. Returns `null`
 * on non-Windows or when absent.
 */
export async function readWindowsAgyCredentialBytes(
  target = "gemini:antigravity",
  platform: string = process.platform,
): Promise<Uint8Array | null> {
  if (!isWindowsPlatform(platform)) return null;
  try {
    const loaded = await getAdvapi32();
    if (!loaded) return null;
    const { ffi, symbols } = loaded;
    const targetBuf = Buffer.from(`${target}\0`, "utf16le");
    const outBuf = new BigUint64Array(1);
    const CRED_TYPE_GENERIC = 1;
    const ok = symbols.CredReadW(
      ffi.ptr(targetBuf),
      CRED_TYPE_GENERIC,
      0,
      ffi.ptr(outBuf),
    );
    if (ok === 0) return null;
    const credAddr = outBuf[0]!;
    if (credAddr === 0n) return null;
    const credPtr = Number(credAddr) as unknown as Parameters<
      typeof ffi.read.u32
    >[0];
    try {
      // CREDENTIALW layout on 64-bit Windows:
      // offset 32: DWORD CredentialBlobSize (u32)
      // offset 40: LPBYTE CredentialBlob (u64 pointer)
      const size = ffi.read.u32(credPtr, 32);
      const blobAddr = ffi.read.ptr(credPtr, 40);
      if (size <= 0 || !blobAddr) return null;
      const view = new Uint8Array(
        ffi.toArrayBuffer(blobAddr as unknown as Parameters<typeof ffi.toArrayBuffer>[0], 0, size),
      );
      return new Uint8Array(view);
    } finally {
      symbols.CredFree(credPtr);
    }
  } catch {
    return null;
  }
}

export async function readWindowsAgyCredential(
  target = "gemini:antigravity",
  platform: string = process.platform,
): Promise<LocalAgyCredential | null> {
  const bytes = await readWindowsAgyCredentialBytes(target, platform);
  if (!bytes || bytes.byteLength === 0) return null;
  return parseAgyCredentialJson(bytes);
}

/**
 * Reads the newest non-empty `antigravity-oauth-token` file between
 * `geminiDir` and `<HOME>/.gemini`.
 */
export function readFileAgyCredential(opts: {
  environment: Record<string, string | undefined>;
  geminiDir: string;
  isWindows?: boolean;
}): LocalAgyCredential | null {
  const hit = readNewestPrimaryTokenFile(opts);
  if (!hit) return null;
  return parseAgyCredentialJson(hit.bytes);
}

function readNewestPrimaryTokenFile(opts: {
  environment: Record<string, string | undefined>;
  geminiDir: string;
  isWindows?: boolean;
}): { file: string; bytes: Buffer; modifiedMs: number } | null {
  const win = opts.isWindows ?? isWindowsPlatform();
  const userHome = appHome(opts.environment, win).trim();
  const relParts = PRIMARY_TOKEN_RELATIVE.split("/");
  const candidates: string[] = [];
  if (opts.geminiDir.trim()) {
    candidates.push(path.join(opts.geminiDir, ...relParts));
  }
  if (userHome) {
    candidates.push(path.join(userHome, ".gemini", ...relParts));
  }

  let newest: string | null = null;
  let newestModifiedMs = -Infinity;
  for (const file of candidates) {
    try {
      if (!existsSync(file)) continue;
      const st = statSync(file);
      if (!st.isFile() || st.size <= 0) continue;
      if (newest === null || st.mtimeMs > newestModifiedMs) {
        newest = file;
        newestModifiedMs = st.mtimeMs;
      }
    } catch {
      // Ignore transient filesystem errors.
    }
  }
  if (!newest) return null;
  try {
    const bytes = readFileSync(newest);
    if (bytes.byteLength === 0) return null;
    return { file: newest, bytes, modifiedMs: newestModifiedMs };
  } catch {
    return null;
  }
}

export interface ProbeLocalCredentialOptions {
  environment: Record<string, string | undefined>;
  geminiDir: string;
  platform?: string;
  readWindows?: () => Promise<LocalAgyCredential | null>;
  readMacOsKeychain?: () => Promise<LocalAgyCredential | null>;
}

/**
 * Probes the current local Antigravity credential identity without prompting
 * the user or spawning `antigravity`.
 */
export async function probeLocalAgyCredential(
  opts: ProbeLocalCredentialOptions,
): Promise<LocalAgyCredential | null> {
  const platform = opts.platform ?? process.platform;
  const win = isWindowsPlatform(platform);
  if (win) {
    const winCred = await (opts.readWindows
      ? opts.readWindows()
      : readWindowsAgyCredential("gemini:antigravity", platform));
    if (winCred) return winCred;
    return readFileAgyCredential({
      environment: opts.environment,
      geminiDir: opts.geminiDir,
      isWindows: true,
    });
  }
  if (isMacPlatform(platform) && !usesFileTokenStorage(opts.environment, false)) {
    return opts.readMacOsKeychain
      ? opts.readMacOsKeychain()
      : readMacOsKeychainAgyMetadata();
  }
  return readFileAgyCredential({
    environment: opts.environment,
    geminiDir: opts.geminiDir,
    isWindows: false,
  });
}

/**
 * Whether `antigravity` uses file-based OAuth token storage under `environment`
 * rather than the OS keyring (`AGY_CLI_FORCE_FILE_TOKEN_STORAGE` on all
 * platforms, or POSIX SSH session).
 */
export function usesFileTokenStorage(
  environment: Record<string, string | undefined>,
  isWindows: boolean = isWindowsPlatform(),
): boolean {
  for (const [key, value] of Object.entries(environment)) {
    const upper = key.toUpperCase();
    const trimmed = (value ?? "").trim().toLowerCase();
    if (
      upper === "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" &&
      trimmed.length > 0 &&
      trimmed !== "0" &&
      trimmed !== "false"
    ) {
      return true;
    }
  }
  if (isWindows) return false;
  for (const key of ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"]) {
    if ((environment[key] ?? "").trim().length > 0) return true;
  }
  return false;
}

export function accountFingerprint(email: string | null | undefined): string | null {
  const normalized = email?.trim().toLowerCase();
  if (!normalized) return null;
  return sha256Hex(normalized);
}

function readSignedOutAccount(markerPath: string): string | null {
  try {
    const decoded = JSON.parse(readFileSync(markerPath, "utf8")) as unknown;
    if (decoded && typeof decoded === "object" && !Array.isArray(decoded)) {
      const account = (decoded as Record<string, unknown>).account;
      if (typeof account === "string" && SHA256_HEX_PATTERN.test(account)) {
        return account;
      }
    }
  } catch {
    // Older or unreadable markers require explicit sign-in.
  }
  return null;
}

export function readTargetTokenMeta(geminiDir: string): LocalAgyCredential | null {
  try {
    const file = path.join(geminiDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    if (!existsSync(file)) return null;
    const bytes = readFileSync(file);
    if (bytes.byteLength === 0) return null;
    return parseAgyCredentialJson(bytes);
  } catch {
    return null;
  }
}

function defaultRestrictFile(filePath: string): boolean {
  try {
    chmodSync(filePath, 0o600);
    return true;
  } catch {
    return false;
  }
}

/**
 * Atomically writes `bytes` to `targetPath` with `0o600` permissions on POSIX,
 * preserving `minModifiedMs` when newer than the newly created file's mtime.
 */
export function writePrivateFile(
  targetPath: string,
  bytes: Uint8Array | Buffer,
  opts?: {
    minModifiedMs?: number;
    isWindows?: boolean;
    restrictFile?: (filePath: string) => boolean;
  },
): void {
  const win = opts?.isWindows ?? isWindowsPlatform();
  mkdirSync(path.dirname(targetPath), { recursive: true });
  const tempPath = `${targetPath}.tmp.${process.pid}.${Date.now()}.${Math.random()
    .toString(36)
    .slice(2, 8)}`;
  try {
    const flags =
      fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL;
    const fd = openSync(tempPath, flags, win ? 0o666 : 0o600);
    try {
      if (!win && opts?.restrictFile) {
        if (!opts.restrictFile(tempPath)) {
          throw new Error("Cannot set private file permissions");
        }
      } else if (!win) {
        if (!defaultRestrictFile(tempPath)) {
          throw new Error("Cannot set private file permissions");
        }
      }
      let offset = 0;
      while (offset < bytes.byteLength) {
        offset += writeSync(fd, bytes, offset, bytes.byteLength - offset);
      }
    } finally {
      closeSync(fd);
    }
    if (opts?.minModifiedMs !== undefined) {
      const st = statSync(tempPath);
      if (opts.minModifiedMs > st.mtimeMs) {
        const sec = opts.minModifiedMs / 1000;
        utimesSync(tempPath, sec, sec);
      }
    }
    renameSync(tempPath, targetPath);
  } catch (error) {
    try {
      if (existsSync(tempPath)) unlinkSync(tempPath);
    } catch {
      // Best-effort cleanup.
    }
    throw error;
  }
}

function resolveSourceToken(opts: {
  userHome: string;
  geminiDir?: string;
}): { file: string; bytes: Buffer; modifiedMs: number } | null {
  const normalizedGemini = opts.geminiDir?.trim()
    ? path.normalize(opts.geminiDir)
    : null;
  const sourceDir = opts.userHome ? path.join(opts.userHome, ".gemini") : null;

  if (
    sourceDir &&
    (!normalizedGemini || path.normalize(sourceDir) !== normalizedGemini)
  ) {
    const primary = path.join(sourceDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    if (existsSync(primary)) {
      const bytes = readFileSync(primary);
      if (bytes.byteLength > 0) {
        return { file: primary, bytes, modifiedMs: statSync(primary).mtimeMs };
      }
    }
  }

  const companionCandidates: string[] = [];
  if (sourceDir) {
    companionCandidates.push(path.join(sourceDir, COMPANION_TOKEN_RELATIVE));
  }
  if (
    normalizedGemini &&
    (!sourceDir || path.normalize(sourceDir) !== normalizedGemini)
  ) {
    companionCandidates.push(
      path.join(normalizedGemini, COMPANION_TOKEN_RELATIVE),
    );
  }

  let newest: { file: string; bytes: Buffer; modifiedMs: number } | null = null;
  for (const candidate of companionCandidates) {
    if (!existsSync(candidate)) continue;
    const bytes = readFileSync(candidate);
    if (bytes.byteLength === 0) continue;
    const modifiedMs = statSync(candidate).mtimeMs;
    if (!newest || modifiedMs > newest.modifiedMs) {
      newest = { file: candidate, bytes, modifiedMs };
    }
  }
  return newest;
}

/**
 * Syncs `~/.gemini` file-based OAuth tokens (falling back to the newest
 * `jetski-standalone-oauth-token`) into BaoCode's isolated `geminiDir`.
 */
export function syncUserFileTokens(opts: {
  environment: Record<string, string | undefined>;
  geminiDir: string;
  root: string;
  isWindows?: boolean;
  restrictFile?: (filePath: string) => boolean;
}): AgyCredentialSyncResult {
  const win = opts.isWindows ?? isWindowsPlatform();
  if (!usesFileTokenStorage(opts.environment, win)) {
    return UNCHANGED_CREDENTIAL_SYNC;
  }
  const userHome = appHome(opts.environment, win).trim();
  const sourceDir = userHome ? path.join(userHome, ".gemini") : "";

  try {
    const resolved = resolveSourceToken({
      userHome,
      geminiDir: opts.geminiDir,
    });
    if (!resolved) return UNCHANGED_CREDENTIAL_SYNC;
    const sourceMeta = parseAgyCredentialJson(resolved.bytes);
    const sourceModifiedMs = resolved.modifiedMs;

    const marker = path.join(opts.root, SIGNED_OUT_MARKER_NAME);
    const signedOut = existsSync(marker);
    if (signedOut) {
      const previous = readSignedOutAccount(marker);
      const incoming = accountFingerprint(sourceMeta.email);
      const markerModifiedMs = statSync(marker).mtimeMs;
      if (
        previous === null ||
        incoming === null ||
        previous === incoming ||
        sourceModifiedMs <= markerModifiedMs
      ) {
        return UNCHANGED_CREDENTIAL_SYNC;
      }
    }

    const targetToken = path.join(
      opts.geminiDir,
      ...PRIMARY_TOKEN_RELATIVE.split("/"),
    );
    let hadExisting = false;
    if (existsSync(targetToken)) {
      const targetBytes = readFileSync(targetToken);
      if (targetBytes.byteLength > 0) {
        hadExisting = true;
        const targetMeta = parseAgyCredentialJson(targetBytes);
        if (targetMeta.fingerprint === sourceMeta.fingerprint) {
          return UNCHANGED_CREDENTIAL_SYNC;
        }
        if (sourceModifiedMs <= statSync(targetToken).mtimeMs) {
          return UNCHANGED_CREDENTIAL_SYNC;
        }
      }
    }

    writePrivateFile(targetToken, resolved.bytes, {
      minModifiedMs: sourceModifiedMs,
      isWindows: win,
      restrictFile: opts.restrictFile,
    });
    if (signedOut) clearSignedOut(opts.root);

    try {
      if (sourceDir) {
        const sourceCompanion = path.join(sourceDir, COMPANION_TOKEN_RELATIVE);
        const targetCompanion = path.join(
          opts.geminiDir,
          COMPANION_TOKEN_RELATIVE,
        );
        const resolvedFromTargetCompanion =
          path.normalize(resolved.file) === path.normalize(targetCompanion);
        if (
          !resolvedFromTargetCompanion &&
          path.normalize(sourceCompanion) !== path.normalize(targetCompanion) &&
          existsSync(sourceCompanion)
        ) {
          const modifiedMs = statSync(sourceCompanion).mtimeMs;
          const shouldCopy =
            !existsSync(targetCompanion) ||
            statSync(targetCompanion).size === 0 ||
            modifiedMs > statSync(targetCompanion).mtimeMs;
          if (shouldCopy) {
            const companionBytes = readFileSync(sourceCompanion);
            if (companionBytes.byteLength > 0) {
              writePrivateFile(targetCompanion, companionBytes, {
                minModifiedMs: modifiedMs,
                isWindows: win,
                restrictFile: opts.restrictFile,
              });
            }
          }
        }
      }
    } catch {
      // Optional companion failure does not undo the primary sync.
    }

    return {
      changed: true,
      switched: hadExisting,
      account: sourceMeta.email,
      fingerprint: sourceMeta.fingerprint,
    };
  } catch {
    return UNCHANGED_CREDENTIAL_SYNC;
  }
}

/** Records an explicit sign-out marker in `root`. */
export function markSignedOut(opts: {
  environment: Record<string, string | undefined>;
  root: string;
  geminiDir: string;
  isWindows?: boolean;
}): void {
  const win = opts.isWindows ?? isWindowsPlatform();
  const account = usesFileTokenStorage(opts.environment, win)
    ? accountFingerprint(readTargetTokenMeta(opts.geminiDir)?.email)
    : null;
  writePrivateFile(
    path.join(opts.root, SIGNED_OUT_MARKER_NAME),
    Buffer.from(JSON.stringify({ account }), "utf8"),
    { isWindows: win },
  );
}

/** Clears any `.signed-out` marker in `root`. */
export function clearSignedOut(root: string): void {
  try {
    const marker = path.join(root, SIGNED_OUT_MARKER_NAME);
    if (existsSync(marker)) unlinkSync(marker);
  } catch {
    // Best-effort cleanup.
  }
}

/**
 * Merges base and extra environments, forces `AGY_CLI_DISABLE_AUTO_UPDATE=true`,
 * sets `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` when `forceFileTokenStorage` is
 * requested (or on headless Linux so D-Bus keyring probes do not hang).
 */
export function buildProcessEnvironment(
  base: Record<string, string | undefined>,
  extra: Record<string, string | undefined> = {},
  opts?: { isLinux?: boolean; forceFileTokenStorage?: boolean },
): Record<string, string> {
  const merged: Record<string, string> = {};
  const stripForceKeys = opts?.forceFileTokenStorage === true;
  for (const [k, v] of Object.entries(base)) {
    if (v === undefined) continue;
    if (stripForceKeys) {
      const upper = k.toUpperCase();
      if (
        upper === "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" ||
        upper === "AGY_ACP_FORCE_FILE_STORAGE"
      ) {
        continue;
      }
    }
    merged[k] = v;
  }
  for (const [k, v] of Object.entries(extra)) {
    if (v !== undefined) merged[k] = v;
  }
  merged.AGY_CLI_DISABLE_AUTO_UPDATE = "true";
  if (opts?.forceFileTokenStorage) {
    merged.AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1";
    merged.AGY_ACP_FORCE_FILE_STORAGE = "1";
    return merged;
  }
  const linux = opts?.isLinux ?? isLinuxPlatform();
  if (
    linux &&
    !(merged.AGY_CLI_FORCE_FILE_TOKEN_STORAGE ?? "") &&
    !(merged.DISPLAY ?? "") &&
    !(merged.WAYLAND_DISPLAY ?? "")
  ) {
    merged.AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1";
  }
  return merged;
}

export interface ExportedAgyCredentials {
  version: 1;
  format: "antigravity-oauth-token";
  tokenBase64: string;
  companionBase64?: string;
  account: string | null;
  fingerprint: string;
  modifiedAt: number;
  [key: string]: unknown;
}

/**
 * Exports local Antigravity OAuth credentials for forwarding to a remote SSH
 * host (zero interactive Keychain prompts: reads file-based tokens on POSIX or
 * Windows Credential Manager via `CredReadW`). Returns `null` when unavailable.
 */
export async function exportLocalCredentials(opts: {
  environment: Record<string, string | undefined>;
  geminiDir: string;
  platform?: string;
  readWindowsBytes?: () => Promise<Uint8Array | null>;
}): Promise<ExportedAgyCredentials | null> {
  const platform = opts.platform ?? process.platform;
  const win = isWindowsPlatform(platform);

  let primaryBytes: Uint8Array | null = null;
  let modifiedAt = Date.now();

  if (win) {
    const winBytes = await (opts.readWindowsBytes
      ? opts.readWindowsBytes()
      : readWindowsAgyCredentialBytes("gemini:antigravity", platform));
    if (winBytes && winBytes.byteLength > 0) {
      primaryBytes = winBytes;
    }
  }

  if (!primaryBytes) {
    const fileHit = readNewestPrimaryTokenFile({
      environment: opts.environment,
      geminiDir: opts.geminiDir,
      isWindows: win,
    });
    if (fileHit) {
      primaryBytes = fileHit.bytes;
      modifiedAt = fileHit.modifiedMs;
    } else {
      const userHome = appHome(opts.environment, win).trim();
      const fallback = resolveSourceToken({
        userHome,
        geminiDir: opts.geminiDir,
      });
      if (fallback) {
        primaryBytes = fallback.bytes;
        modifiedAt = fallback.modifiedMs;
      }
    }
  }

  if (!primaryBytes || primaryBytes.byteLength === 0) return null;
  const meta = parseAgyCredentialJson(primaryBytes);

  let companionBase64: string | undefined;
  const userHome = appHome(opts.environment, win).trim();
  for (const dir of [opts.geminiDir, userHome ? path.join(userHome, ".gemini") : ""]) {
    if (!dir) continue;
    const companion = path.join(dir, COMPANION_TOKEN_RELATIVE);
    try {
      if (existsSync(companion)) {
        const bytes = readFileSync(companion);
        if (bytes.byteLength > 0) {
          companionBase64 = bytes.toString("base64");
          break;
        }
      }
    } catch {
      // Ignore.
    }
  }

  return {
    version: 1,
    format: "antigravity-oauth-token",
    tokenBase64: Buffer.from(primaryBytes).toString("base64"),
    ...(companionBase64 ? { companionBase64 } : {}),
    account: meta.email,
    fingerprint: meta.fingerprint,
    modifiedAt,
  };
}

/**
 * Seeds a remote host's isolated `geminiDir` from a credential payload
 * returned by `ctx.readLocalCredentials()`. Respects `.signed-out` markers and
 * never overwrites an existing newer credential.
 */
export function applyRemoteLocalCredentials(opts: {
  payload: Record<string, unknown> | null | undefined;
  geminiDir: string;
  root: string;
  isWindows?: boolean;
  restrictFile?: (filePath: string) => boolean;
}): AgyCredentialSyncResult {
  const payload = opts.payload;
  if (!payload || typeof payload !== "object") return UNCHANGED_CREDENTIAL_SYNC;
  const tokenBase64 = payload.tokenBase64;
  if (typeof tokenBase64 !== "string" || !tokenBase64.trim()) {
    return UNCHANGED_CREDENTIAL_SYNC;
  }
  const bytes = Buffer.from(tokenBase64, "base64");
  if (bytes.byteLength === 0) return UNCHANGED_CREDENTIAL_SYNC;

  const win = opts.isWindows ?? isWindowsPlatform();
  const modifiedAt =
    typeof payload.modifiedAt === "number" && Number.isFinite(payload.modifiedAt)
      ? payload.modifiedAt
      : Date.now();
  const meta = parseAgyCredentialJson(bytes);

  const marker = path.join(opts.root, SIGNED_OUT_MARKER_NAME);
  const signedOut = existsSync(marker);
  if (signedOut) {
    const previous = readSignedOutAccount(marker);
    const incoming = accountFingerprint(meta.email);
    const markerModifiedMs = statSync(marker).mtimeMs;
    if (
      previous === null ||
      incoming === null ||
      previous === incoming ||
      modifiedAt <= markerModifiedMs
    ) {
      return UNCHANGED_CREDENTIAL_SYNC;
    }
  }

  const targetToken = path.join(
    opts.geminiDir,
    ...PRIMARY_TOKEN_RELATIVE.split("/"),
  );
  let hadExisting = false;
  if (existsSync(targetToken)) {
    const existingBytes = readFileSync(targetToken);
    if (existingBytes.byteLength > 0) {
      hadExisting = true;
      const existingMeta = parseAgyCredentialJson(existingBytes);
      if (existingMeta.fingerprint === meta.fingerprint) {
        return UNCHANGED_CREDENTIAL_SYNC;
      }
      if (modifiedAt <= statSync(targetToken).mtimeMs) {
        return UNCHANGED_CREDENTIAL_SYNC;
      }
    }
  }

  writePrivateFile(targetToken, bytes, {
    minModifiedMs: modifiedAt,
    isWindows: win,
    restrictFile: opts.restrictFile,
  });
  if (signedOut) clearSignedOut(opts.root);

  if (typeof payload.companionBase64 === "string" && payload.companionBase64.trim()) {
    try {
      const compBytes = Buffer.from(payload.companionBase64, "base64");
      if (compBytes.byteLength > 0) {
        writePrivateFile(
          path.join(opts.geminiDir, COMPANION_TOKEN_RELATIVE),
          compBytes,
          { minModifiedMs: modifiedAt, isWindows: win, restrictFile: opts.restrictFile },
        );
      }
    } catch {
      // Optional companion.
    }
  }

  return {
    changed: true,
    switched: hadExisting,
    account: meta.email,
    fingerprint: meta.fingerprint,
  };
}
