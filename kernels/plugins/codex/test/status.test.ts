import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import type { KernelHostContext, PluginQuotaSnapshot, PluginStatusPanel } from "@baocode/kernel-sdk";
import { managedBinaryPath } from "../src/connection.ts";
import { codexStatusHooks, rateLimitWindows } from "../src/status.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { force: true, recursive: true });
});

function fixture(mode = "normal") {
  const dir = mkdtempSync(join(tmpdir(), "baocode-status-"));
  dirs.push(dir);
  const log = join(dir, "requests.jsonl");
  const binaryPath = join(dir, "fake-codex");
  writeFileSync(log, "");
  writeFileSync(binaryPath, `#!${process.execPath}
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const mode = process.env.MODE;
if (process.argv.includes("--version")) { console.log("codex-cli 0.145.0"); process.exit(); }
const send = (value) => console.log(JSON.stringify(value));
const account = { type: "chatgpt", email: "private-user@example.org", planType: "plus" };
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
      reply({ requiresOpenaiAuth: mode !== "custom",
        account: mode === "out" || mode === "custom" ? null
          : mode === "api" ? {type:"apiKey"} : account });
      break;
    }
    case "account/rateLimits/read":
      if (mode === "offline") fail();
      else if (mode === "legacy") reply({ rateLimits: limits });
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
`, { mode: 0o755 });
  const progress: unknown[] = [];
  const quotas: (PluginQuotaSnapshot | null)[] = [];
  const panels: PluginStatusPanel[] = [];
  const urls: string[] = [];
  const logs: Array<{ level: string; message: string; data?: unknown }> = [];
  const host = {
    config: { binaryPath }, pluginDataDir: dir, appVersion: "test",
    env: { PATH: dir, HOME: dir, MODE: mode, TEST_LOG: log },
    hostInfo: { isRemote: false, platform: process.platform, arch: process.arch },
    log(level: string, message: string, data?: unknown) { logs.push({ level, message, data }); },
    reportActionProgress(...args: unknown[]) { progress.push(args); },
    reportQuotaUpdated(quota: PluginQuotaSnapshot | null) { quotas.push(quota); },
    reportStatusUpdated(panel: PluginStatusPanel) { panels.push(panel); },
    async openUrl(url: string) { urls.push(url); return true; },
  } as unknown as KernelHostContext;
  return {
    host, progress, quotas, panels, urls, logs,
    requests: () => readFileSync(log, "utf8").trim().split("\n").filter(Boolean).map((line) => JSON.parse(line)),
    run: (id: string, signal = new AbortController().signal) => codexStatusHooks.runAction(host, id, {}, signal),
  };
}

test("rolling windows convert seconds, clamp utilization and skip malformed values", () => {
  expect(rateLimitWindows(null)).toEqual([]);
  expect(rateLimitWindows({
    primary: { usedPercent: NaN }, secondary: { usedPercent: "2" },
  })).toEqual([]);
  expect(rateLimitWindows({
    primary: { usedPercent: -1, windowDurationMins: 1440, resetsAt: 1000 },
    secondary: { usedPercent: 101, resetsAt: 1e30 },
  })).toEqual([
    { label: "1d", utilization: 0, resetsAt: 1_000_000 },
    { label: "secondary", utilization: 1 },
  ]);
});

