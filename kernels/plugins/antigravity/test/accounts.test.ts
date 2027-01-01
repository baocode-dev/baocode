import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import type {
  KernelHostContext,
  PluginAccountsSnapshot,
} from "@baocode/kernel-sdk";
import {
  AgyAccountStore,
  DEFAULT_QUOTA_COOLDOWN_MS,
  MIN_QUOTA_COOLDOWN_MS,
  classifyAgyFailoverError,
  copyTokensBetweenDirs,
  detectInlineAgyQuotaNotice,
  parseGoDurationMs,
  parseQuotaResetUntilMs,
  readGeminiDirTokenIdentity,
} from "../src/accounts.ts";
import { withAgyGeminiHome } from "../src/cli.ts";
import {
  COMPANION_TOKEN_RELATIVE,
  PRIMARY_TOKEN_RELATIVE,
  SIGNED_OUT_MARKER_NAME,
  UNIFIED_SESSION_RELATIVE,
  UNIFIED_TOKEN_RELATIVE,
  buildProcessEnvironment,
  parseAgyCredentialJson,
  probeLocalAgyCredential,
  readLocalCliAgyCredential,
  usesFileTokenStorage,
} from "../src/credentials.ts";
import { createAntigravityKernel } from "../src/index.ts";
import { AgyRuntimeManager } from "../src/runtime.ts";

const tempDirs: string[] = [];

