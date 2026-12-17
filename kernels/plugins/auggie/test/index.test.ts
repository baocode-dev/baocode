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
  const dir = mkdtempSync(join(tmpdir(), "baocode-auggie-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeFakeCli(dir: string, scriptBody: string): string {
  const jsPath = join(dir, "auggie.mjs");
  const binPath = join(dir, "auggie");
  writeFileSync(jsPath, scriptBody, "utf8");
  writeFileSync(binPath, `#!/bin/sh\nexec "${process.execPath}" "${jsPath}" "$@"\n`, "utf8");
  chmodSync(binPath, 0o755);
  return binPath;
}

function makeHost(
  dir: string,
  config: Record<string, unknown> = {},
  secrets: Record<string, string> = {},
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
    secrets,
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

describe("@baocode/kernel-auggie", () => {
  test("package.json manifest and icon are valid", () => {
    const pkg = JSON.parse(readFileSync(join(PLUGIN_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-auggie");
    expect(pkg.type).toBe("module");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("auggie");
    expect(pkg.baocode.icon).toEqual({ svg: "./icon.svg", svgDark: "./icon-dark.svg" });
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.icon.svg))).toBe(true);
    expect(existsSync(resolve(PLUGIN_DIR, pkg.baocode.entry))).toBe(true);
    expect(pkg.baocode.configSchema.sessionAuth.secret).toBe(true);
  });

  test("checkHealth fails for missing binary path and succeeds for fake binary", async () => {
    const dir = makeTempDir();
    const missing = await kernel.checkHealth!(
      makeHost(dir, { binaryPath: join(dir, "missing-auggie") }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@augmentcode/auggie");

    const fake = makeFakeCli(dir, `console.log("0.12.0 (commit caae5f40)");`);
    const ready = await kernel.checkHealth!(makeHost(dir, { binaryPath: fake }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("0.12.0");
  });

  test("runs full ACP turn with --acp, -w, --model, --ask, and AUGMENT_SESSION_AUTH", async () => {
    const dir = makeTempDir();
    const metaFile = join(dir, "meta.json");
    const fake = makeFakeCli(
      dir,
      `
import { writeFileSync } from "node:fs";
if (process.argv.includes("--version")) { console.log("0.12.0"); process.exit(0); }
writeFileSync(${JSON.stringify(metaFile)}, JSON.stringify({ argv: process.argv.slice(2), auth: process.env.AUGMENT_SESSION_AUTH }));
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\\n");
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let nl;
  while ((nl = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      send({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1, agentCapabilities: { promptCapabilities: { image: true } } } });
    } else if (msg.method === "session/new") {
      send({ jsonrpc: "2.0", id: msg.id, result: { sessionId: "aug-42" } });
    } else if (msg.method === "session/prompt") {
      send({ jsonrpc: "2.0", method: "session/update", params: { sessionId: "aug-42", update: { sessionUpdate: "agent_message_chunk", content: { type: "text", text: "Auggie reply" } } } });
      send({ jsonrpc: "2.0", id: msg.id, result: { stopReason: "end_turn" } });
    }
  }
});
`,
    );

    const events: KernelEvent[] = [];
    const states: KernelStatePatch[] = [];
    const emit = createSessionEmitter((e) => events.push(e), (s) => states.push(s));
    const host = makeHost(
      dir,
      {
        binaryPath: fake,
        model: "sonnet-4",
        askOnly: true,
        tokenFile: join(dir, "tok.json"),
        extraArgs: "--dont-save-session",
      },
      { sessionAuth: '{"token":"abc"}' },
    );
    const session = await kernel.createSession({
      instanceId: "inst-1",
      cwd: dir,
      settings: {},
      host,
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.send({ id: "t1", text: "explain" }, emit);
    await session.dispose?.();

    const meta = JSON.parse(readFileSync(metaFile, "utf8"));
    expect(meta.argv).toEqual([
      "--acp",
      "-w",
      dir,
      "--model",
      "sonnet-4",
      "--ask",
      "--augment-token-file",
      join(dir, "tok.json"),
      "--dont-save-session",
    ]);
    expect(meta.auth).toBe('{"token":"abc"}');
    expect(states.some((s) => s.sessionId === "aug-42")).toBe(true);
    expect(
      events.filter((e) => e.type === "textDelta").map((e) => (e as { text: string }).text).join(""),
    ).toContain("Auggie reply");
  });
});