test("shared inspection, masked account, multi-limit and legacy quota views", async () => {
  const f = fixture();
  const [status, quota] = await Promise.all([
    codexStatusHooks.getStatus(f.host), codexStatusHooks.getQuota(f.host),
  ]);
  expect(status.setupStage).toBe("ready");
  expect(status.account).toBe("p***@example.org");
  expect(JSON.stringify(status)).not.toContain("private-user");
  expect(f.quotas).toEqual([quota]);
  expect(f.requests().filter((r) => r.method === "account/read")).toHaveLength(1);
  expect(status.cards.find((card) => card.id === "quota")?.quotaGroups).toEqual(quota.groups);
  expect(quota.groups.map((g) => g.name)).toEqual(["Codex", "Extra"]);
  expect(quota.groups[0]!.buckets[0]).toMatchObject({
    window: "5h", remainingFraction: 0.75, resetTime: "2024-03-09T16:00:00.000Z",
  });
  expect(quota.groups[0]!.buckets[1]).toMatchObject({ window: "7d", remainingFraction: 0 });
  expect(quota.groups[1]!.buckets[0]!.window).toBe("30m");
  expect(status.cards[1]!.actions!.find((a) => a.id === "signOut")!.confirm).toBeTruthy();
  expect((await codexStatusHooks.getQuota(fixture("legacy").host)).groups).toHaveLength(1);
});

test("custom providers and API keys do not require ChatGPT login or request subscription quota", async () => {
  for (const mode of ["out", "api", "custom"]) {
    const f = fixture(mode);
    const panel = await codexStatusHooks.getStatus(f.host);
    expect(panel.setupStage).toBe(mode === "out" ? "needsSignIn" : "ready");
    expect(f.requests().some((r) => r.method === "account/rateLimits/read")).toBeFalse();
    expect(f.quotas[0]?.groups).toEqual([]);
  }
});

test("plan availability, credits and model scope come from account reads without consuming credits", async () => {
  const f = fixture("blocked");
  const card = (await codexStatusHooks.getStatus(f.host)).cards.find((c) => c.id === "quota");
  expect(card?.quotaGroups?.[0]?.description).toBe("gpt test");
  expect(card?.banner?.tone).toBe("warning");
  expect(card?.rows?.map((r) => r.value)).toEqual(["15.25", "2"]);
  expect(f.requests().filter((r) => r.method.startsWith("account/")).map((r) => r.method))
    .toEqual(["account/read", "account/rateLimits/read"]);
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
  const header = Buffer.from(JSON.stringify({ alg: "none" })).toString("base64url");
  const payload = Buffer.from(JSON.stringify({
    email: "fallback-user@example.org",
    "https://api.openai.com/auth": { chatgpt_plan_type: "plus" },
  })).toString("base64url");
  writeFileSync(join(codexHome, "auth.json"), JSON.stringify({
    tokens: { id_token: `${header}.${payload}.sig`, access_token: "at", refresh_token: "rt" },
  }));

  const [panel, quota] = await Promise.all([
    codexStatusHooks.getStatus(f.host),
    codexStatusHooks.getQuota(f.host),
  ]);
  expect(panel.setupStage).toBe("ready");
  expect(panel.account).toBe("f***@example.org");
  expect(quota.groups.map((g) => g.name)).toEqual(["Codex", "Extra"]);
  expect(f.requests().filter((r) => r.method.startsWith("account/")).map((r) => r.method))
    .toEqual(["account/read", "account/rateLimits/read"]);
});

test("local browser and remote device sign-in match completion IDs and refresh the host", async () => {
  for (const remote of [false, true]) {
    const f = fixture("out");
    f.host.hostInfo.isRemote = remote;
    const result = await f.run("signIn");
    expect(result).toMatchObject({ ok: true, refreshModels: true, refreshQuota: true, refreshStatus: true });
    expect(f.requests().find((r) => r.method === "account/login/start").params.type)
      .toBe(remote ? "chatgptDeviceCode" : "chatgpt");
    expect(f.urls).toEqual([remote ? "https://auth.openai.com/codex/device" : "https://auth.openai.com/oauth/authorize"]);
    expect(JSON.stringify(f.progress).includes("TEST-1234")).toBe(remote);
    expect(JSON.stringify(result)).not.toContain("TEST-1234");
    expect(f.quotas).toEqual([null]);
  }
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
  expect(f.requests().at(-1)).toMatchObject({ method: "account/login/cancel", params: { loginId: "login-1" } });
});

