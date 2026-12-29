import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import type {
  KernelHostContext,
  PluginAccountsSnapshot,
  PluginQuotaSnapshot,
  PluginStatusPanel,
} from "@baocode/kernel-sdk";
import {
  codexAccountStoreFor,
  exportLocalCodexCredentials,
  maskEmail,
} from "../src/accounts.ts";
import {
  checkCodexHealth,
  clearDefaultModeRequestUserInputArgCache,
  isDefaultModeRequestUserInputArgUnsupported,
  managedBinaryPath,
  markDefaultModeRequestUserInputArgUnsupported,
} from "../src/connection.ts";
import { codexClientRegistry } from "../src/shared_contracts.ts";
import { codexStatusHooks, rateLimitWindows } from "../src/status.ts";
import { writeFakeExecutable } from "./harness.ts";

const dirs: string[] = [];
afterEach(async () => {
  clearDefaultModeRequestUserInputArgCache();
  codexClientRegistry.resetForTest();
  for (const dir of dirs.splice(0)) rmSync(dir, { force: true, recursive: true });
});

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

function fixture(mode = "normal") {
  const dir = mkdtempSync(join(tmpdir(), "baocode-status-"));
  dirs.push(dir);
  const log = join(dir, "requests.jsonl");
  writeFileSync(log, "");
  const binaryPath = writeFakeExecutable(
    dir,
    "fake-codex",
    `
import { appendFileSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
const mode = process.env.MODE;
if (process.argv.includes("--version")) { console.log("codex-cli 0.145.0"); process.exit(); }
const send = (value) => console.log(JSON.stringify(value));
const account = { type: "chatgpt", email: "private-user@example.org", planType: "plus", workspaceName: mode === "workspace" ? "Tea Lab" : null };
const limits = {
  limitId: "codex", primary: { windowDurationMins: 300, usedPercent: 25, resetsAt: 1710000000 },
  secondary: { windowDurationMins: 10080, usedPercent: 100 },
};
for await (const line of createInterface({input:process.stdin})) {
  const req = JSON.parse(line);
  appendFileSync(process.env.TEST_LOG, line + "\\n");
  if (req.id === undefined) continue;
  const reply = (result) => send({id:req.id,result});
  const fail = () => send({id:req.id,error:{code:-1,message:"secret-data"}});
  switch (req.method) {
    case "initialize": reply({}); break;
    case "account/read": {
      if (mode === "failed") { fail(); break; }
      if (mode === "bedrock") {
        reply({ requiresOpenaiAuth: false, account: { type: "amazonBedrock", usesCodexManagedCredentials: true } });
        break;
      }
      if (mode === "gcp") {
        reply({ requiresOpenaiAuth: false, account: { type: "gcp" } });
        break;
      }
      reply({ requiresOpenaiAuth: mode !== "custom",
        account: mode === "out" || mode === "custom" ? null
          : mode === "api" ? {type:"apiKey"} : account });
      break;
    }
    case "account/rateLimits/read":
      if (mode === "offline") fail();
      else if (mode === "legacy") reply({ rateLimits: limits });
      else if (mode === "spend") reply({
        ordinaryUsageAllowed: true,
        rateLimits: {
          ...limits,
          spendControlReached: true,
          individualLimit: { unit: "usd", limit: "25.00", used: "25.00", remainingPercent: 0, resetsAt: 1800000000 },
        },
      });
      else if (mode === "blocked") reply({
        ordinaryUsageAllowed: false, rateLimitResetCredits: {availableCount:2},
        rateLimits: { ...limits, credits:{hasCredits:true,balance:"15.25"}, normalModelSlug:"gpt-test" },
      });
      else reply({ rateLimits: limits, rateLimitsByLimitId: {
        codex: limits, extra: { limitName:"Extra", primary: {usedPercent:12, windowDurationMins:30} },
      } });
      break;
    case "account/login/start": {
      const done = (loginId, success) => send({method:"account/login/completed",params:{loginId,success}});
      const type = req.params.type;
      if (process.env.WRITE_AUTH_EMAIL && process.env.CODEX_HOME) {
        mkdirSync(process.env.CODEX_HOME, { recursive: true });
        const header = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
        const payload = Buffer.from(JSON.stringify({
          email: process.env.WRITE_AUTH_EMAIL,
          "https://api.openai.com/auth": { chatgpt_plan_type: "pro" },
        })).toString("base64url");
        writeFileSync(join(process.env.CODEX_HOME, "auth.json"), JSON.stringify({
          tokens: { id_token: header + "." + payload + ".sig", access_token: "at", refresh_token: "rt" },
        }));
      }
      reply({type, loginId:"login-1", verificationUrl:"https://auth.openai.com/codex/device",
        userCode:"TEST-1234", authUrl: mode === "invalid" ? "https://auth.openai.com.example.org/" : "https://auth.openai.com/oauth/authorize"});
      done("other", false);
      if (mode === "exit") process.exit();
      if (mode !== "wait") done("login-1", mode !== "denied");
      break;
    }
    case "account/login/cancel":
    case "account/logout": reply({}); break;
    default: fail();
  }
}
`,
  );
  const progress: unknown[] = [];
  const quotas: (PluginQuotaSnapshot | null)[] = [];
  const panels: PluginStatusPanel[] = [];
  const accountsUpdates: (PluginAccountsSnapshot | null)[] = [];
  const urls: string[] = [];
  const logs: Array<{ level: string; message: string; data?: unknown }> = [];
  const host: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "test",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "zh",
    config: { binaryPath },
    secrets: {},
    proxyEnv: {},
    env: { PATH: dir, HOME: dir, MODE: mode, TEST_LOG: log },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    log(level: string, message: string, data?: unknown) {
      logs.push({ level, message, data });
    },
    async openUrl(url: string) {
      urls.push(url);
      return true;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    reportActionProgress(...args: unknown[]) {
      progress.push(args);
    },
    reportQuotaUpdated(quota: PluginQuotaSnapshot | null) {
      quotas.push(quota);
    },
    reportStatusUpdated(panel: PluginStatusPanel) {
      panels.push(panel);
    },
    reportAccountsUpdated(accounts: PluginAccountsSnapshot | null) {
      accountsUpdates.push(accounts);
    },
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
  };
  return {
    dir,
    host,
    progress,
    quotas,
    panels,
    accountsUpdates,
    urls,
    logs,
    requests: () =>
      readFileSync(log, "utf8")
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((line) => JSON.parse(line)),
    run: (id: string, signal = new AbortController().signal) =>
      codexStatusHooks.runAction(host, id, {}, signal),
  };
}

