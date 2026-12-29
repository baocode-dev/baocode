import { afterEach, describe, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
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
  classifyCodexFailoverError,
  codexAccountsHandler,
  resolveCodexHomeForAccount,
} from "../src/accounts.ts";

const tempDirs: string[] = [];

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

function writeCodexAuth(dir: string, email: string, plan = "plus", refresh = "rt"): void {
  mkdirSync(dir, { recursive: true });
  writeFileSync(
    path.join(dir, "auth.json"),
    JSON.stringify({
      tokens: {
        id_token: makeFakeJwt(email, plan),
        access_token: "at",
        refresh_token: refresh,
      },
    }),
    "utf8",
  );
}

afterEach(() => {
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

    // Fake `codex` executable reading CODEX_HOME/auth.json for account/read + rateLimits
    // and writing new auth.json into CODEX_HOME during account/login/start.
    const fakeBin = path.join(dir, "fake-codex");
    writeFileSync(
      fakeBin,
      `#!${process.execPath}
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";

if (process.argv.includes("--version")) {
  console.log("codex-cli 0.150.0");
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
      reply({ requiresOpenaiAuth: true, account: info ? { type: "chatgpt", email: info.email, planType: info.plan } : null });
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
      "utf8",
    );
    chmodSync(fakeBin, 0o755);

    const accountsPushes: Array<PluginAccountsSnapshot | null> = [];
    const quotaPushes: Array<PluginQuotaSnapshot | null> = [];
    const ctx = {
      protocolVersion: 2,
      appVersion: "2.0.15",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir,
      locale: "zh",
      config: { binaryPath: fakeBin },
      secrets: {},
      proxyEnv: {},
      env: { PATH: dir, HOME: ambientHome },
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
      log() {},
      async openUrl() { return true; },
      reportActionProgress() {},
      reportQuotaUpdated(q: PluginQuotaSnapshot | null) { quotaPushes.push(q); },
      reportAccountsUpdated(a: PluginAccountsSnapshot | null) { accountsPushes.push(a); },
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const listed = await codexAccountsHandler.list(ctx);
    expect(listed.accounts.length).toBe(1);
    const firstId = listed.accounts[0]!.id;

    // Add second account via isolated CODEX_HOME
    const addRes = await codexAccountsHandler.add!(ctx, { label: "Codex小王" }, new AbortController().signal);
    expect(addRes.ok).toBe(true);
    expect(addRes.accounts?.accounts.length).toBe(2);
    const secondId = addRes.accounts!.activeAccountId!;
    expect(secondId).not.toBe(firstId);
    expect(resolveCodexHomeForAccount(ctx, firstId)).not.toBe(resolveCodexHomeForAccount(ctx, secondId));

    // Refresh quota across all enabled accounts
    const qRes = await codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal);
    expect(qRes.ok).toBe(true);
    const firstSnap = qRes.accounts!.accounts.find((a) => a.id === firstId)!;
    const secondSnap = qRes.accounts!.accounts.find((a) => a.id === secondId)!;
    expect(firstSnap.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.8, 5);
    expect(secondSnap.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.35, 5);
    expect(accountsPushes.length).toBeGreaterThan(0);
    expect(quotaPushes.length).toBeGreaterThan(0);
  });

  test("refreshQuota bypasses hanging account/read for local ChatGPT auth.json and reports failures honestly", async () => {
    const dir = makeTempDir();
    const pluginDataDir = path.join(dir, "codex-data");
    const ambientHome = path.join(dir, "user-home");
    writeCodexAuth(path.join(ambientHome, ".codex"), "hung@example.com", "plus", "rt-hung");

    // Fake CLI whose `account/read` never replies (simulating codex-cli 0.167+
    // workspace routing hang) while `account/rateLimits/read` succeeds or fails
    // based on RATE_LIMIT_MODE.
    const fakeBin = path.join(dir, "fake-codex-hung");
    writeFileSync(
      fakeBin,
      `#!${process.execPath}
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) {
  console.log("codex-cli 0.167.2");
  process.exit(0);
}
const send = (v) => console.log(JSON.stringify(v));
for await (const line of createInterface({ input: process.stdin })) {
  const req = JSON.parse(line);
  if (req.id === undefined) continue;
  if (req.method === "initialize") {
    send({ id: req.id, result: {} });
  } else if (req.method === "account/read") {
    // Intentionally hang forever; ChatGPT slots with local auth.json must not call this.
  } else if (req.method === "account/rateLimits/read") {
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
      "utf8",
    );
    chmodSync(fakeBin, 0o755);

    const ctx = {
      protocolVersion: 2,
      appVersion: "2.0.16",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir,
      locale: "zh",
      config: { binaryPath: fakeBin },
      secrets: {},
      proxyEnv: {},
      env: { PATH: dir, HOME: ambientHome },
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
      log() {},
      async openUrl() { return true; },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;

    const okRes = await codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal);
    expect(okRes.ok).toBe(true);
    expect(okRes.accounts!.accounts[0]!.status).toBe("ready");
    expect(okRes.accounts!.accounts[0]!.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.7, 5);

    // When all slots fail, refreshQuota must return ok: false and keep prior cached quota.
    ctx.env = { PATH: dir, HOME: ambientHome, RATE_LIMIT_MODE: "fail" };
    const failRes = await codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal);
    expect(failRes.ok).toBe(false);
    expect(failRes.accounts!.accounts[0]!.status).toBe("error");
    expect(failRes.accounts!.accounts[0]!.error).toContain("proxy unreachable");
    expect(failRes.accounts!.accounts[0]!.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBeCloseTo(0.7, 5);

    // Explicit auth revocation marks the slot signedOut and returns ok: false.
    ctx.env = { PATH: dir, HOME: ambientHome, RATE_LIMIT_MODE: "signed-out" };
    const outRes = await codexAccountsHandler.refreshQuota!(ctx, undefined, new AbortController().signal);
    expect(outRes.ok).toBe(false);
    expect(outRes.accounts!.accounts[0]!.status).toBe("signedOut");
  });

  test("classifyCodexFailoverError parses reset hints, fallback cooldown, and auth errors", () => {
    const now = new Date(2026, 11, 29, 10, 0, 0, 0).getTime();

    // Future local clock time on the same day.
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

    // Past local clock time rolls forward to the next day.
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

    // Relative duration.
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

    // No reset hint falls back to DEFAULT_CODEX_COOLDOWN_MS.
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

    // Decimal relative duration ("1.5 hours") and trailing sentence after clock time.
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

    // No-year date + clock time parses cleanly instead of returning NaN/fallback.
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

    // Very-soon clock time is clamped to MIN_CODEX_COOLDOWN_MS.
    const almostNow = classifyCodexFailoverError(
      "Usage limit reached. Try again at 10:00:01 AM.",
      now,
    );
    expect(almostNow).toEqual({
      kind: "quota",
      resetUntilMs: now + MIN_CODEX_COOLDOWN_MS,
    });

    // Comma-terminated hints ("Try again in 15m, or upgrade" / "Try again at 2:58 PM, or upgrade").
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

    // Bare business number 429 must not be misclassified as quota exhaustion.
    expect(classifyCodexFailoverError("Order 429 could not be saved", now)).toBeNull();

    // Signed-out auth failure.
    expect(
      classifyCodexFailoverError(
        "Your access token could not be refreshed. Please log out and sign in again.",
        now,
      ),
    ).toEqual({ kind: "auth" });

    // Unrelated error returns null.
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
      quotaGroups: [{ id: "codex", label: { en: "Codex", zh: "Codex", vi: "Codex" }, buckets: [{ id: "5h", remainingFraction: 0.9 }] }],
    })!;
    const b = store.upsertFromCodexHome(s2, {
      quotaGroups: [{ id: "codex", label: { en: "Codex", zh: "Codex", vi: "Codex" }, buckets: [{ id: "5h", remainingFraction: 0.4 }] }],
    })!;
    const c = store.upsertFromCodexHome(s3, {
      quotaGroups: [{ id: "codex", label: { en: "Codex", zh: "Codex", vi: "Codex" }, buckets: [{ id: "5h", remainingFraction: 0.8 }] }],
    })!;

    // markSlotLimited survives toSnapshot even when cached quotaGroups look non-zero.
    const resetAt = now + 10 * 60_000;
    store.markSlotLimited(a.id, resetAt, "usage limit");
    const snap = store.toSnapshot(now);
    const snapA = snap.accounts.find((x) => x.id === a.id)!;
    expect(snapA.status).toBe("limited");
    expect(snapA.limitedUntil).toBe(resetAt);

    // updateSlotQuota (e.g. refreshQuota) and upsert keep unexpired runtime cooldown.
    store.updateSlotQuota(a.id, {
      quotaGroups: [],
      error: null,
    });
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.status).toBe("limited");
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.limitedUntil).toBe(resetAt);
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.error).toBe("usage limit");

    store.upsertFromCodexHome(s1, { quotaGroups: [] });
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.status).toBe("limited");
    expect(store.toSnapshot(now).accounts.find((x) => x.id === a.id)?.limitedUntil).toBe(resetAt);

    // Once cooldown expires, account recovers to "ready" without leaving stale limit error.
    const afterExpiry = store.toSnapshot(resetAt + 1_000).accounts.find((x) => x.id === a.id)!;
    expect(afterExpiry.status).toBe("ready");
    expect(afterExpiry.limitedUntil).toBeNull();
    expect(afterExpiry.error).toBeNull();

    // Non-limit error remains visible as "error".
    store.updateSlotQuota(a.id, { error: "proxy unreachable" });
    const withRealErr = store.toSnapshot(resetAt + 1_000).accounts.find((x) => x.id === a.id)!;
    expect(withRealErr.status).toBe("error");
    expect(withRealErr.error).toBe("proxy unreachable");
    // Restore clean state on a for downstream assertions.
    store.markSlotLimited(a.id, resetAt, "usage limit");

    // Manual mode never auto-switches away from a limited active account.
    store.setBalanceStrategy("manual");
    expect(store.selectNextAvailable({ nowMs: now })).toBeNull();

    // Fill-first picks the first available slot (b).
    store.setBalanceStrategy("fill-first");
    expect(store.selectNextAvailable({ nowMs: now })?.id).toBe(b.id);

    // Most-remaining picks c (0.8 remaining vs b's 0.4 remaining).
    store.setBalanceStrategy("most-remaining");
    expect(store.selectNextAvailable({ nowMs: now })?.id).toBe(c.id);

    // Round-robin cycles through available accounts and respects exclude.
    store.setBalanceStrategy("round-robin");
    const first = store.selectNextAvailable({ nowMs: now })?.id;
    const second = store.selectNextAvailable({ nowMs: now })?.id;
    expect(first).not.toBe(second);
    expect([b.id, c.id]).toContain(first!);
    expect([b.id, c.id]).toContain(second!);
    expect(store.selectNextAvailable({ nowMs: now, exclude: [b.id, c.id] })).toBeNull();

    // Signed-out slot is excluded from selection.
    store.markSlotSignedOut(b.id, "Sign in required");
    expect(store.selectNextAvailable({ strategy: "fill-first", nowMs: now })?.id).toBe(c.id);

    // Change listener notifications from codexAccountsHandler (and unsubscribe).
    const events: string[] = [];
    const hostCtx = {
      protocolVersion: 2,
      appVersion: "2.0.19",
      platform: process.platform,
      arch: process.arch,
      dataDir: dir,
      pluginDataDir: dir,
      locale: "en",
      config: {},
      secrets: {},
      proxyEnv: {},
      env: {},
      hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
      log() {},
      async openUrl() { return true; },
      reportActionProgress() {},
      reportQuotaUpdated() {},
      reportAccountsUpdated() {},
      reportStatusUpdated() {},
      reportModelsUpdated() {},
    } as unknown as KernelHostContext;
    const handlerStore = codexAccountsHandler;
    const sharedStore = (await import("../src/accounts.ts")).codexAccountStoreFor(hostCtx);
    const unsub = sharedStore.onAccountChanged((e) => events.push(`${e.reason}:${e.activeAccountId}:${e.balanceStrategy}`));
    await handlerStore.activate!(hostCtx, c.id, new AbortController().signal);
    await handlerStore.setBalance!(hostCtx, "fill-first", new AbortController().signal);
    await handlerStore.setEnabled!(hostCtx, b.id, false, new AbortController().signal);
    await handlerStore.remove!(hostCtx, b.id, new AbortController().signal);
    unsub();
    await handlerStore.setBalance!(hostCtx, "manual", new AbortController().signal);
    expect(events).toEqual([
      `activate:${c.id}:round-robin`,
      `setBalance:${c.id}:fill-first`,
      `setEnabled:${c.id}:fill-first`,
      `remove:${c.id}:fill-first`,
    ]);
  });
});