test("cancelling login notifies the CLI and concurrent actions cannot interfere", async () => {
  const f = fixture("wait");
  const controller = new AbortController();
  let started!: () => void;
  const opened = new Promise<void>((resolve) => { started = resolve; });
  f.host.openUrl = async () => { started(); return true; };
  const result = f.run("signIn", controller.signal);
  await opened;
  expect((await f.run("signOut")).ok).toBeFalse();
  controller.abort();
  expect((await result).ok).toBeFalse();
  expect(f.requests().at(-1)).toMatchObject({ method: "account/login/cancel", params: { loginId: "login-1" } });
  expect((await f.run("signOut", controller.signal)).ok).toBeFalse();
  expect(f.requests().some((r) => r.method === "account/logout")).toBeFalse();
  expect((await f.run("signOut")).ok).toBeTrue();
  expect(f.requests().at(-1).method).toBe("account/logout");
  expect(f.quotas).toEqual([null]);
});

test("refresh pushes status and quota, custom CLI cannot be overwritten", async () => {
  const f = fixture();
  expect(await f.run("refresh")).toMatchObject({ ok: true, refreshModels: true });
  expect(f.panels).toHaveLength(1);
  expect(f.quotas).toHaveLength(1);
  expect((await f.run("refreshModels")).refreshModels).toBeTrue();
  expect((await f.run("unknown")).ok).toBeFalse();
  expect((await f.run("install")).ok).toBeFalse();
  expect((await f.run("update")).ok).toBeFalse();
  f.host.config.binaryPath = join(f.host.pluginDataDir, "missing");
  expect((await codexStatusHooks.getStatus(f.host)).setupStage).toBe("error");
});

test("npm check, staged validation and swap only affect the managed CLI", async () => {
  const f = fixture();
  const current = managedBinaryPath(f.host);
  const dir = f.host.pluginDataDir;
  const original = readFileSync(String(f.host.config.binaryPath), "utf8");
  mkdirSync(dirname(current), { recursive: true });
  writeFileSync(current, original, { mode: 0o755 });
  f.host.config = {};
  f.host.env.PATH = `${dirname(current)}:${dir}`;
  writeFileSync(join(dir, "npm"), `#!${process.execPath}
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const args = process.argv.slice(2);
if (!args.includes("--ignore-scripts")) process.exit(1);
if (args.some((a) => a.startsWith("--registry=") || a.startsWith("--@openai:registry="))) process.exit(1);
if (args[0] === "view") { console.log("0.200.0"); process.exit(); }
if (process.env.NPM_FAIL) { console.error("npm ERR! Bearer secret_token_99999999"); process.exit(1); }
if (!args.includes("--prefix") || !args.includes("--global=false")) process.exit(1);
const bin = join(args[args.indexOf("--prefix")+1], "node_modules", ".bin");
mkdirSync(bin, {recursive:true});
writeFileSync(join(bin, "codex"), process.env.BROKEN ? "#!/bin/sh\\nexit 1" : "#!/bin/sh\\necho codex-cli 0.200.0", {mode:0o755});
`, { mode: 0o755 });
  expect((await f.run("checkUpdate")).ok).toBeTrue();
  const panel = await codexStatusHooks.getStatus(f.host);
  expect(panel.latestVersion).toBe("0.200.0");
  expect(panel.cards[0]?.actions?.[0]).toMatchObject({ id: "update" });
  f.host.env.NPM_FAIL = "1";
  expect((await f.run("update")).ok).toBeFalse();
  expect(JSON.stringify(f.logs)).toContain("[REDACTED]");
  expect(JSON.stringify(f.logs)).not.toContain("secret_token_99999999");
  delete f.host.env.NPM_FAIL;
  f.host.env.BROKEN = "1";
  expect((await f.run("update")).ok).toBeFalse();
  expect(readFileSync(current, "utf8")).toBe(original);
  delete f.host.env.BROKEN;
  expect((await f.run("update")).ok).toBeTrue();
  expect(readFileSync(current, "utf8")).toContain("0.200.0");
});
