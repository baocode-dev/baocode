import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createSessionEmitter,
  type KernelEvent,
  type KernelHostContext,
  type KernelStatePatch,
} from "@baocode/kernel-sdk";
import kernel from "../src/index.ts";

const PLUGIN_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-crush-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string): string {
  const jsPath = join(dir, "crush.mjs");
  const binPath = join(dir, "crush");
  writeFileSync(jsPath, scriptBody, "utf8");
  writeFileSync(binPath, `#!/bin/sh\nexec "${process.execPath}" "${jsPath}" "$@"\n`, "utf8");
  chmodSync(binPath, 0o755);
  return binPath;
}

function makeHost(
  dir: string,
  config: Record<string, unknown> = {},
): KernelHostContext {
  return {
    protocolVersion: 1,
    appVersion: "0.0.0-test",
    platform: process.platform,
    arch: process.arch,
    dataDir: dir,
    pluginDataDir: dir,
    locale: "en",
    config,
    secrets: {},
    proxyEnv: {},
    env: { PATH: process.env.PATH, HOME: dir },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
  };
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-crush", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-crush");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBeUndefined();
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("crush");
    expect(pkg.baocode.cli.installCommand).toContain("@charmland/crush");
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth reports missing binary and fake executable", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-crush") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@charmland/crush");

    const fake = makeFakeCli(dir, `console.log("crush version 1.0.0");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toBe("crush version 1.0.0");
  });

  test("streams `crush run --quiet`, tracks session via `session last --json`, and supports rename/catalog/error", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "calls.jsonl");
    const fake = makeFakeCli(
      dir,
      `
import { appendFileSync } from "node:fs";
const argv = process.argv.slice(2);
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(argv) + "\\n");

if (argv[0] === "--version") { console.log("crush version 1.0.0"); process.exit(0); }
if (argv[0] === "session" && argv[1] === "last") {
  console.log(JSON.stringify({ id: "abc123", uuid: "uuid-crush-1", title: "non-interactive" }));
  process.exit(0);
}
if (argv[0] === "session" && argv[1] === "list") {
  console.log(JSON.stringify([
    { id: "abc123", uuid: "uuid-crush-1", title: "Chat 1", created: "2026-12-01T00:00:00Z", modified: "2026-12-02T00:00:00Z" },
  ]));
  process.exit(0);
}
if (argv[0] === "session" && (argv[1] === "rename" || argv[1] === "delete")) {
  console.log(JSON.stringify({ id: "abc123", uuid: argv[2], renamed: argv[1] === "rename", deleted: argv[1] === "delete" }));
  process.exit(0);
}
if (argv[0] === "run") {
  const dashDash = argv.indexOf("--");
  const prompt = dashDash >= 0 ? argv[dashDash + 1] : "";
  if (prompt === "fail") {
    process.stderr.write("provider error\\n");
    process.exit(2);
  }
  process.stdout.write("\\x1b[32mHello\\x1b[0m ");
  await new Promise((r) => setTimeout(r, 20));
  process.stdout.write("Crush!");
  process.exit(0);
}
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(dir, { binaryPath: fake, model: "openai/gpt-5" });
    const session = await kernel.createSession({
      instanceId: "inst-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    await session.prepare?.(emit);
    await session.send({ id: "t1", text: "-leading-dash prompt" }, emit);

    expect(states.some((s) => s.sessionId === "uuid-crush-1")).toBe(true);
    const t1Text = events
      .filter((e) => e.type === "itemCompleted" && e.item?.t === "text" && e.id.startsWith("t1:"))
      .map((e) => (e.type === "itemCompleted" && e.item?.t === "text" ? e.item.text : ""))
      .join("");
    expect(t1Text).toBe("Hello Crush!");

    await session.select?.("permission", "yolo");
    await session.select?.("effort", "high");
    await session.send({ id: "t2", text: "second" }, emit);
    await session.rename?.("Renamed Crush");
    await session.send({ id: "t3", text: "fail" }, emit);
    expect(
      events.some((e) => e.type === "itemUpserted" && e.item.t === "notice" && e.item.kind === "error" && e.item.text.includes("provider error")),
    ).toBe(true);
    await session.dispose?.();

    const listed = await kernel.catalog!.sessionsIn!(dir, host);
    expect(listed).toHaveLength(1);
    expect(listed[0].id).toBe("uuid-crush-1");
    expect(listed[0].title).toBe("Chat 1");
    await kernel.catalog!.delete!("uuid-crush-1", host, dir);

    const calls = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    expect(calls[0]).toEqual([
      "run",
      "--quiet",
      "--cwd",
      dir,
      "--model",
      "openai/gpt-5",
      "--normal",
      "--",
      "-leading-dash prompt",
    ]);
    expect(calls[2]).toContain("--session");
    expect(calls[2]).toContain("uuid-crush-1");
    expect(calls[2]).toContain("--yolo");
    expect(calls[2]).toContain("--reasoning-effort");
    expect(calls[2]).toContain("high");
    expect(calls[3].slice(0, 4)).toEqual(["session", "rename", "uuid-crush-1", "Renamed Crush"]);
  });

  test("cancel kills running crush run subprocess", async () => {
    const dir = makeTempDir();
    const fake = makeFakeCli(
      dir,
      `
process.stdout.write("partial");
await new Promise((r) => setTimeout(r, 15000));
`,
    );

    const events: KernelEvent[] = [];
    const emit = createSessionEmitter((e) => events.push(e), () => {});
    const host = makeHost(dir, { binaryPath: fake });
    const session = await kernel.createSession({
      instanceId: "inst-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });

    const p = session.send({ id: "t-stop", text: "hang" }, emit);
    await new Promise((r) => setTimeout(r, 120));
    await session.cancel?.();
    await p;
    await session.dispose?.();

    const ended = events.find((e) => e.type === "turnEnded" && e.turnId === "t-stop");
    expect(ended?.type === "turnEnded" && ended.interrupted).toBe(true);
  });
});
