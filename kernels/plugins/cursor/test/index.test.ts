import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { createSessionEmitter, type KernelHostContext } from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-cursor-test-"));
  tempDirs.push(dir);
  return dir;
}

function makeHost(overrides: Partial<KernelHostContext> = {}): KernelHostContext {
  return {
    protocolVersion: 1,
    appVersion: "1.0.0",
    platform: process.platform,
    arch: process.arch,
    dataDir: "/tmp/baocode-data",
    pluginDataDir: "/tmp/baocode-plugin-data",
    locale: "en",
    config: {},
    secrets: {},
    proxyEnv: {},
    env: { ...process.env },
    log() {},
    async openUrl() {
      return false;
    },
    async beforeEdit() {},
    async afterEdit() {},
    onConfigUpdated() {
      return () => {};
    },
    ...overrides,
  };
}

function writeFakeCursor(dir: string, name: string, logFile: string): string {
  const scriptPath = join(dir, name);
  const code = `#!${process.execPath}
import { appendFileSync } from "node:fs";
const args = process.argv.slice(2);
if (args.includes("--version")) {
  console.log("cursor-agent 0.9.0-mock");
  process.exit(0);
}
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv: args, key: process.env.CURSOR_API_KEY }) + "\\n");
process.exit(1);
`;
  writeFileSync(scriptPath, code, "utf8");
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

describe("@baocode/kernel-cursor", () => {
  test("manifest is valid and icon exists", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-cursor");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("cursor");
    expect(pkg.baocode.cli.binary).toBe("agent");
    expect(pkg.baocode.cli.alternates).toEqual(["cursor-agent"]);
    expect(pkg.baocode.configSchema.apiKey.secret).toBe(true);
    expect(pkg.baocode.configSchema.trustWorkspace.type).toBe("boolean");
    expect(pkg.baocode.configSchema.trustWorkspace.default).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.icon.svg))).toBe(true);
  });

  test("checkHealth handles missing binary, explicit path, and cursor-agent alternate", async () => {
    const missing = await plugin.checkHealth!(
      makeHost({ config: { binaryPath: "/nonexistent/cursor-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("cursor.com/install");

    const dir = makeTempDir();
    const fake = writeFakeCursor(dir, "cursor-agent", join(dir, "log.jsonl"));
    const readyExplicit = await plugin.checkHealth!(makeHost({ config: { binaryPath: fake } }));
    expect(readyExplicit.status).toBe("ready");
    expect(readyExplicit.version).toContain("0.9.0-mock");

    const readyAlt = await plugin.checkHealth!(makeHost({ env: { PATH: dir } }));
    expect(readyAlt.status).toBe("ready");
  });

  async function captureSessionLaunch(
    config: Record<string, unknown>,
    secrets: Record<string, string> = {},
  ): Promise<{ argv: string[]; key?: string }> {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeCursor(dir, "agent", logFile);
    const emit = createSessionEmitter(() => {}, () => {});
    const session = await plugin.createSession({
      instanceId: "cur-1",
      cwd: dir,
      settings: {},
      host: makeHost({
        config: { binaryPath: fake, ...config },
        secrets,
      }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.prepare!(emit).catch(() => {});
    await session.dispose!();
    return JSON.parse(readFileSync(logFile, "utf8").trim());
  }

  test("passes --trust before acp by default and forwards CURSOR_API_KEY", async () => {
    const logged = await captureSessionLaunch({}, { apiKey: "cur_secret" });
    expect(logged.argv).toEqual(["--trust", "acp"]);
    expect(logged.key).toBe("cur_secret");
  });

  test("appends extraArgs after acp while keeping --trust before acp", async () => {
    const logged = await captureSessionLaunch({ extraArgs: "--sandbox disabled" });
    expect(logged.argv).toEqual(["--trust", "acp", "--sandbox", "disabled"]);
  });

  test("omits --trust when trustWorkspace is false", async () => {
    const logged = await captureSessionLaunch({ trustWorkspace: false });
    expect(logged.argv).toEqual(["acp"]);
  });

  test("does not duplicate --trust when extraArgs already sets a trust or force flag", async () => {
    for (const flag of ["--trust", "--yolo", "-f", "--force"]) {
      const logged = await captureSessionLaunch({ extraArgs: flag });
      expect(logged.argv).toEqual(["acp", flag]);
    }
  });

  test("omits --trust when listing catalog sessions", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeCursor(dir, "agent", logFile);
    const host = makeHost({ config: { binaryPath: fake } });

    await plugin.catalog!.projects(host);
    await plugin.catalog!.sessionsIn!(dir, host);

    const lines = readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line) as { argv: string[] });
    expect(lines.map((entry) => entry.argv)).toEqual([["acp"], ["acp"]]);
  });
});
