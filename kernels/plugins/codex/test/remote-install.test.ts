import { afterEach, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { CodexClient } from "../src/client.ts";
import { checkCodexHealth, managedBinaryPath } from "../src/connection.ts";
import plugin from "../src/index.ts";
import { MAX_ARCHIVE_BYTES, MAX_EXTRACTED_BYTES, stageRemote } from "../src/remote_install.ts";
import { codexClientRegistry } from "../src/shared_contracts.ts";
import { fixture, writeFakeExecutable } from "./harness.ts";

const builtExeCache = new Map<string, Uint8Array>();
const tempBuildDirs: string[] = [];

afterEach(async () => {
  await codexClientRegistry.stopAll();
  codexClientRegistry.resetForTest();
});

function currentTargetTriple(): string {
  const cpu = process.arch === "arm64" ? "aarch64" : "x86_64";
  const os =
    process.platform === "darwin"
      ? "apple-darwin"
      : process.platform === "win32"
        ? "pc-windows-msvc"
        : "unknown-linux-musl";
  return `${cpu}-${os}`;
}

function binaryEntryRelPath(): string {
  return process.platform === "win32" ? "bin/codex.exe" : "bin/codex";
}

function findWindowsCsc(): string {
  const winDir = process.env.WINDIR || "C:\\Windows";
  const candidates = [
    join(winDir, "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe"),
    join(winDir, "Microsoft.NET", "Framework", "v4.0.30319", "csc.exe"),
  ];
  for (const c of candidates) {
    if (existsSync(c)) return c;
  }
  throw new Error("Could not locate .NET csc.exe to build Windows test fixture binary");
}

/**
 * Builds a real runnable fake Codex executable for the current OS:
 * - On Windows: compiles a tiny ~4KB native PE `codex.exe` via built-in .NET `csc.exe`
 *   that responds to `--version` and holds a live process + JSON-RPC stdio loop on `app-server`.
 * - On POSIX: returns an executable shell/Bun script supporting the same interface.
 */
function buildFakeCodexBinaryBytes(version: string): Uint8Array {
  const cached = builtExeCache.get(version);
  if (cached) return cached;

  if (process.platform === "win32") {
    const work = mkdtempSync(join(tmpdir(), "baocode-win-csc-"));
    tempBuildDirs.push(work);
    try {
      const csPath = join(work, "codex.cs");
      const exePath = join(work, "codex.exe");
      const source = `
using System;
class FakeCodex {
  static int Main(string[] args) {
    foreach (var a in args) {
      if (a == "--version") {
        Console.WriteLine("codex-cli ${version}");
        return 0;
      }
    }
    string line;
    while ((line = Console.ReadLine()) != null) {
      if (line.IndexOf("\\"method\\":\\"version\\"") >= 0) {
        int idIdx = line.IndexOf("\\"id\\":");
        string idVal = "1";
        if (idIdx >= 0) {
          int start = idIdx + 5;
          int end = start;
          while (end < line.Length && char.IsDigit(line[end])) end++;
          if (end > start) idVal = line.Substring(start, end - start);
        }
        Console.WriteLine("{\\"id\\":" + idVal + ",\\"result\\":\\"codex-cli ${version}\\"}");
        Console.Out.Flush();
      }
    }
    return 0;
  }
}
`;
      writeFileSync(csPath, source, "utf8");
      const res = Bun.spawnSync(
        [findWindowsCsc(), "/nologo", "/optimize+", `/out:${exePath}`, csPath],
        { windowsHide: true },
      );
      if (res.exitCode !== 0 || !existsSync(exePath)) {
        throw new Error(
          `Failed to compile Windows test codex.exe: ${res.stderr.toString()} ${res.stdout.toString()}`,
        );
      }
      const bytes = new Uint8Array(readFileSync(exePath));
      builtExeCache.set(version, bytes);
      return bytes;
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  const shellQuote = (value: string) => `'${value.replace(/'/g, `'\\''`)}'`;
  const script =
    /\s/.test(process.execPath) || process.execPath.length > 100
      ? `#!/bin/sh
exec ${shellQuote(process.execPath)} -e ${shellQuote(
          `if (process.argv.includes("--version")) {
  console.log("codex-cli ${version}");
  process.exit(0);
}
const rl = require("node:readline").createInterface({ input: process.stdin });
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === "version") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: "codex-cli ${version}" }) + "\\n");
  }
});`,
        )} -- "$@"
`
      : `#!${process.execPath}
import { createInterface } from "node:readline";
if (process.argv.includes("--version")) {
  console.log("codex-cli ${version}");
  process.exit(0);
}
for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const msg = JSON.parse(line);
  if (msg.method === "version") {
    process.stdout.write(JSON.stringify({ id: msg.id, result: "codex-cli ${version}" }) + "\\n");
  }
}
`;
  const bytes = new Uint8Array(Buffer.from(script, "utf8"));
  builtExeCache.set(version, bytes);
  return bytes;
}

function writeManagedFakeBinary(root: string, version: string): string {
  const rel = binaryEntryRelPath();
  const target = join(root, rel);
  mkdirSync(join(target, ".."), { recursive: true });
  writeFileSync(target, buildFakeCodexBinaryBytes(version));
  if (process.platform !== "win32") chmodSync(target, 0o755);
  return target;
}

test("offline remote update verifies desktop uploads via streaming extract, rejects foreign sources and preserves the old CLI on failure", async () => {
  const { dir, host } = fixture();
  const version = "0.179.0";
  const registry = "https://registry.npmjs.org/@openai/codex/";
  const tag = version + "-" + process.platform + "-" + process.arch;
  const triple = currentTargetTriple();
  const bytes = await new Bun.Archive(
    {
      [`package/vendor/${triple}/${binaryEntryRelPath()}`]: buildFakeCodexBinaryBytes(version),
      [`package/vendor/${triple}/codex-path/rg`]: "helper",
    },
    { compress: "gzip" },
  ).bytes();
  const expected = createHash("sha512").update(bytes).digest();
  const tarball = registry + "-/codex-" + tag + ".tgz";
  let source = "https://invalid.example/package.tgz";
  let valid = false;
  const cache = join(dir, "uploads");
  mkdirSync(cache);

  const managedRoot = join(dir, "codex-cli");
  writeManagedFakeBinary(managedRoot, "0.160.0");
  const current = managedBinaryPath(host);

  const bin = join(dir, "commands");
  mkdirSync(bin);
  writeFakeExecutable(bin, "npm", "process.exit(1);");

  host.env = {
    PATH: [bin, join(managedRoot, "bin"), join(current, "..")].join(delimiter),
    HOME: dir,
    USERPROFILE: dir,
    ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
  };
  host.config = {};
  host.hostInfo.isRemote = true;

  const uploads: string[] = [];
  host.downloadAsset = async (opts) => {
    uploads.push(opts.url);
    expect(opts.allowedPrefixes).toEqual([registry]);
    expect(opts.destPath).toMatch(/^codex\/[a-zA-Z0-9.-]+$/);
    const path = join(cache, opts.destPath.slice(6));
    if (opts.url === tarball) {
      expect(opts.sha512).toBe(expected.toString("hex"));
      writeFileSync(path, valid ? bytes : new Uint8Array([42]));
    } else {
      const meta =
        opts.url === registry + "latest"
          ? { version }
          : {
              version: tag,
              dist: { tarball: source, integrity: "sha512-" + expected.toString("base64") },
            };
      writeFileSync(path, JSON.stringify({ name: "@openai/codex", ...meta }));
    }
    return { path };
  };

  const run = (action: string) => plugin.runAction!(host, action, {}, new AbortController().signal);
  expect((await run("checkUpdate")).data).toMatchObject({ latestVersion: version });
  expect((await run("update")).ok).toBe(false);
  expect(uploads).not.toContain(source);
  source = tarball;
  expect((await run("update")).ok).toBe(false);
  expect((await plugin.checkHealth!(host)).version).toBe("codex-cli 0.160.0");
  valid = true;
  expect((await run("update")).ok).toBe(true);
  expect((await plugin.checkHealth!(host)).version).toBe("codex-cli 0.179.0");
  expect(existsSync(join(managedRoot, "codex-path", "rg"))).toBe(true);
  expect(readdirSync(cache)).toEqual([]);
});

test("streaming remote archive extraction rejects path traversal entries", async () => {
  const { dir, host } = fixture();
  const version = "0.179.0";
  const registry = "https://registry.npmjs.org/@openai/codex/";
  const tag = version + "-" + process.platform + "-" + process.arch;
  const triple = currentTargetTriple();
  const badBytes = await new Bun.Archive(
    {
      [`package/vendor/${triple}/../escape`]: "evil",
    },
    { compress: "gzip" },
  ).bytes();
  const expected = createHash("sha512").update(badBytes).digest();
  const tarball = registry + "-/codex-" + tag + ".tgz";
  const cache = join(dir, "uploads");
  mkdirSync(cache);
  const bin = join(dir, "commands");
  mkdirSync(bin);
  const managedRoot = join(dir, "codex-cli");
  writeManagedFakeBinary(managedRoot, "0.160.0");
  writeFakeExecutable(bin, "npm", "process.exit(1);");

  host.env = {
    PATH: [bin, join(managedRoot, "bin")].join(delimiter),
    HOME: dir,
    USERPROFILE: dir,
    ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
  };
  host.config = {};
  host.hostInfo.isRemote = true;
  host.downloadAsset = async (opts) => {
    const path = join(cache, opts.destPath.slice(6));
    if (opts.url === tarball) {
      writeFileSync(path, badBytes);
    } else {
      const meta =
        opts.url === registry + "latest"
          ? { version }
          : {
              version: tag,
              dist: { tarball, integrity: "sha512-" + expected.toString("base64") },
            };
      writeFileSync(path, JSON.stringify({ name: "@openai/codex", ...meta }));
    }
    return { path };
  };
  const result = await plugin.runAction!(host, "install", {}, new AbortController().signal);
  expect(result.ok).toBe(false);
  expect(existsSync(join(dir, "escape"))).toBe(false);
  expect(readdirSync(cache)).toEqual([]);
});

test("stageRemote acquires maintenance lock, stops live managed CLI processes to avoid Windows EPERM, and blocks concurrent spawns", async () => {
  const { dir, host } = fixture();
  const version = "0.179.0";
  const registry = "https://registry.npmjs.org/@openai/codex/";
  const tag = version + "-" + process.platform + "-" + process.arch;
  const triple = currentTargetTriple();
  const bytes = await new Bun.Archive(
    {
      [`package/vendor/${triple}/${binaryEntryRelPath()}`]: buildFakeCodexBinaryBytes(version),
    },
    { compress: "gzip" },
  ).bytes();
  const expected = createHash("sha512").update(bytes).digest();
  const tarball = registry + "-/codex-" + tag + ".tgz";
  const cache = join(dir, "uploads");
  mkdirSync(cache);

  const managedRoot = join(dir, "codex-cli");
  const managedBin = writeManagedFakeBinary(managedRoot, "0.160.0");

  // Launch a real live managed process holding a lock on `bin/codex.exe` (Windows) / `bin/codex`.
  const liveClient = await CodexClient.create({ executable: managedBin, codexHome: dir });
  const livePid = liveClient.pid!;
  expect(await liveClient.request<string>("version")).toBe("codex-cli 0.160.0");
  expect(() => process.kill(livePid, 0)).not.toThrow();
  expect(codexClientRegistry.activeCount()).toBe(1);

  host.config = {};
  host.env = {
    HOME: dir,
    USERPROFILE: dir,
    PATH: "",
    ...(process.platform === "win32" ? { PATHEXT: ".COM;.EXE;.BAT;.CMD" } : {}),
  };
  host.downloadAsset = async (opts) => {
    const path = join(cache, opts.destPath.slice(6));
    if (opts.url === tarball) {
      writeFileSync(path, bytes);
    } else {
      const meta =
        opts.url === registry + "latest"
          ? { version }
          : {
              version: tag,
              dist: { tarball, integrity: "sha512-" + expected.toString("base64") },
            };
      writeFileSync(path, JSON.stringify({ name: "@openai/codex", ...meta }));
    }
    return { path };
  };

  // Also register a lock-phase hook to launch a concurrent CodexClient.create()
  // *during* the maintenance window; if the lock did not block spawns, it would
  // launch the old 0.160.0 binary and re-lock codex.exe (causing EPERM on Windows).
  let concurrentCreate: Promise<CodexClient> | undefined;
  let probeRan = false;
  let resolvedDuringStop = false;
  let snapshotResolvedWhileLocked = true;
  codexClientRegistry.register({
    id: "test-concurrent-spawn-probe",
    binaryPath: managedRoot,
    async stop() {
      probeRan = true;
      concurrentCreate = CodexClient.create({ executable: managedBin, codexHome: dir });
      void concurrentCreate.then(() => {
        resolvedDuringStop = true;
      });
      await Bun.sleep(50);
      snapshotResolvedWhileLocked = resolvedDuringStop;
    },
  });

  // Extracting directly over the live binary must stop `liveClient` first via maintenance lock
  // (preventing Windows EPERM / EBUSY) and hold `concurrentCreate` until extraction finishes.
  const installedVersion = await stageRemote(host, managedRoot, new AbortController().signal);
  expect(installedVersion).toBe(version);
  expect(probeRan).toBe(true);
  expect(snapshotResolvedWhileLocked).toBe(false);
  expect(liveClient.isClosed).toBe(true);
  expect(() => process.kill(livePid, 0)).toThrow();

  const health = await checkCodexHealth(host);
  expect(health.status).toBe("ready");
  expect(health.version).toBe("codex-cli 0.179.0");

  // The queued concurrent spawn must have waited until after extraction and run the 0.179.0 binary.
  const nextClient = await concurrentCreate!;
  expect(await nextClient.request<string>("version")).toBe("codex-cli 0.179.0");
  await nextClient.close();
  expect(codexClientRegistry.activeCount()).toBe(0);
});

test("maintenance lock surfaces stop() errors to abort maintenance and strictly serializes overlapping A/B locks", async () => {
  const { dir } = fixture();
  const target = join(dir, "codex-cli");

  // 1. A failing stop() must propagate and prevent the maintenance body from executing.
  let maintenanceRan = false;
  const unreg = codexClientRegistry.register({
    id: "stuck-client",
    binaryPath: target,
    async stop() {
      throw new Error("stuck-process-refused-to-exit");
    },
  });
  await expect(
    codexClientRegistry.withMaintenanceLock({ binaryPath: target }, async () => {
      maintenanceRan = true;
    }),
  ).rejects.toThrow("stuck-process-refused-to-exit");
  expect(maintenanceRan).toBe(false);
  unreg();

  // 2. Two concurrent withMaintenanceLock calls on the same target must serialize strictly without overlap.
  const timeline: string[] = [];
  const lockA = codexClientRegistry.withMaintenanceLock({ binaryPath: target }, async () => {
    timeline.push("A:enter");
    await Bun.sleep(70);
    timeline.push("A:exit");
  });
  const lockB = codexClientRegistry.withMaintenanceLock({ binaryPath: target }, async () => {
    timeline.push("B:enter");
    await Bun.sleep(20);
    timeline.push("B:exit");
  });
  await Promise.all([lockA, lockB]);
  expect(timeline).toEqual(["A:enter", "A:exit", "B:enter", "B:exit"]);

  // 3. Outer lock A -> concurrent waiter W queues behind A -> outer lock A acquires disjoint lock B -> no self-deadlock.
  const dirA = join(dir, "root-a");
  const dirB = join(dir, "root-b");
  const nestedTimeline: string[] = [];
  let waiterPromise: Promise<void> | undefined;

  await codexClientRegistry.withMaintenanceLock({ binaryPath: dirA }, async () => {
    nestedTimeline.push("A:enter");
    waiterPromise = codexClientRegistry.withMaintenanceLock({ binaryPath: dirA }, async () => {
      nestedTimeline.push("W:enter");
      nestedTimeline.push("W:exit");
    });
    // Let W enter withMaintenanceLock and suspend on A's barrier.
    await Bun.sleep(30);
    // Acquiring disjoint lock B from inside A must proceed immediately without deadlocking behind W.
    await codexClientRegistry.withMaintenanceLock({ binaryPath: dirB }, async () => {
      nestedTimeline.push("B:inside-A");
    });
    nestedTimeline.push("A:exit");
  });
  await waiterPromise!;
  expect(nestedTimeline).toEqual(["A:enter", "B:inside-A", "A:exit", "W:enter", "W:exit"]);
});

test("archive and extraction limits comfortably accommodate real Codex platform packages", () => {
  expect(MAX_ARCHIVE_BYTES).toBeGreaterThanOrEqual(256 * 1024 * 1024);
  expect(MAX_EXTRACTED_BYTES).toBeGreaterThanOrEqual(768 * 1024 * 1024);
  // Measured @openai/codex@0.180.0 sizes across darwin/linux x64/arm64.
  const measuredTarballs = [163_489_578, 165_824_016, 147_801_584, 159_255_419];
  const measuredUnpacked = [436_381_162, 436_339_396, 388_522_030, 412_747_222];
  for (const bytes of measuredTarballs) {
    expect(MAX_ARCHIVE_BYTES).toBeGreaterThan(bytes);
  }
  for (const bytes of measuredUnpacked) {
    expect(MAX_EXTRACTED_BYTES).toBeGreaterThan(bytes);
  }
});
