import { afterEach, describe, expect, test } from "bun:test";
import {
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
  PluginQuotaSnapshot,
} from "@baocode/kernel-sdk";
import {
  CodexAccountStore,
  DEFAULT_CODEX_COOLDOWN_MS,
  MIN_CODEX_COOLDOWN_MS,
  assertAccountPoolUsable,
  classifyCodexFailoverError,
  codexAccountStoreFor,
  codexAccountsHandler,
  commitAccountUse,
  exportLocalCodexCredentials,
  maskEmail,
  mergeSparseRateLimits,
  parseCodexAccountResponse,
  parseCodexRateLimitMetadata,
  recordAccountLimited,
  resetQuotaRefreshStateForTest,
  resolveCodexAccountSelection,
  resolveCodexHomeForAccount,
  syncCodexCredentials,
} from "../src/accounts.ts";
import { CodexSessionStateStore, codexClientRegistry } from "../src/shared_contracts.ts";
import { writeFakeExecutable } from "./harness.ts";

const tempDirs: string[] = [];
const cleanups: Array<() => void | Promise<void>> = [];

function makeTempDir(prefix = "baocode-codex-acct-"): string {
  const dir = mkdtempSync(path.join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

function makeFakeJwt(email: string, plan = "plus"): string {
  const header = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
  const payload = Buffer.from(
    JSON.stringify({
      email,
      "https://api.openai.com/auth": { chatgpt_plan_type: plan },
    }),
  ).toString("base64url");
  return `${header}.${payload}.sig`;
}

function writeCodexAuth(
  dir: string,
  email: string,
  plan = "plus",
  refresh = "rt",
  extra?: Record<string, unknown>,
): void {
  mkdirSync(dir, { recursive: true });
  writeFileSync(
    path.join(dir, "auth.json"),
    JSON.stringify({
      tokens: {
        id_token: makeFakeJwt(email, plan),
        access_token: "at",
        refresh_token: refresh,
      },
      ...extra,
    }),
    "utf8",
  );
}

function makeHostCtx(
  dir: string,
  overrides: Partial<KernelHostContext> = {},
): KernelHostContext {
  return {
    protocolVersion: 2,
    appVersion: "2.0.19",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "zh",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { PATH: dir, HOME: dir },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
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
    reportAccountsUpdated() {},
    reportStatusUpdated() {},
    reportModelsUpdated() {},
    async promptInput() {
      return null;
    },
    async downloadAsset() {
      throw new Error("Unexpected download");
    },
    async forwardLoopback() {
      throw new Error("Unexpected forwarding");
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
    ...overrides,
  };
}

afterEach(async () => {
  while (cleanups.length > 0) {
    await cleanups.pop()!();
  }
  codexClientRegistry.resetForTest();
  resetQuotaRefreshStateForTest();
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("Codex multi-account CODEX_HOME vault & protocol handler", () => {
  test("creates and replaces the account index without a prior login", () => {
    const root = makeTempDir();
    const store = new CodexAccountStore(root);
    store.setBalanceStrategy("round-robin");
    expect(new CodexAccountStore(root).balanceStrategy).toBe("round-robin");
    store.setBalanceStrategy("most-remaining");
    expect(new CodexAccountStore(root).balanceStrategy).toBe("most-remaining");
  });

  test("adopts ambient ~/.codex/auth.json, manages multiple isolated CODEX_HOME slots, and supports concurrent paths", () => {
    const dir = makeTempDir();
    const ambientHome = path.join(dir, "ambient-codex");
    writeCodexAuth(ambientHome, "alpha@example.com", "plus", "rt-a");
    writeFileSync(path.join(ambientHome, "config.toml"), 'model = "gpt-5"\n', "utf8");

    const store = new CodexAccountStore(path.join(dir, "plugin-data"));
    const first = store.adoptAmbientIfNeeded({ CODEX_HOME: ambientHome });
    expect(first).not.toBeNull();
    expect(first?.plan).toBe("plus");
    expect(existsSync(path.join(store.slotCodexHome(first!.id), "auth.json"))).toBe(true);
    expect(existsSync(path.join(store.slotCodexHome(first!.id), "config.toml"))).toBe(true);

    // Add second account into its own isolated CODEX_HOME
    const stage2 = path.join(dir, "stage2");
    writeCodexAuth(stage2, "beta@example.com", "pro", "rt-b");
    const second = store.upsertFromCodexHome(stage2, { label: "Pro号", makeActive: false });
    expect(second).not.toBeNull();
    expect(store.resolveCodexHome(first!.id)).not.toBe(store.resolveCodexHome(second!.id));

    // Rename, reorder, balance strategy, and remove fallback
    store.rename(first!.id, "主号");
    store.reorder([second!.id, first!.id]);
    store.setBalanceStrategy("most-remaining");
    const snap = store.toSnapshot();
    expect(snap.supportsConcurrent).toBe(true);
    expect(snap.balanceStrategy).toBe("most-remaining");
    expect(snap.accounts.map((a) => a.label)).toEqual(["Pro号", "主号"]);

    store.activate(second!.id);
    const removed = store.remove(second!.id);
    expect(removed.nextActive?.id).toBe(first!.id);
    expect(store.activeAccountId).toBe(first!.id);
  });

  test("codexAccountsHandler runs add, refreshQuota per isolated CODEX_HOME, and activates accounts", async () => {
    const dir = makeTempDir();
    const pluginDataDir = path.join(dir, "codex-data");
    const ambientHome = path.join(dir, "user-home");
    writeCodexAuth(path.join(ambientHome, ".codex"), "first@example.com", "plus", "rt-1");

    const fakeBin = writeFakeExecutable(
      dir,
      "fake-codex",
      `
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";

if (process.argv.includes("--version")) {
  console.log("codex-cli 0.180.0");
  process.exit(0);
}
const codexHome = process.env.CODEX_HOME || "";
function readEmail() {
  const f = path.join(codexHome, "auth.json");
  if (!existsSync(f)) return null;
  const raw = JSON.parse(readFileSync(f, "utf8"));
  const parts = String(raw.tokens?.id_token || "").split(".");
  if (parts.length < 2) return null;
  const payload = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
  return { email: payload.email, plan: payload["https://api.openai.com/auth"]?.chatgpt_plan_type || "plus" };
}
const send = (v) => console.log(JSON.stringify(v));
for await (const line of createInterface({ input: process.stdin })) {
  const req = JSON.parse(line);
  if (req.id === undefined) continue;
  const reply = (result) => send({ id: req.id, result });
  switch (req.method) {
    case "initialize": reply({}); break;
    case "account/read": {
      const info = readEmail();
      reply({ requiresOpenaiAuth: true, account: info ? { type: "chatgpt", email: info.email, planType: info.plan, workspaceName: "Team A" } : null });
      break;
    }
    case "account/rateLimits/read": {
      const info = readEmail();
      const used = info?.email === "first@example.com" ? 20 : 65;
      reply({
        rateLimits: {
          limitId: "codex",
          primary: { windowDurationMins: 300, usedPercent: used },
          secondary: { windowDurationMins: 10080, usedPercent: 10 },
        },
      });
      break;
    }
    case "account/login/start": {
      mkdirSync(codexHome, { recursive: true });
      const header = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
      const payload = Buffer.from(JSON.stringify({
        email: "second@example.com",
        "https://api.openai.com/auth": { chatgpt_plan_type: "pro" },
      })).toString("base64url");
      writeFileSync(path.join(codexHome, "auth.json"), JSON.stringify({
        tokens: { id_token: header + "." + payload + ".sig", access_token: "a2", refresh_token: "r2" },
      }));
      reply({ type: req.params.type, loginId: "l-2", authUrl: "https://auth.openai.com/oauth/authorize" });
      send({ method: "account/login/completed", params: { loginId: "l-2", success: true } });
      break;
    }
    default: reply({});
  }
}
`,
    );

    const accountsPushes: Array<PluginAccountsSnapshot | null> = [];
    const quotaPushes: Array<PluginQuotaSnapshot | null> = [];
    const ctx = makeHostCtx(dir, {
      pluginDataDir,
      config: { binaryPath: fakeBin },
      env: { PATH: dir, HOME: ambientHome },
      reportQuotaUpdated(q: PluginQuotaSnapshot | null) {
        quotaPushes.push(q);
      },
      reportAccountsUpdated(a: PluginAccountsSnapshot | null) {
        accountsPushes.push(a);
      },
    });

    const listed = await codexAccountsHandler.list(ctx);
    expect(listed.accounts.length).toBe(1);
    const firstId = listed.accounts[0]!.id;

    // Add second account via isolated CODEX_HOME
    const addRes = await codexAccountsHandler.add!(
      ctx,
      { label: "Codex小王" },
      new AbortController().signal,
    );
    expect(addRes.ok).toBe(true);
    expect(addRes.accounts?.accounts.length).toBe(2);
    const secondId = addRes.accounts!.activeAccountId!;
    expect(secondId).not.toBe(firstId);
    expect(resolveCodexHomeForAccount(ctx, firstId)).not.toBe(
      resolveCodexHomeForAccount(ctx, secondId),
    );

    // Refresh quota across all enabled accounts
    const qRes = await codexAccountsHandler.refreshQuota!(
      ctx,
      undefined,
      new AbortController().signal,
    );
    expect(qRes.ok).toBe(true);
    const firstSnap = qRes.accounts!.accounts.find((a) => a.id === firstId)!;
    const secondSnap = qRes.accounts!.accounts.find((a) => a.id === secondId)!;
    expect(firstSnap.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.8, 5);
    expect(secondSnap.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.35, 5);
    expect(accountsPushes.length).toBeGreaterThan(0);
    expect(quotaPushes.length).toBeGreaterThan(0);
  });

  test("refreshQuota bypasses hanging account/read for local ChatGPT auth.json, deduplicates concurrent calls, and backs off failures", async () => {
    const dir = makeTempDir();
    const pluginDataDir = path.join(dir, "codex-data");
    const ambientHome = path.join(dir, "user-home");
    const spawnLog = path.join(dir, "spawns.log");
    writeCodexAuth(path.join(ambientHome, ".codex"), "hung@example.com", "plus", "rt-hung");

    const fakeBin = writeFakeExecutable(
      dir,
      "fake-codex-hung",
      `
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) {
  console.log("codex-cli 0.180.0");
  process.exit(0);
}
if (process.env.SPAWN_LOG) appendFileSync(process.env.SPAWN_LOG, "spawn\\n");
const send = (v) => console.log(JSON.stringify(v));
for await (const line of createInterface({ input: process.stdin })) {
  const req = JSON.parse(line);
  if (req.id === undefined) continue;
  if (req.method === "initialize") {
    send({ id: req.id, result: {} });
  } else if (req.method === "account/read") {
    // Intentionally hang forever; ChatGPT slots with local auth.json must not call this.
  } else if (req.method === "account/rateLimits/read") {
    await new Promise((r) => setTimeout(r, 40));
    if (process.env.RATE_LIMIT_MODE === "fail") {
      send({ id: req.id, error: { code: -32603, message: "failed to fetch codex rate limits: proxy unreachable" } });
    } else if (process.env.RATE_LIMIT_MODE === "signed-out") {
      send({ id: req.id, error: { code: -32603, message: "Your access token could not be refreshed. Please log out and sign in again." } });
    } else {
      send({
        id: req.id,
        result: {
          rateLimits: {
            limitId: "codex",
            primary: { windowDurationMins: 300, usedPercent: 30 },
          },
        },
      });
    }
  }
}
`,
    );

    const ctx = makeHostCtx(dir, {
      pluginDataDir,
      config: { binaryPath: fakeBin },
      env: { PATH: dir, HOME: ambientHome, SPAWN_LOG: spawnLog },
    });

    const spawnCount = () =>
      existsSync(spawnLog)
        ? readFileSync(spawnLog, "utf8").trim().split("\n").filter(Boolean).length
        : 0;

    // Concurrent single-flight deduplication: 3 parallel refreshes spawn only 1 process.
    const [ok1, ok2, ok3] = await Promise.all([
      codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal),
      codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal),
      codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal),
    ]);
    expect(ok1.ok).toBe(true);
    expect(ok2.ok).toBe(true);
    expect(ok3.ok).toBe(true);
    expect(spawnCount()).toBe(1);
    expect(ok1.accounts!.accounts[0]!.status).toBe("ready");
    expect(ok1.accounts!.accounts[0]!.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(
      0.7,
      5,
    );

    // When all slots fail, refreshQuota returns ok: false, keeps prior cached quota,
    // and applies backoff on immediate retry under identical env/config.
    ctx.env = { PATH: dir, HOME: ambientHome, SPAWN_LOG: spawnLog, RATE_LIMIT_MODE: "fail" };
    const failRes = await codexAccountsHandler.refreshQuota!(
      ctx,
      undefined,
      new AbortController().signal,
    );
    expect(failRes.ok).toBe(false);
    expect(spawnCount()).toBe(2);
    expect(failRes.accounts!.accounts[0]!.status).toBe("error");
    expect(failRes.accounts!.accounts[0]!.error).toContain("proxy unreachable");
    expect(
      failRes.accounts!.accounts[0]!.quotaGroups?.[0]?.buckets[0]?.remainingFraction,
    ).toBeCloseTo(0.7, 5);

    // Immediate retry with same env hits backoff and avoids re-spawning the CLI.
    const backoffRes = await codexAccountsHandler.refreshQuota!(
      ctx,
      undefined,
      new AbortController().signal,
    );
    expect(backoffRes.ok).toBe(false);
    expect(spawnCount()).toBe(2);

    // Changing env clears backoff and immediately probes signed-out state.
    ctx.env = { PATH: dir, HOME: ambientHome, SPAWN_LOG: spawnLog, RATE_LIMIT_MODE: "signed-out" };
    const outRes = await codexAccountsHandler.refreshQuota!(
      ctx,
      undefined,
      new AbortController().signal,
    );
    expect(outRes.ok).toBe(false);
    expect(spawnCount()).toBe(3);
    expect(outRes.accounts!.accounts[0]!.status).toBe("signedOut");
  });

  test("classifyCodexFailoverError parses reset hints, fallback cooldown, and auth errors", () => {
    const now = new Date(2026, 11, 29, 10, 0, 0, 0).getTime();

    const atFuture = classifyCodexFailoverError(
      "You've hit your usage limit. Try again at 2:58 PM.",
      now,
    );
    expect(atFuture?.kind).toBe("quota");
    if (atFuture?.kind === "quota") {
      const dt = new Date(atFuture.resetUntilMs);
      expect(dt.getDate()).toBe(29);
      expect(dt.getHours()).toBe(14);
      expect(dt.getMinutes()).toBe(58);
    }

    const atPast = classifyCodexFailoverError(
      "You've hit your usage limit. Try again at 9:30 AM.",
      now,
    );
    expect(atPast?.kind).toBe("quota");
    if (atPast?.kind === "quota") {
      const dt = new Date(atPast.resetUntilMs);
      expect(dt.getDate()).toBe(30);
      expect(dt.getHours()).toBe(9);
      expect(dt.getMinutes()).toBe(30);
    }

    const in15m = classifyCodexFailoverError(
      "usage_limit_reached: please try again in 15m.",
      now,
    );
    expect(in15m).toEqual({ kind: "quota", resetUntilMs: now + 15 * 60_000 });

    const inCompound = classifyCodexFailoverError(
      "Rate limit exceeded. Try again in 1 hour 30 minutes.",
      now,
    );
    expect(inCompound).toEqual({ kind: "quota", resetUntilMs: now + 90 * 60_000 });

    expect(classifyCodexFailoverError("usageLimitExceeded", now)).toEqual({
      kind: "quota",
      resetUntilMs: now + DEFAULT_CODEX_COOLDOWN_MS,
    });
    expect(classifyCodexFailoverError("HTTP 429 Too Many Requests", now)).toEqual({
      kind: "quota",
      resetUntilMs: now + DEFAULT_CODEX_COOLDOWN_MS,
    });
    expect(classifyCodexFailoverError("Request failed with status: 429", now)).toEqual({
      kind: "quota",
      resetUntilMs: now + DEFAULT_CODEX_COOLDOWN_MS,
    });

    const inDecimal = classifyCodexFailoverError(
      "Usage limit hit. Try again in 1.5 hours. Upgrade to Pro for more.",
      now,
    );
    expect(inDecimal).toEqual({ kind: "quota", resetUntilMs: now + 90 * 60_000 });

    const atWithTrailingSentence = classifyCodexFailoverError(
      "You've hit your usage limit. Try again at 2:58 PM. Upgrade to Pro to keep going.",
      now,
    );
    expect(atWithTrailingSentence?.kind).toBe("quota");
    if (atWithTrailingSentence?.kind === "quota") {
      const dt = new Date(atWithTrailingSentence.resetUntilMs);
      expect(dt.getDate()).toBe(29);
      expect(dt.getHours()).toBe(14);
      expect(dt.getMinutes()).toBe(58);
    }

    const noYearDate = classifyCodexFailoverError(
      "You've hit your usage limit. Try again at Dec 30, 2:58 PM.",
      now,
    );
    expect(noYearDate?.kind).toBe("quota");
    if (noYearDate?.kind === "quota") {
      const dt = new Date(noYearDate.resetUntilMs);
      expect(dt.getMonth()).toBe(11);
      expect(dt.getDate()).toBe(30);
      expect(dt.getHours()).toBe(14);
      expect(dt.getMinutes()).toBe(58);
    }

    const almostNow = classifyCodexFailoverError(
      "Usage limit reached. Try again at 10:00:01 AM.",
      now,
    );
    expect(almostNow).toEqual({
      kind: "quota",
      resetUntilMs: now + MIN_CODEX_COOLDOWN_MS,
    });

    expect(
      classifyCodexFailoverError("Usage limit reached. Try again in 15m, or upgrade.", now),
    ).toEqual({ kind: "quota", resetUntilMs: now + 15 * 60_000 });

    const atComma = classifyCodexFailoverError(
      "Usage limit reached. Try again at 2:58 PM, or upgrade.",
      now,
    );
    expect(atComma?.kind).toBe("quota");
    if (atComma?.kind === "quota") {
      const dt = new Date(atComma.resetUntilMs);
      expect(dt.getDate()).toBe(29);
      expect(dt.getHours()).toBe(14);
      expect(dt.getMinutes()).toBe(58);
    }

    const dateTimeComma = classifyCodexFailoverError(
      "Usage limit reached. Try again at Dec 30, 2:58 PM, or upgrade.",
      now,
    );
    expect(dateTimeComma?.kind).toBe("quota");
    if (dateTimeComma?.kind === "quota") {
      const dt = new Date(dateTimeComma.resetUntilMs);
      expect(dt.getMonth()).toBe(11);
      expect(dt.getDate()).toBe(30);
      expect(dt.getHours()).toBe(14);
      expect(dt.getMinutes()).toBe(58);
    }

    expect(classifyCodexFailoverError("Order 429 could not be saved", now)).toBeNull();
    expect(
      classifyCodexFailoverError(
        "Your access token could not be refreshed. Please log out and sign in again.",
        now,
      ),
    ).toEqual({ kind: "auth" });
    expect(classifyCodexFailoverError("Syntax error in foo.ts", now)).toBeNull();
  });

  test("preserves runtime limitedUntil in snapshots, honors balancing strategies, and notifies listeners", async () => {
    const dir = makeTempDir();
    const store = new CodexAccountStore(dir);
    const s1 = path.join(dir, "s1");
    const s2 = path.join(dir, "s2");
    const s3 = path.join(dir, "s3");
    writeCodexAuth(s1, "a@example.com", "plus", "rt-1");
    writeCodexAuth(s2, "b@example.com", "plus", "rt-2");
    writeCodexAuth(s3, "c@example.com", "plus", "rt-3");

    const now = Date.now();
    const a = store.upsertFromCodexHome(s1, {
      makeActive: true,
      quotaGroups: [
        {
          name: "Codex",
          buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.9 }],
        },
      ],
    })!;
    const b = store.upsertFromCodexHome(s2, {
      quotaGroups: [
        {
          name: "Codex",
          buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.4 }],
        },
      ],
    })!;
    const c = store.upsertFromCodexHome(s3, {
      quotaGroups: [
        {
          name: "Codex",
          buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: 0.8 }],
        },
      ],
    })!;

    const resetAt = now + 10 * 60_000;
    store.markSlotLimited(a.id, resetAt, "usage limit");
    const snap = store.toSnapshot(now);
    const snapA = snap.accounts.find((x) => x.id === a.id)!;
    expect(snapA.status).toBe("limited");
    expect(snapA.limitedUntil).toBe(resetAt);

    store.updateSlotQuota(a.id, { quotaGroups: [], error: null });
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.status).toBe("limited");
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.limitedUntil).toBe(resetAt);
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.error).toBe("usage limit");

    store.upsertFromCodexHome(s1, { quotaGroups: [] });
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.status).toBe("limited");
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.limitedUntil).toBe(resetAt);

    const afterExpiry = store.toSnapshot(resetAt + 1_000).accounts.find((x) => x.id === a.id)!;
    expect(afterExpiry.status).toBe("ready");
    expect(afterExpiry.limitedUntil).toBeNull();
    expect(afterExpiry.error).toBeNull();

    store.updateSlotQuota(a.id, { error: "proxy unreachable" });
    const withRealErr = store.toSnapshot(resetAt + 1_000).accounts.find((x) => x.id === a.id)!;
    expect(withRealErr.status).toBe("error");
    expect(withRealErr.error).toBe("proxy unreachable");
    store.markSlotLimited(a.id, resetAt, "usage limit");

    store.setBalanceStrategy("manual");
    expect(store.selectNextAvailable({ nowMs: now })).toBeNull();

    store.setBalanceStrategy("fill-first");
    expect(store.selectNextAvailable({ nowMs: now })?.id).toBe(b.id);

    store.setBalanceStrategy("most-remaining");
    expect(store.selectNextAvailable({ nowMs: now })?.id).toBe(c.id);

    store.setBalanceStrategy("round-robin");
    const first = store.selectNextAvailable({ nowMs: now })?.id;
    const second = store.selectNextAvailable({ nowMs: now })?.id;
    expect(first).not.toBe(second);
    expect([b.id, c.id]).toContain(first!);
    expect([b.id, c.id]).toContain(second!);
    expect(store.selectNextAvailable({ nowMs: now, exclude: [b.id, c.id] })).toBeNull();

    store.markSlotSignedOut(b.id, "Sign in required");
    expect(store.selectNextAvailable({ strategy: "fill-first", nowMs: now })?.id).toBe(c.id);

    const events: string[] = [];
    const hostCtx = makeHostCtx(dir, { locale: "en", env: {} });
    const sharedStore = codexAccountStoreFor(hostCtx);
    const unsub = sharedStore.onAccountChanged((e) =>
      events.push(`${e.reason}:${e.activeAccountId}:${e.balanceStrategy}`),
    );
    await codexAccountsHandler.activate!(hostCtx, c.id, new AbortController().signal);
    await codexAccountsHandler.setBalance!(hostCtx, "fill-first");
    await codexAccountsHandler.setEnabled!(hostCtx, b.id, false);
    await codexAccountsHandler.remove!(hostCtx, b.id, new AbortController().signal);
    unsub();
    await codexAccountsHandler.setBalance!(hostCtx, "manual");
    expect(events).toEqual([
      `activate:${c.id}:round-robin`,
      `setBalance:${c.id}:fill-first`,
      `setEnabled:${c.id}:fill-first`,
      `remove:${c.id}:fill-first`,
    ]);
  });

  test("authMode apiKey short-circuits all OAuth entry points even when ambient auth.json exists", async () => {
    const dir = makeTempDir();
    const pluginDataDir = path.join(dir, "plugin-data");
    const ambientHome = path.join(dir, "user-home");
    writeCodexAuth(path.join(ambientHome, ".codex"), "ambient@example.com", "pro", "rt-ambient");

    const apiCtx = makeHostCtx(dir, {
      pluginDataDir,
      config: { authMode: "apiKey", apiBaseUrl: "https://api.openai.com/v1" },
      secrets: { apiKey: "sk-test-secret-1234567890" },
      env: { PATH: dir, HOME: ambientHome },
    });

    // 1. Empty vault + ambient auth.json must NOT adopt or touch OAuth files.
    const listed = await codexAccountsHandler.list(apiCtx, { refresh: true });
    expect(listed.accounts).toEqual([]);
    expect(listed.activeAccountId).toBeNull();
    expect(existsSync(path.join(pluginDataDir, "accounts.json"))).toBe(false);
    expect(existsSync(path.join(pluginDataDir, "accounts"))).toBe(false);

    const selected = await codexAccountsHandler.selectAccount!(apiCtx, {
      strategy: "manual",
      accounts: [],
      activeAccountId: null,
    });
    expect(selected).toEqual({
      accountId: null,
      strategy: "manual",
      reason: "api_key_mode",
    });
    expect(resolveCodexAccountSelection(apiCtx)).toEqual({
      accountId: null,
      strategy: "manual",
      reason: "api_key_mode",
    });
    expect(resolveCodexHomeForAccount(apiCtx)).toBeUndefined();
    expect(assertAccountPoolUsable(apiCtx)).toBeNull();
    expect(await exportLocalCodexCredentials(apiCtx)).toBeNull();
    expect(await syncCodexCredentials(apiCtx)).toEqual({ changed: false, switched: false });

    const refreshRes = await codexAccountsHandler.refreshQuota!(apiCtx);
    expect(refreshRes.ok).toBe(true);
    expect(refreshRes.accounts?.accounts).toEqual([]);
    expect(existsSync(path.join(pluginDataDir, "accounts.json"))).toBe(false);

    // 2. Existing OAuth vault remains untouched when switching into apiKey mode.
    const oauthCtx = makeHostCtx(dir, {
      pluginDataDir,
      config: { authMode: "oauth" },
      env: { PATH: dir, HOME: ambientHome },
    });
    const oauthList = await codexAccountsHandler.list(oauthCtx);
    expect(oauthList.accounts).toHaveLength(1);
    const accountsJsonBefore = readFileSync(path.join(pluginDataDir, "accounts.json"), "utf8");

    expect((await codexAccountsHandler.list(apiCtx)).accounts).toEqual([]);
    expect(resolveCodexHomeForAccount(apiCtx)).toBeUndefined();
    expect(resolveCodexHomeForAccount(apiCtx, oauthList.accounts[0]!.id)).toBeUndefined();
    expect(readFileSync(path.join(pluginDataDir, "accounts.json"), "utf8")).toBe(
      accountsJsonBefore,
    );
  });

  test("selectAccount never falls back to active when all accounts are disabled or cooled down, and rejects explicit disabled/deleted IDs", async () => {
    const dir = makeTempDir();
    const ctx = makeHostCtx(dir, { pluginDataDir: dir });
    const store = codexAccountStoreFor(ctx);
    const s1 = path.join(dir, "s1");
    const s2 = path.join(dir, "s2");
    writeCodexAuth(s1, "one@example.com", "plus", "rt-1");
    writeCodexAuth(s2, "two@example.com", "plus", "rt-2");
    const a = store.upsertFromCodexHome(s1, { makeActive: true })!;
    const b = store.upsertFromCodexHome(s2, { makeActive: false })!;

    // Disable all accounts -> selectAccount returns null, resolveCodexHome returns undefined, assertAccountPoolUsable throws.
    store.setEnabled(a.id, false);
    store.setEnabled(b.id, false);
    for (const strategy of ["manual", "fill-first", "round-robin", "most-remaining"]) {
      const res = await codexAccountsHandler.selectAccount!(ctx, {
        strategy,
        accounts: store.toSnapshot().accounts,
        activeAccountId: a.id,
      });
      expect(res).toMatchObject({ accountId: null, strategy, reason: "all_accounts_disabled" });
    }
    expect(resolveCodexHomeForAccount(ctx)).toBeUndefined();
    expect(resolveCodexHomeForAccount(ctx, a.id)).toBeUndefined();
    expect(() => assertAccountPoolUsable(ctx)).toThrow(/No usable Codex OAuth account/);
    expect(() => assertAccountPoolUsable(ctx, a.id)).toThrow(/disabled/);
    expect(() => assertAccountPoolUsable(ctx, "codex_deleted_999")).toThrow(/does not exist/);
    expect(() =>
      resolveCodexAccountSelection(ctx, { requestedAccountId: a.id }),
    ).toThrow(/disabled/);
    expect(() =>
      resolveCodexAccountSelection(ctx, { requestedAccountId: "codex_deleted_999" }),
    ).toThrow(/does not exist/);

    // Re-enable both, then rate-limit both -> must not fall back to active.
    store.setEnabled(a.id, true);
    store.setEnabled(b.id, true);
    const future = Date.now() + 120_000;
    store.markSlotLimited(a.id, future, "429");
    store.markSlotLimited(b.id, future, "429");
    const limitedSel = await codexAccountsHandler.selectAccount!(ctx, {
      strategy: "fill-first",
      accounts: store.toSnapshot().accounts,
      activeAccountId: a.id,
    });
    expect(limitedSel).toMatchObject({ accountId: null, reason: "all_accounts_limited" });
    expect(resolveCodexHomeForAccount(ctx)).toBeUndefined();
    expect(() => assertAccountPoolUsable(ctx)).toThrow(/No usable Codex OAuth account/);
    expect(() => assertAccountPoolUsable(ctx, a.id)).toThrow(/rate-limited/);
  });

  test("modelLimitedUntil cools down only the target model while preserving v1 accounts.json compatibility", async () => {
    const dir = makeTempDir();
    const ctx = makeHostCtx(dir, { pluginDataDir: dir });
    const store = codexAccountStoreFor(ctx);
    const s1 = path.join(dir, "s1");
    const s2 = path.join(dir, "s2");
    writeCodexAuth(s1, "m1@example.com", "plus", "rt-1");
    writeCodexAuth(s2, "m2@example.com", "plus", "rt-2");
    const a = store.upsertFromCodexHome(s1, { makeActive: true })!;
    const b = store.upsertFromCodexHome(s2, { makeActive: false })!;

    // Default balanceStrategy remains "manual" and version stays 1.
    const rawBefore = JSON.parse(readFileSync(store.indexFile, "utf8")) as Record<string, unknown>;
    expect(rawBefore.version).toBe(1);
    expect(rawBefore.balanceStrategy).toBe("manual");

    const now = Date.now();
    const resetAt = now + 180_000;
    recordAccountLimited(ctx, a.id, resetAt, "gpt-5.4");
    const rawAfter = JSON.parse(readFileSync(store.indexFile, "utf8")) as {
      version: number;
      balanceStrategy: string;
      accounts: Array<Record<string, unknown>>;
    };
    expect(rawAfter.version).toBe(1);
    expect(rawAfter.balanceStrategy).toBe("manual");
    expect((rawAfter.accounts[0]!.modelLimitedUntil as Record<string, number>)["gpt-5.4"]).toBe(
      resetAt,
    );
    expect(rawAfter.accounts[1]!.modelLimitedUntil).toBeUndefined();

    // Global status of `a` remains "ready" for other models, while gpt-5.4 routes to `b`.
    expect(store.toSnapshot(now).accounts[0]!.status).toBe("ready");
    store.setBalanceStrategy("fill-first");
    expect(
      resolveCodexAccountSelection(ctx, { model: "gpt-5.4", nowMs: now }).accountId,
    ).toBe(b.id);
    expect(
      resolveCodexAccountSelection(ctx, { model: "gpt-4.1", nowMs: now }).accountId,
    ).toBe(a.id);

    // When all accounts are model-limited for gpt-5.4, selection returns null and guard throws,
    // while another model still succeeds.
    recordAccountLimited(ctx, b.id, resetAt, "gpt-5.4");
    expect(
      resolveCodexAccountSelection(ctx, { model: "gpt-5.4", nowMs: now }),
    ).toMatchObject({ accountId: null, reason: "all_accounts_model_limited" });
    expect(() => assertAccountPoolUsable(ctx, undefined, "gpt-5.4", now)).toThrow(
      /No usable Codex OAuth account/,
    );
    expect(assertAccountPoolUsable(ctx, undefined, "gpt-4.1", now)?.id).toBe(a.id);

    // After expiry, `a` is usable for gpt-5.4 again.
    expect(
      resolveCodexAccountSelection(ctx, { model: "gpt-5.4", nowMs: resetAt + 1_000 }).accountId,
    ).toBe(a.id);
  });

  test("selectAccount read-selection is idempotent until commitAccountUse and resets stickiness on activate", async () => {
    const dir = makeTempDir();
    const ctx = makeHostCtx(dir, { pluginDataDir: dir });
    const store = codexAccountStoreFor(ctx);
    const s1 = path.join(dir, "s1");
    const s2 = path.join(dir, "s2");
    const s3 = path.join(dir, "s3");
    writeCodexAuth(s1, "rr1@example.com", "plus", "rt-1");
    writeCodexAuth(s2, "rr2@example.com", "plus", "rt-2");
    writeCodexAuth(s3, "rr3@example.com", "plus", "rt-3");
    const a = store.upsertFromCodexHome(s1, { makeActive: true })!;
    const b = store.upsertFromCodexHome(s2, { makeActive: false })!;
    const c = store.upsertFromCodexHome(s3, { makeActive: false })!;
    store.setBalanceStrategy("round-robin");

    const snap = store.toSnapshot();
    // Repeated selectAccount calls must NOT advance the round-robin cursor.
    const p1 = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-1",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    const p2 = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-1",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    const p3 = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-2",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    expect(p1).toMatchObject({ accountId: a.id });
    expect(p2).toMatchObject({ accountId: a.id });
    expect(p3).toMatchObject({ accountId: a.id });

    // Committing sess-1 advances the cursor to b and binds sess-1 stickily to a.
    commitAccountUse(ctx, a.id, { sessionId: "sess-1" });
    // Duplicate commit for same sticky session does not double-advance cursor.
    commitAccountUse(ctx, a.id, { sessionId: "sess-1" });

    const s1Sticky = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-1",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    expect(s1Sticky).toMatchObject({ accountId: a.id, reason: "sticky" });

    const s2First = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-2",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    const s2Second = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-2",
      strategy: "round-robin",
      accounts: snap.accounts,
      activeAccountId: snap.activeAccountId,
    });
    expect(s2First).toMatchObject({ accountId: b.id });
    expect(s2Second).toMatchObject({ accountId: b.id });

    // Activating account c resets sticky sessions (working around runner.js missing reset).
    await codexAccountsHandler.activate!(ctx, c.id, new AbortController().signal);
    const afterActivate = await codexAccountsHandler.selectAccount!(ctx, {
      sessionId: "sess-1",
      strategy: "round-robin",
      accounts: store.toSnapshot().accounts,
      activeAccountId: c.id,
    });
    expect(afterActivate).toMatchObject({ accountId: a.id });
    expect(afterActivate && typeof afterActivate === "object" ? afterActivate.reason : undefined).toBeUndefined();
  });

  test("hot-reloads external modifications to accounts.json without recreating store", () => {
    const dir = makeTempDir();
    const store = new CodexAccountStore(dir);
    const s1 = path.join(dir, "s1");
    writeCodexAuth(s1, "reload@example.com", "plus", "rt-1");
    const slot = store.upsertFromCodexHome(s1, { label: "Initial", makeActive: true })!;
    expect(store.accounts[0]!.label).toBe("Initial");

    // Externally mutate accounts.json on disk.
    const raw = JSON.parse(readFileSync(store.indexFile, "utf8")) as {
      version: 1;
      activeAccountId: string | null;
      balanceStrategy: string;
      accounts: Array<Record<string, unknown>>;
    };
    raw.balanceStrategy = "fill-first";
    raw.accounts[0]!.label = "Externally Renamed";
    raw.accounts[0]!.enabled = false;
    writeFileSync(store.indexFile, `${JSON.stringify(raw, null, 2)}\n`, "utf8");

    expect(store.balanceStrategy).toBe("fill-first");
    expect(store.find(slot.id)?.label).toBe("Externally Renamed");
    expect(store.find(slot.id)?.enabled).toBe(false);
    expect(store.resolveSelection()).toMatchObject({
      accountId: null,
      reason: "all_accounts_disabled",
    });
  });

  test("remove uses maintenance lock to stop active clients, blocks spawns, and surfaces rmSync errors", async () => {
    const dir = makeTempDir();
    const ctx = makeHostCtx(dir, { pluginDataDir: dir });
    const store = codexAccountStoreFor(ctx);
    const s1 = path.join(dir, "s1");
    writeCodexAuth(s1, "locked@example.com", "plus", "rt-1");
    const slot = store.upsertFromCodexHome(s1, { makeActive: true })!;
    const slotHome = store.slotCodexHome(slot.id);

    // Spawn a real child holding cwd=slotHome (guarantees EBUSY on Windows until killed).
    const holder = Bun.spawn([process.execPath, "-e", "setInterval(() => {}, 500)"], {
      cwd: slotHome,
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
      windowsHide: true,
    });
    cleanups.push(async () => {
      try {
        holder.kill("SIGKILL");
        await holder.exited;
      } catch {
        // already exited
      }
    });
    // Wait briefly so the child process has acquired cwd lock.
    await Bun.sleep(100);

    if (process.platform === "win32") {
      // Unregistered lock: handler must NOT swallow rmSync failure and must preserve account record.
      const failRes = await codexAccountsHandler.remove!(
        ctx,
        slot.id,
        new AbortController().signal,
      );
      expect(failRes.ok).toBe(false);
      expect(store.find(slot.id)).toBeDefined();
    }

    // Register the holding client in codexClientRegistry; remove must stop it under maintenance lock.
    let stopCalled = false;
    let spawnBlockedDuringStop = false;
    let releaseStop!: () => void;
    const stopGate = new Promise<void>((resolve) => {
      releaseStop = resolve;
    });
    codexClientRegistry.register({
      id: "test-slot-holder",
      codexHome: slotHome,
      stop: async () => {
        stopCalled = true;
        // Start a concurrent spawn attempt while maintenance lock is held.
        let resumed = false;
        const waiter = codexClientRegistry.waitForMaintenance(slotHome).then(() => {
          resumed = true;
        });
        await Bun.sleep(30);
        spawnBlockedDuringStop = !resumed;
        holder.kill("SIGKILL");
        await holder.exited;
        releaseStop();
        void waiter;
      },
    });

    const okRes = await codexAccountsHandler.remove!(ctx, slot.id, new AbortController().signal);
    await stopGate;
    expect(stopCalled).toBe(true);
    expect(spawnBlockedDuringStop).toBe(true);
    expect(okRes.ok).toBe(true);
    expect(store.find(slot.id)).toBeUndefined();
    expect(existsSync(store.slotDir(slot.id))).toBe(false);
  });

  test("parses 0.180.0 accounts/spend controls and merges sparse rate-limit updates without wiping metadata", () => {
    expect(
      parseCodexAccountResponse({
        requiresOpenaiAuth: false,
        account: { type: "amazonBedrock", usesCodexManagedCredentials: true },
      }),
    ).toEqual({
      type: "amazonBedrock",
      email: null,
      plan: null,
      workspaceName: null,
      usesCodexManagedCredentials: true,
      signedOut: false,
    });
    expect(
      parseCodexAccountResponse({
        requiresOpenaiAuth: false,
        account: { type: "gcp" },
      }),
    ).toEqual({
      type: "gcp",
      email: null,
      plan: null,
      workspaceName: null,
      signedOut: false,
    });
    expect(
      parseCodexAccountResponse({
        requiresOpenaiAuth: true,
        account: {
          type: "chatgpt",
          email: "ws@example.com",
          planType: "team",
          workspaceName: "Acme Eng",
        },
      }),
    ).toEqual({
      type: "chatgpt",
      email: "ws@example.com",
      plan: "team",
      workspaceName: "Acme Eng",
      signedOut: false,
    });

    const prevFull = {
      ordinaryUsageAllowed: false,
      accountId: "acct-1",
      rateLimits: {
        limitId: "codex",
        limitName: "Codex",
        primary: { usedPercent: 25, windowDurationMins: 300, resetsAt: 1710000000 },
        secondary: { usedPercent: 60, windowDurationMins: 10080, resetsAt: 1710500000 },
        spendControlReached: true,
        individualLimit: {
          unit: "usd",
          limit: "50.00",
          used: "50.00",
          remainingPercent: 0,
          resetsAt: 1800000000,
        },
        planType: "team",
      },
      rateLimitsByLimitId: {
        codex: {
          limitId: "codex",
          primary: { usedPercent: 25, windowDurationMins: 300 },
        },
        spark: {
          limitId: "spark",
          limitName: "Spark",
          primary: { usedPercent: 10, windowDurationMins: 60 },
        },
      },
    };

    const sparseUpdate = {
      rateLimits: {
        limitId: "codex",
        primary: { usedPercent: 80, windowDurationMins: null, resetsAt: null },
        secondary: null,
        spendControlReached: null,
        individualLimit: null,
        planType: null,
      },
    };

    const merged = mergeSparseRateLimits(prevFull, sparseUpdate);
    expect(merged.ordinaryUsageAllowed).toBe(false);
    expect(merged.accountId).toBe("acct-1");
    const mergedPrimary = (merged.rateLimits as Record<string, unknown>).primary as Record<
      string,
      unknown
    >;
    expect(mergedPrimary.usedPercent).toBe(80);
    expect(mergedPrimary.windowDurationMins).toBe(300);
    expect(mergedPrimary.resetsAt).toBe(1710000000);
    expect((merged.rateLimits as Record<string, unknown>).secondary).toEqual(
      prevFull.rateLimits.secondary,
    );
    expect((merged.rateLimitsByLimitId as Record<string, unknown>).spark).toEqual(
      prevFull.rateLimitsByLimitId.spark,
    );

    const meta = parseCodexRateLimitMetadata(merged);
    expect(meta.ordinaryUsageAllowed).toBe(false);
    expect(meta.spendControlReached).toBe(true);
    expect(meta.individualLimit).toMatchObject({
      unit: "usd",
      limit: "50.00",
      used: "50.00",
      remainingPercent: 0,
      unlimited: false,
      resetsAt: 1800000000 * 1000,
    });
  });

  test("exports minimal OAuth credentials and syncs them into an isolated remote slot", async () => {
    const desktopDir = makeTempDir("baocode-desktop-");
    const remoteDir = makeTempDir("baocode-remote-");
    const stage1 = path.join(desktopDir, "stage1");
    const stage2 = path.join(desktopDir, "stage2");
    writeCodexAuth(stage1, "alice-dev@example.com", "pro", "rt-alice", {
      OPENAI_API_KEY: "sk-must-never-be-exported-123456",
    });
    writeCodexAuth(stage2, "bob-dev@example.com", "plus", "rt-bob");

    const desktopCtx = makeHostCtx(desktopDir, { pluginDataDir: desktopDir });
    const desktopStore = codexAccountStoreFor(desktopCtx);
    desktopStore.upsertFromCodexHome(stage1, { makeActive: true });

    const exported1 = await exportLocalCodexCredentials(desktopCtx);
    expect(exported1).not.toBeNull();
    expect(exported1!.format).toBe("codex-oauth-auth-v1");
    expect(exported1!.account).toBe(maskEmail("alice-dev@example.com"));
    const decoded1 = Buffer.from(String(exported1!.authJsonBase64), "base64").toString("utf8");
    expect(decoded1).not.toContain("OPENAI_API_KEY");
    expect(decoded1).not.toContain("sk-must-never-be-exported");

    const reported: PluginAccountsSnapshot[] = [];
    let nextPayload: Record<string, unknown> | null = exported1;
    const remoteCtx = makeHostCtx(remoteDir, {
      pluginDataDir: remoteDir,
      hostInfo: { isRemote: true, platform: process.platform, arch: process.arch },
      async readLocalCredentials() {
        return nextPayload;
      },
      reportAccountsUpdated(snap) {
        if (snap) reported.push(snap);
      },
    });

    const firstSync = await syncCodexCredentials(remoteCtx);
    expect(firstSync).toMatchObject({
      changed: true,
      switched: false,
      account: maskEmail("alice-dev@example.com"),
    });
    expect(reported).toHaveLength(1);
    expect(reported[0]!.accounts).toHaveLength(1);

    // Repeating with identical credentials is idempotent.
    const secondSync = await syncCodexCredentials(remoteCtx);
    expect(secondSync).toMatchObject({
      changed: false,
      switched: false,
      account: maskEmail("alice-dev@example.com"),
    });
    expect(reported).toHaveLength(1);

    // Switching desktop active account and re-syncing switches remote slot.
    desktopStore.upsertFromCodexHome(stage2, { makeActive: true });
    nextPayload = await exportLocalCodexCredentials(desktopCtx);
    const thirdSync = await syncCodexCredentials(remoteCtx);
    expect(thirdSync).toMatchObject({
      changed: true,
      switched: true,
      account: maskEmail("bob-dev@example.com"),
    });
    expect(reported).toHaveLength(2);
    expect(reported[1]!.accounts).toHaveLength(2);

    // Invalid payload safely returns unchanged.
    nextPayload = { format: "wrong", authJsonBase64: "bm9wZQ==" };
    expect(await syncCodexCredentials(remoteCtx)).toEqual({ changed: false, switched: false });
  });

  test("redacts sensitive OAuth tokens and secrets before persisting account errors", () => {
    const dir = makeTempDir();
    const hostSecret = "custom-gw-secret-token-445566";
    const ctx = makeHostCtx(dir, {
      pluginDataDir: dir,
      secrets: { apiKey: hostSecret },
    });
    const store = codexAccountStoreFor(ctx);
    const stage = path.join(dir, "s1");
    writeCodexAuth(stage, "redact@example.com", "plus", "rt-1");
    const slot = store.upsertFromCodexHome(stage, { makeActive: true })!;

    store.markSlotSignedOut(
      slot.id,
      `Authorization: Bearer secret_access_999999 refresh_token=rt_leak_88888 ${hostSecret} victim@example.org`,
      [hostSecret],
    );
    let rawDisk = readFileSync(store.indexFile, "utf8");
    expect(rawDisk).toContain("[REDACTED]");
    expect(rawDisk).not.toContain("secret_access_999999");
    expect(rawDisk).not.toContain("rt_leak_88888");
    expect(rawDisk).not.toContain(hostSecret);
    expect(rawDisk).not.toContain("victim@example.org");

    recordAccountLimited(
      ctx,
      slot.id,
      Date.now() + 60_000,
      undefined,
      `429 rate_limit_exceeded sk-secretkey1234567890 ${hostSecret}`,
    );
    rawDisk = readFileSync(store.indexFile, "utf8");
    expect(rawDisk).toContain("[REDACTED]");
    expect(rawDisk).not.toContain("sk-secretkey1234567890");
    expect(rawDisk).not.toContain(hostSecret);

    store.updateSlotQuota(slot.id, {
      error: `https://user:pass999@proxy.internal/api?access_token=tok_xyz ${hostSecret}`,
      extraSecrets: [hostSecret],
    });
    rawDisk = readFileSync(store.indexFile, "utf8");
    expect(rawDisk).not.toContain("pass999");
    expect(rawDisk).not.toContain("tok_xyz");
    expect(rawDisk).not.toContain(hostSecret);
  });

  test("surfaces maintenance stop failures on account remove without deleting slot or account", async () => {
    const dir = makeTempDir();
    const ctx = makeHostCtx(dir, {
      pluginDataDir: dir,
      env: { PATH: dir, HOME: dir },
    });
    const store = codexAccountStoreFor(ctx);
    const s1 = path.join(dir, "s1");
    writeCodexAuth(s1, "lock1@example.com", "plus", "rt-1");
    const a = store.upsertFromCodexHome(s1, { makeActive: true })!;

    const slotAHome = store.slotCodexHome(a.id);
    const unregFail = codexClientRegistry.register({
      id: "unstoppable-client",
      codexHome: slotAHome,
      stop: async () => {
        throw new Error("refused to terminate slot client");
      },
    });
    const failRemove = await codexAccountsHandler.remove!(ctx, a.id, new AbortController().signal);
    expect(failRemove.ok).toBe(false);
    expect(JSON.stringify(failRemove.message)).toContain("refused to terminate slot client");
    expect(store.find(a.id)).toBeDefined();
    expect(existsSync(store.slotDir(a.id))).toBe(true);
    unregFail();

    const okRemove = await codexAccountsHandler.remove!(ctx, a.id, new AbortController().signal);
    expect(okRemove.ok).toBe(true);
    expect(store.find(a.id)).toBeUndefined();
    expect(existsSync(store.slotDir(a.id))).toBe(false);
  });

  test("rejects empty dataDir/pluginDataDir during pre-initialize race without poisoning singleton store", async () => {
    const reportedAccounts: PluginAccountsSnapshot[] = [];
    const ctx: KernelHostContext = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: "",
      pluginDataDir: "",
      locale: "en",
      config: {},
      secrets: {},
      proxyEnv: {},
      env: {},
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
      log() {},
      async openUrl() {
        return false;
      },
      async beforeEdit() {},
      async afterEdit() {},
      onConfigUpdated() {
        return () => {};
      },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportStatusUpdated() {},
      reportAccountsUpdated(snap) {
        reportedAccounts.push(snap);
      },
      reportModelsUpdated() {},
      async promptInput() {
        return null;
      },
      async downloadAsset() {
        throw new Error("unused");
      },
      async forwardLoopback() {
        throw new Error("unused");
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
    };

    // Pre-initialize race (both dataDir and pluginDataDir empty or whitespace) must throw
    // without creating relative/tmpdir files or publishing empty account snapshots.
    expect(() => codexAccountStoreFor(ctx)).toThrow("not initialized");
    await expect(codexAccountsHandler.list(ctx)).rejects.toThrow("not initialized");
    await expect(
      codexAccountsHandler.selectAccount!(ctx, { sessionId: "s-pre", strategy: "manual" }),
    ).rejects.toThrow("not initialized");
    expect(() => new CodexSessionStateStore("")).toThrow("non-empty pluginDataDir");
    expect(() => new CodexSessionStateStore("   ")).toThrow("non-empty pluginDataDir");
    expect(reportedAccounts).toHaveLength(0);

    // Once runner's initialize mutates the SAME ctx object in place with real paths,
    // subsequent calls must succeed cleanly with zero poisoned cached state.
    const realRoot = makeTempDir("baocode-codex-post-init-");
    const realPluginDir = path.join(realRoot, "plugin-data");
    mkdirSync(realPluginDir, { recursive: true });
    ctx.dataDir = realRoot;
    ctx.pluginDataDir = realPluginDir;

    const store = codexAccountStoreFor(ctx);
    const stage = makeTempDir("baocode-codex-post-init-stage-");
    writeCodexAuth(stage, "recovered@example.com", "plus");
    store.upsertFromCodexHome(stage, {
      email: "recovered@example.com",
      plan: "plus",
      makeActive: true,
    });

    const snapshot = await codexAccountsHandler.list(ctx);
    expect(snapshot.accounts).toHaveLength(1);
    expect(snapshot.accounts[0]?.email).toBe(maskEmail("recovered@example.com"));
  });
});