test("rolling windows convert seconds, clamp utilization and skip malformed values", () => {
  expect(rateLimitWindows(null)).toEqual([]);
  expect(
    rateLimitWindows({
      primary: { usedPercent: NaN },
      secondary: { usedPercent: "2" },
    }),
  ).toEqual([]);
  expect(
    rateLimitWindows({
      primary: { usedPercent: -1, windowDurationMins: 1440, resetsAt: 1000 },
      secondary: { usedPercent: 101, resetsAt: 1e30 },
    }),
  ).toEqual([
    { label: "1d", utilization: 0, resetsAt: 1_000_000 },
    { label: "secondary", utilization: 1 },
  ]);
});

test("shared inspection, unified masked account, multi-limit and legacy quota views", async () => {
  const f = fixture();
  const cloneHost = { ...f.host };
  const [status, quota] = await Promise.all([
    codexStatusHooks.getStatus(f.host),
    codexStatusHooks.getQuota(cloneHost),
  ]);
  expect(status.setupStage).toBe("ready");
  expect(status.account).toBe(maskEmail("private-user@example.org"));
  expect(status.account).toBe("pr***er@example.org");
  expect(JSON.stringify(status)).not.toContain("private-user");
  expect(f.quotas).toEqual([quota]);
  expect(f.requests().filter((r) => r.method === "account/read")).toHaveLength(1);
  expect(status.cards.find((card) => card.id === "quota")?.quotaGroups).toEqual(quota.groups);
  expect(quota.groups.map((g) => g.name)).toEqual(["Codex", "Extra"]);
  expect(quota.groups[0]!.buckets[0]).toMatchObject({
    window: "5h",
    remainingFraction: 0.75,
    resetTime: "2024-03-09T16:00:00.000Z",
  });
  expect(quota.groups[0]!.buckets[1]).toMatchObject({ window: "7d", remainingFraction: 0 });
  expect(quota.groups[1]!.buckets[0]!.window).toBe("30m");
  expect(status.cards[1]!.actions!.find((a) => a.id === "signOut")!.confirm).toBeTruthy();
  expect((await codexStatusHooks.getQuota(fixture("legacy").host)).groups).toHaveLength(1);
});

