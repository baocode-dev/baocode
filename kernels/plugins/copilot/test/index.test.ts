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
  const dir = mkdtempSync(join(tmpdir(), "baocode-copilot-test-"));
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

function writeFakeCopilot(dir: string, logFile: string): string {
  const scriptPath = join(dir, "fake-copilot");
  const code = `#!${process.execPath}
import { appendFileSync } from "node:fs";
const args = process.argv.slice(2);
if (args.includes("--version")) {
  console.log("copilot 1.0.0-mock");
  process.exit(0);
}
appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ argv: args, token: process.env.COPILOT_GITHUB_TOKEN }) + "\\n");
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

describe("@baocode/kernel-copilot", () => {
  test("manifest is valid", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-copilot");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("copilot");
    expect(pkg.baocode.icon).toEqual({ svg: "./icon.svg", svgDark: "./icon-dark.svg" });
    expect(pkg.baocode.configSchema.token.secret).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
  });

  test("checkHealth handles missing binary and fake executable", async () => {
    const missing = await plugin.checkHealth!(
      makeHost({ config: { binaryPath: "/nonexistent/copilot-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("@github/copilot");

    const dir = makeTempDir();
    const fake = writeFakeCopilot(dir, join(dir, "log.jsonl"));
    const ready = await plugin.checkHealth!(makeHost({ config: { binaryPath: fake } }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("1.0.0-mock");
  });

  test("passes --acp --stdio and COPILOT_GITHUB_TOKEN via env", async () => {
    const dir = makeTempDir();
    const logFile = join(dir, "log.jsonl");
    const fake = writeFakeCopilot(dir, logFile);
    const emit = createSessionEmitter(() => {}, () => {});
    const session = await plugin.createSession({
      instanceId: "cp-1",
      cwd: dir,
      settings: {},
      host: makeHost({
        config: { binaryPath: fake },
        secrets: { token: "ghp_mock_token" },
      }),
      emit,
      async beforeEdit() {},
      async afterEdit() {},
    });
    await session.prepare!(emit).catch(() => {});
    await session.dispose!();

    const logged = JSON.parse(readFileSync(logFile, "utf8").trim());
    expect(logged.argv).toEqual(["--acp", "--stdio"]);
    expect(logged.token).toBe("ghp_mock_token");
  });
});
