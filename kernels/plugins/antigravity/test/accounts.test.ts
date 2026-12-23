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
  copyTokensBetweenDirs,
  readGeminiDirTokenIdentity,
} from "../src/accounts.ts";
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
import { mkdirSync, writeFileSync } from "node:fs";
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
      const tok = path.join(geminiDir, "antigravity-cli", "antigravity-oauth-token");
      mkdirSync(path.dirname(tok), { recursive: true });
      writeFileSync(tok, JSON.stringify({
        id_token_email: "isolated@gmail.com",
        token: { access_token: "at-iso", refresh_token: "rt-iso" },
      }));
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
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
});