test("custom providers, bedrock/gcp, workspace and API keys render without subscription quota", async () => {
  for (const mode of ["out", "api", "custom", "bedrock", "gcp"]) {
    const f = fixture(mode);
    const panel = await codexStatusHooks.getStatus(f.host);
    expect(panel.setupStage).toBe(mode === "out" ? "needsSignIn" : "ready");
    expect(f.requests().some((r) => r.method === "account/rateLimits/read")).toBeFalse();
    expect(f.quotas[0]?.groups).toEqual([]);
    if (mode === "bedrock") {
      expect(JSON.stringify(panel.cards[1])).toContain("Amazon Bedrock (Managed)");
    }
    if (mode === "gcp") {
      expect(JSON.stringify(panel.cards[1])).toContain("Google Cloud (GCP)");
    }
  }

  const ws = fixture("workspace");
  const wsPanel = await codexStatusHooks.getStatus(ws.host);
  expect(wsPanel.cards[1]?.rows?.some((r) => r.value === "Tea Lab")).toBeTrue();

  const spend = fixture("spend");
  const spendCard = (await codexStatusHooks.getStatus(spend.host)).cards.find(
    (c) => c.id === "quota",
  );
  expect(spendCard?.banner?.tone).toBe("warning");
  expect(spendCard?.rows?.some((r) => r.value === "$25.00 / $25.00")).toBeTrue();
});

test("authMode apiKey renders dedicated gateway status without probing OAuth or ChatGPT quota", async () => {
  const f = fixture("normal");
  // Place ambient auth.json to verify apiKey mode ignores it completely.
  const ambientDir = join(f.dir, ".codex");
  mkdirSync(ambientDir, { recursive: true });
  writeFileSync(
    join(ambientDir, "auth.json"),
    JSON.stringify({ tokens: { id_token: makeFakeJwt("oauth-hidden@example.org"), access_token: "at", refresh_token: "rt" } }),
  );

  // 1. Missing API key
  f.host.config = { binaryPath: f.host.config.binaryPath, authMode: "apiKey" };
  f.host.secrets = {};
  const missingPanel = await codexStatusHooks.getStatus(f.host);
  expect(missingPanel.setupStage).toBe("needsSignIn");
  expect(missingPanel.account).toBeNull();
  expect(f.requests()).toHaveLength(0);
  expect(missingPanel.cards.find((c) => c.id === "account")?.banner?.tone).toBe("warning");
  expect(JSON.stringify(missingPanel)).not.toContain("oauth-hidden");

  // 2. Configured API key + custom HTTPS gateway
  f.host.config = {
    binaryPath: f.host.config.binaryPath,
    authMode: "apiKey",
    apiBaseUrl: "https://gateway.example.com/v1",
  };
  f.host.secrets = { apiKey: "sk-live-secret-999999999999999" };
  const [readyPanel, readyQuota] = await Promise.all([
    codexStatusHooks.getStatus(f.host),
    codexStatusHooks.getQuota(f.host),
  ]);
  expect(readyPanel.setupStage).toBe("ready");
  expect(readyPanel.account).toBe("gateway.example.com");
  expect(readyQuota.groups).toEqual([]);
  expect(f.requests()).toHaveLength(0);
  expect(JSON.stringify(readyPanel)).toContain("https://gateway.example.com/v1");
  expect(JSON.stringify(readyPanel)).not.toContain("sk-live-secret");

  // 3. Invalid gateway URL (non-HTTPS & embedded credentials)
  f.host.config = {
    binaryPath: f.host.config.binaryPath,
    authMode: "apiKey",
    apiBaseUrl: "https://user:topsecret@gateway.example.com/v1",
  };
  const badUrlPanel = await codexStatusHooks.getStatus(f.host);
  expect(badUrlPanel.setupStage).toBe("error");
  expect(badUrlPanel.cards.find((c) => c.id === "account")?.banner?.tone).toBe("error");
  expect(JSON.stringify(badUrlPanel)).not.toContain("topsecret");
  expect(f.requests()).toHaveLength(0);

  // 4. Conflicting extraArgs in apiKey mode reports error cleanly
  f.host.config = {
    binaryPath: f.host.config.binaryPath,
    authMode: "apiKey",
    extraArgs: '-c model_provider="openai"',
  };
  const conflictPanel = await codexStatusHooks.getStatus(f.host);
  expect(conflictPanel.setupStage).toBe("error");
  expect(conflictPanel.cards.find((c) => c.id === "account")?.banner?.tone).toBe("error");
  expect(f.requests()).toHaveLength(0);

  // OAuth actions are rejected in apiKey mode.
  expect((await f.run("signIn")).ok).toBeFalse();
  expect((await f.run("signOut")).ok).toBeFalse();
  expect((await f.run("syncCredentials")).ok).toBeFalse();
});

