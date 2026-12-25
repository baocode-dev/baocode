import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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
  readLastModels,
  saveLastModels,
} from "../src/models.ts";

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
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function picker(mode: string) {
  const dir = mkdtempSync(join(tmpdir(), "baocode-models-"));
  dirs.push(dir);
  const log = join(dir, "calls.txt");
  const binaryPath = join(dir, "fake-codex");
  writeFileSync(
    binaryPath,
    `#!${process.execPath}
    import { appendFileSync, writeFileSync } from "node:fs";
    import { createInterface } from "node:readline";
    writeFileSync(process.env.TEST_LOG + ".pid", String(process.pid));
    for await (const line of createInterface({input: process.stdin})) {
      const {method,id} = JSON.parse(line);
      appendFileSync(process.env.TEST_LOG, method + "\\n");
      if (id === undefined) continue;
      if (method === "initialize") console.log(JSON.stringify({id, result: {}}));
      else if (process.env.MODE === "normal") {
        console.log(JSON.stringify({id, result: {data: [
          {id:"a"}, {id:"b",isDefault:true,supportedReasoningEfforts:["max"]},
        ]}}));
      } else if (process.env.MODE !== "timeout") {
        const code = process.env.MODE === "old" ? -32601 : -32000;
        console.log(JSON.stringify({id, error:{code, message:"private information"}}));
      }
    }
  `,
    { mode: 0o755 },
  );
  const ctx = {
    config: { binaryPath },
    appVersion: "test",
    pluginDataDir: dir,
    env: { HOME: dir, CODEX_HOME: dir, TEST_LOG: log, MODE: mode },
  } as unknown as KernelHostContext;
  return {
    ctx,
    calls: () => readFileSync(log, "utf8").trim().split("\n"),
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

  test("extracts per-model fast service tiers across modern and legacy catalog shapes", async () => {
    const { client } = server({
      data: [
        {
          model: "modern-fast",
          displayName: "Modern Fast",
          serviceTiers: [
            { id: "priority", name: "Fast", description: "2x speed, increased usage" },
          ],
          additionalSpeedTiers: ["fast"],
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
    ]);
    expect(result.fastWireTierByModel["modern-fast"]).toBe("priority");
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
  });

  test("interrupts a hung server within the desktop's five-second budget", async () => {
    const { ctx, assertClosed } = picker("timeout");
    const start = Date.now();
    await expect(getModels(ctx)).rejects.toThrow("timed out");
    expect(Date.now() - start).toBeLessThan(5_000);
    assertClosed();
  }, 6_000);

  test("persists full model metadata scoped per account/CODEX_HOME and tolerates corrupt cache", async () => {
    const { ctx } = picker("normal");
    await getModels(ctx);
    const saved = readLastModels(ctx);
    expect(saved?.models.map((m) => m.id)).toEqual(["b", "a"]);
    expect(saved?.defaultModel).toBe("b");
    expect(saved?.effortsByModel.b).toEqual([{ id: "max", label: "Max" }]);

    // Full snapshot preserves per-model fast tiers, empty opt-out arrays, and defaults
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

    // Account B does not inherit Account A's cached catalog
    expect(readLastModels(ctx, { accountId: "acct-b" })).toBeUndefined();

    // Corrupt JSON returns undefined cleanly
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
