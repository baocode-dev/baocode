import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import type { KernelHostContext } from "@baocode/kernel-sdk";
import plugin from "../src/index.ts";

const PKG_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "baocode-kiro-test-"));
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

function writeFakeCli(dir: string): string {
  const scriptPath = join(dir, "fake-kiro-cli");
  const code = `#!${process.execPath}
console.log("kiro-cli 1.5.0-mock");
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

describe("@baocode/kernel-kiro", () => {
  test("manifest is valid and icon exists", () => {
    const pkg = JSON.parse(readFileSync(join(PKG_DIR, "package.json"), "utf8"));
    expect(pkg.name).toBe("@baocode/kernel-kiro");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies["@baocode/kernel-sdk"]).toBe("^0.1.0");
    expect(pkg.peerDependencies["@baocode/kernel-acp"]).toBe("^0.1.0");
    expect(pkg.baocode.type).toBe("kernel");
    expect(pkg.baocode.apiVersion).toBe(1);
    expect(pkg.baocode.id).toBe("kiro");
    expect(pkg.baocode.cli.binary).toBe("kiro-cli");
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.entry))).toBe(true);
    expect(existsSync(resolve(PKG_DIR, pkg.baocode.icon.svg))).toBe(true);
  });

  test("checkHealth handles missing binary and fake executable", async () => {
    const missing = await plugin.checkHealth!(
      makeHost({ config: { binaryPath: "/nonexistent/kiro-cli-missing" } }),
    );
    expect(missing.status).toBe("failed");
    expect(missing.installCommand).toContain("cli.kiro.dev/install");

    const dir = makeTempDir();
    const fake = writeFakeCli(dir);
    const ready = await plugin.checkHealth!(makeHost({ config: { binaryPath: fake } }));
    expect(ready.status).toBe("ready");
    expect(ready.version).toContain("1.5.0-mock");
  });
});