test("plan availability, credits and model scope come from account reads without consuming credits", async () => {
  const f = fixture("blocked");
  const card = (await codexStatusHooks.getStatus(f.host)).cards.find((c) => c.id === "quota");
  expect(card?.quotaGroups?.[0]?.description).toBe("gpt test");
  expect(card?.banner?.tone).toBe("warning");
  expect(card?.rows?.map((r) => r.value)).toEqual(["15.25", "2"]);
  expect(
    f
      .requests()
      .filter((r) => r.method.startsWith("account/"))
      .map((r) => r.method),
  ).toEqual(["account/read", "account/rateLimits/read"]);
});

test("configuration changes during inspection cannot publish the previous account", async () => {
  const f = fixture();
  const status = codexStatusHooks.getStatus(f.host);
  f.host.env = { ...f.host.env, MODE: "out" };
  expect((await status).setupStage).toBe("needsSignIn");
  expect(f.quotas[0]?.groups).toEqual([]);
  expect(f.quotas[0]?.account).toBeNull();
});

test("offline quota leaves CLI ready and account errors never expose raw RPC data", async () => {
  const f = fixture("offline");
  expect((await f.run("refreshQuota")).ok).toBeFalse();
  expect(f.panels[0]?.setupStage).toBe("ready");
  expect(f.panels[0]?.cards[2]?.banner?.tone).toBe("warning");
  expect(JSON.stringify(f.panels)).not.toContain("secret-data");
  await expect(codexStatusHooks.getQuota(f.host)).rejects.toThrow("quota");
  const failed = await codexStatusHooks.getStatus(fixture("failed").host);
  expect(failed.setupStage).toBe("error");
  expect(JSON.stringify(failed)).not.toContain("secret-data");
});

test("account/read failure falls back to local auth.json and still fetches quota", async () => {
  const f = fixture("failed");
  const codexHome = join(f.host.pluginDataDir, ".codex");
  mkdirSync(codexHome, { recursive: true });
  writeFileSync(
    join(codexHome, "auth.json"),
    JSON.stringify({
      tokens: {
        id_token: makeFakeJwt("fallback-user@example.org", "plus"),
        access_token: "at",
        refresh_token: "rt",
      },
    }),
  );

  const [panel, quota] = await Promise.all([
    codexStatusHooks.getStatus(f.host),
    codexStatusHooks.getQuota(f.host),
  ]);
  expect(panel.setupStage).toBe("ready");
  expect(panel.account).toBe(maskEmail("fallback-user@example.org"));
  expect(panel.account).toBe("fa***er@example.org");
  expect(quota.groups.map((g) => g.name)).toEqual(["Codex", "Extra"]);
  expect(
    f
      .requests()
      .filter((r) => r.method.startsWith("account/"))
      .map((r) => r.method),
  ).toEqual(["account/read", "account/rateLimits/read"]);
});

test("signIn and signOut persist via CodexAccountStore and reportAccountsUpdated", async () => {
  const f = fixture("out");
  f.host.env = { ...f.host.env, WRITE_AUTH_EMAIL: "signed-in@example.org" };
  const inRes = await f.run("signIn");
  expect(inRes).toMatchObject({
    ok: true,
    refreshModels: true,
    refreshQuota: true,
    refreshStatus: true,
  });
  const store = codexAccountStoreFor(f.host);
  expect(store.accounts).toHaveLength(1);
  expect(store.accounts[0]!.email).toBe("signed-in@example.org");
  expect(existsSync(store.indexFile)).toBeTrue();
  expect(f.accountsUpdates).toHaveLength(1);
  expect(f.accountsUpdates[0]!.accounts[0]!.email).toBe(maskEmail("signed-in@example.org"));

  const outRes = await f.run("signOut");
  expect(outRes.ok).toBeTrue();
  expect(store.accounts[0]!.status).toBe("signedOut");
  expect(f.accountsUpdates).toHaveLength(2);
  expect(f.accountsUpdates[1]!.accounts[0]!.status).toBe("signedOut");
});

