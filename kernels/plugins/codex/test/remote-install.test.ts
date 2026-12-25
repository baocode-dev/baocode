import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync, existsSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { fixture } from "./harness.ts";
import plugin from "../src/index.ts";
import { managedBinaryPath } from "../src/connection.ts";
import { MAX_ARCHIVE_BYTES, MAX_EXTRACTED_BYTES } from "../src/remote_install.ts";

test("offline remote update verifies desktop uploads via streaming extract, rejects foreign sources and preserves the old CLI on failure", async () => {
  const { dir, host } = fixture();
  const version = "0.179.0";
  const registry = "https://registry.npmjs.org/@openai/codex/";
  const tag = version + "-" + process.platform + "-" + process.arch;
  const triple =
    (process.arch === "arm64" ? "aarch64" : "x86_64") +
    (process.platform === "darwin" ? "-apple-darwin" : "-unknown-linux-musl");
  const bytes = await new Bun.Archive(
    {
      ["package/vendor/" + triple + "/bin/codex"]: "#!/bin/sh\necho codex-cli " + version + "\n",
      ["package/vendor/" + triple + "/codex-path/rg"]: "helper",
    },
    { compress: "gzip" },
  ).bytes();
  const expected = createHash("sha512").update(bytes).digest();
  const tarball = registry + "-/codex-" + tag + ".tgz";
  let source = "https://invalid.example/package.tgz";
  let valid = false;
  const cache = join(dir, "uploads");
  mkdirSync(cache);
  const current = managedBinaryPath(host);
  mkdirSync(join(current, ".."), { recursive: true });
  writeFileSync(current, "#!/bin/sh\necho codex-cli 0.160.0\n", { mode: 0o755 });
  const bin = join(dir, "commands");
  mkdirSync(bin);
  writeFileSync(join(bin, "npm"), "#!/bin/sh\nexit 1\n", { mode: 0o755 });
  host.env = { PATH: `${join(dir, "codex-cli", "bin")}:${join(current, "..")}:${bin}`, HOME: dir };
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
  expect(existsSync(join(dir, "codex-cli", "codex-path", "rg"))).toBe(true);
  expect(readdirSync(cache)).toEqual([]);
});

test("streaming remote archive extraction rejects path traversal entries", async () => {
  const { dir, host } = fixture();
  const version = "0.179.0";
  const registry = "https://registry.npmjs.org/@openai/codex/";
  const tag = version + "-" + process.platform + "-" + process.arch;
  const triple =
    (process.arch === "arm64" ? "aarch64" : "x86_64") +
    (process.platform === "darwin" ? "-apple-darwin" : "-unknown-linux-musl");
  const badBytes = await new Bun.Archive(
    {
      ["package/vendor/" + triple + "/../escape"]: "evil",
    },
    { compress: "gzip" },
  ).bytes();
  const expected = createHash("sha512").update(badBytes).digest();
  const tarball = registry + "-/codex-" + tag + ".tgz";
  const cache = join(dir, "uploads");
  mkdirSync(cache);
  const bin = join(dir, "commands");
  mkdirSync(bin);
  const current = managedBinaryPath(host);
  mkdirSync(join(current, ".."), { recursive: true });
  writeFileSync(current, "#!/bin/sh\necho codex-cli 0.160.0\n", { mode: 0o755 });
  writeFileSync(join(bin, "npm"), "#!/bin/sh\nexit 1\n", { mode: 0o755 });
  host.env = { PATH: `${join(dir, "codex-cli", "bin")}:${join(current, "..")}:${bin}`, HOME: dir };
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
