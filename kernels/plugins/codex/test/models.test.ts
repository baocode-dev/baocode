import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";
import type { CodexClient } from "../src/client.ts";
import {
  DEFAULT_CONTEXTS,
  DEFAULT_EFFORTS,
  DEFAULT_FAST,
  DEFAULT_MODELS,
  getModels,
  listModels,
  MODEL_DISCOVERY_TIMEOUT_MS,
  readCachedModels,
  readLastModels,
  saveLastModels,
  setModelDiscoveryTimeoutForTest,
} from "../src/models.ts";
import { codexClientRegistry, resolveCodexAuthConfig } from "../src/shared_contracts.ts";
import { writeFakeExecutable } from "./harness.ts";

function server(...responses: unknown[]) {
  const requests: unknown[] = [];
  const client = {
    async request(method: string, params: unknown) {
      requests.push([method, params]);
      const response = responses.shift();
      if (response instanceof Error) throw response;
      return response;
    },
  } as unknown as CodexClient;
  return { client, requests };
}

const dirs: string[] = [];
afterEach(async () => {
  setModelDiscoveryTimeoutForTest();
  await codexClientRegistry.stopAll();
  codexClientRegistry.resetForTest();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function picker(
  mode: string,
  opts?: {
    delayMs?: number;
    modelsJson?: string;
    config?: Record<string, unknown>;
    secrets?: Record<string, string>;
    dir?: string;
  },
) {
  const dir = opts?.dir ?? mkdtempSync(join(tmpdir(), "baocode-models-"));
  if (!opts?.dir) dirs.push(dir);
  const log = join(dir, "calls.txt");
  const spawns = join(dir, "spawns.txt");
  const binaryPath = writeFakeExecutable(
    dir,
    "fake-codex",
    `import { appendFileSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
writeFileSync(process.env.TEST_LOG + ".pid", String(process.pid));
appendFileSync(process.env.TEST_SPAWNS, String(process.pid) + "\\n");
const delayMs = Number(process.env.TEST_DELAY_MS || "0");
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const { method, id } = JSON.parse(line);
  appendFileSync(process.env.TEST_LOG, method + "\\n");
  if (id === undefined) continue;
  if (method === "initialize") {
    console.log(JSON.stringify({ id, result: { userAgent: "fake/0.180.0", codexHome: process.env.CODEX_HOME } }));
  } else if (process.env.MODE === "normal") {
    if (delayMs > 0) await Bun.sleep(delayMs);
    const data = process.env.TEST_MODELS_JSON
      ? JSON.parse(process.env.TEST_MODELS_JSON)
      : [{ id: "a" }, { id: "b", isDefault: true, supportedReasoningEfforts: ["max"] }];
    console.log(JSON.stringify({ id, result: { data } }));
  } else if (process.env.MODE !== "timeout") {
    const code = process.env.MODE === "old" ? -32601 : -32000;
    console.log(JSON.stringify({ id, error: { code, message: "private information" } }));
  }
}
`,
  );
  const ctx = {
    config: { binaryPath, ...(opts?.config ?? {}) },
    secrets: { ...(opts?.secrets ?? {}) },
    proxyEnv: {},
    appVersion: "test",
    pluginDataDir: dir,
    env: {
      HOME: dir,
      USERPROFILE: dir,
      CODEX_HOME: dir,
      TEST_LOG: log,
      TEST_SPAWNS: spawns,
      MODE: mode,
      ...(opts?.delayMs ? { TEST_DELAY_MS: String(opts.delayMs) } : {}),
      ...(opts?.modelsJson ? { TEST_MODELS_JSON: opts.modelsJson } : {}),
    },
  } as unknown as KernelHostContext;
  return {
    dir,
    ctx,
    binaryPath,
    calls: () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n").filter(Boolean) : []),
    spawnCount: () =>
      existsSync(spawns) ? readFileSync(spawns, "utf8").trim().split("\n").filter(Boolean).length : 0,
    assertClosed() {
      const pid = Number(readFileSync(log + ".pid", "utf8"));
      expect(() => process.kill(pid, 0)).toThrow();
    },
  };
}

describe("Codex model discovery", () => {
  test("preserves opaque cursors, removes duplicates and hidden entries, and honors the wire model id", async () => {
    const { client, requests } = server(
      {
        data: [
          { id: "hidden", hidden: true, isDefault: true },
          {
            id: "alias",
            model: " actual ",
            displayName: " Actual model ",
            description: " A ",
            supportedReasoningEfforts: [
              { reasoningEffort: "low" },
              { reasoningEffort: "low" },
              { reasoningEffort: "xhigh", description: " Hard tasks " },
            ],
            defaultReasoningEffort: "xhigh",
          },
        ],
        nextCursor: " opaque ",
      },
      {
        data: [{ id: "actual" }, { id: "b", isDefault: true, supportedReasoningEfforts: [] }],
        nextCursor: " opaque ",
      },
    );
    const result = await listModels(client);
    expect(requests).toEqual([
      ["model/list", { limit: 100 }],
      ["model/list", { cursor: " opaque ", limit: 100 }],
    ]);
    expect(result.models).toEqual([
      { id: "actual", label: "Actual model", description: "A", brand: "openai" },
      { id: "b", label: "b", brand: "openai" },
    ]);
    expect(result.effortsByModel.actual).toEqual([
      { id: "low", label: "Low" },
      { id: "xhigh", label: "Extra high", description: "Hard tasks" },
    ]);
    expect(result.effortsByModel.b).toEqual([]);
    expect(result.defaults.actual).toEqual("xhigh");
    expect(result.defaults.b).toBeUndefined();
    expect(result.defaultModel).toEqual("b");
  });

  test("accepts older catalog shapes, avoids invalid efforts and isolates reserved keys", async () => {
    const { client } = server(
      {
        models: [
          null,
          12,
          { model: "  " },
          { id: "*" },
          { id: "__proto__" },
          { id: "constructor" },
          { slug: "old", visibility: "hide" },
          {
            slug: "ok",
            display_name: "First",
            supported_reasoning_levels: [
              { effort: "high" },
              "medium",
              null,
              { reasoning_effort: "" },
            ],
            default_reasoning_effort: "unsupported",
          },
        ],
        next_cursor: "2",
      },
      ["last"],
    );
    const result = await listModels(client);
    expect(result.models.map((model) => model.id)).toEqual(["ok", "last"]);
    expect(result.defaultModel).toBe("ok");
    expect(result.defaults.ok).toBe("medium");
    expect(result.effortsByModel.ok?.map((effort) => effort.id)).toEqual(["high", "medium"]);
    expect(result.effortsByModel.last).toBeUndefined();
  });

  test("distinguishes an empty catalog from failed and malformed responses", async () => {
    expect((await listModels(server({ data: [] }).client)).models).toEqual([]);
    await expect(listModels(server({ data: "bad" }).client)).rejects.toThrow("Invalid Codex");
    await expect(listModels(server(new Error("offline")).client)).rejects.toThrow("offline");
  });

  test("host picker starts a short-lived server without creating a chat and shows the default first", async () => {
    const { ctx, calls, assertClosed } = picker("normal");
    const result = await getModels(ctx);
    expect(result.models.map((row) => row.id)).toEqual(["b", "a"]);
    expect(result.effortsByModel?.b).toEqual([{ id: "max", label: "Max" }]);
    expect(result.defaultContexts).toEqual(DEFAULT_CONTEXTS);
    expect(calls()).toEqual(["initialize", "initialized", "model/list"]);
    assertClosed();
  });

  test("only falls back for the unsupported-method error and suppresses raw diagnostics", async () => {
    expect(await getModels(picker("old").ctx)).toEqual({
      models: DEFAULT_MODELS,
      defaultEfforts: DEFAULT_EFFORTS,
      defaultContexts: DEFAULT_CONTEXTS,
      defaultFast: DEFAULT_FAST,
    });
    await expect(getModels(picker("error").ctx)).rejects.toThrow(
      /^Could not load Codex models. Check the Codex CLI and sign-in status\.$/,
    );
  });

  test("extracts per-model fast/ultrafast service tiers and 0.180.0 defaultServiceTier, inputModalities, upgradeInfo", async () => {
    const { client } = server({
      data: [
        {
          model: "modern-fast",
          displayName: "Modern Fast",
          serviceTiers: [
            { id: "priority", name: "Fast", description: "2x speed, increased usage" },
            { id: "ultrafast", name: "Ultrafast", description: "4x speed, highest tier" },
          ],
          additionalSpeedTiers: ["fast", "ultrafast"],
          defaultServiceTier: "priority",
          inputModalities: ["text", "image", "audio", "unknown"],
          upgradeInfo: {
            model: "gpt-6-codex",
            upgradeCopy: "Switch to GPT-6 Codex",
            modelLink: "https://openai.com/models/gpt-6-codex",
            migrationMarkdown: "No breaking changes.",
            retirementAt: 1893456000,
          },
        },
        {
          model: "ultrafast-only",
          displayName: "Ultrafast Only",
          additionalSpeedTiers: ["ultrafast"],
          default_service_tier: "ultrafast",
          input_modalities: ["text", "image"],
          upgrade: "gpt-6-mini",
        },
        {
          model: "modern-no-fast",
          displayName: "Modern Standard Only",
          serviceTiers: [],
          additionalSpeedTiers: [],
        },
        {
          model: "legacy-speed-tier",
          displayName: "Legacy Fast",
          additional_speed_tiers: ["fast"],
        },
        {
          model: "snake-case-tier",
          displayName: "Snake Fast",
          service_tiers: [{ id: "priority", label: "Fast", description: "1.5x speed" }],
        },
        {
          model: "no-tier-metadata",
          displayName: "Older CLI",
        },
      ],
    });
    const result = await listModels(client);
    expect(result.fastByModel["modern-fast"]).toEqual([
      {
        id: "fast",
        label: "Fast",
        description: "2x speed, increased usage",
        icon: "fast",
      },
      {
        id: "ultrafast",
        label: "Ultrafast",
        description: "4x speed, highest tier",
        icon: "fast",
      },
    ]);
    expect(result.fastWireTierByModel["modern-fast"]).toBe("priority");
    expect(result.serviceTierWireByModel?.["modern-fast"]).toEqual({
      fast: "priority",
      ultrafast: "ultrafast",
    });
    expect(result.defaultServiceTierByModel?.["modern-fast"]).toBe("priority");
    expect(result.inputModalitiesByModel?.["modern-fast"]).toEqual(["text", "image", "audio"]);
    expect(result.upgradeInfoByModel?.["modern-fast"]).toEqual({
      model: "gpt-6-codex",
      upgradeCopy: "Switch to GPT-6 Codex",
      modelLink: "https://openai.com/models/gpt-6-codex",
      migrationMarkdown: "No breaking changes.",
      retirementAt: 1893456000,
    });

    expect(result.fastByModel["ultrafast-only"]).toEqual([
      {
        id: "ultrafast",
        label: "Ultrafast",
        description: "Ultra-fast responses with highest priority tier",
        icon: "fast",
      },
    ]);
    expect(result.fastWireTierByModel["ultrafast-only"]).toBe("ultrafast");
    expect(result.defaultServiceTierByModel?.["ultrafast-only"]).toBe("ultrafast");
    expect(result.inputModalitiesByModel?.["ultrafast-only"]).toEqual(["text", "image"]);
    expect(result.upgradeInfoByModel?.["ultrafast-only"]).toEqual({ model: "gpt-6-mini" });

    expect(result.fastByModel["modern-no-fast"]).toEqual([]);
    expect(result.fastWireTierByModel["modern-no-fast"]).toBeUndefined();
    expect(result.fastByModel["legacy-speed-tier"]).toEqual(DEFAULT_FAST);
    expect(result.fastWireTierByModel["legacy-speed-tier"]).toBe("fast");
    expect(result.fastByModel["snake-case-tier"]).toEqual([
      {
        id: "fast",
        label: "Fast",
        description: "1.5x speed",
        icon: "fast",
      },
    ]);
    expect(result.fastWireTierByModel["snake-case-tier"]).toBe("priority");
    expect(result.fastByModel["no-tier-metadata"]).toBeUndefined();

    // Round-trip 0.180.0 fields through disk cache via readCachedModels.
    const cacheDir = mkdtempSync(join(tmpdir(), "baocode-models-0180-"));
    dirs.push(cacheDir);
    const cacheCtx = {
      config: {},
      secrets: {},
      appVersion: "test",
      pluginDataDir: cacheDir,
      env: { CODEX_HOME: cacheDir },
    } as unknown as KernelHostContext;
    saveLastModels(cacheCtx, result);
    const cached = readCachedModels(cacheCtx, cacheDir);
    expect(cached?.defaultServiceTierByModel?.["modern-fast"]).toBe("priority");
    expect(cached?.inputModalitiesByModel?.["modern-fast"]).toEqual(["text", "image", "audio"]);
    expect(cached?.upgradeInfoByModel?.["modern-fast"]?.model).toBe("gpt-6-codex");
    expect(cached?.serviceTierWireByModel?.["modern-fast"]).toEqual({
      fast: "priority",
      ultrafast: "ultrafast",
    });
  });

  test("defaults discovery timeout to 12s and interrupts a hung server cleanly when no cache exists", async () => {
    expect(MODEL_DISCOVERY_TIMEOUT_MS).toBe(12_000);
    setModelDiscoveryTimeoutForTest(900);
    const { ctx, assertClosed } = picker("timeout");
    const start = Date.now();
    await expect(getModels(ctx)).rejects.toThrow("timed out");
    expect(Date.now() - start).toBeLessThan(3_000);
    assertClosed();
  }, 5_000);

  test("deduplicates concurrent getModels calls via single-flight per cache key", async () => {
    const { ctx, spawnCount } = picker("normal", { delayMs: 120 });
    const [r1, r2, r3] = await Promise.all([
      getModels(ctx),
      getModels(ctx),
      getModels(ctx, { refresh: true }),
    ]);
    expect(spawnCount()).toBe(1);
    expect(r1.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(r2.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(r3.models.map((m) => m.id)).toEqual(["b", "a"]);
  });

  test("honors refresh:false without spawning and falls back to disk cache on refresh failure or timeout", async () => {
    const p = picker("normal");
    const first = await getModels(p.ctx);
    expect(first.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(p.spawnCount()).toBe(1);

    // refresh:false returns valid disk cache immediately with zero new spawns.
    const cachedImmediate = await getModels(p.ctx, { refresh: false });
    expect(cachedImmediate.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(p.spawnCount()).toBe(1);

    // Live refresh error falls back to disk cache instead of throwing.
    const errCtx = {
      ...p.ctx,
      env: { ...p.ctx.env, MODE: "error" },
    } as KernelHostContext;
    const fromErrorFallback = await getModels(errCtx, { refresh: true });
    expect(fromErrorFallback.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(p.spawnCount()).toBe(2);

    // Live refresh timeout falls back to disk cache instead of throwing.
    setModelDiscoveryTimeoutForTest(250);
    const timeoutCtx = {
      ...p.ctx,
      env: { ...p.ctx.env, MODE: "timeout" },
    } as KernelHostContext;
    const fromTimeoutFallback = await getModels(timeoutCtx, { refresh: true });
    expect(fromTimeoutFallback.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(p.spawnCount()).toBe(3);
  });

  test("buckets apiKey mode caches by configFingerprint so switching gateway A->B never reuses stale models", async () => {
    const sharedDir = mkdtempSync(join(tmpdir(), "baocode-models-gw-"));
    dirs.push(sharedDir);

    const pA = picker("normal", {
      dir: sharedDir,
      modelsJson: JSON.stringify([{ id: "gateway-a-model", isDefault: true }]),
      config: { authMode: "apiKey", apiBaseUrl: "https://gw-a.example/v1" },
      secrets: { apiKey: "sk-key-gateway-a-123456" },
    });
    const resA = await getModels(pA.ctx);
    expect(resA.models.map((m) => m.id)).toEqual(["gateway-a-model"]);
    const fpA = resolveCodexAuthConfig(pA.ctx).configFingerprint;
    expect(existsSync(join(sharedDir, `last-models-apikey-${fpA}.json`))).toBe(true);

    // Switch to Gateway B -> must NOT see Gateway A's cached models.
    const pB = picker("normal", {
      dir: sharedDir,
      modelsJson: JSON.stringify([{ id: "gateway-b-model", isDefault: true }]),
      config: { authMode: "apiKey", apiBaseUrl: "https://gw-b.example/v1" },
      secrets: { apiKey: "sk-key-gateway-a-123456" },
    });
    const fpB = resolveCodexAuthConfig(pB.ctx).configFingerprint;
    expect(fpB).not.toBe(fpA);
    expect(readCachedModels(pB.ctx)).toBeUndefined();

    // Even with refresh:false, Gateway B has no bucket yet so it queries live and writes bucket B.
    const resB = await getModels(pB.ctx, { refresh: false });
    expect(resB.models.map((m) => m.id)).toEqual(["gateway-b-model"]);
    expect(existsSync(join(sharedDir, `last-models-apikey-${fpB}.json`))).toBe(true);

    // Returning to Gateway A with refresh:false immediately reads bucket A without spawning.
    const spawnsBefore = pA.spawnCount();
    const resAAgain = await getModels(pA.ctx, { refresh: false });
    expect(resAAgain.models.map((m) => m.id)).toEqual(["gateway-a-model"]);
    expect(pA.spawnCount()).toBe(spawnsBefore);
  });

  test("prevents slow gateway-A response from polluting gateway-B cache when host ctx mutates in place", async () => {
    const sharedDir = mkdtempSync(join(tmpdir(), "baocode-models-race-"));
    dirs.push(sharedDir);

    // Use a single mutable ctx object (mirroring runner.js in-place config updates).
    const mutable = picker("normal", {
      dir: sharedDir,
      delayMs: 250,
      modelsJson: JSON.stringify([{ id: "stale-gateway-a-model", isDefault: true }]),
      config: { authMode: "apiKey", apiBaseUrl: "https://gw-a.example/v1" },
      secrets: { apiKey: "sk-race-key-123456" },
    });
    const ctx = mutable.ctx;
    const fpA = resolveCodexAuthConfig(ctx).configFingerprint;

    // 1. Start slow discovery on Gateway A.
    const slowA = getModels(ctx);
    await Bun.sleep(40);

    // 2. Mid-flight, mutate the SAME ctx in place to Gateway B (no B fetch yet).
    ctx.config.apiBaseUrl = "https://gw-b.example/v1";
    ctx.env.TEST_DELAY_MS = "0";
    ctx.env.TEST_MODELS_JSON = JSON.stringify([{ id: "fresh-gateway-b-model", isDefault: true }]);
    const fpB = resolveCodexAuthConfig(ctx).configFingerprint;
    expect(fpB).not.toBe(fpA);

    // 3. Concurrently run fast Gateway B discovery while A is still in flight.
    const fastB = await getModels(ctx);
    expect(fastB.models.map((m) => m.id)).toEqual(["fresh-gateway-b-model"]);

    // 4. Slow A finishes after ctx switched to B: must discard stale A and return B's models (never A's).
    const resA = await slowA;
    expect(resA.models.map((m) => m.id)).toEqual(["fresh-gateway-b-model"]);

    // Bucket B must NOT be overwritten by stale A, and stale A must not have created bucket A.
    expect(readCachedModels(ctx)?.models.map((m) => m.id)).toEqual(["fresh-gateway-b-model"]);
    expect(existsSync(join(sharedDir, `last-models-apikey-${fpA}.json`))).toBe(false);

    // 5. Switching to uncached Gateway C mid-flight discards stale B and refreshes C cleanly.
    const spawnsBeforeC = mutable.spawnCount();
    ctx.env.TEST_DELAY_MS = "220";
    ctx.env.TEST_MODELS_JSON = JSON.stringify([{ id: "stale-gateway-b-model", isDefault: true }]);
    const slowB = getModels(ctx, { refresh: true });
    while (mutable.spawnCount() < spawnsBeforeC + 1) await Bun.sleep(10);
    ctx.config.apiBaseUrl = "https://gw-c.example/v1";
    ctx.env.TEST_DELAY_MS = "0";
    ctx.env.TEST_MODELS_JSON = JSON.stringify([{ id: "fresh-gateway-c-model", isDefault: true }]);
    const fpC = resolveCodexAuthConfig(ctx).configFingerprint;
    const resAfterSwitchToC = await slowB;
    expect(resAfterSwitchToC.models.map((m) => m.id)).toEqual(["fresh-gateway-c-model"]);
    expect(existsSync(join(sharedDir, `last-models-apikey-${fpC}.json`))).toBe(true);
    expect(readCachedModels(ctx)?.models.map((m) => m.id)).toEqual(["fresh-gateway-c-model"]);

    // 6. Double drift (C -> D -> E during retry, E uncached) stops retrying and throws rather than returning stale models.
    const spawnsBeforeDouble = mutable.spawnCount();
    ctx.env.TEST_DELAY_MS = "150";
    ctx.env.TEST_MODELS_JSON = JSON.stringify([{ id: "stale-c", isDefault: true }]);
    const doubleDrift = getModels(ctx, { refresh: true });
    while (mutable.spawnCount() < spawnsBeforeDouble + 1) await Bun.sleep(10);
    ctx.config.apiBaseUrl = "https://gw-d.example/v1";
    ctx.env.TEST_DELAY_MS = "250";
    ctx.env.TEST_MODELS_JSON = JSON.stringify([{ id: "stale-d", isDefault: true }]);
    while (mutable.spawnCount() < spawnsBeforeDouble + 2) await Bun.sleep(10);
    ctx.config.apiBaseUrl = "https://gw-e.example/v1";
    const fpE = resolveCodexAuthConfig(ctx).configFingerprint;
    await expect(doubleDrift).rejects.toThrow("configuration changed while loading models");
    expect(existsSync(join(sharedDir, `last-models-apikey-${fpE}.json`))).toBe(false);
    expect(readCachedModels(ctx)).toBeUndefined();
  });

  test("discards stale model response when binaryPath or extraArgs changes mid-flight on the same CODEX_HOME", async () => {
    const dir = mkdtempSync(join(tmpdir(), "baocode-models-cli-drift-"));
    dirs.push(dir);
    const oldSpawns = join(dir, "old-spawns.txt");
    const newSpawns = join(dir, "new-spawns.txt");

    const oldCli = writeFakeExecutable(
      dir,
      "codex-old",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
appendFileSync(${JSON.stringify(oldSpawns)}, String(process.pid) + "\\n");
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const { method, id } = JSON.parse(line);
  if (id === undefined) continue;
  if (method === "initialize") console.log(JSON.stringify({ id, result: {} }));
  else if (method === "model/list") {
    await Bun.sleep(240);
    console.log(JSON.stringify({ id, result: { data: [{ id: "stale-old-cli-model", isDefault: true }] } }));
  }
}
`,
    );

    const newCli = writeFakeExecutable(
      dir,
      "codex-new",
      `import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
appendFileSync(${JSON.stringify(newSpawns)}, process.argv.slice(2).join(" ") + "\\n");
const delay = process.argv.includes("--slow") ? 240 : 0;
const modelId = process.argv.includes("--v2") ? "extra-args-v2-model" : "fresh-new-cli-model";
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const { method, id } = JSON.parse(line);
  if (id === undefined) continue;
  if (method === "initialize") console.log(JSON.stringify({ id, result: {} }));
  else if (method === "model/list") {
    if (delay > 0) await Bun.sleep(delay);
    console.log(JSON.stringify({ id, result: { data: [{ id: modelId, isDefault: true }] } }));
  }
}
`,
    );

    const ctx = {
      config: { binaryPath: oldCli },
      secrets: {},
      proxyEnv: {},
      appVersion: "test",
      pluginDataDir: dir,
      env: { HOME: dir, USERPROFILE: dir, CODEX_HOME: dir },
    } as unknown as KernelHostContext;

    // 1. Switch binaryPath mid-flight while oldCli is slow (same authMode & CODEX_HOME).
    const pendingSwitch = getModels(ctx);
    while (!existsSync(oldSpawns)) await Bun.sleep(10);
    ctx.config.binaryPath = newCli;

    const switchedResult = await pendingSwitch;
    expect(switchedResult.models.map((m) => m.id)).toEqual(["fresh-new-cli-model"]);
    expect(readCachedModels(ctx)?.models.map((m) => m.id)).toEqual(["fresh-new-cli-model"]);

    // 2. Switch extraArgs mid-flight while newCli (--slow) is running: discards slow response and retries with --v2.
    ctx.config.extraArgs = "--slow";
    const spawnsBeforeExtra = readFileSync(newSpawns, "utf8").trim().split("\n").length;
    const pendingExtra = getModels(ctx, { refresh: true });
    while (readFileSync(newSpawns, "utf8").trim().split("\n").length < spawnsBeforeExtra + 1) {
      await Bun.sleep(10);
    }
    ctx.config.extraArgs = "--v2";

    const extraResult = await pendingExtra;
    expect(extraResult.models.map((m) => m.id)).toEqual(["extra-args-v2-model"]);
    expect(readCachedModels(ctx)?.models.map((m) => m.id)).toEqual(["extra-args-v2-model"]);
  });

  test("persists full model metadata scoped per account/CODEX_HOME and tolerates corrupt cache", async () => {
    const { ctx } = picker("normal");
    await getModels(ctx);
    const saved = readLastModels(ctx);
    expect(saved?.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(saved?.defaultModel).toBe("b");
    expect(saved?.effortsByModel.b).toEqual([{ id: "max", label: "Max" }]);

    saveLastModels(
      ctx,
      {
        models: [
          { id: "std", label: "Standard", brand: "openai" },
          { id: "fast-pro", label: "Fast Pro", description: "Fast", brand: "openai" },
        ],
        effortsByModel: {
          "fast-pro": [
            { id: "low", label: "Low" },
            { id: "xhigh", label: "Extra high" },
          ],
          std: [],
        },
        fastByModel: {
          "fast-pro": [{ id: "fast", label: "Fast", icon: "fast" }],
          std: [],
        },
        fastWireTierByModel: { "fast-pro": "priority" },
        defaults: { "fast-pro": "xhigh" },
        defaultModel: "fast-pro",
      },
      { accountId: "acct-a" },
    );

    const acctA = readLastModels(ctx, { accountId: "acct-a" });
    expect(acctA?.models.map((m) => m.id)).toEqual(["fast-pro", "std"]);
    expect(acctA?.defaultModel).toBe("fast-pro");
    expect(acctA?.effortsByModel["fast-pro"]?.map((e) => e.id)).toEqual(["low", "xhigh"]);
    expect(acctA?.effortsByModel.std).toEqual([]);
    expect(acctA?.fastByModel["fast-pro"]?.map((f) => f.id)).toEqual(["fast"]);
    expect(acctA?.fastByModel.std).toEqual([]);
    expect(acctA?.fastWireTierByModel["fast-pro"]).toBe("priority");
    expect(acctA?.defaults["fast-pro"]).toBe("xhigh");

    // Account B does not inherit Account A's cached catalog.
    expect(readLastModels(ctx, { accountId: "acct-b" })).toBeUndefined();

    // Corrupt JSON returns undefined cleanly (also exercises partial host context without secrets).
    const corruptDir = mkdtempSync(join(tmpdir(), "baocode-models-corrupt-"));
    dirs.push(corruptDir);
    const corruptCtx = {
      config: {},
      appVersion: "test",
      pluginDataDir: corruptDir,
      env: {},
    } as unknown as KernelHostContext;
    writeFileSync(join(corruptDir, "last-models.json"), "{broken");
    expect(readLastModels(corruptCtx)).toBeUndefined();
  });
});