test("local browser and remote device sign-in match completion IDs and refresh the host", async () => {
  for (const remote of [false, true]) {
    const f = fixture("out");
    f.host.hostInfo.isRemote = remote;
    const result = await f.run("signIn");
    expect(result).toMatchObject({
      ok: true,
      refreshModels: true,
      refreshQuota: true,
      refreshStatus: true,
    });
    expect(f.requests().find((r) => r.method === "account/login/start").params.type).toBe(
      remote ? "chatgptDeviceCode" : "chatgpt",
    );
    expect(f.urls).toEqual([
      remote ? "https://auth.openai.com/codex/device" : "https://auth.openai.com/oauth/authorize",
    ]);
    expect(JSON.stringify(f.progress).includes("TEST-1234")).toBe(remote);
    expect(JSON.stringify(result)).not.toContain("TEST-1234");
    expect(f.quotas).toEqual([null]);
  }
});

test("remote signIn uses browser OAuth only when forwardLoopback binds port 1455 and always closes loopback", async () => {
  // 1. Exact port 1455 -> browser OAuth ("chatgpt") + closeLoopback in finally
  {
    const f = fixture("out");
    f.host.hostInfo.isRemote = true;
    const forwardedPorts: number[] = [];
    const closedIds: string[] = [];
    f.host.forwardLoopback = async (port) => {
      forwardedPorts.push(port);
      return { localPort: 1455, id: "fwd-1455" };
    };
    f.host.closeLoopback = async (id) => {
      closedIds.push(id);
    };
    const res = await f.run("signIn");
    expect(res.ok).toBeTrue();
    expect(forwardedPorts).toEqual([1455]);
    expect(f.requests().find((r) => r.method === "account/login/start").params.type).toBe("chatgpt");
    expect(f.urls).toEqual(["https://auth.openai.com/oauth/authorize"]);
    expect(closedIds).toEqual(["fwd-1455"]);
  }

  // 2. Mismatched localPort (e.g. 2455) -> automatic downgrade to chatgptDeviceCode + closeLoopback in finally
  {
    const f = fixture("out");
    f.host.hostInfo.isRemote = true;
    const closedIds: string[] = [];
    f.host.forwardLoopback = async () => ({ localPort: 2455, id: "fwd-2455" });
    f.host.closeLoopback = async (id) => {
      closedIds.push(id);
    };
    const res = await f.run("signIn");
    expect(res.ok).toBeTrue();
    expect(f.requests().find((r) => r.method === "account/login/start").params.type).toBe(
      "chatgptDeviceCode",
    );
    expect(f.urls).toEqual(["https://auth.openai.com/codex/device"]);
    expect(JSON.stringify(f.progress)).toContain("TEST-1234");
    expect(closedIds).toEqual(["fwd-2455"]);
  }

  // 3. Failure path STILL closes forwarded loopback in finally
  {
    const f = fixture("denied");
    f.host.hostInfo.isRemote = true;
    const closedIds: string[] = [];
    f.host.forwardLoopback = async () => ({ localPort: 1455, id: "fwd-err" });
    f.host.closeLoopback = async (id) => {
      closedIds.push(id);
    };
    const res = await f.run("signIn");
    expect(res.ok).toBeFalse();
    expect(closedIds).toEqual(["fwd-err"]);
  }
});

test("remote status panel exposes syncCredentials button and executes credential sync", async () => {
  const desktopDir = mkdtempSync(join(tmpdir(), "baocode-status-desktop-"));
  dirs.push(desktopDir);
  const stage = join(desktopDir, "stage");
  mkdirSync(stage, { recursive: true });
  writeFileSync(
    join(stage, "auth.json"),
    JSON.stringify({
      tokens: {
        id_token: makeFakeJwt("remote-sync@example.org", "pro"),
        access_token: "at-sync",
        refresh_token: "rt-sync",
      },
    }),
  );
  const desktopCtx = fixture("normal").host;
  desktopCtx.pluginDataDir = desktopDir;
  codexAccountStoreFor(desktopCtx).upsertFromCodexHome(stage, { makeActive: true });
  const exported = await exportLocalCodexCredentials(desktopCtx);
  expect(exported).not.toBeNull();

  const f = fixture("out");
  f.host.hostInfo.isRemote = true;
  f.host.readLocalCredentials = async () => exported;

  const panel = await codexStatusHooks.getStatus(f.host);
  const accountCard = panel.cards.find((c) => c.id === "account");
  expect(accountCard?.actions?.some((a) => a.id === "syncCredentials")).toBeTrue();

  const syncRes = await f.run("syncCredentials");
  expect(syncRes).toMatchObject({
    ok: true,
    refreshStatus: true,
    refreshModels: true,
    refreshQuota: true,
  });
  expect(codexAccountStoreFor(f.host).accounts).toHaveLength(1);
  expect(f.accountsUpdates).toHaveLength(1);
});