function makeTempDir(prefix = "baocode-agy-acct-"): string {
  const dir = mkdtempSync(path.join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

function writeToken(
  geminiDir: string,
  email: string,
  refreshToken: string,
  opts?: { unified?: boolean },
): void {
  const payload = JSON.stringify({
    id_token_email: email,
    token: { access_token: "at", refresh_token: refreshToken },
  });
  if (opts?.unified) {
    const tok = path.join(geminiDir, ...UNIFIED_TOKEN_RELATIVE.split("/"));
    const marker = path.join(geminiDir, ...UNIFIED_SESSION_RELATIVE.split("/"));
    mkdirSync(path.dirname(tok), { recursive: true });
    writeFileSync(tok, payload, "utf8");
    writeFileSync(marker, "", "utf8");
  } else {
    const tok = path.join(geminiDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(tok), { recursive: true });
    writeFileSync(tok, payload, "utf8");
  }
}

function makeFakeHost(dataDir: string): {
  ctx: KernelHostContext;
  accountsEvents: Array<PluginAccountsSnapshot | null>;
} {
  const accountsEvents: Array<PluginAccountsSnapshot | null> = [];
  const ctx = {
    protocolVersion: 2,
    appVersion: "2.0.15",
    platform: process.platform,
    arch: process.arch,
    dataDir,
    pluginDataDir: path.join(dataDir, "kernels", "data", "antigravity"),
    locale: "zh",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...process.env },
    hostInfo: {
      isRemote: false,
      platform: process.platform,
      arch: process.arch,
    },
    log() {},
    async openUrl() {
      return true;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress() {},
    reportQuotaUpdated() {},
    reportAccountsUpdated(snapshot: PluginAccountsSnapshot | null) {
      accountsEvents.push(snapshot);
    },
    reportStatusUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      throw new Error("not used");
    },
    async forwardLoopback() {
      throw new Error("not used");
    },
    async closeLoopback() {},
    async readLocalCredentials() {
      return null;
    },
    async mcpCall() {
      return null;
    },
    storeNote() {},
    async readStoreChain() {
      return { chain: [] };
    },
    async getSecret() {
      return null;
    },
    async setSecret() {},
    async deleteSecret() {},
  } as unknown as KernelHostContext;
  return { ctx, accountsEvents };
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("Antigravity multi-account vault & cross-platform file storage", () => {
  test("creates and replaces the account index without a prior login", () => {
    const root = makeTempDir();
    const store = new AgyAccountStore(root, { isWindows: true });
    store.setBalanceStrategy("round-robin");
    expect(new AgyAccountStore(root).balanceStrategy).toBe("round-robin");
    store.setBalanceStrategy("most-remaining");
    expect(new AgyAccountStore(root).balanceStrategy).toBe("most-remaining");
  });

  test("forceFileTokenStorage enables file token storage across macOS, Linux, and Windows without SSH_CONNECTION", () => {
    const winEnv = buildProcessEnvironment(
      {
        USERPROFILE: "C:\\Users\\dev",
        agy_cli_force_file_token_storage: "0",
        AGY_ACP_FORCE_FILE_STORAGE: "0",
      },
      {},
      { isLinux: false, forceFileTokenStorage: true },
    );
    expect(winEnv.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");
    expect(winEnv.AGY_ACP_FORCE_FILE_STORAGE).toBe("1");
    expect(winEnv.agy_cli_force_file_token_storage).toBeUndefined();
    expect(winEnv.SSH_CONNECTION).toBeUndefined();
    expect(usesFileTokenStorage(winEnv, true)).toBe(true);
    expect(usesFileTokenStorage(winEnv, false)).toBe(true);
  });

  test("file-mode CLI commands promote a companion-only token without replacing primary or unified credentials", async () => {
    const geminiDir = makeTempDir();
    const primary = path.join(geminiDir, PRIMARY_TOKEN_RELATIVE);
    const companion = path.join(geminiDir, COMPANION_TOKEN_RELATIVE);
    const payload = JSON.stringify({
      id_token_email: "saved@gmail.com",
      token: { access_token: "at", refresh_token: "rt" },
    });
    writeFileSync(companion, payload);

    const run = (environment: Record<string, string>) =>
      withAgyGeminiHome({
        environment,
        geminiDir,
        action: async () =>
          existsSync(primary) ? readFileSync(primary, "utf8") : null,
      });
    expect(await run({})).toBeNull();

    const isolated = { AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1" };
    expect(await run(isolated)).toBe(payload);
    expect(readFileSync(companion, "utf8")).toBe(payload);

    writeToken(geminiDir, "primary@gmail.com", "r-primary");
    const existing = readFileSync(primary, "utf8");
    expect(await run(isolated)).toBe(existing);

    rmSync(primary);
    writeToken(geminiDir, "team@company.com", "r-unified", { unified: true });
    expect(await run(isolated)).toBeNull();
    expect(readGeminiDirTokenIdentity(geminiDir)).toMatchObject({
      email: "team@company.com",
      isUnified: true,
    });
  });

  test("copyTokensBetweenDirs swaps legacy and unified token formats cleanly without stale markers", () => {
    const dir = makeTempDir();
    const legacyDir = path.join(dir, "legacy");
    const unifiedDir = path.join(dir, "unified");
    const liveDir = path.join(dir, "live");

    writeToken(legacyDir, "legacy@gmail.com", "r-legacy");
    writeFileSync(
      path.join(legacyDir, COMPANION_TOKEN_RELATIVE),
      JSON.stringify({ id_token_email: "legacy@gmail.com", token: { refresh_token: "c1" } }),
    );
    writeToken(unifiedDir, "team@company.com", "r-unified", { unified: true });

    // Apply unified -> live
    expect(copyTokensBetweenDirs(unifiedDir, liveDir)).toBe(true);
    expect(readGeminiDirTokenIdentity(liveDir)).toMatchObject({
      email: "team@company.com",
      isUnified: true,
    });
    expect(existsSync(path.join(liveDir, ...UNIFIED_SESSION_RELATIVE.split("/")))).toBe(true);
    expect(existsSync(path.join(liveDir, ...PRIMARY_TOKEN_RELATIVE.split("/")))).toBe(false);

    // Swap back to legacy -> stale unified marker & token must be removed
    expect(copyTokensBetweenDirs(legacyDir, liveDir)).toBe(true);
    expect(readGeminiDirTokenIdentity(liveDir)).toMatchObject({
      email: "legacy@gmail.com",
      isUnified: false,
    });
    expect(existsSync(path.join(liveDir, ...UNIFIED_SESSION_RELATIVE.split("/")))).toBe(false);
    expect(existsSync(path.join(liveDir, ...UNIFIED_TOKEN_RELATIVE.split("/")))).toBe(false);
  });

  test("AgyAccountStore supports adoption, vault sync, model-aware declarative balancing, and custom strategies", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "agy");
    const home = path.join(root, "home");
    writeToken(home, "king@gmail.com", "rt-king-1");

    const store = new AgyAccountStore(root, {
      manifest: {
        strategies: ["manual", "fill-first", "round-robin", "most-remaining"],
        customStrategies: [
          {
            id: "label-match",
            label: { en: "Prefer 小王", zh: "优先小王" },
          },
        ],
        defaultStrategy: "manual",
        canToggle: true,
        canActivate: true,
        canRename: true,
        canReorder: true,
      },
      customBalanceResolvers: {
        "label-match": ({ available }) => {
          const hit = available.find((a) => a.label === "小王");
          return {
            accountId: hit?.id ?? available[0]?.id ?? null,
            reason: "matched-label",
          };
        },
      },
    });

    // Legacy adoption into slot 1
    const first = store.adoptExistingHomeIfNeeded(home);
    expect(first).not.toBeNull();
    expect(store.accounts.length).toBe(1);
    store.rename(first!.id, "大王");

    // Add second account from staging dir
    const stage2 = path.join(dir, "stage2");
    writeToken(stage2, "minor@gmail.com", "rt-minor-1", { unified: true });
    const second = store.upsertFromGeminiDir(stage2, {
      label: "小王",
      makeActive: false,
    });
    expect(second).not.toBeNull();
    expect(store.accounts.length).toBe(2);

    // Simulate refreshed token in live home before switching away
    writeToken(home, "king@gmail.com", "rt-king-refreshed");
    store.activate(second!.id, home);
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("minor@gmail.com");
    // Vault preserved refreshed token for 大王
    const vaultKing = JSON.parse(
      readFileSync(
        path.join(store.slotGeminiDir(first!.id), ...PRIMARY_TOKEN_RELATIVE.split("/")),
        "utf8",
      ),
    );
    expect(vaultKing.token.refresh_token).toBe("rt-king-refreshed");

    // Write per-model quota pools: 大王 has 90% Gemini / 10% Claude; 小王 has 20% Gemini / 95% Claude
    const now = new Date();
    await store.writeSlotQuota(first!.id, {
      fetchedAt: now,
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            { id: "g5", window: "5h", name: "5h", remainingFraction: 0.9, resetTime: null, description: null },
          ],
        },
        {
          name: "Claude and GPT Models",
          description: null,
          buckets: [
            { id: "c5", window: "5h", name: "5h", remainingFraction: 0.1, resetTime: null, description: null },
          ],
        },
      ],
    });
    await store.writeSlotQuota(second!.id, {
      fetchedAt: now,
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            { id: "g5", window: "5h", name: "5h", remainingFraction: 0.2, resetTime: null, description: null },
          ],
        },
        {
          name: "Claude and GPT Models",
          description: null,
          buckets: [
            { id: "c5", window: "5h", name: "5h", remainingFraction: 0.95, resetTime: null, description: null },
          ],
        },
      ],
    });

    // Model-aware most-remaining picks 大王 for Gemini and 小王 for Claude
    store.setBalanceStrategy("most-remaining");
    expect(
      store.selectAccount({
        strategy: "most-remaining",
        sessionId: "s-gemini",
        model: "gemini-4-neon",
      }).accountId,
    ).toBe(first!.id);
    expect(
      store.selectAccount({
        strategy: "most-remaining",
        sessionId: "s-claude",
        model: "claude-sonnet-4-5",
      }).accountId,
    ).toBe(second!.id);

    // Custom strategy
    store.setBalanceStrategy("label-match");
    expect(
      store.selectAccount({ strategy: "label-match", sessionId: "s-custom" }),
    ).toEqual({
      accountId: second!.id,
      strategy: "label-match",
      reason: "matched-label",
    });

    // Reorder & fill-first
    store.reorder([second!.id, first!.id]);
    store.setBalanceStrategy("fill-first");
    expect(store.selectAccount({ strategy: "fill-first" }).accountId).toBe(second!.id);

    // Removing active slot falls back to remaining account
    const removed = store.remove(second!.id, home);
    expect(removed.nextActive?.id).toBe(first!.id);
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("king@gmail.com");
  });

  test("AgyRuntimeManager addAccount isolates staging dir, refreshes quotas per slot, and prepares session account", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const root = path.join(dataDir, "antigravity");
    const home = path.join(root, "home");
    writeToken(home, "first@gmail.com", "rt-1");

    // Stub `agy` executable that handles `initialize` and `authenticate`, writing a
    // brand new token into whichever `--gemini-dir` was passed!
    const fakeBin = path.join(dir, "fake-agy");
    writeFileSync(
      fakeBin,
      `#!/usr/bin/env bun
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
const args = process.argv.slice(2);
if (args.includes("--version")) {
  console.log("1.5.40");
  process.exit(0);
}
const gIdx = args.indexOf("--gemini-dir");
const geminiDir = gIdx >= 0 ? args[gIdx + 1] : "";
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  const lines = buf.split("\\n");
  buf = lines.pop() ?? "";
  for (const line of lines) {
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } }) + "\\n");
    } else if (msg.method === "authenticate") {
      const tok = path.join(geminiDir, "antigravity-cli", "antigravity-oauth-token");
      mkdirSync(path.dirname(tok), { recursive: true });
      writeFileSync(tok, JSON.stringify({
        id_token_email: "second@gmail.com",
        token: { access_token: "a2", refresh_token: "rt-2" },
      }));
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
    }
  }
});
`,
      "utf8",
    );
    chmodSync(fakeBin, 0o755);

    const { ctx, accountsEvents } = makeFakeHost(dataDir);
    const quotaQueriedDirs: string[] = [];
    const rt = new AgyRuntimeManager(ctx, {
      root,
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
      runModels: async ({ geminiDir }) => ({
        models: [{ id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["high"] }],
        account: readGeminiDirTokenIdentity(geminiDir ?? "")?.email ?? null,
      }),
      runQuota: async ({ geminiDir }) => {
        quotaQueriedDirs.push(geminiDir ?? "");
        const email = readGeminiDirTokenIdentity(geminiDir ?? "")?.email;
        return {
          fetchedAt: new Date(),
          description: null,
          groups: [
            {
              name: "Gemini Models",
              description: null,
              buckets: [
                {
                  id: "5h",
                  window: "5h",
                  name: "5h",
                  remainingFraction: email === "first@gmail.com" ? 0.85 : 0.4,
                  resetTime: null,
                  description: null,
                },
              ],
            },
          ],
        };
      },
    });

    const initial = await rt.getAccounts();
    expect(initial.accounts.length).toBe(1);
    const firstId = initial.accounts[0]!.id;

    // Add second account -> isolates staging dir, adopts second@gmail.com, activates it
    const added = await rt.addAccount(undefined, { label: "小王" });
    expect(added.accounts.accounts.length).toBe(2);
    expect(added.account?.label).toBe("小王");
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("second@gmail.com");

    // Refresh quota for all slots -> queries each slot's isolated geminiDir without touching home
    const refreshed = await rt.refreshAccountQuota();
    expect(quotaQueriedDirs.length).toBe(2);
    expect(quotaQueriedDirs.every((d) => d !== home)).toBe(true);
    const firstSnap = refreshed.accounts.find((a) => a.id === firstId);
    expect(firstSnap?.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBe(0.85);

    // prepareSessionAccount switches back to first account seamlessly
    const prep = await rt.prepareSessionAccount(firstId);
    expect(prep.switched).toBe(true);
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("first@gmail.com");
    expect(accountsEvents.length).toBeGreaterThan(0);

    await rt.stopAll();
  });

  test("on-demand isolation reuses native macOS Keychain when unconfigured, protects terminal on signOut, and isolates on plugin signIn", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const userHome = path.join(dir, "user-home");
    mkdirSync(userHome, { recursive: true });
    const root = path.join(dataDir, "antigravity");

    let logoutCalled = false;
    let signInSawForceFile = false;
    const fakeBin = path.join(dir, "fake-agy-mac");
    const logoutFlag = path.join(dir, "logout-called");
    const forceFileFlag = path.join(dir, "signin-force-file");
    writeFileSync(
      fakeBin,
      `#!/usr/bin/env bun
import { existsSync, writeFileSync } from "node:fs";
import path from "node:path";
const args = process.argv.slice(2);
if (args.includes("--version")) {
  console.log("1.6.2");
  process.exit(0);
}
const gIdx = args.indexOf("--gemini-dir");
const geminiDir = gIdx >= 0 ? args[gIdx + 1] : "";
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  const lines = buf.split("\\n");
  buf = lines.pop() ?? "";
  for (const line of lines) {
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } }) + "\\n");
    } else if (msg.method === "logout") {
      writeFileSync(${JSON.stringify(logoutFlag)}, "1");
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
    } else if (msg.method === "authenticate") {
      if (process.env.AGY_CLI_FORCE_FILE_TOKEN_STORAGE === "1") {
        writeFileSync(${JSON.stringify(forceFileFlag)}, "1");
      }
      writeFileSync(path.join(geminiDir, ${JSON.stringify(COMPANION_TOKEN_RELATIVE)}), JSON.stringify({
        id_token_email: "isolated@gmail.com",
        token: { access_token: "at-iso", refresh_token: "rt-iso" },
      }));
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
    } else if (msg.method === "session/list") {
      const authenticated = process.env.AGY_CLI_FORCE_FILE_TOKEN_STORAGE === "1" &&
        existsSync(path.join(geminiDir, ${JSON.stringify(PRIMARY_TOKEN_RELATIVE)}));
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, ...(authenticated
        ? { result: { sessions: [] } }
        : { error: { code: -32000, message: "Authentication required" } }) }) + "\\n");
    }
  }
});
`,
      "utf8",
    );
    chmodSync(fakeBin, 0o755);

    const { ctx } = makeFakeHost(dataDir);
    ctx.env = { HOME: userHome, PATH: process.env.PATH ?? "/usr/bin:/bin" };

    const seenEnvs: Array<Record<string, string | undefined>> = [];
    const rt = new AgyRuntimeManager(ctx, {
      root,
      platform: "darwin",
      arch: "arm64",
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
      probeCredential: async () => ({
        fingerprint: "keychain-mdat:20261223030000Z",
        email: null,
      }),
      runModels: async ({ environment }) => {
        seenEnvs.push(environment);
        return {
          models: [{ id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["high"] }],
          account: "mac-native@gmail.com",
        };
      },
    });

    // Fresh macOS install with zero vault tokens -> does NOT force file storage.
    expect(rt.usesIsolatedFileStorage).toBe(false);
    const nativeEnv = await rt.runEnvironment();
    expect(nativeEnv.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBeUndefined();
    expect(nativeEnv.AGY_ACP_FORCE_FILE_STORAGE).toBeUndefined();

    const models = await rt.models();
    expect(models.length).toBe(1);
    expect(seenEnvs[0]?.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBeUndefined();
    expect(rt.signedInAccount).toBe("mac-native@gmail.com");

    // Signing out while reusing native Keychain must NOT invoke `agy logout`.
    await rt.signOut();
    logoutCalled = existsSync(logoutFlag);
    expect(logoutCalled).toBe(false);
    expect(existsSync(path.join(root, SIGNED_OUT_MARKER_NAME))).toBe(true);
    // `.signed-out` engages isolation to empty `<root>/home` so BaoCode stays signed out.
    expect(rt.usesIsolatedFileStorage).toBe(true);
    expect((await rt.runEnvironment()).AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");

    // Explicit sync clears `.signed-out` and restores native Keychain reuse.
    const synced = await rt.syncCredentials(undefined, { explicit: true });
    expect(synced.changed).toBe(true);
    expect(existsSync(path.join(root, SIGNED_OUT_MARKER_NAME))).toBe(false);
    expect(rt.usesIsolatedFileStorage).toBe(false);

    // Explicit plugin sign-in forces isolated file storage so terminal Keychain stays untouched.
    await rt.signIn();
    signInSawForceFile = existsSync(forceFileFlag);
    expect(signInSawForceFile).toBe(true);
    expect(rt.usesIsolatedFileStorage).toBe(true);
    expect((await rt.runEnvironment()).AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");
    expect(readGeminiDirTokenIdentity(rt.home)?.email).toBe("isolated@gmail.com");
    expect(existsSync(path.join(rt.home, PRIMARY_TOKEN_RELATIVE))).toBe(false);

    await rt.warmAndWait();
    expect(rt.hasSpare).toBe(true);
    await rt.stopAll();
  });

  test("auto-recovers a signedOut single slot missing vault tokens from Windows Credential Manager", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const userHome = path.join(dir, "win-home");
    mkdirSync(userHome, { recursive: true });
    const root = path.join(dataDir, "antigravity");
    const home = path.join(root, "home");

    // Pre-seed accounts.json with a single `signedOut` account whose token files are missing.
    const fakeBin = path.join(dir, "fake-agy-win");
    writeFileSync(fakeBin, "#!/bin/sh\necho 1.6.2\n", "utf8");
    chmodSync(fakeBin, 0o755);

    mkdirSync(root, { recursive: true });
    writeFileSync(
      path.join(root, "accounts.json"),
      JSON.stringify({
        version: 1,
        activeAccountId: "acc_broken_1",
        balanceStrategy: "manual",
        accounts: [
          {
            id: "acc_broken_1",
            label: "al***ce@gmail.com",
            email: "alice@gmail.com",
            plan: null,
            fingerprint: "old-fp",
            enabled: true,
            error: "Sign in required",
            limitedUntil: null,
            status: "signedOut",
            createdAt: 1000,
            updatedAt: 1000,
          },
        ],
      }),
      "utf8",
    );

    const winTokenBytes = Buffer.from(
      JSON.stringify({
        id_token_email: "alice@gmail.com",
        token: { access_token: "at-fresh", refresh_token: "rt-fresh" },
      }),
      "utf8",
    );
    const winMeta = parseAgyCredentialJson(winTokenBytes);

    const { ctx } = makeFakeHost(dataDir);
    ctx.env = { USERPROFILE: userHome, PATH: process.env.PATH ?? "" };

    let runModelsEnv: Record<string, string | undefined> | null = null;
    const rt = new AgyRuntimeManager(ctx, {
      root,
      platform: "win32",
      arch: "x64",
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
      readLocalCliCredential: async () => ({
        source: "windows-keyring",
        tokenBytes: winTokenBytes,
        email: winMeta.email,
        fingerprint: winMeta.fingerprint,
        modifiedMs: null,
      }),
      runModels: async ({ environment, geminiDir }) => {
        runModelsEnv = environment;
        const id = readGeminiDirTokenIdentity(geminiDir ?? "");
        if (!id) throw new Error("missing token in geminiDir");
        return {
          models: [{ id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["high"] }],
          account: id.email,
        };
      },
    });

    // Initially missing vault tokens -> not yet isolated.
    expect(rt.usesIsolatedFileStorage).toBe(false);

    // Calling models() auto-recovers the signedOut slot from Windows Credential Manager,
    // updates the slot + home without creating duplicates, and re-resolves env with file storage.
    const models = await rt.models();
    expect(models.length).toBe(1);
    expect(rt.usesIsolatedFileStorage).toBe(true);
    expect(runModelsEnv?.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("alice@gmail.com");

    const snap = await rt.getAccounts();
    expect(snap.accounts.length).toBe(1);
    expect(snap.accounts[0]?.id).toBe("acc_broken_1");
    expect(snap.accounts[0]?.status).toBe("ready");
    expect(snap.accounts[0]?.error).toBeNull();

    await rt.stopAll();
  });

  test("preserves existing accounts on different local CLI account: silent sync skips, explicit Sync adds new slot without overwriting", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const userHome = path.join(dir, "user-home");
    const root = path.join(dataDir, "antigravity");
    const home = path.join(root, "home");

    // Existing healthy BaoCode vault account: alice@gmail.com
    writeToken(home, "alice@gmail.com", "rt-alice-1");

    // Local terminal ~/.gemini has a DIFFERENT account (unified format): bob@gmail.com
    const userGemini = path.join(userHome, ".gemini");
    writeToken(userGemini, "bob@gmail.com", "rt-bob-unified", { unified: true });

    const fakeBin = path.join(dir, "fake-agy-sync");
    writeFileSync(fakeBin, "#!/bin/sh\necho 1.6.2\n", "utf8");
    chmodSync(fakeBin, 0o755);

    const { ctx } = makeFakeHost(dataDir);
    ctx.env = { HOME: userHome, PATH: process.env.PATH ?? "/usr/bin:/bin" };

    const kernel = createAntigravityKernel({
      runtimeOptions: {
        root,
        platform: "linux",
        arch: "x64",
        binaryPath: fakeBin,
        autoWarm: false,
        adoptLegacy: false,
        runModels: async ({ geminiDir }) => {
          const id = readGeminiDirTokenIdentity(geminiDir ?? "");
          return {
            models: [{ id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["high"] }],
            account: id?.email ?? null,
          };
        },
      },
    });
    await kernel.initialize?.(ctx);

    // Populate initial models for alice@gmail.com
    const initialModels = await kernel.getModels!(ctx);
    expect(initialModels.account).toBe("alice@gmail.com");

    // Background silent sync MUST NOT clobber or switch away from healthy alice@gmail.com
    const silent = await kernel.syncCredentials!(ctx);
    expect(silent.changed).toBe(false);
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("alice@gmail.com");
    expect((await kernel.accounts!.list(ctx)).accounts.length).toBe(1);

    // Simulate alice refreshing her token in live `home` before explicit sync
    writeToken(home, "alice@gmail.com", "rt-alice-refreshed");

    // User clicks Sync (`runAction("syncCredentials")`) -> preserves alice's refreshed token,
    // adds bob as a separate account slot, activates bob, and requests model/quota refresh.
    const actionRes = await kernel.runAction!(
      ctx,
      "syncCredentials",
      {},
      new AbortController().signal,
    );
    expect(actionRes.ok).toBe(true);
    expect(actionRes.refreshModels).toBe(true);
    expect(actionRes.refreshQuota).toBe(true);

    const snap = await kernel.accounts!.list(ctx);
    expect(snap.accounts.length).toBe(2);
    const active = snap.accounts.find((a) => a.active);
    expect(active?.email).toBe("b***@gmail.com");
    expect(readGeminiDirTokenIdentity(home)).toMatchObject({
      email: "bob@gmail.com",
      isUnified: true,
    });

    // Verify alice's slot still holds her refreshed token untouched
    const aliceSlot = snap.accounts.find((a) => !a.active)!;
    const aliceTokenFile = path.join(
      root,
      "accounts",
      aliceSlot.id,
      "gemini",
      ...PRIMARY_TOKEN_RELATIVE.split("/"),
    );
    expect(JSON.parse(readFileSync(aliceTokenFile, "utf8")).token.refresh_token).toBe(
      "rt-alice-refreshed",
    );

    // Terminal ~/.gemini was never modified
    expect(readGeminiDirTokenIdentity(userGemini)).toMatchObject({
      email: "bob@gmail.com",
      isUnified: true,
    });

    // Next getModels() reflects bob@gmail.com (stale alice cache was cleared)
    const afterModels = await kernel.getModels!(ctx);
    expect(afterModels.account).toBe("bob@gmail.com");

    await kernel.shutdown?.();
  });

  test("isolatedVault probe never reads OS keyring or ~/.gemini, and signOut suppresses same-account auto re-import until explicit sync or account change", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const userHome = path.join(dir, "user-home");
    const root = path.join(dataDir, "antigravity");
    const home = path.join(root, "home");
    const userGemini = path.join(userHome, ".gemini");

    writeToken(home, "vault-b@gmail.com", "rt-b");
    writeToken(userGemini, "terminal-a@gmail.com", "rt-a");

    // isolatedVault: true ignores Windows Credential Manager and ~/.gemini
    const isolatedProbe = await probeLocalAgyCredential({
      environment: { USERPROFILE: userHome },
      geminiDir: home,
      platform: "win32",
      isolatedVault: true,
      readWindows: async () => ({
        fingerprint: "win-a",
        email: "terminal-a@gmail.com",
      }),
    });
    expect(isolatedProbe?.email).toBe("vault-b@gmail.com");

    // readLocalCliAgyCredential reads ~/.gemini and excludes `geminiDir` itself
    const cliSnap = await readLocalCliAgyCredential({
      environment: { HOME: userHome },
      geminiDir: home,
      platform: "linux",
    });
    expect(cliSnap?.source).toBe("user-gemini-dir");
    expect(cliSnap?.email).toBe("terminal-a@gmail.com");

    // Sign out of single isolated account -> writes .signed-out -> silent sync does not re-import same account
    const fakeBin = path.join(dir, "fake-agy-signout");
    writeFileSync(
      fakeBin,
      `#!/usr/bin/env bun
const args = process.argv.slice(2);
if (args.includes("--version")) { console.log("1.6.2"); process.exit(0); }
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  const lines = buf.split("\\n");
  buf = lines.pop() ?? "";
  for (const line of lines) {
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
  }
});
`,
      "utf8",
    );
    chmodSync(fakeBin, 0o755);

    const singleRoot = path.join(dataDir, "antigravity-single");
    const singleHome = path.join(singleRoot, "home");
    writeToken(singleHome, "terminal-a@gmail.com", "rt-a");

    const { ctx } = makeFakeHost(dataDir);
    ctx.env = { HOME: userHome, PATH: process.env.PATH ?? "/usr/bin:/bin" };

    const rt = new AgyRuntimeManager(ctx, {
      root: singleRoot,
      platform: "linux",
      arch: "x64",
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
    });

    await rt.signOut();
    expect(existsSync(path.join(singleRoot, SIGNED_OUT_MARKER_NAME))).toBe(true);

    // Silent sync respects `.signed-out` for the same account
    const blocked = await rt.syncCredentials();
    expect(blocked.changed).toBe(false);
    expect(readGeminiDirTokenIdentity(singleHome)).toBeNull();

    // Explicit sync overrides `.signed-out` and re-imports cleanly
    const reimported = await rt.syncCredentials(undefined, { explicit: true });
    expect(reimported.changed).toBe(true);
    expect(reimported.account).toBe("terminal-a@gmail.com");
    expect(existsSync(path.join(singleRoot, SIGNED_OUT_MARKER_NAME))).toBe(false);
    expect(readGeminiDirTokenIdentity(singleHome)?.email).toBe("terminal-a@gmail.com");

    await rt.stopAll();
  });

  test("classifyAgyFailoverError parses quota resets, auth failures, and ignores bare prompt refusals", () => {
    const now = Date.UTC(2026, 11, 23, 12, 0, 0);

    expect(parseGoDurationMs("1h43m56s")).toBe((3600 + 43 * 60 + 56) * 1000);
    expect(parseGoDurationMs("2d4h")).toBe((2 * 86_400 + 4 * 3600) * 1000);
    expect(parseGoDurationMs("500ms")).toBe(500);
    expect(parseGoDurationMs("invalid")).toBeNull();

    // Antigravity ACP inline warning wording ("Individual quota reached ... Resets in 41h22m33s.")
    const qReached = classifyAgyFailoverError(
      "\n⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 41h22m33s.\n",
      { nowMs: now },
    );
    expect(qReached).toEqual({
      kind: "quota",
      resetUntilMs: now + (41 * 3600 + 22 * 60 + 33) * 1000,
    });

    // detectInlineAgyQuotaNotice: standalone warning, trailing warning, and non-matching prose
    const standalone = detectInlineAgyQuotaNotice(
      "\n⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 41h22m33s.\n",
      { nowMs: now },
    );
    expect(standalone).toEqual({
      notice:
        "⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 41h22m33s.",
      precedingText: "",
      classification: {
        kind: "quota",
        resetUntilMs: now + (41 * 3600 + 22 * 60 + 33) * 1000,
      },
    });

    const trailing = detectInlineAgyQuotaNotice(
      "Step 1 finished.\n⚠ Individual quota reached. Resets in 2h.",
      { nowMs: now },
    );
    expect(trailing).toEqual({
      notice: "⚠ Individual quota reached. Resets in 2h.",
      precedingText: "Step 1 finished.",
      classification: {
        kind: "quota",
        resetUntilMs: now + 2 * 3600 * 1000,
      },
    });

    // Normal prose or fenced/backtick-quoted discussion must NOT trigger inline failover
    expect(
      detectInlineAgyQuotaNotice(
        "The user saw `⚠ Individual quota reached. Resets in 1h.` in the logs.",
        { nowMs: now },
      ),
    ).toBeNull();
    expect(
      detectInlineAgyQuotaNotice(
        "Example output:\n```\n⚠ Individual quota reached. Resets in 1h.\n",
        { nowMs: now },
      ),
    ).toBeNull();
    expect(
      detectInlineAgyQuotaNotice(
        "⚠ Note: remember to run tests before committing.",
        { nowMs: now },
      ),
    ).toBeNull();

    // Quota exhaustion with human text reset delay
    const q1 = classifyAgyFailoverError(
      "You have exhausted your capacity on this model. Your quota will reset after 1h30m.",
      { nowMs: now },
    );
    expect(q1).toEqual({
      kind: "quota",
      resetUntilMs: now + 90 * 60_000,
    });

    // Structured ACP error data with quotaResetDelay
    const q2 = classifyAgyFailoverError("Request failed", {
      code: 429,
      data: {
        error: {
          status: "RESOURCE_EXHAUSTED",
          details: [{ metadata: { quotaResetDelay: "12m" } }],
        },
      },
      nowMs: now,
    });
    expect(q2).toEqual({
      kind: "quota",
      resetUntilMs: now + 12 * 60_000,
    });

    // Short delay is clamped to MIN_QUOTA_COOLDOWN_MS
    expect(
      parseQuotaResetUntilMs("Quota will reset after 2s.", { nowMs: now }),
    ).toBe(now + MIN_QUOTA_COOLDOWN_MS);

    // Explicit quota error without reset time falls back to DEFAULT_QUOTA_COOLDOWN_MS
    const q3 = classifyAgyFailoverError("HTTP 429 Too Many Requests", {
      nowMs: now,
    });
    expect(q3).toEqual({
      kind: "quota",
      resetUntilMs: now + DEFAULT_QUOTA_COOLDOWN_MS,
    });

    // Auth / sign-in required error
    expect(
      classifyAgyFailoverError("Sign in to Antigravity in Plugins → Antigravity.", {
        signInRequired: true,
        nowMs: now,
      }),
    ).toEqual({ kind: "auth" });

    // Bare "resource has been exhausted" refusal without quota/429 markers must NOT failover
    expect(
      classifyAgyFailoverError("The resource has been exhausted for this prompt.", {
        nowMs: now,
      }),
    ).toBeNull();

    // Ordinary non-quota error must NOT failover
    expect(
      classifyAgyFailoverError("ENOENT: file not found", { nowMs: now }),
    ).toBeNull();
  });

  test("AgyAccountStore tracks per-model runtime limits, pool propagation, quota reconciliation, and strategy migration", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "agy-limits");
    const home = path.join(root, "home");
    let nowMs = Date.UTC(2026, 11, 23, 12, 0, 0);

    // Legacy 0.1.2 file with implicit `"manual"` migrates to `"fill-first"`
    mkdirSync(root, { recursive: true });
    writeFileSync(
      path.join(root, "accounts.json"),
      JSON.stringify({
        version: 1,
        activeAccountId: null,
        balanceStrategy: "manual",
        accounts: [],
      }),
      "utf8",
    );

    const store = new AgyAccountStore(root, { now: () => new Date(nowMs) });
    expect(store.balanceStrategy).toBe("fill-first");

    const s1 = path.join(dir, "s1");
    const s2 = path.join(dir, "s2");
    writeToken(s1, "one@gmail.com", "rt-1");
    writeToken(s2, "two@gmail.com", "rt-2");
    const acc1 = store.upsertFromGeminiDir(s1, { label: "One", makeActive: true })!;
    const acc2 = store.upsertFromGeminiDir(s2, { label: "Two", makeActive: false })!;
    store.applySlotToHome(acc1.id, home);

    // Populate quota pools for acc1: Gemini Models + Claude and GPT Models
    await store.writeSlotQuota(acc1.id, {
      fetchedAt: new Date(nowMs),
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            { id: "g", window: "5h", name: "5h", remainingFraction: 0.5, resetTime: null, description: null },
          ],
        },
        {
          name: "Claude and GPT Models",
          description: null,
          buckets: [
            { id: "c", window: "5h", name: "5h", remainingFraction: 0.8, resetTime: null, description: null },
          ],
        },
      ],
    });

    // Mark acc1 limited on gemini-4-neon-high for 10 minutes
    store.markModelLimited(acc1.id, "gemini-4-neon-high", nowMs + 10 * 60_000);
    // Same model family & same Gemini quota pool are limited; Claude remains available
    expect(store.isAccountModelAvailable(acc1.id, "gemini-4-neon", nowMs)).toBe(false);
    expect(store.isAccountModelAvailable(acc1.id, "@plugin:antigravity/gemini-4-neon", nowMs)).toBe(false);
    expect(store.isAccountModelAvailable(acc1.id, "gemini-3.8-flash", nowMs)).toBe(false);
    expect(store.isAccountModelAvailable(acc1.id, "claude-sonnet-4-5", nowMs)).toBe(true);
    expect(
      store.selectAccount({ model: "gemini-4-neon", sessionId: "s-1" }).accountId,
    ).toBe(acc2.id);
    expect(
      store.selectAccount({ model: "claude-sonnet-4-5", sessionId: "s-2" }).accountId,
    ).toBe(acc1.id);

    // Background quota refresh reporting a tiny non-zero remaining fraction (e.g. 0.57%)
    // must NOT wipe the active runtime limit — it tightens to the near-zero bucket's reset time
    const weeklyResetMs = nowMs + 41 * 3600 * 1000;
    await store.writeSlotQuota(acc1.id, {
      fetchedAt: new Date(nowMs + 500),
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            { id: "g-5h", window: "5h", name: "5h", remainingFraction: 0.94, resetTime: new Date(nowMs + 3 * 3600 * 1000), description: null },
            { id: "g-wk", window: "weekly", name: "weekly", remainingFraction: 0.0057, resetTime: new Date(weeklyResetMs), description: null },
          ],
        },
        {
          name: "Claude and GPT Models",
          description: null,
          buckets: [
            { id: "c", window: "5h", name: "5h", remainingFraction: 0.8, resetTime: null, description: null },
          ],
        },
      ],
    });
    expect(store.isAccountModelAvailable(acc1.id, "gemini-4-neon", nowMs + 500)).toBe(false);
    expect(
      store.selectAccount({ model: "gemini-4-neon", sessionId: "s-1b" }).accountId,
    ).toBe(acc2.id);
    expect(store.isAccountModelAvailable(acc1.id, "claude-sonnet-4-5", nowMs + 500)).toBe(true);

    // Authoritative quota refresh reporting Gemini recovered clears runtime limit
    await store.writeSlotQuota(acc1.id, {
      fetchedAt: new Date(nowMs + 1000),
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            { id: "g", window: "5h", name: "5h", remainingFraction: 1.0, resetTime: null, description: null },
          ],
        },
        {
          name: "Claude and GPT Models",
          description: null,
          buckets: [
            { id: "c", window: "5h", name: "5h", remainingFraction: 0.8, resetTime: null, description: null },
          ],
        },
      ],
    });
    expect(store.isAccountModelAvailable(acc1.id, "gemini-4-neon", nowMs + 1000)).toBe(true);

    // Explicit `setBalanceStrategy("manual")` persists and is NOT migrated on reload
    store.setBalanceStrategy("manual");
    const reloaded = new AgyAccountStore(root, { now: () => new Date(nowMs) });
    expect(reloaded.balanceStrategy).toBe("manual");
  });

  test("AgyRuntimeManager failoverAccount & ensureTurnAccount switch on quota, recover reset slots, guard concurrent races, and respect explicit manual mode", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const root = path.join(dataDir, "antigravity");
    const home = path.join(root, "home");
    const fakeBin = path.join(dir, "fake-agy-fo");
    writeFileSync(fakeBin, "#!/bin/sh\necho 1.6.2\n", "utf8");
    chmodSync(fakeBin, 0o755);

    const s1 = path.join(dir, "a1");
    const s2 = path.join(dir, "a2");
    writeToken(s1, "alpha@gmail.com", "rt-alpha");
    writeToken(s2, "beta@gmail.com", "rt-beta");

    let nowMs = Date.UTC(2026, 11, 23, 12, 0, 0);
    const seedStore = new AgyAccountStore(root, { now: () => new Date(nowMs) });
    const a1 = seedStore.upsertFromGeminiDir(s1, { label: "Alpha", makeActive: true })!;
    const a2 = seedStore.upsertFromGeminiDir(s2, { label: "Beta", makeActive: false })!;
    seedStore.applySlotToHome(a1.id, home);

    // Pre-seed stale exhausted quota on Beta so failover must refresh Beta to discover reset
    await seedStore.writeSlotQuota(a2.id, {
      fetchedAt: new Date(nowMs - 120_000),
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            {
              id: "5h",
              window: "5h",
              name: "5h",
              remainingFraction: 0,
              resetTime: new Date(nowMs + 30 * 60_000),
              description: null,
            },
          ],
        },
      ],
    });

    const quotaCalls: string[] = [];
    const { ctx } = makeFakeHost(dataDir);
    const rt = new AgyRuntimeManager(ctx, {
      root,
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
      now: () => new Date(nowMs),
      runQuota: async ({ geminiDir }) => {
        const email = readGeminiDirTokenIdentity(geminiDir ?? "")?.email ?? "unknown";
        quotaCalls.push(email);
        return {
          fetchedAt: new Date(nowMs),
          description: null,
          groups: [
            {
              name: "Gemini Models",
              description: null,
              buckets: [
                {
                  id: "5h",
                  window: "5h",
                  name: "5h",
                  remainingFraction: email === "alpha@gmail.com" ? 0 : 0.9,
                  resetTime:
                    email === "alpha@gmail.com"
                      ? new Date(nowMs + 45 * 60_000)
                      : null,
                  description: null,
                },
              ],
            },
          ],
        };
      },
    });

    // Failover from Alpha on gemini-4-neon refreshes stale Beta and switches to Beta
    const fo1 = await rt.failoverAccount({
      sessionId: "conv-1",
      model: "gemini-4-neon",
      reason: "quota",
      error: "RESOURCE_EXHAUSTED: quota exceeded",
      resetUntilMs: nowMs + 5 * 60_000,
      failedFingerprint: a1.fingerprint,
    });
    expect(fo1.switched).toBe(true);
    expect(fo1.fromAccountId).toBe(a1.id);
    expect(fo1.toAccountId).toBe(a2.id);
    expect(readGeminiDirTokenIdentity(home)?.email).toBe("beta@gmail.com");
    expect(quotaCalls).toContain("beta@gmail.com");

    // Concurrent session that was still on Alpha (failedFingerprint === a1.fingerprint)
    // adopts already-active healthy Beta without marking Beta limited!
    const foConcurrent = await rt.failoverAccount({
      sessionId: "conv-2",
      model: "gemini-4-neon",
      reason: "quota",
      error: "429 Too Many Requests",
      failedFingerprint: a1.fingerprint,
    });
    expect(foConcurrent.switched).toBe(true);
    expect(foConcurrent.fromAccountId).toBe(a1.id);
    expect(foConcurrent.toAccountId).toBe(a2.id);

    // Proactive ensureTurnAccount switches away when active account is already limited
    await rt.activateAccount(a1.id);
    const preTurn = await rt.ensureTurnAccount({
      sessionId: "conv-3",
      model: "gemini-4-neon",
    });
    expect(preTurn.switched).toBe(true);
    expect(preTurn.toAccountId).toBe(a2.id);

    // Explicit `manual` mode refuses automatic failover
    await rt.setBalanceStrategy("manual");
    const manualFo = await rt.failoverAccount({
      sessionId: "conv-4",
      model: "gemini-4-neon",
      reason: "quota",
      error: "429 quota exhausted",
      failedFingerprint: a2.fingerprint,
    });
    expect(manualFo.switched).toBe(false);
    expect(manualFo.reason).toBe("manual");

    await rt.stopAll();
  });

  test("syncActiveToVault refuses to overwrite active slot on identity mismatch and returns token to owning slot", () => {
    const dir = makeTempDir();
    const root = path.join(dir, "antigravity");
    const home = path.join(root, "home");
    const store = new AgyAccountStore(root);

    const srcA = path.join(dir, "srcA");
    const srcB = path.join(dir, "srcB");
    writeToken(srcA, "alpha@gmail.com", "rt-alpha-1");
    writeToken(srcB, "beta@corp.com", "rt-beta-1");
    const slotA = store.upsertFromGeminiDir(srcA, { makeActive: true })!;
    const slotB = store.upsertFromGeminiDir(srcB, { makeActive: true })!;
    expect(store.activeAccountId).toBe(slotB.id);

    // Simulate a stale live process for A refreshing A's token into shared `home`.
    writeToken(home, "alpha@gmail.com", "rt-alpha-refreshed");
    const synced = store.syncActiveToVault(home);
    expect(synced).toBe(false);

    // B's slot stays untouched, A's slot receives its refreshed token,
    // and shared `home` is restored to B so A's stale token does not linger.
    const alphaId = readGeminiDirTokenIdentity(store.slotGeminiDir(slotA.id))!;
    const betaId = readGeminiDirTokenIdentity(store.slotGeminiDir(slotB.id))!;
    expect(betaId.email).toBe("beta@corp.com");
    expect(betaId.fingerprint).toBe(slotB.fingerprint!);
    expect(readGeminiDirTokenIdentity(home)!.email).toBe("beta@corp.com");
    expect(readGeminiDirTokenIdentity(home)!.fingerprint).toBe(slotB.fingerprint!);
    expect(alphaId.email).toBe("alpha@gmail.com");
    expect(alphaId.fingerprint).not.toBe(slotB.fingerprint!);
    expect(store.find(slotA.id)!.fingerprint).toBe(alphaId.fingerprint);

    // Unknown third account in `home` also refuses to overwrite B and restores B.
    writeToken(home, "stranger@other.com", "rt-stranger");
    expect(store.syncActiveToVault(home)).toBe(false);
    expect(readGeminiDirTokenIdentity(store.slotGeminiDir(slotB.id))!.email).toBe(
      "beta@corp.com",
    );
    expect(readGeminiDirTokenIdentity(home)!.email).toBe("beta@corp.com");

    // Active slot with explicit email refuses an email-less token with a different fingerprint.
    const anonHomeToken = path.join(home, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(anonHomeToken), { recursive: true });
    writeFileSync(
      anonHomeToken,
      JSON.stringify({ token: { access_token: "at", refresh_token: "rt-anon-diff" } }),
      "utf8",
    );
    expect(store.syncActiveToVault(home)).toBe(false);
    expect(readGeminiDirTokenIdentity(store.slotGeminiDir(slotB.id))!.email).toBe(
      "beta@corp.com",
    );
    expect(readGeminiDirTokenIdentity(home)!.email).toBe("beta@corp.com");

    // When both active slot and home token have no email (and fingerprint doesn't
    // belong to another slot), refresh is allowed.
    const srcNoEmail = path.join(dir, "srcNoEmail");
    const noEmailFile = path.join(srcNoEmail, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(noEmailFile), { recursive: true });
    writeFileSync(
      noEmailFile,
      JSON.stringify({ token: { access_token: "at", refresh_token: "rt-noemail-1" } }),
      "utf8",
    );
    const slotAnon = store.upsertFromGeminiDir(srcNoEmail, { makeActive: true })!;
    expect(slotAnon.email).toBeNull();
    writeFileSync(
      anonHomeToken,
      JSON.stringify({ token: { access_token: "at", refresh_token: "rt-noemail-2" } }),
      "utf8",
    );
    expect(store.syncActiveToVault(home)).toBe(true);
    expect(store.find(slotAnon.id)!.fingerprint).toBe(
      readGeminiDirTokenIdentity(home)!.fingerprint,
    );

    // Probed-email account (slot has email metadata, token file itself has no
    // email claim) must still accept refresh_token rotation without reverting.
    const srcProbed = path.join(dir, "srcProbed");
    const probedFile = path.join(srcProbed, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(probedFile), { recursive: true });
    writeFileSync(
      probedFile,
      JSON.stringify({ token: { access_token: "at", refresh_token: "rt-probe-1" } }),
      "utf8",
    );
    const slotProbed = store.upsertFromGeminiDir(srcProbed, {
      email: "probed@example.com",
      makeActive: true,
    })!;
    expect(slotProbed.email).toBe("probed@example.com");
    expect(readGeminiDirTokenIdentity(store.slotGeminiDir(slotProbed.id))!.email).toBeNull();
    writeFileSync(
      anonHomeToken,
      JSON.stringify({ token: { access_token: "at", refresh_token: "rt-probe-2" } }),
      "utf8",
    );
    expect(store.syncActiveToVault(home)).toBe(true);
    expect(store.find(slotProbed.id)!.fingerprint).toBe(
      readGeminiDirTokenIdentity(home)!.fingerprint,
    );

    // `activate` back to A must not corrupt B either when `home` still has A's token.
    store.activate(slotB.id, home);
    writeToken(home, "alpha@gmail.com", "rt-alpha-refreshed-2");
    store.activate(slotA.id, home);
    expect(readGeminiDirTokenIdentity(store.slotGeminiDir(slotB.id))!.email).toBe(
      "beta@corp.com",
    );
    expect(readGeminiDirTokenIdentity(store.slotGeminiDir(slotA.id))!.email).toBe(
      "alpha@gmail.com",
    );

    // Matching email with different casing still syncs normally.
    writeToken(home, "ALPHA@GMAIL.COM", "rt-alpha-3");
    expect(store.syncActiveToVault(home)).toBe(true);
    expect(store.find(slotA.id)!.fingerprint).toBe(
      readGeminiDirTokenIdentity(home)!.fingerprint,
    );
  });

  test("ensureRuntime rejects empty dataDir without poisoning subsequent initialize", async () => {
    const dir = makeTempDir();
    const realDataDir = path.join(dir, "real-data");
    mkdirSync(realDataDir, { recursive: true });
    const seenDataDirs: string[] = [];

    const kernel = createAntigravityKernel({
      createRuntime: (ctx) => {
        seenDataDirs.push(ctx.dataDir);
        return {
          brainDir: path.join(ctx.dataDir, "antigravity", "brain"),
          home: path.join(ctx.dataDir, "antigravity", "home"),
          root: path.join(ctx.dataDir, "antigravity"),
          isApiKeyMode: false,
          handleAuthConfigChanged() {},
          version: async () => "1.6.2",
          latestVersion: async () => "1.6.2",
          install: async () => ({
            version: "1.6.2",
            executable: "/fake/agy",
            source: "managed" as const,
          }),
          start: async () => {
            throw new Error("unused");
          },
          warm() {},
          dropSpare() {},
          models: async () => [],
          cachedModels: [],
          signedInAccount: null,
          quota: async () => ({ groups: [], fetchedAt: Date.now() }),
          cachedQuota: null,
          signIn: async () => {},
          signOut: async () => {},
          deleteSession: async () => {},
          syncCredentials: async () => ({
            changed: false,
            switched: false,
            account: null,
          }),
          stopAll: async () => {},
          exportLocalCredentials: async () => null,
          getStatus: async () => ({ cards: [], actions: [] }),
          getAccounts: async () => ({ accounts: [] }),
          addAccount: async () => ({ accounts: { accounts: [] }, account: null }),
          activateAccount: async () => ({ accounts: [] }),
          removeAccount: async () => ({
            accounts: { accounts: [] },
            removedLabel: "",
          }),
          setAccountEnabled: async () => ({ accounts: [] }),
          renameAccount: async () => ({ accounts: [] }),
          reorderAccounts: async () => ({ accounts: [] }),
          setBalanceStrategy: async () => ({ accounts: [] }),
          refreshAccountQuota: async () => ({ accounts: [] }),
          selectAccount: async () => ({ accountId: null }),
          prepareSessionAccount: async () => ({
            switched: false,
            fromAccount: null,
            toAccount: null,
          }),
          ensureTurnAccount: async () => ({
            switched: false,
            fromAccount: null,
            toAccount: null,
          }),
          failoverAccount: async () => ({
            switched: false,
            fromAccountId: null,
            fromAccount: null,
            toAccountId: null,
            toAccount: null,
            toFingerprint: null,
          }),
        } as unknown as AgyRuntimeManager;
      },
    });

    const emptyHost = makeFakeHost("").ctx;
    emptyHost.dataDir = "   ";
    await expect(kernel.getStatus!(emptyHost)).rejects.toThrow("dataDir");
    expect(seenDataDirs).toEqual([]);

    const realHost = makeFakeHost(realDataDir).ctx;
    await kernel.initialize?.(realHost);
    const status = await kernel.getStatus!(realHost);
    expect(status.cards).toEqual([]);
    expect(seenDataDirs).toEqual([realDataDir]);
    await kernel.shutdown?.();
  });

  test("refreshAccountQuota returns cleanly without resolving executable when there are no accounts", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const userHome = path.join(dir, "user-home");
    mkdirSync(dataDir, { recursive: true });
    mkdirSync(userHome, { recursive: true });
    const root = path.join(dataDir, "antigravity");

    const { ctx } = makeFakeHost(dataDir);
    ctx.env = { HOME: userHome, PATH: "" };

    const rt = new AgyRuntimeManager(ctx, {
      root,
      platform: "linux",
      arch: "x64",
      autoWarm: false,
      adoptLegacy: false,
      systemCandidates: () => [],
      probeCredential: async () => null,
      readLocalCliCredential: async () => null,
    });

    const snapshot = await rt.refreshAccountQuota();
    expect(snapshot.accounts).toEqual([]);
    await rt.stopAll();
  });
});