test("failed authorization, foreign origins and early CLI exit fail closed", async () => {
  for (const mode of ["invalid", "denied", "exit"]) {
    const f = fixture(mode);
    expect((await f.run("signIn")).ok).toBeFalse();
    if (mode === "invalid") expect(f.urls).toEqual([]);
  }
});

test("browser failure explicitly cancels a pending login", async () => {
  const f = fixture("wait");
  f.host.openUrl = async () => false;
  expect((await f.run("signIn")).ok).toBeFalse();
  expect(f.requests().at(-1)).toMatchObject({
    method: "account/login/cancel",
    params: { loginId: "login-1" },
  });
});

test("cancelling login notifies the CLI and concurrent actions cannot interfere", async () => {
  const f = fixture("wait");
  const controller = new AbortController();
  let started!: () => void;
  const opened = new Promise<void>((resolve) => {
    started = resolve;
  });
  f.host.openUrl = async () => {
    started();
    return true;
  };
  const result = f.run("signIn", controller.signal);
  await opened;
  expect((await f.run("signOut")).ok).toBeFalse();
  controller.abort();
  expect((await result).ok).toBeFalse();
  expect(f.requests().at(-1)).toMatchObject({
    method: "account/login/cancel",
    params: { loginId: "login-1" },
  });
  expect((await f.run("signOut", controller.signal)).ok).toBeFalse();
  expect(f.requests().some((r) => r.method === "account/logout")).toBeFalse();
  expect((await f.run("signOut")).ok).toBeTrue();
  expect(f.requests().at(-1).method).toBe("account/logout");
  expect(f.quotas).toEqual([null]);
});

test("refresh pushes status and quota, custom CLI cannot be overwritten and shows upgrade banner", async () => {
  const f = fixture();
  expect(await f.run("refresh")).toMatchObject({ ok: true, refreshModels: true });
  expect(f.panels).toHaveLength(1);
  expect(f.quotas).toHaveLength(1);
  expect((await f.run("refreshModels")).refreshModels).toBeTrue();
  expect((await f.run("unknown")).ok).toBeFalse();
  expect((await f.run("install")).ok).toBeFalse();
  expect((await f.run("update")).ok).toBeFalse();

  // External CLI checkUpdate populates upgrade banner.
  writeFakeExecutable(
    f.dir,
    "npm",
    `if (process.argv[2] === "view") { console.log("0.200.0"); process.exit(0); } process.exit(1);`,
  );
  expect((await f.run("checkUpdate")).ok).toBeTrue();
  const externalPanel = await codexStatusHooks.getStatus(f.host);
  expect(externalPanel.cards[0]?.banner?.tone).toBe("info");
  expect(JSON.stringify(externalPanel.cards[0]?.banner?.message)).toContain("0.200.0");

  f.host.config.binaryPath = join(f.host.pluginDataDir, "missing");
  expect((await codexStatusHooks.getStatus(f.host)).setupStage).toBe("error");
});

test("npm check, staged validation, maintenance lock and swap only affect the managed CLI", async () => {
  const f = fixture();
  const current = managedBinaryPath(f.host);
  const dir = f.host.pluginDataDir;
  mkdirSync(dirname(current), { recursive: true });
  const initialBin = writeFakeExecutable(
    dirname(current),
    "codex",
    `if (process.argv.includes("--version")) { console.log("codex-cli 0.145.0"); process.exit(0); }`,
  );
  const originalContent = readFileSync(initialBin, "utf8");
  f.host.config = {};
  f.host.env.PATH = `${dirname(current)}${delimiter}${dir}`;

  writeFakeExecutable(
    dir,
    "npm",
    `
import { chmodSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const args = process.argv.slice(2);
if (!args.includes("--ignore-scripts")) process.exit(1);
if (args.some((a) => a.startsWith("--registry=") || a.startsWith("--@openai:registry="))) process.exit(1);
if (args[0] === "view") { console.log("0.200.0"); process.exit(0); }
if (process.env.NPM_FAIL) { console.error("npm ERR! Bearer secret_token_99999999"); process.exit(1); }
if (!args.includes("--prefix") || !args.includes("--global=false")) process.exit(1);
const bin = join(args[args.indexOf("--prefix") + 1], "node_modules", ".bin");
mkdirSync(bin, { recursive: true });
const js = process.env.BROKEN ? "process.exit(1);" : 'console.log("codex-cli 0.200.0");';
if (process.platform === "win32") {
  const scriptPath = join(bin, "codex.mjs");
  writeFileSync(scriptPath, js, "utf8");
  writeFileSync(join(bin, "codex.cmd"), '@echo off\\r\\n"' + process.execPath + '" "%~dp0codex.mjs" %*\\r\\n', "utf8");
} else {
  const exe = join(bin, "codex");
  const scriptPath = join(bin, "codex.mjs");
  writeFileSync(scriptPath, js, "utf8");
  writeFileSync(
    exe,
    [
      "#!/bin/sh",
      'DIR="\${0%/*}"',
      'exec "' + process.execPath + '" "$DIR/codex.mjs" "$@"',
      "",
    ].join("\\n"),
    "utf8",
  );
  chmodSync(exe, 0o755);
}
`,
  );

  expect((await f.run("checkUpdate")).ok).toBeTrue();
  const panel = await codexStatusHooks.getStatus(f.host);
  expect(panel.latestVersion).toBe("0.200.0");
  expect(panel.cards[0]?.actions?.[0]).toMatchObject({ id: "update" });
  expect(panel.cards[0]?.banner?.tone).toBe("info");
  expect(JSON.stringify(panel.cards[0]?.banner?.message)).toContain("0.200.0");

  f.host.env.NPM_FAIL = "1";
  expect((await f.run("update")).ok).toBeFalse();
  expect(JSON.stringify(f.logs)).toContain("[REDACTED]");
  expect(JSON.stringify(f.logs)).not.toContain("secret_token_99999999");

  delete f.host.env.NPM_FAIL;
  f.host.env.BROKEN = "1";
  expect((await f.run("update")).ok).toBeFalse();
  expect(readFileSync(current, "utf8")).toBe(originalContent);

  delete f.host.env.BROKEN;
  // 1. If a registered managed-CLI client fails to stop, update MUST fail visibly without swapping.
  const unregFailing = codexClientRegistry.register({
    id: "managed-cli-stop-fail",
    binaryPath: current,
    stop: async () => {
      throw new Error("cannot stop managed codex");
    },
  });
  expect((await f.run("update")).ok).toBeFalse();
  expect(readFileSync(current, "utf8")).toBe(originalContent);
  expect(JSON.stringify(f.logs)).toContain("cannot stop managed codex");
  unregFailing();

  // 2. Mark default_mode_request_user_input unsupported for old binary; update via
  // replaceManagedCliDirectory must stop active clients, swap, and clear that cache.
  markDefaultModeRequestUserInputArgUnsupported(current);
  expect(isDefaultModeRequestUserInputArgUnsupported(current)).toBeTrue();

  let stoppedManagedClient = false;
  let spawnBlockedDuringSwap = false;
  codexClientRegistry.register({
    id: "managed-cli-client",
    binaryPath: current,
    stop: async () => {
      stoppedManagedClient = true;
      let resumed = false;
      const waiter = codexClientRegistry.waitForMaintenance(undefined, current).then(() => {
        resumed = true;
      });
      await Bun.sleep(25);
      spawnBlockedDuringSwap = !resumed;
      void waiter;
    },
  });

  expect((await f.run("update")).ok).toBeTrue();
  expect(stoppedManagedClient).toBeTrue();
  expect(spawnBlockedDuringSwap).toBeTrue();
  expect(isDefaultModeRequestUserInputArgUnsupported(current)).toBeFalse();
  const updatedHealth = await checkCodexHealth(f.host);
  expect(updatedHealth.status).toBe("ready");
  expect(updatedHealth.version).toBe("codex-cli 0.200.0");
});
