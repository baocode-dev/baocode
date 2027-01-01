import { afterEach, describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import {
  type DownloadAssetOptions,
  type KernelHostContext,
  type LocalizedText,
  type ModelListResult,
  type PluginQuotaSnapshot,
  type PluginStatusPanel,
  type PromptInputOptions,
  resolveLocalized,
} from "@baocode/kernel-sdk";
import {
  AgyAccountCache,
  AgyOnboardingLogWatcher,
  AgyQuotaCache,
  AgySignInBrowserShim,
  agyQuotaLimitedUntil,
  agyQuotaWindowsFor,
  antigravityPoolName,
  extractAgyOnboardingLogUrl,
  isAgyOnboardingWebSocketMissing,
  isAgyWebSocketOnboardingRegression,
  parseAgyAccountFromLog,
  parseAgyModels,
  parseAgyOAuthUrl,
  parseAgyUsageOutput,
  patchAgyOnboardingUrl,
  rewriteOAuthRedirectPort,
  runAgyModels,
  runAgyQuota,
  runHeadlessRemoteSignIn,
  splitAntigravityId,
  withAgyGeminiHome,
} from "../src/cli.ts";
import { agyContextUsage, agyTokens } from "../src/context.ts";
import {
  COMPANION_TOKEN_RELATIVE,
  PRIMARY_TOKEN_RELATIVE,
  SIGNED_OUT_MARKER_NAME,
  applyRemoteLocalCredentials,
  buildProcessEnvironment,
  clearSignedOut,
  exportLocalCredentials,
  extractJwtEmail,
  markSignedOut,
  maskEmail,
  parseAgyCredentialJson,
  parseMacOsKeychainMdat,
  probeLocalAgyCredential,
  syncUserFileTokens,
  usesFileTokenStorage,
} from "../src/credentials.ts";
import {
  AgyRelease,
  AgyUnavailable,
  DEFAULT_DOWNLOADS_PREFIX,
  DEFAULT_RELEASE_FEED,
  ManagedAgy,
  adoptLegacyAgyRoot,
  isAllowedDownloadUrl,
  parseReleaseManifest,
  resolveProxyUrl,
  targetOf,
  verifySha512,
} from "../src/release.ts";
import { AgyRuntimeManager, redactAgyDiagnostics } from "../src/runtime.ts";
import {
  buildAgyQuotaSnapshot,
  buildAgyStatusPanel,
  toModelListResult,
} from "../src/status.ts";

const PLUGIN_DIR = path.resolve(import.meta.dir, "..");
const tempDirs: string[] = [];

function makeTempDir(prefix = "baocode-agy-test-"): string {
  const dir = mkdtempSync(path.join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

function sha512(data: string | Uint8Array): string {
  return createHash("sha512").update(data).digest("hex");
}

function makeFakeJwt(payload: Record<string, unknown>): string {
  const encode = (obj: unknown) =>
    Buffer.from(JSON.stringify(obj), "utf8")
      .toString("base64")
      .replace(/\+/g, "-")
      .replace(/\//g, "_")
      .replace(/=+$/, "");
  return `${encode({ alg: "RS256", typ: "JWT" })}.${encode(payload)}.sig`;
}

function writeExecutable(filePath: string, body: string): void {
  mkdirSync(path.dirname(filePath), { recursive: true });
  writeFileSync(filePath, body, "utf8");
  chmodSync(filePath, 0o755);
}

interface MockHostRecorder {
  ctx: KernelHostContext;
  statuses: PluginStatusPanel[];
  quotas: Array<PluginQuotaSnapshot | null>;
  models: ModelListResult[];
  openedUrls: string[];
  progress: Array<{ actionId: string; progress: number | null }>;
  forwarded: number[];
  closedForwards: string[];
  downloadAssets: DownloadAssetOptions[];
}

function createMockHost(opts: {
  dataDir: string;
  homeDir: string;
  isRemote?: boolean;
  hostName?: string;
  config?: Record<string, unknown>;
  downloadAsset?: (
    req: DownloadAssetOptions,
  ) => Promise<{ path: string; size?: number }>;
  forwardLoopback?: (
    port: number,
  ) => Promise<{ localPort: number; id: string }>;
  promptInput?: (req: PromptInputOptions) => Promise<string | null>;
  readLocalCredentials?: () => Promise<Record<string, unknown> | null>;
}): MockHostRecorder {
  const statuses: PluginStatusPanel[] = [];
  const quotas: Array<PluginQuotaSnapshot | null> = [];
  const models: ModelListResult[] = [];
  const openedUrls: string[] = [];
  const progress: Array<{ actionId: string; progress: number | null }> = [];
  const forwarded: number[] = [];
  const closedForwards: string[] = [];
  const downloadAssets: DownloadAssetOptions[] = [];

  const ctx: KernelHostContext = {
    protocolVersion: 2,
    appVersion: "1.0.0-test",
    platform: process.platform,
    arch: process.arch,
    dataDir: opts.dataDir,
    pluginDataDir: path.join(opts.dataDir, "plugins", "antigravity"),
    locale: "en",
    config: opts.config ?? {},
    secrets: {},
    proxyEnv: {},
    env: {
      PATH: process.env.PATH ?? "/usr/bin:/bin",
      HOME: opts.homeDir,
      BAOCODE_AGY_IGNORE_SYSTEM: "1",
      BAOCODE_AGY_SKIP_LEGACY_ADOPT: "1",
    },
    hostInfo: {
      isRemote: opts.isRemote ?? false,
      hostName: opts.hostName,
      platform: process.platform,
      arch: process.arch,
    },
    log: () => {},
    openUrl: async (url) => {
      openedUrls.push(url);
      return true;
    },
    beforeEdit: async () => {},
    afterEdit: async () => {},
    onConfigUpdated: () => () => {},
    reportActionProgress: (actionId, value) => {
      progress.push({ actionId, progress: value });
    },
    reportQuotaUpdated: (quota) => {
      quotas.push(quota);
    },
    reportStatusUpdated: (status) => {
      statuses.push(status);
    },
    reportModelsUpdated: (result) => {
      models.push(result);
    },
    promptInput: async (req) => (opts.promptInput ? opts.promptInput(req) : null),
    downloadAsset: async (req) => {
      downloadAssets.push(req);
      if (opts.downloadAsset) return opts.downloadAsset(req);
      throw new Error("downloadAsset not stubbed");
    },
    forwardLoopback: async (port) => {
      forwarded.push(port);
      if (opts.forwardLoopback) return opts.forwardLoopback(port);
      return { localPort: port + 100, id: `fwd-${port}` };
    },
    closeLoopback: async (id) => {
      closedForwards.push(id);
    },
    readLocalCredentials: async () =>
      opts.readLocalCredentials ? opts.readLocalCredentials() : null,
    mcpCall: async () => null,
    storeNote: () => {},
    readStoreChain: async () => ({ chain: [] }),
    getSecret: async () => null,
    setSecret: async () => {},
    deleteSecret: async () => {},
  };

  return {
    ctx,
    statuses,
    quotas,
    models,
    openedUrls,
    progress,
    forwarded,
    closedForwards,
    downloadAssets,
  };
}

const FORBIDDEN_COPY = /\bbun\b|内核|\bkernel\b|--ignore-scripts/i;

function assertTrilingualClean(text: LocalizedText | undefined, label: string) {
  expect(text, `${label} missing`).toBeDefined();
  if (typeof text === "object" && text !== null) {
    for (const lang of ["en", "zh", "vi"]) {
      const value = text[lang];
      expect(typeof value === "string" && value.trim().length > 0, `${label}.${lang}`).toBe(true);
      expect(FORBIDDEN_COPY.test(value!), `${label}.${lang} forbidden: ${value}`).toBe(false);
    }
  } else if (typeof text === "string") {
    expect(FORBIDDEN_COPY.test(text), `${label} forbidden: ${text}`).toBe(false);
  }
}

// --- 1. Manifest & README ----------------------------------------------------

describe("package.json manifest", () => {
  test("declares Protocol v2, zero runtime deps, icon.png, and clean trilingual copy", () => {
    const pkg = JSON.parse(
      readFileSync(path.join(PLUGIN_DIR, "package.json"), "utf8"),
    ) as Record<string, unknown>;
    expect(pkg.name).toBe("@baocode/kernel-antigravity");
    expect(pkg.version).toBe("0.1.8");
    expect(pkg.type).toBe("module");
    expect(pkg.license).toBe("GPL-3.0-only");
    expect(pkg.main).toBe("./src/index.ts");
    expect(pkg.exports).toEqual({ ".": "./src/index.ts" });
    expect(pkg.files).toEqual(["src", "icon.png", "README.md"]);
    expect(pkg.dependencies).toBeUndefined();
    expect(pkg.peerDependencies).toEqual({
      "@baocode/kernel-sdk": "^0.1.0",
      "@baocode/kernel-acp": "^0.1.0",
    });

    const baocode = pkg.baocode as Record<string, unknown>;
    expect(baocode.type).toBe("kernel");
    expect(baocode.apiVersion).toBe(2);
    expect(baocode.id).toBe("antigravity");
    expect(baocode.legacyKernelIds).toEqual(["antigravity-acp"]);
    expect(baocode.protocolMode).toBe("claude-stream");
    expect(baocode.supportsRemote).toBe(true);
    expect(baocode.label).toBe("Antigravity");
    expect(baocode.icon).toEqual({ image: "./icon.png" });
    expect(existsSync(path.join(PLUGIN_DIR, "icon.png"))).toBe(true);
    expect(baocode.entry).toBe("./src/index.ts");
    expect(baocode.platforms).toEqual(["macos", "windows", "linux"]);
    expect(baocode.capabilities).toEqual([
      "model",
      "mode",
      "permission",
      "effort",
      "commands",
      "context",
      "usage",
      "backgroundTasks",
      "queue",
      "watchEdits",
      "images",
      "mcp",
      "startPlans",
      "swarm",
      "subagents",
      "quota",
      "accounts",
      "auxiliary",
      "remote",
      "auth",
      "actions",
      "statusPanel",
      "claudeStream",
    ]);

    assertTrilingualClean(baocode.description as LocalizedText, "description");
    const schema = baocode.configSchema as Record<string, Record<string, unknown>>;
    expect(schema.binaryPath?.type).toBe("string");
    expect(schema.binaryPath?.pathKind).toBe("file");
    assertTrilingualClean(schema.binaryPath?.title as LocalizedText, "binaryPath.title");
    assertTrilingualClean(
      schema.binaryPath?.description as LocalizedText,
      "binaryPath.description",
    );
    expect(schema.preferSystemCli?.type).toBe("boolean");
    expect(schema.preferSystemCli?.default).toBe(false);
    assertTrilingualClean(
      schema.preferSystemCli?.title as LocalizedText,
      "preferSystemCli.title",
    );
    assertTrilingualClean(
      schema.preferSystemCli?.description as LocalizedText,
      "preferSystemCli.description",
    );
    expect(schema.autoWarm?.type).toBe("boolean");
    expect(schema.autoWarm?.default).toBe(true);
    assertTrilingualClean(schema.autoWarm?.title as LocalizedText, "autoWarm.title");
    assertTrilingualClean(
      schema.autoWarm?.description as LocalizedText,
      "autoWarm.description",
    );
  });
});

// --- 2. Release updater & ManagedAgy -----------------------------------------

describe("release & ManagedAgy", () => {
  test("preserves exact Google feed/prefix constants and target mapping", () => {
    expect(DEFAULT_RELEASE_FEED).toBe(
      "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests",
    );
    expect(DEFAULT_DOWNLOADS_PREFIX).toBe(
      "https://storage.googleapis.com/antigravity-public/antigravity-cli/",
    );
    expect(targetOf("linux", "x64")).toBe("linux_amd64");
    expect(targetOf("linux", "arm64")).toBe("linux_arm64");
    expect(targetOf("darwin", "arm64")).toBe("darwin_arm64");
    expect(targetOf("macos", "x64")).toBe("darwin_amd64");
    expect(targetOf("win32", "x64")).toBe("windows_amd64");
    expect(targetOf("win", "arm64")).toBe("windows_arm64");
  });

  test("enforces manifest validation and download prefix allowlist", () => {
    const goodSha = sha512("payload").toUpperCase();
    const prefix = DEFAULT_DOWNLOADS_PREFIX;
    const valid = parseReleaseManifest(
      JSON.stringify({
        version: "1.5.40",
        url: `${prefix}1.5.40/antigravity.tar.gz`,
        sha512: goodSha,
      }),
      "darwin_arm64",
      [prefix],
    );
    expect(valid.sha512).toBe(goodSha.toLowerCase());
    expect(valid.version).toBe("1.5.40");

    expect(isAllowedDownloadUrl(`${prefix}../evil`, [prefix])).toBe(false);
    expect(
      isAllowedDownloadUrl("https://evil.example.com/antigravity", [prefix]),
    ).toBe(false);
    expect(() =>
      parseReleaseManifest(
        JSON.stringify({
          version: "../1.0.0",
          url: `${prefix}a`,
          sha512: goodSha,
        }),
        "darwin_arm64",
        [prefix],
      ),
    ).toThrow(AgyUnavailable);
    expect(() =>
      parseReleaseManifest(
        JSON.stringify({
          version: "1.0.0",
          url: `${prefix}a`,
          sha512: "deadbeef",
        }),
        "darwin_arm64",
        [prefix],
      ),
    ).toThrow(AgyUnavailable);
  });

  test("downloads with streaming SHA-512, rejects mismatch & off-allowlist redirect", async () => {
    const dir = makeTempDir();
    const payload = Buffer.from("hello-antigravity-binary-contents");
    const goodSha = sha512(payload);
    const server = http.createServer((req, res) => {
      if (req.url === "/manifests/linux_amd64.json") {
        res.writeHead(200, { "content-type": "application/json" });
        res.end(
          JSON.stringify({
            version: "1.6.0",
            url: `${baseUrl}/dl/agy-1.6.0`,
            sha512: goodSha,
          }),
        );
      } else if (req.url === "/dl/agy-1.6.0") {
        res.writeHead(200, { "content-length": String(payload.length) });
        res.end(payload);
      } else if (req.url === "/dl/redirect-bad") {
        res.writeHead(302, { location: "https://evil.example.com/bin" });
        res.end();
      } else {
        res.writeHead(404);
        res.end();
      }
    });
    await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
    const addr = server.address() as { port: number };
    const baseUrl = `http://127.0.0.1:${addr.port}`;

    try {
      const release = new AgyRelease({
        feed: `${baseUrl}/manifests`,
        downloadsPrefix: `${baseUrl}/dl/`,
      });
      const build = await release.latest("linux_amd64");
      expect(build.version).toBe("1.6.0");

      const dest = path.join(dir, "part");
      let lastReceived = 0;
      await release.download(build, dest, {
        onProgress: (r) => {
          lastReceived = r;
        },
      });
      expect(lastReceived).toBe(payload.length);
      expect(await verifySha512(dest, goodSha)).toBe(true);

      const badDest = path.join(dir, "bad");
      await expect(
        release.download(
          { ...build, sha512: "0".repeat(128) },
          badDest,
        ),
      ).rejects.toThrow("checksum");
      expect(existsSync(badDest)).toBe(false);

      const redirDest = path.join(dir, "redir");
      await expect(
        release.download(
          { ...build, url: `${baseUrl}/dl/redirect-bad` },
          redirDest,
        ),
      ).rejects.toThrow(AgyUnavailable);
      expect(existsSync(redirDest)).toBe(false);
    } finally {
      server.close();
    }
  });

  test("installs tar.gz atomically, prunes previous, rejects path traversal, and adopts legacy root", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "antigravity");
    const managed = new ManagedAgy(root);

    // Raw binary v1.0.0
    const raw1 = path.join(dir, "raw1");
    writeFileSync(raw1, "#!/bin/sh\necho v1\n");
    const exe1 = await managed.installArchive(
      {
        version: "1.0.0",
        target: "darwin_arm64",
        url: "https://example.com/antigravity",
        sha512: sha512("x"),
      },
      raw1,
    );
    expect(existsSync(exe1)).toBe(true);
    expect(await managed.version()).toBe("1.0.0");
    expect((statSync(exe1).mode & 0o111) !== 0).toBe(true);

    // .tar.gz v1.1.0 prunes v1.0.0
    const stageSrc = path.join(dir, "src");
    mkdirSync(stageSrc);
    writeFileSync(path.join(stageSrc, "antigravity"), "#!/bin/sh\necho v2\n");
    const tgz = path.join(dir, "agy.tar.gz");
    Bun.spawnSync(["tar", "-czf", tgz, "-C", stageSrc, "antigravity"]);
    const exe2 = await managed.installArchive(
      {
        version: "1.1.0",
        target: "darwin_arm64",
        url: "https://example.com/antigravity.tar.gz",
        sha512: sha512("y"),
      },
      tgz,
      { prunePrevious: true },
    );
    expect(await managed.version()).toBe("1.1.0");
    expect(readFileSync(exe2, "utf8")).toContain("echo v2");
    expect(existsSync(path.join(managed.binDir, "1.0.0"))).toBe(false);

    // Traversal tar.gz (via python3 tarfile for portability)
    const evilTgz = path.join(dir, "evil.tar.gz");
    const evilSymTgz = path.join(dir, "evil-sym.tar.gz");
    const zipPath = path.join(dir, "agy.zip");
    const py = Bun.spawnSync([
      "python3",
      "-c",
      `import tarfile, zipfile, io
with tarfile.open(${JSON.stringify(evilTgz)}, "w:gz") as tf:
    info = tarfile.TarInfo("../escape")
    data = b"pwn"
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
with tarfile.open(${JSON.stringify(evilSymTgz)}, "w:gz") as tf:
    info = tarfile.TarInfo("antigravity")
    info.type = tarfile.SYMTYPE
    info.linkname = "/etc/passwd"
    tf.addfile(info)
with zipfile.ZipFile(${JSON.stringify(zipPath)}, "w") as zf:
    zf.writestr("antigravity", "#!/bin/sh\\necho v-zip\\n")`,
    ]);
    if (py.exitCode === 0) {
      await expect(
        managed.installArchive(
          {
            version: "1.2.0",
            target: "darwin_arm64",
            url: "https://example.com/evil.tar.gz",
            sha512: sha512("z"),
          },
          evilTgz,
        ),
      ).rejects.toThrow("unsafe path");
      await expect(
        managed.installArchive(
          {
            version: "1.2.1",
            target: "darwin_arm64",
            url: "https://example.com/evil-sym.tar.gz",
            sha512: sha512("z2"),
          },
          evilSymTgz,
        ),
      ).rejects.toThrow("unsafe symlink");
      expect(await managed.version()).toBe("1.1.0");

      const exeZip = await managed.installArchive(
        {
          version: "1.3.0",
          target: "darwin_arm64",
          url: "https://example.com/agy.zip",
          sha512: sha512("zip"),
        },
        zipPath,
        { prunePrevious: false },
      );
      expect(await managed.version()).toBe("1.3.0");
      expect(readFileSync(exeZip, "utf8")).toContain("echo v-zip");
      expect(existsSync(path.join(managed.binDir, "1.1.0"))).toBe(true);
    }

    // deleteSession respects length and safety guards
    const brainSession = path.join(managed.brainDir, "abcd1234-session");
    mkdirSync(brainSession, { recursive: true });
    writeFileSync(path.join(brainSession, "note.md"), "hi");
    const otherSession = path.join(managed.brainDir, "ffff9999-keep");
    mkdirSync(otherSession, { recursive: true });
    await managed.deleteSession("short");
    await managed.deleteSession("../abcd1234");
    await managed.deleteSession("abcd1234-session");
    expect(existsSync(brainSession)).toBe(false);
    expect(existsSync(otherSession)).toBe(true);

    // adoptLegacyAgyRoot copies missing entries without overwriting existing ones
    const legacy = path.join(dir, "legacy");
    const target = path.join(dir, "target");
    mkdirSync(path.join(legacy, "bin"), { recursive: true });
    mkdirSync(path.join(legacy, "home"), { recursive: true });
    writeFileSync(path.join(legacy, "bin", "current"), "1.0.0");
    writeFileSync(path.join(legacy, "home", "state.json"), "legacy");
    writeFileSync(path.join(legacy, "account_cache.json"), '{"old":true}');
    mkdirSync(path.join(target, "home"), { recursive: true });
    writeFileSync(path.join(target, "home", "state.json"), "existing");
    adoptLegacyAgyRoot({ legacyRoot: legacy, targetRoot: target });
    expect(readFileSync(path.join(target, "bin", "current"), "utf8")).toBe("1.0.0");
    expect(readFileSync(path.join(target, "home", "state.json"), "utf8")).toBe("existing");
    expect(readFileSync(path.join(target, "account_cache.json"), "utf8")).toBe('{"old":true}');
  });

  test("resumes interrupted and truncated downloads via HTTP Range, keeps .part on failure, and distinguishes download vs manifest errors", async () => {
    const dir = makeTempDir();
    const payload = Buffer.alloc(96 * 1024);
    for (let i = 0; i < payload.length; i++) payload[i] = (i * 31 + 7) & 0xff;
    const goodSha = sha512(payload);
    const build = {
      version: "1.6.3",
      target: "windows_amd64",
      url: "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.3/agy.zip",
      sha512: goodSha,
    };

    const makeRangeStream = (
      slice: Uint8Array,
      opts?: { failAfter?: number; stall?: boolean; prematureEof?: boolean },
    ) => {
      let emitted = false;
      return new ReadableStream<Uint8Array>({
        pull(controller) {
          if (opts?.stall) {
            if (!emitted) {
              emitted = true;
              controller.enqueue(slice.subarray(0, Math.min(1024, slice.length)));
            }
            return;
          }
          if (opts?.failAfter !== undefined) {
            if (!emitted) {
              emitted = true;
              controller.enqueue(slice.subarray(0, opts.failAfter));
              return;
            }
            controller.error(new Error("The socket connection was closed unexpectedly"));
            return;
          }
          controller.enqueue(slice);
          controller.close();
        },
      });
    };

    // 1. Mid-stream socket drop + premature EOF -> Range resume succeeds with If-Range
    const seenHeaders: Array<{ range: string | null; ifRange: string | null }> = [];
    let call = 0;
    const resumeRelease = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      downloadMaxRetries: 3,
      fetchFn: async (_input, init) => {
        call++;
        const hdrs = new Headers(init?.headers);
        const range = hdrs.get("range");
        const ifRange = hdrs.get("if-range");
        seenHeaders.push({ range, ifRange });
        if (call === 1) {
          // Drop after 32 KiB
          return new Response(
            makeRangeStream(payload, { failAfter: 32 * 1024 }),
            {
              status: 200,
              headers: {
                "content-length": String(payload.length),
                etag: '"v163"',
              },
            },
          );
        }
        const m = /^bytes=(\d+)-$/.exec(range ?? "");
        const start = m ? Number(m[1]) : 0;
        if (call === 2) {
          // Premature EOF after another 32 KiB
          const end = payload.length - 1;
          const remaining = payload.length - start;
          return new Response(
            makeRangeStream(payload.subarray(start, start + 32 * 1024), {
              prematureEof: true,
            }),
            {
              status: 206,
              headers: {
                "content-length": String(remaining),
                "content-range": `bytes ${start}-${end}/${payload.length}`,
                etag: '"v163"',
              },
            },
          );
        }
        const rest = payload.subarray(start);
        return new Response(makeRangeStream(rest), {
          status: 206,
          headers: {
            "content-length": String(rest.length),
            "content-range": `bytes ${start}-${payload.length - 1}/${payload.length}`,
            etag: '"v163"',
          },
        });
      },
    });

    const dest1 = path.join(dir, "resumed.zip");
    const progressPoints: number[] = [];
    await resumeRelease.download(build, dest1, {
      onProgress: (r) => progressPoints.push(r),
    });
    expect(await verifySha512(dest1, goodSha)).toBe(true);
    expect(seenHeaders[0]).toEqual({ range: null, ifRange: null });
    expect(seenHeaders[1]).toEqual({ range: `bytes=${32 * 1024}-`, ifRange: '"v163"' });
    expect(seenHeaders[2]).toEqual({ range: `bytes=${64 * 1024}-`, ifRange: '"v163"' });
    expect(progressPoints[progressPoints.length - 1]).toBe(payload.length);

    // 2. Exhausted retries keep .part on disk and report a download error (not release feed);
    //    subsequent download() call resumes from preserved .part and completes.
    let phase2Calls = 0;
    const flakyRelease = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      downloadMaxRetries: 2,
      fetchFn: async (_input, init) => {
        phase2Calls++;
        const range = new Headers(init?.headers).get("range");
        if (phase2Calls === 1) {
          return new Response(
            makeRangeStream(payload, { failAfter: 40 * 1024 }),
            {
              status: 200,
              headers: { "content-length": String(payload.length) },
            },
          );
        }
        if (phase2Calls <= 4) {
          throw new Error("The socket connection was closed unexpectedly");
        }
        const m = /^bytes=(\d+)-$/.exec(range ?? "");
        const start = m ? Number(m[1]) : 0;
        const rest = payload.subarray(start);
        return new Response(makeRangeStream(rest), {
          status: 206,
          headers: {
            "content-length": String(rest.length),
            "content-range": `bytes ${start}-${payload.length - 1}/${payload.length}`,
          },
        });
      },
    });
    const dest2 = path.join(dir, "keep-part.zip");
    let caught: unknown = null;
    try {
      await flakyRelease.download(build, dest2);
    } catch (err) {
      caught = err;
    }
    expect(caught).toBeInstanceOf(AgyUnavailable);
    expect((caught as AgyUnavailable).message).toContain("download");
    expect((caught as AgyUnavailable).message.toLowerCase()).not.toContain("release feed");
    expect((caught as AgyUnavailable).detail).toContain("socket connection was closed");
    expect(existsSync(dest2)).toBe(true);
    expect(statSync(dest2).size).toBe(40 * 1024);

    // Second invocation resumes seamlessly from the preserved 40 KiB .part file.
    await flakyRelease.download(build, dest2);
    expect(await verifySha512(dest2, goodSha)).toBe(true);

    // 3. 416 Range Not Satisfiable: valid complete .part succeeds without redownload;
    //    corrupted/oversized .part resets and redownloads cleanly.
    const dest416Ok = path.join(dir, "done-416.zip");
    writeFileSync(dest416Ok, payload);
    const rel416Ok = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      fetchFn: async () => new Response(null, { status: 416 }),
    });
    await rel416Ok.download(build, dest416Ok);
    expect(await verifySha512(dest416Ok, goodSha)).toBe(true);

    const dest416Bad = path.join(dir, "bad-416.zip");
    writeFileSync(dest416Bad, Buffer.alloc(payload.length + 10, 0xaa));
    let calls416Bad = 0;
    const rel416Bad = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      fetchFn: async (_input, init) => {
        calls416Bad++;
        if (new Headers(init?.headers).get("range")) {
          return new Response(null, { status: 416 });
        }
        return new Response(payload, {
          status: 200,
          headers: { "content-length": String(payload.length) },
        });
      },
    });
    await rel416Bad.download(build, dest416Bad);
    expect(calls416Bad).toBe(2);
    expect(await verifySha512(dest416Bad, goodSha)).toBe(true);

    // 4. Server ignoring Range with 200 OK overwrites cleanly (no duplicate bytes).
    const dest200 = path.join(dir, "ignore-range.zip");
    writeFileSync(dest200, payload.subarray(0, 1024));
    const rel200 = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      fetchFn: async () =>
        new Response(payload, {
          status: 200,
          headers: { "content-length": String(payload.length) },
        }),
    });
    await rel200.download(build, dest200);
    expect(statSync(dest200).size).toBe(payload.length);
    expect(await verifySha512(dest200, goodSha)).toBe(true);

    // 5. Corrupted pre-existing .part resets once and redownloads cleanly.
    const destCorruptPart = path.join(dir, "corrupt-part.zip");
    writeFileSync(destCorruptPart, Buffer.alloc(4096, 0x55));
    let corruptCalls = 0;
    const relCorrupt = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      fetchFn: async (_input, init) => {
        corruptCalls++;
        const range = new Headers(init?.headers).get("range");
        if (range) {
          const start = Number(/^bytes=(\d+)-$/.exec(range)![1]);
          const rest = payload.subarray(start);
          return new Response(rest, {
            status: 206,
            headers: {
              "content-length": String(rest.length),
              "content-range": `bytes ${start}-${payload.length - 1}/${payload.length}`,
            },
          });
        }
        return new Response(payload, {
          status: 200,
          headers: { "content-length": String(payload.length) },
        });
      },
    });
    await relCorrupt.download(build, destCorruptPart);
    expect(corruptCalls).toBe(2);
    expect(await verifySha512(destCorruptPart, goodSha)).toBe(true);

    // 6. Stream idle timeout triggers retry and resumes; user abort cleans up .part.
    let stallCalls = 0;
    const relStall = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      downloadIdleTimeoutMs: 40,
      downloadMaxRetries: 1,
      fetchFn: async (_input, init) => {
        stallCalls++;
        const range = new Headers(init?.headers).get("range");
        if (stallCalls === 1) {
          return new Response(makeRangeStream(payload, { stall: true }), {
            status: 200,
            headers: { "content-length": String(payload.length) },
          });
        }
        const start = range ? Number(/^bytes=(\d+)-$/.exec(range)![1]) : 0;
        const rest = payload.subarray(start);
        return new Response(rest, {
          status: 206,
          headers: {
            "content-length": String(rest.length),
            "content-range": `bytes ${start}-${payload.length - 1}/${payload.length}`,
          },
        });
      },
    });
    const destStall = path.join(dir, "stall.zip");
    await relStall.download(build, destStall);
    expect(stallCalls).toBe(2);
    expect(await verifySha512(destStall, goodSha)).toBe(true);

    // 7. Manifest fetch failure still reports release feed error, distinct from download.
    const relManifestErr = new AgyRelease({
      fetchFn: async () => {
        throw new Error("ECONNREFUSED");
      },
    });
    await expect(relManifestErr.latest("windows_amd64")).rejects.toThrow(
      "release feed could not be reached",
    );

    // 8. Cancellation deletes .part file.
    const destCancel = path.join(dir, "cancel.zip");
    writeFileSync(destCancel, payload.subarray(0, 1024));
    const ac = new AbortController();
    ac.abort();
    await expect(
      rel200.download(build, destCancel, { signal: ac.signal }),
    ).rejects.toThrow("cancelled");
  });

  test("ManagedAgy.pruneStaleParts cleans old version partials and locateSystem detects Windows Local\\agy\\bin", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "antigravity");
    const managed = new ManagedAgy(root);
    mkdirSync(managed.binDir, { recursive: true });
    const oldPart = path.join(managed.binDir, ".part-1.6.1-windows_amd64.zip");
    const curPart = path.join(managed.binDir, ".part-1.6.3-windows_amd64.zip");
    const keepOther = path.join(managed.binDir, "current");
    writeFileSync(oldPart, "old");
    writeFileSync(curPart, "cur");
    writeFileSync(keepOther, "1.6.2");

    await managed.pruneStaleParts(curPart);
    expect(existsSync(oldPart)).toBe(false);
    expect(existsSync(curPart)).toBe(true);
    expect(existsSync(keepOther)).toBe(true);

    // Windows default candidate discovery includes %LOCALAPPDATA%\agy\bin\agy.exe
    const localAppData = path.join(dir, "LocalAppData");
    const agyExe = path.join(localAppData, "agy", "bin", "agy.exe");
    mkdirSync(path.dirname(agyExe), { recursive: true });
    writeFileSync(agyExe, "fake-exe");
    const winManaged = new ManagedAgy(path.join(dir, "win-agy"), {
      platform: "win32",
    });
    const found = winManaged.locateSystem({
      USERPROFILE: dir,
      LOCALAPPDATA: localAppData,
      PATH: "",
    });
    expect(found).toBe(agyExe);
  });

  test("ManagedAgy.pruneOldVersions sweeps all stale version dirs and .part files while preserving current and active versions", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "antigravity");
    const managed = new ManagedAgy(root);

    // Install v1.6.0, v1.6.1, v1.6.2, v1.6.3 with prunePrevious=false so history accumulates.
    for (const ver of ["1.6.0", "1.6.1", "1.6.2", "1.6.3"]) {
      const raw = path.join(dir, `raw-${ver}`);
      writeFileSync(raw, `#!/bin/sh\necho ${ver}\n`);
      await managed.installArchive(
        {
          version: ver,
          target: "darwin_arm64",
          url: `https://example.com/antigravity-${ver}`,
          sha512: sha512(ver),
        },
        raw,
        { prunePrevious: false },
      );
    }
    const stalePart = path.join(managed.binDir, ".part-1.6.1-darwin_arm64.tar.gz");
    const staleStage = path.join(managed.binDir, ".stage-1.6.1-999-123");
    const keepPart = path.join(managed.binDir, ".part-1.6.4-darwin_arm64.tar.gz");
    const customDir = path.join(managed.binDir, "custom-notes");
    writeFileSync(stalePart, "stale");
    mkdirSync(staleStage);
    writeFileSync(keepPart, "resuming");
    mkdirSync(customDir);

    const removed = await managed.pruneOldVersions({
      keepVersions: ["1.6.2"],
      keepPartPath: keepPart,
    });
    expect(removed).toContain("1.6.0");
    expect(removed).toContain("1.6.1");
    expect(removed).toContain(".part-1.6.1-darwin_arm64.tar.gz");
    expect(removed).toContain(".stage-1.6.1-999-123");
    expect(existsSync(path.join(managed.binDir, "1.6.0"))).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.6.1"))).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.6.2"))).toBe(true);
    expect(existsSync(path.join(managed.binDir, "1.6.3"))).toBe(true);
    expect(existsSync(stalePart)).toBe(false);
    expect(existsSync(staleStage)).toBe(false);
    expect(existsSync(keepPart)).toBe(true);
    expect(existsSync(customDir)).toBe(true);

    // Once v1.6.2 is no longer active, sweeping removes both v1.6.2 and leftover .part files.
    await managed.pruneOldVersions();
    expect(existsSync(path.join(managed.binDir, "1.6.2"))).toBe(false);
    expect(existsSync(keepPart)).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.6.3"))).toBe(true);
    expect(existsSync(customDir)).toBe(true);

    // Safety guard: never delete version dirs when `current` is absent and no keepVersions are given.
    rmSync(managed.currentFile, { force: true });
    await managed.pruneOldVersions();
    expect(existsSync(path.join(managed.binDir, "1.6.3"))).toBe(true);
  });

  test("AgyRuntimeManager.install cleans historical versions and .part while keeping a live version until exit", async () => {
    const dir = makeTempDir();
    const root = path.join(dir, "antigravity");
    const cwd = path.join(dir, "work");
    mkdirSync(cwd, { recursive: true });
    const managed = new ManagedAgy(root);

    // Seed v1.0.0 (historical), v1.1.0 (active & live), and a stale .part file.
    const bin100 = path.join(dir, "raw-1.0.0");
    writeFileSync(bin100, "#!/bin/sh\nexit 0\n");
    await managed.installArchive(
      {
        version: "1.0.0",
        target: "darwin_arm64",
        url: "https://example.com/1.0.0",
        sha512: sha512("1.0.0"),
      },
      bin100,
      { prunePrevious: false },
    );
    const bin110 = path.join(dir, "raw-1.1.0");
    writeFileSync(bin110, "#!/bin/sh\nexec sleep 30\n");
    await managed.installArchive(
      {
        version: "1.1.0",
        target: "darwin_arm64",
        url: "https://example.com/1.1.0",
        sha512: sha512("1.1.0"),
      },
      bin110,
      { prunePrevious: false },
    );
    const stalePart = path.join(managed.binDir, ".part-1.0.9-darwin_arm64");
    writeFileSync(stalePart, "partial");

    const v120Bytes = Buffer.from("#!/bin/sh\nexit 0\n");
    const v120Hash = sha512(v120Bytes);
    const release = new AgyRelease({
      feed: "https://feed.test/manifests",
      downloadsPrefix: "https://dl.test/",
      fetchFn: async (input) => {
        const url = String(input);
        if (url.endsWith(".json")) {
          return new Response(
            JSON.stringify({
              version: "1.2.0",
              url: "https://dl.test/antigravity-1.2.0",
              sha512: v120Hash,
            }),
          );
        }
        return new Response(v120Bytes, {
          headers: { "content-length": String(v120Bytes.byteLength) },
        });
      },
    });

    const host = createMockHost({ dataDir: dir, homeDir: dir });
    const rt = new AgyRuntimeManager(host.ctx, {
      root,
      release,
      autoWarm: false,
      forceFileTokenStorage: true,
      probeCredential: async () => null,
      readLocalCliCredential: async () => null,
      environment: () => ({ ...host.ctx.env, BAOCODE_AGY_IGNORE_SYSTEM: "1" }),
    });

    // Launch a live process on v1.1.0 before upgrading to v1.2.0.
    const liveProc = await rt.start(cwd);
    try {
      await rt.install();
      expect(await managed.version()).toBe("1.2.0");
      expect(existsSync(path.join(managed.binDir, "1.0.0"))).toBe(false);
      expect(existsSync(stalePart)).toBe(false);
      // v1.1.0 is still executing, so it stays until the process exits.
      expect(existsSync(path.join(managed.binDir, "1.1.0"))).toBe(true);
      expect(existsSync(path.join(managed.binDir, "1.2.0"))).toBe(true);
    } finally {
      await liveProc.close();
      await liveProc.exited;
    }

    // onExit triggers background cleanup of v1.1.0.
    const deadline = Date.now() + 2_000;
    while (existsSync(path.join(managed.binDir, "1.1.0")) && Date.now() < deadline) {
      await Bun.sleep(20);
    }
    expect(existsSync(path.join(managed.binDir, "1.1.0"))).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.2.0"))).toBe(true);

    // Upgrading while a warmed spare runs on v1.2.0 waits for the spare to exit and prunes v1.2.0.
    const v120Runnable = managed.executableOf("1.2.0");
    writeFileSync(
      v120Runnable,
      '#!/bin/sh\nread _l1\nprintf \'{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}\\n\'\nread _l2\nprintf \'{"jsonrpc":"2.0","id":2,"result":{"sessions":[]}}\\n\'\nexec sleep 30\n',
    );
    chmodSync(v120Runnable, 0o755);
    const v130Bytes = Buffer.from("#!/bin/sh\nexit 0\n");
    const v130Hash = sha512(v130Bytes);
    const release130 = new AgyRelease({
      feed: "https://feed.test/manifests",
      downloadsPrefix: "https://dl.test/",
      fetchFn: async (input) => {
        const url = String(input);
        if (url.endsWith(".json")) {
          return new Response(
            JSON.stringify({
              version: "1.3.0",
              url: "https://dl.test/antigravity-1.3.0",
              sha512: v130Hash,
            }),
          );
        }
        return new Response(v130Bytes, {
          headers: { "content-length": String(v130Bytes.byteLength) },
        });
      },
    });
    const rtSpare = new AgyRuntimeManager(host.ctx, {
      root,
      release: release130,
      autoWarm: false,
      forceFileTokenStorage: true,
      probeCredential: async () => null,
      readLocalCliCredential: async () => null,
      environment: () => ({ ...host.ctx.env, BAOCODE_AGY_IGNORE_SYSTEM: "1" }),
    });
    await rtSpare.warmAndWait();
    expect(rtSpare.hasSpare).toBe(true);
    await rtSpare.install();
    expect(await managed.version()).toBe("1.3.0");
    expect(rtSpare.hasSpare).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.2.0"))).toBe(false);
    expect(existsSync(path.join(managed.binDir, "1.3.0"))).toBe(true);
  });
});

// --- 3. Credentials ----------------------------------------------------------

describe("credentials", () => {
  test("maskEmail, extractJwtEmail, parseAgyCredentialJson, parseMacOsKeychainMdat", () => {
    expect(maskEmail("bob@gmail.com")).toBe("b***@gmail.com");
    expect(maskEmail("abcd@gmail.com")).toBe("a***d@gmail.com");
    expect(maskEmail("alice.smith@gmail.com")).toBe("al***th@gmail.com");
    expect(maskEmail("not-an-email")).toBe("not-an-email");

    const jwt = makeFakeJwt({ email: "cockpit@example.com" });
    expect(extractJwtEmail(jwt)).toBe("cockpit@example.com");
    expect(extractJwtEmail("not.a.jwt")).toBeNull();
    expect(extractJwtEmail(null)).toBeNull();

    const a1 = parseAgyCredentialJson(
      Buffer.from(
        JSON.stringify({
          id_token_email: "alice@example.com",
          token: { access_token: "tok1", refresh_token: "refA" },
        }),
      ),
    );
    const a2 = parseAgyCredentialJson(
      Buffer.from(
        JSON.stringify({
          id_token_email: "alice@example.com",
          token: { access_token: "tok2-refreshed", refresh_token: "refA" },
        }),
      ),
    );
    const b = parseAgyCredentialJson(
      Buffer.from(
        JSON.stringify({
          id_token: jwt,
          token: { refresh_token: "refB" },
        }),
      ),
    );
    expect(a1.email).toBe("alice@example.com");
    expect(a1.fingerprint).toBe(a2.fingerprint);
    expect(b.email).toBe("cockpit@example.com");
    expect(b.fingerprint).not.toBe(a1.fingerprint);

    const mdatOut = `keychain: "/tmp/login.keychain"\n    "mdat"<timedate>=0x32303236  "20260401120000Z\\000"\n`;
    expect(parseMacOsKeychainMdat(mdatOut)).toBe("20260401120000Z");
    expect(parseMacOsKeychainMdat("no match")).toBeNull();
  });

  test("syncUserFileTokens seeds, detects switch, falls back to jetski, respects .signed-out", () => {
    const dir = makeTempDir();
    const home = path.join(dir, "home");
    const root = path.join(dir, "agy");
    const geminiDir = path.join(root, "home");
    const env = { HOME: home, AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1" };

    expect(usesFileTokenStorage(env, false)).toBe(true);
    expect(usesFileTokenStorage(env, true)).toBe(true);
    expect(usesFileTokenStorage({ USERPROFILE: home, SSH_CONNECTION: "1" }, true)).toBe(false);
    expect(usesFileTokenStorage({ HOME: home, SSH_CONNECTION: "1" }, false)).toBe(true);

    // Fallback to jetski-standalone-oauth-token when primary is missing
    const jetskiPath = path.join(home, ".gemini", COMPANION_TOKEN_RELATIVE);
    mkdirSync(path.dirname(jetskiPath), { recursive: true });
    writeFileSync(
      jetskiPath,
      JSON.stringify({
        id_token_email: "alice@example.com",
        token: { refresh_token: "r1" },
      }),
    );
    const t0 = new Date(Date.now() - 10_000);
    utimesSync(jetskiPath, t0, t0);

    const seeded = syncUserFileTokens({ environment: env, geminiDir, root, isWindows: false });
    expect(seeded.changed).toBe(true);
    expect(seeded.switched).toBe(false);
    expect(seeded.account).toBe("alice@example.com");

    const targetToken = path.join(geminiDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    expect(statSync(targetToken).mode & 0o777).toBe(0o600);
    expect(
      syncUserFileTokens({ environment: env, geminiDir, root, isWindows: false }).changed,
    ).toBe(false);

    // Mark signed out: same account must not re-import
    markSignedOut({ environment: env, root, geminiDir, isWindows: false });
    rmSync(targetToken);
    expect(existsSync(path.join(root, SIGNED_OUT_MARKER_NAME))).toBe(true);
    const t1 = new Date(Date.now() + 2_000);
    utimesSync(jetskiPath, t1, t1);
    expect(
      syncUserFileTokens({ environment: env, geminiDir, root, isWindows: false }).changed,
    ).toBe(false);

    // Newer different account clears marker and imports
    const primarySrc = path.join(home, ".gemini", ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(primarySrc), { recursive: true });
    writeFileSync(
      primarySrc,
      JSON.stringify({
        id_token_email: "bob@example.com",
        token: { refresh_token: "r2" },
      }),
    );
    const t2 = new Date(Date.now() + 5_000);
    utimesSync(primarySrc, t2, t2);
    const switched = syncUserFileTokens({ environment: env, geminiDir, root, isWindows: false });
    expect(switched.changed).toBe(true);
    expect(switched.account).toBe("bob@example.com");
    expect(existsSync(path.join(root, SIGNED_OUT_MARKER_NAME))).toBe(false);
    clearSignedOut(root);
  });

  test("buildProcessEnvironment & exportLocalCredentials/applyRemoteLocalCredentials round-trip", async () => {
    const linuxHeadless = buildProcessEnvironment({ HOME: "/tmp/h" }, {}, { isLinux: true });
    expect(linuxHeadless.AGY_CLI_DISABLE_AUTO_UPDATE).toBe("true");
    expect(linuxHeadless.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");

    const linuxGui = buildProcessEnvironment(
      { HOME: "/tmp/h", DISPLAY: ":0" },
      {},
      { isLinux: true },
    );
    expect(linuxGui.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBeUndefined();

    const dir = makeTempDir();
    const srcHome = path.join(dir, "src");
    const srcGemini = path.join(srcHome, "gemini");
    const srcToken = path.join(srcGemini, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(srcToken), { recursive: true });
    writeFileSync(
      srcToken,
      JSON.stringify({
        id_token_email: "sync@example.com",
        token: { refresh_token: "r-sync" },
      }),
    );
    const exported = await exportLocalCredentials({
      environment: { HOME: srcHome },
      geminiDir: srcGemini,
      platform: "linux",
    });
    expect(exported).not.toBeNull();
    expect(exported!.account).toBe("sync@example.com");

    const dstRoot = path.join(dir, "dst");
    const dstGemini = path.join(dstRoot, "home");
    const applied = applyRemoteLocalCredentials({
      payload: exported,
      geminiDir: dstGemini,
      root: dstRoot,
      isWindows: false,
    });
    expect(applied.changed).toBe(true);
    expect(applied.account).toBe("sync@example.com");
  });
});

// --- 4. CLI (models, quota, OAuth, shim) -------------------------------------

describe("cli", () => {
  test("parseAgyModels, parseAgyAccountFromLog, and account_cache.json round-trip", async () => {
    const out = [
      "gemini-3-flash-high\tGemini 3 Flash (High)",
      "gemini-3-flash-low\tGemini 3 Flash (Low)",
      "gemini-4-neon-xhigh\tGemini Neon (XHigh)",
      "gemini-4-neon-high\tGemini Neon (High)",
      "gemini-4-neon-medium\tGemini Neon (Medium)",
      "gemini-4-neon-low\tGemini Neon (Low)",
      "gemini-pro-orchestrator-neon\tOrchestrator (Neon)",
      "gemini-pro-orchestrator\tOrchestrator (Carbon)",
      "claude-sonnet-4\tClaude Sonnet 4",
      "solo-high\tSolo High",
      "lone-xhigh\tLone XHigh",
    ].join("\n");
    const models = parseAgyModels(out);
    expect(models).toEqual([
      { id: "gemini-3-flash", label: "Gemini 3 Flash", efforts: ["low", "high"] },
      {
        id: "gemini-4-neon",
        label: "Gemini Neon",
        efforts: ["low", "medium", "high", "xhigh"],
      },
      {
        id: "gemini-pro-orchestrator-neon",
        label: "Orchestrator (Neon)",
        efforts: [],
      },
      {
        id: "gemini-pro-orchestrator",
        label: "Orchestrator (Carbon)",
        efforts: [],
      },
      { id: "claude-sonnet-4", label: "Claude Sonnet 4", efforts: [] },
      { id: "solo-high", label: "Solo High", efforts: [] },
      { id: "lone-xhigh", label: "Lone XHigh", efforts: [] },
    ]);

    expect(
      parseAgyAccountFromLog(
        "info applyAuthResult: email=first@example.com,\napplyAuthResult: email=last@example.com.",
      ),
    ).toBe("last@example.com");
    expect(
      parseAgyAccountFromLog("oauth authenticated successfully as user@example.com!"),
    ).toBe("user@example.com!");
    expect(
      parseAgyAccountFromLog("oauth authenticated successfully as user@example.com."),
    ).toBe("user@example.com");

    const dir = makeTempDir();
    const cache = new AgyAccountCache(dir);
    await cache.write({ models, account: "last@example.com" });
    const raw = JSON.parse(readFileSync(cache.filePath, "utf8")) as Record<string, unknown>;
    expect(raw.version).toBe(1);
    expect(raw.account).toBe("last@example.com");
    expect((raw.models as Array<Record<string, unknown>>)[4]).toEqual({
      id: "claude-sonnet-4",
      label: "Claude Sonnet 4",
    });
    expect(cache.readSync()).toEqual({ models, account: "last@example.com" });

    // Legacy cache written before xhigh was collapsed should merge on read.
    writeFileSync(
      cache.filePath,
      JSON.stringify({
        version: 1,
        models: [
          {
            id: "gemini-4-neon",
            label: "Gemini Neon",
            efforts: ["low", "medium", "high"],
          },
          { id: "gemini-4-neon-xhigh", label: "Gemini Neon (XHigh)" },
          { id: "gemini-pro-orchestrator-neon", label: "Orchestrator (Neon)" },
        ],
        account: "last@example.com",
      }),
      "utf8",
    );
    expect(cache.readSync()).toEqual({
      models: [
        {
          id: "gemini-4-neon",
          label: "Gemini Neon",
          efforts: ["low", "medium", "high", "xhigh"],
        },
        {
          id: "gemini-pro-orchestrator-neon",
          label: "Orchestrator (Neon)",
          efforts: [],
        },
      ],
      account: "last@example.com",
    });
    await cache.clear();
    expect(cache.readSync()).toBeNull();
  });

  test("withAgyGeminiHome and runAgyModels / runAgyQuota via stub scripts", async () => {
    const dir = makeTempDir();
    const geminiDir = path.join(dir, "gemini");
    const fakeHome = path.join(dir, "user-home");
    mkdirSync(geminiDir, { recursive: true });
    mkdirSync(fakeHome, { recursive: true });

    let capturedHome = "";
    await withAgyGeminiHome({
      environment: { HOME: fakeHome, AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1" },
      geminiDir,
      isWindows: false,
      action: async (env) => {
        capturedHome = env.HOME!;
        expect(env.XDG_CONFIG_HOME).toBe(path.join(fakeHome, ".config"));
        expect(existsSync(path.join(capturedHome, ".gemini"))).toBe(true);
      },
    });
    expect(existsSync(capturedHome)).toBe(false);

    const agyBin = path.join(dir, "fake-agy");
    writeExecutable(
      agyBin,
      `#!/bin/sh
if [ "$AGY_CLI_DISABLE_AUTO_UPDATE" != "true" ]; then
  echo "missing disable flag" >&2
  exit 2
fi
if [ "$1" = "--log-file" ]; then
  LOG="$2"
  echo "applyAuthResult: email=dev@example.com" > "$LOG"
  shift 2
fi
if [ "$1" = "models" ]; then
  printf "gemini-2.5-pro\\tGemini 2.5 Pro\\n"
  exit 0
fi
if [ "$1" = "usage" ] && [ "$2" = "--json" ]; then
  echo "Starting..."
  echo '{"status":"OK","command":{"data":{"groups":[{"name":"Gemini Models","description":"Includes: Gemini 2.5 Pro","buckets":[{"id":"b2","window":"weekly","name":"Weekly","remaining_fraction":0.75,"reset_time":"2026-12-25T00:00:00Z"},{"id":"b1","window":"5h","name":"5h","remaining_fraction":0.25,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}'
  exit 0
fi
exit 1
`,
    );

    const env = { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: fakeHome };
    const listed = await runAgyModels({
      executable: agyBin,
      environment: env,
      geminiDir,
    });
    expect(listed.account).toBe("dev@example.com");
    expect(listed.models).toEqual([
      { id: "gemini-2.5-pro", label: "Gemini 2.5 Pro", efforts: [] },
    ]);

    const quota = await runAgyQuota({
      executable: agyBin,
      environment: env,
      geminiDir,
    });
    expect(quota.groups.length).toBe(1);
    expect(quota.groups[0]!.buckets.map((b) => b.window)).toEqual(["5h", "weekly"]);
    expect(quota.groups[0]!.buckets[0]!.resetTime).toBeNull();
    expect(quota.groups[0]!.buckets[1]!.remainingFraction).toBe(0.75);

    const qCache = new AgyQuotaCache(dir);
    await qCache.write(quota);
    const roundTripped = qCache.readSync();
    expect(roundTripped).not.toBeNull();
    expect(roundTripped!.groups[0]!.buckets[1]!.resetTime?.toISOString()).toBe(
      "2026-12-25T00:00:00.000Z",
    );

    // Quota windows helper
    expect(antigravityPoolName("Claude and GPT models")).toBe("Claude & GPT");
    expect(splitAntigravityId("gemini-3-flash-high")).toEqual(["gemini-3-flash", "high"]);
    const wins = agyQuotaWindowsFor(quota, "gemini-2.5-pro", listed.models);
    expect(wins.map((w) => w.minutes)).toEqual([300, 10080]);
    expect(
      agyQuotaLimitedUntil(
        [{ usedPercent: 100, minutes: 300, resetsAt: new Date("2026-12-20T00:00:00Z"), name: "Gemini" }],
        new Date("2026-12-16T00:00:00Z"),
      )?.toISOString(),
    ).toBe("2026-12-20T00:00:00.000Z");

    // Sign-in error parsing
    expect(() =>
      parseAgyUsageOutput(JSON.stringify({ status: "ERROR", error: "Authentication required" })),
    ).toThrow(AgyUnavailable);

    // runAgyModels and runAgyQuota retry without `--log-file` if unsupported
    const noLogBin = path.join(dir, "fake-agy-nolog");
    writeExecutable(
      noLogBin,
      `#!/bin/sh
if [ "$1" = "--log-file" ]; then
  echo "unknown flag: --log-file" >&2
  exit 2
fi
if [ "$1" = "models" ]; then
  printf "gemini-2.5-flash\\tGemini 2.5 Flash\\n"
  exit 0
fi
if [ "$1" = "usage" ] && [ "$2" = "--json" ]; then
  echo '{"status":"OK","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"b1","window":"5h","name":"5h","remaining_fraction":0.5}]}]}}}'
  exit 0
fi
exit 1
`,
    );
    const fallbackListed = await runAgyModels({
      executable: noLogBin,
      environment: env,
      geminiDir,
    });
    expect(fallbackListed).toEqual({
      models: [{ id: "gemini-2.5-flash", label: "Gemini 2.5 Flash", efforts: [] }],
      account: null,
    });
    const fallbackQuota = await runAgyQuota({
      executable: noLogBin,
      environment: env,
      geminiDir,
    });
    expect(fallbackQuota.groups[0]!.buckets[0]!.remainingFraction).toBe(0.5);
  });

  test("withAgyGeminiHome and probeLocalAgyCredential follow usesFileTokenStorage", async () => {
    const dir = makeTempDir();
    const geminiDir = path.join(dir, "gemini");
    const fakeHome = path.join(dir, "user-home");
    const strayToken = path.join(geminiDir, ...PRIMARY_TOKEN_RELATIVE.split("/"));
    mkdirSync(path.dirname(strayToken), { recursive: true });
    mkdirSync(fakeHome, { recursive: true });
    writeFileSync(
      strayToken,
      JSON.stringify({
        id_token_email: "stale@example.com",
        token: { refresh_token: "stale-ref" },
      }),
    );

    // Stray fallback token file alone must not rewrite HOME.
    let seenHome = "";
    await withAgyGeminiHome({
      environment: { HOME: fakeHome },
      geminiDir,
      isWindows: false,
      action: async (env) => {
        seenHome = env.HOME!;
      },
    });
    expect(seenHome).toBe(fakeHome);

    // POSIX SSH session enables file token storage and rewrites HOME.
    let sshHome = "";
    await withAgyGeminiHome({
      environment: { HOME: fakeHome, SSH_CONNECTION: "1.2.3.4 1234 5.6.7.8 22" },
      geminiDir,
      isWindows: false,
      action: async (env) => {
        sshHome = env.HOME!;
        expect(existsSync(path.join(sshHome, ".gemini"))).toBe(true);
      },
    });
    expect(sshHome).not.toBe(fakeHome);
    expect(existsSync(sshHome)).toBe(false);

    // macOS without file token storage probes Keychain instead of the stray file.
    const macKeychain = await probeLocalAgyCredential({
      environment: { HOME: fakeHome },
      geminiDir,
      platform: "darwin",
      readMacOsKeychain: async () => ({
        fingerprint: "keychain-mdat:20261217103130Z",
        email: null,
      }),
    });
    expect(macKeychain).toEqual({
      fingerprint: "keychain-mdat:20261217103130Z",
      email: null,
    });

    // macOS with explicit file token storage reads the file token.
    const macFile = await probeLocalAgyCredential({
      environment: { HOME: fakeHome, AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1" },
      geminiDir,
      platform: "darwin",
      readMacOsKeychain: async () => {
        throw new Error("should not probe keychain when file storage is active");
      },
    });
    expect(macFile?.email).toBe("stale@example.com");

    // Linux continues to read the file token.
    const linuxFile = await probeLocalAgyCredential({
      environment: { HOME: fakeHome },
      geminiDir,
      platform: "linux",
    });
    expect(linuxFile?.email).toBe("stale@example.com");
  });

  test("runAgyQuota and runAgyModels keep signIn=false on network token refresh errors", async () => {
    const dir = makeTempDir();
    const fakeHome = path.join(dir, "user-home");
    mkdirSync(fakeHome, { recursive: true });
    const env = { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: fakeHome };

    const netFailBin = path.join(dir, "fake-agy-netfail");
    writeExecutable(
      netFailBin,
      `#!/bin/sh
LOG=""
if [ "$1" = "--log-file" ]; then
  LOG="$2"
  shift 2
fi
if [ -n "$LOG" ]; then
  echo 'W1217 18:38:18.910 browser.go:402] token refresh failed due to network error: EOF' > "$LOG"
fi
echo "Error: Please sign in to continue." >&2
exit 1
`,
    );

    const quotaErr = await runAgyQuota({
      executable: netFailBin,
      environment: env,
    }).catch((e: unknown) => e);
    expect(quotaErr).toBeInstanceOf(AgyUnavailable);
    expect((quotaErr as AgyUnavailable).signIn).toBe(false);

    const modelsErr = await runAgyModels({
      executable: netFailBin,
      environment: env,
    }).catch((e: unknown) => e);
    expect(modelsErr).toBeInstanceOf(AgyUnavailable);
    expect((modelsErr as AgyUnavailable).signIn).toBe(false);

    // JSON ERROR envelope from usage --json also stays signIn=false on network error.
    const jsonErrBin = path.join(dir, "fake-agy-json-netfail");
    writeExecutable(
      jsonErrBin,
      `#!/bin/sh
if [ "$1" = "--log-file" ]; then
  echo 'W1217 18:38:18.910 keyring.go:71] keyringAuth: token validation failed due to network error: EOF' > "$2"
  shift 2
fi
echo '{"status":"ERROR","error":"Please sign in"}'
exit 1
`,
    );
    const jsonQuotaErr = await runAgyQuota({
      executable: jsonErrBin,
      environment: env,
    }).catch((e: unknown) => e);
    expect(jsonQuotaErr).toBeInstanceOf(AgyUnavailable);
    expect((jsonQuotaErr as AgyUnavailable).signIn).toBe(false);

    // Genuine unauthenticated response (no network error in log) still sets signIn=true.
    const signedOutBin = path.join(dir, "fake-agy-signedout");
    writeExecutable(
      signedOutBin,
      `#!/bin/sh
if [ "$1" = "--log-file" ]; then
  echo 'I1217 18:38:18.910 auth.go:1] no token found' > "$2"
  shift 2
fi
echo "Error: Please sign in to view account usage." >&2
exit 1
`,
    );
    const signedOutErr = await runAgyQuota({
      executable: signedOutBin,
      environment: env,
    }).catch((e: unknown) => e);
    expect(signedOutErr).toBeInstanceOf(AgyUnavailable);
    expect((signedOutErr as AgyUnavailable).signIn).toBe(true);
  });

  test("parseAgyOAuthUrl, rewriteOAuthRedirectPort, useWebSocket=false shim, and log watcher", async () => {
    const line =
      "Visit \x1b[34mhttps://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=http%3A%2F%2F127.0.0.1%3A51121%2Fcb\x1b[0m.";
    const parsed = parseAgyOAuthUrl(line);
    expect(parsed).toEqual({
      url: "https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=http%3A%2F%2F127.0.0.1%3A51121%2Fcb",
      callbackPort: 51121,
      needsCode: false,
    });
    const rewritten = rewriteOAuthRedirectPort(parsed!.url, 52222);
    expect(new URL(rewritten).searchParams.get("redirect_uri")).toBe(
      "http://127.0.0.1:52222/cb",
    );
    expect(rewriteOAuthRedirectPort(parsed!.url, 51121)).toBe(parsed!.url);

    const oob = parseAgyOAuthUrl(
      "https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=urn:ietf:wg:oauth:2.0:oob",
    );
    expect(oob?.callbackPort).toBeNull();
    expect(oob?.needsCode).toBe(true);
    expect(parseAgyOAuthUrl("https://example.com/docs")).toBeNull();

    expect(
      patchAgyOnboardingUrl(
        "http://127.0.0.1:4321/onboarding?login=true&acpOnboarding=1#step",
      ),
    ).toBe(
      "http://127.0.0.1:4321/onboarding?login=true&acpOnboarding=1&useWebSocket=false#step",
    );
    expect(
      patchAgyOnboardingUrl(
        "http://127.0.0.1:4321/onboarding?acpOnboarding=1&useWebSocket=true",
      ),
    ).toBeNull();
    expect(
      extractAgyOnboardingLogUrl(
        "2026 INFO Opening browser for Google sign-in: http://localhost:9000/onboarding?acpOnboarding=1",
      ),
    ).toBe("http://localhost:9000/onboarding?acpOnboarding=1&useWebSocket=false");

    expect(isAgyWebSocketOnboardingRegression("1.5.31")).toBe(false);
    expect(isAgyWebSocketOnboardingRegression("1.5.32")).toBe(true);
    expect(isAgyWebSocketOnboardingRegression("1.6.0")).toBe(true);
    expect(isAgyWebSocketOnboardingRegression(null)).toBe(true);

    // Execute generated POSIX shim script against a fake launcher
    const dir = makeTempDir();
    const fakeBin = path.join(dir, "bin");
    const logOut = path.join(dir, "opened.txt");
    writeExecutable(
      path.join(fakeBin, "fake-open"),
      `#!/bin/sh\necho "$1" >> ${JSON.stringify(logOut)}\n`,
    );
    const shim = await AgySignInBrowserShim.prepare(
      { PATH: `${fakeBin}:${process.env.PATH ?? "/usr/bin:/bin"}` },
      { parent: dir, launcher: "fake-open" },
    );
    expect(shim).not.toBeNull();
    Bun.spawnSync(
      ["fake-open", "http://127.0.0.1:8080/onboarding?acpOnboarding=1"],
      { env: shim!.environment },
    );
    Bun.spawnSync(["fake-open", "https://accounts.google.com/o/oauth2"], {
      env: shim!.environment,
    });
    const lines = readFileSync(logOut, "utf8").trim().split("\n");
    expect(lines).toEqual([
      "http://127.0.0.1:8080/onboarding?acpOnboarding=1&useWebSocket=false",
      "https://accounts.google.com/o/oauth2",
    ]);
    await shim!.dispose();
    expect(existsSync(shim!.directory)).toBe(false);

    // Log watcher + WebSocket missing probe
    const seen: string[] = [];
    const watcher = await AgyOnboardingLogWatcher.start({
      onUrl: (u) => {
        seen.push(u);
      },
      isWebSocketMissing: async () => true,
      pollIntervalMs: 15,
      openDelayMs: 0,
      parent: dir,
    });
    expect(watcher).not.toBeNull();
    writeFileSync(
      watcher!.logFile,
      "Opening browser for Google sign-in: http://127.0.0.1:7777/onboarding?acpOnboarding=1\n",
    );
    await new Promise((r) => setTimeout(r, 80));
    expect(seen).toEqual([
      "http://127.0.0.1:7777/onboarding?acpOnboarding=1&useWebSocket=false",
    ]);
    await watcher!.dispose();

    const wsServer = http.createServer((req, res) => {
      if (req.url === "/connect-websocket") {
        res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
        res.end("<html>spa</html>");
      } else {
        res.writeHead(404);
        res.end();
      }
    });
    await new Promise<void>((r) => wsServer.listen(0, "127.0.0.1", r));
    const wsPort = (wsServer.address() as { port: number }).port;
    try {
      expect(
        await isAgyOnboardingWebSocketMissing(`http://127.0.0.1:${wsPort}/onboarding`),
      ).toBe(true);
    } finally {
      wsServer.close();
    }
  });

  test("runHeadlessRemoteSignIn handles loopback forwarding, manual code, and abort", async () => {
    const dir = makeTempDir();
    const geminiDir = path.join(dir, "gemini");
    const env = { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: dir };

    // Loopback port forwarding
    const loopBin = path.join(dir, "agy-loop");
    writeExecutable(
      loopBin,
      `#!/bin/sh
echo "https://accounts.google.com/o/oauth2/auth?client_id=c&redirect_uri=http%3A%2F%2F127.0.0.1%3A44111%2Fcb"
sleep 0.1
exit 0
`,
    );
    const opened: string[] = [];
    const closed: string[] = [];
    await runHeadlessRemoteSignIn({
      executable: loopBin,
      geminiDir,
      environment: env,
      openUrl: async (u) => {
        opened.push(u);
      },
      forwardLoopback: async (port) => ({ localPort: port + 5, id: "t1" }),
      closeLoopback: async (id) => {
        closed.push(id);
      },
    });
    expect(new URL(opened[0]!).searchParams.get("redirect_uri")).toBe(
      "http://127.0.0.1:44116/cb",
    );
    expect(closed).toEqual(["t1"]);

    // Manual auth code via promptInput
    const codeBin = path.join(dir, "agy-code");
    writeExecutable(
      codeBin,
      `#!/bin/sh
echo "https://accounts.google.com/o/oauth2/auth?client_id=c&redirect_uri=urn:ietf:wg:oauth:2.0:oob"
read line
if [ "$line" = "secret-code-123" ]; then exit 0; fi
exit 3
`,
    );
    await runHeadlessRemoteSignIn({
      executable: codeBin,
      geminiDir,
      environment: env,
      openUrl: async () => {},
      promptInput: async () => "  secret-code-123  ",
    });

    // Cancellation closes loopback
    const hangBin = path.join(dir, "agy-hang");
    writeExecutable(
      hangBin,
      `#!/bin/sh
echo "https://accounts.google.com/o/oauth2/auth?client_id=c&redirect_uri=http%3A%2F%2F127.0.0.1%3A44112%2Fcb"
sleep 10
`,
    );
    const ac = new AbortController();
    const closedCancel: string[] = [];
    const promise = runHeadlessRemoteSignIn({
      executable: hangBin,
      geminiDir,
      environment: env,
      signal: ac.signal,
      openUrl: async () => {
        ac.abort();
      },
      forwardLoopback: async (port) => ({ localPort: port, id: "t-cancel" }),
      closeLoopback: async (id) => {
        closedCancel.push(id);
      },
    });
    await expect(promise).rejects.toThrow("cancelled");
    expect(closedCancel).toEqual(["t-cancel"]);
  });
});

// --- 5. Context usage --------------------------------------------------------

describe("context", () => {
  test("agyTokens handles ASCII, CJK, and surrogate-pair emoji", () => {
    expect(agyTokens("")).toBe(0);
    expect(agyTokens("abcd")).toBe(1);
    expect(agyTokens("你好")).toBe(2);
    expect(agyTokens("🚀")).toBe(1);
    expect(agyTokens("abcd你🚀")).toBe(3);
  });

  test("agyContextUsage estimates breakdown and scales down when exceeding used", () => {
    const usage = agyContextUsage({
      used: 1000,
      size: 10_000,
      handedOff: 50,
      brief: {
        files: [{ path: "CLAUDE.md", type: "file", text: "a".repeat(400) }],
        skills: [{ name: "test", text: "b".repeat(200) }],
      },
      chain: [
        { type: "user", message: { content: "ignored other kernel prompt" } },
        { type: "assistant", message: { id: "msg_claude_1", content: [{ type: "text", text: "x".repeat(400) }] } },
        {
          type: "user",
          message: {
            content: [
              { type: "text", text: "a".repeat(40) },
              { type: "tool_result", tool_use_id: "toolu_agy_1", content: "r".repeat(80) },
            ],
          },
        },
        {
          type: "assistant",
          message: {
            id: "msg_agy_1",
            content: [
              { type: "text", text: "t".repeat(120) },
              { type: "tool_use", id: "toolu_agy_1", name: "Read", input: { path: "foo.ts" } },
            ],
          },
        },
      ],
    });
    expect(usage.totalTokens).toBe(1000);
    expect(usage.percentage).toBe(10);
    expect(usage.isAutoCompactEnabled).toBe(false);
    expect(usage.memoryFiles[0]?.tokens).toBe(100);
    expect(usage.skills.skillFrontmatter[0]?.tokens).toBe(50);
    expect(usage.messageBreakdown.userMessageTokens).toBe(60);
    expect(usage.messageBreakdown.assistantMessageTokens).toBe(30);
    expect(usage.messageBreakdown.toolResultTokens).toBe(20);

    // Compacted case: image (1600) + text exceeds room (200 - 100 = 100)
    const scaled = agyContextUsage({
      used: 200,
      size: 1000,
      brief: {
        files: [{ path: "CLAUDE.md", type: "file", text: "a".repeat(400) }],
        skills: [],
      },
      chain: [
        { type: "user", message: { content: [{ type: "image" }] } },
        { type: "assistant", message: { id: "msg_agy_2", content: [{ type: "text", text: "ok" }] } },
      ],
    });
    const usedSum = scaled.categories
      .filter((c) => c.kind === "used")
      .reduce((acc, c) => acc + c.tokens, 0);
    expect(usedSum).toBe(200);
    expect(scaled.messageBreakdown.userMessageTokens).toBeLessThanOrEqual(100);
  });

  test("agyContextUsage ignores entries before the last compact_boundary", () => {
    const usage = agyContextUsage({
      used: 1000,
      size: 10_000,
      chain: [
        {
          type: "user",
          message: {
            content: [
              { type: "text", text: "u".repeat(2000) },
              { type: "tool_result", tool_use_id: "toolu_agy_old", content: "r".repeat(2000) },
            ],
          },
        },
        {
          type: "assistant",
          message: {
            id: "msg_agy_old",
            content: [
              { type: "text", text: "a".repeat(2000) },
              { type: "tool_use", id: "toolu_agy_old", name: "Edit", input: { old: "x".repeat(2000) } },
            ],
          },
        },
        { type: "system", subtype: "compact_boundary", content: "Conversation compacted" },
        { type: "user", message: { content: "s".repeat(40) }, isCompactSummary: true },
        {
          type: "assistant",
          message: { id: "msg_agy_new", content: [{ type: "text", text: "n".repeat(80) }] },
        },
      ],
    });
    expect(usage.messageBreakdown.userMessageTokens).toBe(10);
    expect(usage.messageBreakdown.assistantMessageTokens).toBe(20);
    expect(usage.messageBreakdown.toolCallTokens).toBe(0);
    expect(usage.messageBreakdown.toolResultTokens).toBe(0);
    expect(usage.messageBreakdown.toolCallsByType).toEqual([]);
  });
});

// --- 6. AgyRuntimeManager ----------------------------------------------------

describe("AgyRuntimeManager", () => {
  test("remote install probes direct download and falls back to downloadAsset on timeout", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const payload = Buffer.from("#!/bin/sh\necho 1.9.0\n");
    const expectedSha = sha512(payload);
    const localArchive = path.join(dir, "cached-bin");
    writeFileSync(localArchive, payload);

    const server = http.createServer((req, _res) => {
      if (req.url === "/manifests/darwin_arm64.json") {
        _res.writeHead(200, { "content-type": "application/json" });
        _res.end(
          JSON.stringify({
            version: "1.9.0",
            url: `${baseUrl}/dl/antigravity`,
            sha512: expectedSha,
          }),
        );
      } else {
        // Intentionally stall to trigger fast probe timeout.
      }
    });
    await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
    const port = (server.address() as { port: number }).port;
    const baseUrl = `http://127.0.0.1:${port}`;

    try {
      const returnedPaths: string[] = [];
      const host = createMockHost({
        dataDir,
        homeDir,
        isRemote: true,
        hostName: "gpu-box",
        downloadAsset: async (req) => {
          expect(path.isAbsolute(req.destPath)).toBe(false);
          expect(req.destPath.startsWith("antigravity/")).toBe(true);
          expect(req.destPath.includes("\\")).toBe(false);
          expect(path.basename(req.destPath).startsWith("-")).toBe(false);
          const resolved = path.join(dataDir, "kernels", "assets", req.destPath);
          mkdirSync(path.dirname(resolved), { recursive: true });
          copyFileSync(localArchive, resolved);
          returnedPaths.push(resolved);
          return { path: resolved, size: payload.length };
        },
      });
      const runtime = new AgyRuntimeManager(host.ctx, {
        platform: "darwin",
        arch: "arm64",
        feed: `${baseUrl}/manifests`,
        downloadsPrefix: `${baseUrl}/dl/`,
        remoteProbeTimeoutMs: 120,
        adoptLegacy: false,
      });

      const build = await runtime.install();
      expect(build.version).toBe("1.9.0");
      expect(host.downloadAssets.length).toBe(1);
      expect(host.downloadAssets[0]!.sha512).toBe(expectedSha);
      expect(host.downloadAssets[0]!.allowedPrefixes).toEqual([`${baseUrl}/dl/`]);
      expect(await runtime.version()).toBe("1.9.0");
      expect(runtime.root).toBe(path.join(dataDir, "antigravity"));
      for (const p of returnedPaths) {
        expect(existsSync(p)).toBe(false);
      }
      await runtime.stopAll();
    } finally {
      server.close();
    }
  });

  test("warm(), dropSpare(), start(), maxLiveProcesses eviction, and signIn cancellation", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    const workDir = path.join(dir, "work");
    mkdirSync(dataDir);
    mkdirSync(homeDir);
    mkdirSync(workDir);

    const fakeAgy = path.join(dir, "fake-acp");
    writeExecutable(
      fakeAgy,
      `#!${process.execPath}
const decoder = new TextDecoder();
let buf = "";
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let idx;
  while ((idx = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    if (msg.method === "initialize") {
      console.log(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { protocolVersion: 1 } }));
    } else if (msg.method === "session/list") {
      console.log(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { sessions: [] } }));
    } else if (msg.method === "authenticate") {
      // Hold open until cancelled.
    } else if (msg.method === "logout") {
      console.log(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }));
    }
  }
}
`,
    );

    const host = createMockHost({ dataDir, homeDir });
    const runtime = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      maxLiveProcesses: 1,
      adoptLegacy: false,
      probeCredential: async () => null,
    });

    try {
      await runtime.warmAndWait();
      expect(runtime.hasSpare).toBe(true);
      const t1 = await runtime.start(workDir);
      expect(runtime.hasSpare).toBe(false);
      expect(runtime.liveCount).toBe(1);

      // Re-warm and dropSpare
      await runtime.warmAndWait();
      expect(runtime.hasSpare).toBe(true);
      runtime.dropSpare();
      expect(runtime.hasSpare).toBe(false);

      // Evict idle t1 when starting t2 under maxLiveProcesses = 1
      t1.idle = true;
      const t2 = await runtime.start(workDir);
      expect(t2.pid).not.toBe(t1.pid);
      expect(t1.ended).toBe(true);
      await t2.close();

      // signIn cancellation
      const ac = new AbortController();
      setTimeout(() => ac.abort(), 80);
      await expect(runtime.signIn(ac.signal)).rejects.toThrow("cancelled");
    } finally {
      await runtime.stopAll();
    }
  });

  test("models/quota caching, cooldown, credential switch, and host notifications", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const fakeBin = path.join(dir, "agy");
    writeExecutable(fakeBin, "#!/bin/sh\necho 1.5.40\n");

    let nowMs = 1_000_000;
    let modelCalls = 0;
    let quotaCalls = 0;
    let currentCred = { fingerprint: "fp-alice", email: "alice@example.com" };

    const host = createMockHost({ dataDir, homeDir });
    const runtime = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeBin,
      autoWarm: false,
      adoptLegacy: false,
      quotaMaxAgeMs: 60_000,
      now: () => new Date(nowMs),
      probeCredential: async () => currentCred,
      runModels: async () => {
        modelCalls++;
        return {
          models: [{ id: "gemini-3", label: "Gemini 3", efforts: ["low", "high"] }],
          account: currentCred.email,
        };
      },
      runQuota: async () => {
        quotaCalls++;
        return {
          fetchedAt: new Date(nowMs),
          description: null,
          groups: [
            {
              name: "Gemini Models",
              description: null,
              buckets: [
                {
                  id: "g-5h",
                  window: "5h",
                  name: "5h",
                  remainingFraction: 0.5,
                  resetTime: null,
                  description: null,
                },
              ],
            },
          ],
        };
      },
    });

    await runtime.models();
    await runtime.models();
    expect(modelCalls).toBe(1);
    expect(host.models.length).toBe(1);

    await runtime.quota();
    await runtime.quota();
    expect(quotaCalls).toBe(1);
    nowMs += 61_000;
    await runtime.quota();
    expect(quotaCalls).toBe(2);
    expect(host.quotas.at(-1)?.groups.length).toBe(1);

    // Switch account -> clears caches and reports null quota
    currentCred = { fingerprint: "fp-bob", email: "bob@example.com" };
    const syncRes = await runtime.syncCredentials();
    expect(syncRes.changed).toBe(true);
    expect(syncRes.switched).toBe(true);
    expect(runtime.cachedModels).toBeNull();
    expect(runtime.cachedQuota).toBeNull();
    expect(host.quotas.at(-1)).toBeNull();
  });

  test("getAccounts silently refreshes stale quota with cooldown, dedup, and failure backoff", async () => {
    const dir = makeTempDir(), homeDir = path.join(dir, "h");
    mkdirSync(homeDir);
    let nowMs = 1_000_000, calls = 0, failNext = false;
    const started = Promise.withResolvers<void>(), gate = Promise.withResolvers<void>(), failed = Promise.withResolvers<void>();
    const accountEvents: number[] = [], host = createMockHost({ dataDir: dir, homeDir });
    host.ctx.reportAccountsUpdated = (s) => { if (s) accountEvents.push(s.accounts[0]?.quotaUpdatedAt ?? 0); };
    const mkQuota = (at: number, frac: number) => ({ fetchedAt: new Date(at), description: null, groups: [{ name: "Gemini", description: null, buckets: [{ id: "5h", window: "5h", name: "5h", remainingFraction: frac, resetTime: null, description: null }] }] });
    const rt = new AgyRuntimeManager(host.ctx, {
      binaryPath: process.execPath, autoWarm: false, adoptLegacy: false, quotaMaxAgeMs: 180_000,
      now: () => new Date(nowMs), readLocalCliCredential: async () => null,
      runQuota: async () => {
        if (++calls === 1) { started.resolve(); await gate.promise; }
        if (failNext) { failed.resolve(); throw new Error("transient error"); }
        return mkQuota(nowMs, 0.75);
      },
    });
    const tok = path.join(rt.home, PRIMARY_TOKEN_RELATIVE);
    mkdirSync(path.dirname(tok), { recursive: true });
    writeFileSync(tok, JSON.stringify({ id_token_email: "alice@example.com", token: { access_token: "a", refresh_token: "r" } }));
    const slot = rt.accountStore.upsertFromGeminiDir(rt.home, { email: "alice@example.com", makeActive: true })!;
    await rt.accountStore.writeSlotQuota(slot.id, mkQuota(nowMs - 200_000, 0.25));
    expect((await rt.getAccounts({ refresh: false })).accounts[0]?.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBe(0.25);
    await started.promise;
    const overlap = rt.getAccounts({ refresh: true }); gate.resolve();
    expect((await overlap).accounts[0]?.quotaGroups?.[0]?.buckets[0]?.remainingFraction).toBe(0.75);
    expect([calls, accountEvents.at(-1), host.quotas.at(-1)?.groups.length]).toEqual([1, nowMs, 1]);
    await rt.getAccounts({ refresh: false }); await rt.refreshAccountQuota(); expect(calls).toBe(1);
    await rt.getAccounts({ refresh: true }); expect(calls).toBe(2);
    nowMs += 181_000; failNext = true;
    await rt.getAccounts({ refresh: false }); await failed.promise; await new Promise((r) => setTimeout(r, 0));
    expect([(await rt.getAccounts({ refresh: false })).accounts[0]?.status, calls]).toEqual(["ready", 3]);
    await rt.stopAll();
  });

  test("remote syncCredentials seeds from readLocalCredentials and signOut writes .signed-out", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const fakeAgy = path.join(dir, "fake-remote-acp");
    writeExecutable(
      fakeAgy,
      `#!${process.execPath}
const decoder = new TextDecoder();
let buf = "";
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let idx;
  while ((idx = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    console.log(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }));
  }
}
`,
    );

    const tokenJson = JSON.stringify({
      id_token_email: "remote@example.com",
      token: { refresh_token: "r-remote" },
    });
    const host = createMockHost({
      dataDir,
      homeDir,
      isRemote: true,
      hostName: "ssh-1",
      readLocalCredentials: async () => ({
        version: 1,
        format: "antigravity-oauth-token",
        tokenBase64: Buffer.from(tokenJson, "utf8").toString("base64"),
        modifiedAt: Date.now() - 1000,
      }),
    });
    host.ctx.env.AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1";

    const runtime = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
    });
    const seeded = await runtime.syncCredentials();
    expect(seeded.changed).toBe(true);
    expect(seeded.switched).toBe(false);
    expect(seeded.account).toBe("remote@example.com");

    await runtime.signOut();
    expect(existsSync(path.join(runtime.root, SIGNED_OUT_MARKER_NAME))).toBe(true);
    await runtime.stopAll();
  });

  test("adoptLegacyAgyRoot guards (FLUTTER_TEST, BAOCODE_AGY_SKIP_LEGACY_ADOPT, non-default dataDir)", () => {
    const setupFakeHome = () => {
      const dir = makeTempDir();
      const fakeHome = path.join(dir, "home");
      const legacyDir = path.join(fakeHome, ".baocode-server", "data", "antigravity");
      mkdirSync(path.join(legacyDir, "bin"), { recursive: true });
      writeFileSync(path.join(legacyDir, "bin", "current"), "1.0.0");
      writeFileSync(path.join(legacyDir, "account_cache.json"), '{"version":1,"models":[]}');
      return { dir, fakeHome, legacyDir };
    };

    // 1. Custom/temp dataDir never adopts even without skip env var
    {
      const { dir, fakeHome, legacyDir } = setupFakeHome();
      const customDataDir = path.join(dir, "custom-data");
      mkdirSync(customDataDir);
      const host = createMockHost({ dataDir: customDataDir, homeDir: fakeHome });
      delete host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;
      const rt = new AgyRuntimeManager(host.ctx, { platform: "linux", arch: "x64" });
      expect(rt.root).toBe(path.join(customDataDir, "antigravity"));
      expect(existsSync(path.join(rt.root, "account_cache.json"))).toBe(false);
      expect(existsSync(path.join(legacyDir, "account_cache.json"))).toBe(true);
    }

    // 2. Default GUI dataDir with FLUTTER_TEST in ctx.env does NOT adopt
    {
      const { fakeHome, legacyDir } = setupFakeHome();
      const defaultGui = path.join(fakeHome, ".config", "baocode");
      const host = createMockHost({ dataDir: defaultGui, homeDir: fakeHome });
      delete host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;
      host.ctx.env.FLUTTER_TEST = "true";
      const rt = new AgyRuntimeManager(host.ctx, { platform: "linux", arch: "x64" });
      expect(existsSync(path.join(rt.root, "account_cache.json"))).toBe(false);
      expect(existsSync(path.join(legacyDir, "account_cache.json"))).toBe(true);
    }

    // 3. Default GUI dataDir with FLUTTER_TEST in process.env does NOT adopt
    {
      const { fakeHome, legacyDir } = setupFakeHome();
      const defaultGui = path.join(fakeHome, ".config", "baocode");
      const host = createMockHost({ dataDir: defaultGui, homeDir: fakeHome });
      delete host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;
      const prev = process.env.FLUTTER_TEST;
      process.env.FLUTTER_TEST = "true";
      try {
        const rt = new AgyRuntimeManager(host.ctx, { platform: "linux", arch: "x64" });
        expect(existsSync(path.join(rt.root, "account_cache.json"))).toBe(false);
        expect(existsSync(path.join(legacyDir, "account_cache.json"))).toBe(true);
      } finally {
        if (prev === undefined) delete process.env.FLUTTER_TEST;
        else process.env.FLUTTER_TEST = prev;
      }
    }

    // 4. Default GUI dataDir with BAOCODE_AGY_SKIP_LEGACY_ADOPT=1 does NOT adopt
    {
      const { fakeHome, legacyDir } = setupFakeHome();
      const defaultGui = path.join(fakeHome, ".config", "baocode");
      const host = createMockHost({ dataDir: defaultGui, homeDir: fakeHome });
      host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT = "1";
      const rt = new AgyRuntimeManager(host.ctx, { platform: "linux", arch: "x64" });
      expect(existsSync(path.join(rt.root, "account_cache.json"))).toBe(false);
      expect(existsSync(path.join(legacyDir, "account_cache.json"))).toBe(true);
    }

    // 5. Default GUI dataDir with no guard DOES adopt once
    {
      const { fakeHome } = setupFakeHome();
      const defaultGui = path.join(fakeHome, ".config", "baocode");
      const host = createMockHost({ dataDir: defaultGui, homeDir: fakeHome });
      delete host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;
      const rt = new AgyRuntimeManager(host.ctx, { platform: "linux", arch: "x64" });
      expect(rt.root).toBe(path.join(defaultGui, "antigravity"));
      expect(existsSync(path.join(rt.root, "account_cache.json"))).toBe(true);
      expect(readFileSync(path.join(rt.root, "bin", "current"), "utf8")).toBe("1.0.0");
    }
  });

  test("remote default server dataDir uses shared GUI root, relative destPath for manifest+binary, and always unlinks dl.path", async () => {
    const dir = makeTempDir();
    const fakeHome = path.join(dir, "home");
    const defaultServerData = path.join(fakeHome, ".baocode-server", "data");
    const legacyAgy = path.join(defaultServerData, "antigravity");
    mkdirSync(legacyAgy, { recursive: true });
    writeFileSync(path.join(legacyAgy, "legacy.txt"), "from-server");

    // Custom remote dataDir stays isolated and does not touch fakeHome
    const customData = path.join(dir, "custom-server");
    mkdirSync(customData);
    const customHost = createMockHost({
      dataDir: customData,
      homeDir: fakeHome,
      isRemote: true,
    });
    delete customHost.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;
    const customRt = new AgyRuntimeManager(customHost.ctx, {
      platform: "linux",
      arch: "x64",
    });
    expect(customRt.root).toBe(path.join(customData, "antigravity"));
    expect(existsSync(path.join(fakeHome, ".config"))).toBe(false);
    expect(existsSync(path.join(legacyAgy, "legacy.txt"))).toBe(true);

    // Default remote server dataDir shares <guiDataDir>/antigravity and adopts legacy
    const payload = Buffer.from("#!/bin/sh\necho 2.0.0\n");
    const goodSha = sha512(payload);
    const stagedDir = path.join(dir, "server-staged");
    mkdirSync(stagedDir);
    const createdPaths: string[] = [];

    const host = createMockHost({
      dataDir: defaultServerData,
      homeDir: fakeHome,
      isRemote: true,
      hostName: "linux-box",
      downloadAsset: async (req) => {
        expect(path.isAbsolute(req.destPath)).toBe(false);
        expect(req.destPath.startsWith("antigravity/")).toBe(true);
        // Simulate server resolving to a distinct path (e.g. symlinked realDataDir)
        const out = path.join(stagedDir, path.basename(req.destPath));
        if (req.url.endsWith(".json")) {
          writeFileSync(
            out,
            JSON.stringify({
              version: "2.0.0",
              url: "http://127.0.0.1:1/dl/2.0.0/antigravity",
              sha512: goodSha,
            }),
          );
        } else {
          writeFileSync(out, payload);
        }
        createdPaths.push(out);
        return { path: out };
      },
    });
    delete host.ctx.env.BAOCODE_AGY_SKIP_LEGACY_ADOPT;

    const rt = new AgyRuntimeManager(host.ctx, {
      platform: "linux",
      arch: "x64",
      // Point at closed local port so both manifest & download fail directly and fall back
      feed: "http://127.0.0.1:1/manifests",
      downloadsPrefix: "http://127.0.0.1:1/dl/",
      remoteProbeTimeoutMs: 100,
      systemCandidates: () => [],
    });
    expect(rt.root).toBe(path.join(fakeHome, ".config", "baocode", "antigravity"));
    expect(existsSync(path.join(rt.root, "legacy.txt"))).toBe(true);

    const build = await rt.install();
    expect(build.version).toBe("2.0.0");
    expect(createdPaths.length).toBe(2);
    for (const p of createdPaths) {
      expect(existsSync(p)).toBe(false);
    }
    expect(await rt.managed.version()).toBe("2.0.0");

    // Checksum mismatch from downloadAsset still unlinks dl.path
    const badOut = path.join(stagedDir, "bad-part");
    const hostBad = createMockHost({
      dataDir: path.join(dir, "bad-data"),
      homeDir: fakeHome,
      isRemote: true,
      downloadAsset: async (req) => {
        if (req.url.endsWith(".json")) {
          const m = path.join(stagedDir, "m-bad.json");
          writeFileSync(
            m,
            JSON.stringify({
              version: "2.1.0",
              url: "http://127.0.0.1:1/dl/2.1.0/antigravity",
              sha512: "a".repeat(128),
            }),
          );
          return { path: m };
        }
        writeFileSync(badOut, "corrupted");
        return { path: badOut };
      },
    });
    const rtBad = new AgyRuntimeManager(hostBad.ctx, {
      platform: "linux",
      arch: "x64",
      feed: "http://127.0.0.1:1/manifests",
      downloadsPrefix: "http://127.0.0.1:1/dl/",
      remoteProbeTimeoutMs: 100,
      adoptLegacy: false,
    });
    await expect(rtBad.install()).rejects.toThrow("checksum");
    expect(existsSync(badOut)).toBe(false);
    expect(existsSync(path.join(stagedDir, "m-bad.json"))).toBe(false);
  });

  test("extractTarGzSafely fails closed when tar -tvzf returns non-zero", async () => {
    const dir = makeTempDir();
    const fakeBin = path.join(dir, "fake-bin");
    writeExecutable(
      path.join(fakeBin, "tar"),
      `#!/bin/sh
if [ "$1" = "-tzf" ]; then
  echo "antigravity"
  exit 0
fi
if [ "$1" = "-tvzf" ]; then
  echo "simulated verbose listing error" >&2
  exit 1
fi
exit 0
`,
    );
    const dummyArchive = path.join(dir, "dummy.tar.gz");
    writeFileSync(dummyArchive, "not-actually-extracted");
    const managed = new ManagedAgy(path.join(dir, "agy"));
    const prevPath = process.env.PATH;
    process.env.PATH = `${fakeBin}:${prevPath ?? ""}`;
    try {
      await expect(
        managed.installArchive(
          {
            version: "1.0.0",
            target: "darwin_arm64",
            url: "https://example.com/dummy.tar.gz",
            sha512: sha512("x"),
          },
          dummyArchive,
        ),
      ).rejects.toThrow("could not be unpacked");
      expect(await managed.version()).toBeNull();
    } finally {
      if (prevPath === undefined) delete process.env.PATH;
      else process.env.PATH = prevPath;
    }
  });

  test("isolates CLI update errors from Google Account / API Key cards and supports preferSystemCli locally", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir, { recursive: true });
    mkdirSync(homeDir, { recursive: true });

    // Seed an installed managed CLI 1.6.0
    const root = path.join(dataDir, "antigravity");
    const managedBin = path.join(root, "bin", "1.6.0", "antigravity");
    mkdirSync(path.dirname(managedBin), { recursive: true });
    writeExecutable(managedBin, "#!/bin/sh\necho 1.6.0\n");
    writeFileSync(path.join(root, "bin", "current"), "1.6.0");

    // Seed account cache so Google Account card is signed in
    writeFileSync(
      path.join(root, "account_cache.json"),
      JSON.stringify({
        version: 1,
        account: "dev@example.com",
        models: [{ id: "gemini-3-pro", label: "Gemini 3 Pro" }],
      }),
    );

    const payload = Buffer.from("new-version-binary-content");
    const release = new AgyRelease({
      downloadRetryBaseDelayMs: 0,
      downloadMaxRetries: 1,
      fetchFn: async (input) => {
        const url = String(input);
        if (url.endsWith(".json")) {
          return new Response(
            JSON.stringify({
              version: "1.6.3",
              url: `${DEFAULT_DOWNLOADS_PREFIX}1.6.3/antigravity`,
              sha512: sha512(payload),
            }),
            { status: 200 },
          );
        }
        throw new Error("The socket connection was closed unexpectedly");
      },
    });

    const host = createMockHost({ dataDir, homeDir });
    const rt = new AgyRuntimeManager(host.ctx, {
      adoptLegacy: false,
      release,
      systemCandidates: () => [],
    });
    await rt.getStatus({ refresh: true });
    expect(rt.statusState.version).toBe("1.6.0");
    expect(rt.statusState.latestVersion).toBe("1.6.3");
    expect(rt.statusState.signedIn).toBe(true);

    // Update fails during download -> error stays scoped to CLI card only
    await expect(rt.install()).rejects.toThrow("Antigravity download was interrupted");
    const panel = await rt.getStatus();
    expect(panel.setupStage).toBe("ready");
    const cliCard = panel.cards.find((c) => c.id === "cli")!;
    const accountCard = panel.cards.find((c) => c.id === "account")!;
    expect(cliCard.banner?.tone).toBe("error");
    expect(String(cliCard.banner?.message ?? "")).toContain("download was interrupted");
    expect(String(cliCard.banner?.message ?? "").toLowerCase()).not.toContain("release feed");
    expect(cliCard.banner?.actions?.map((a) => a.id)).toEqual(["update"]);
    expect(accountCard.banner).toBeUndefined();

    // API Key mode also keeps CLI errors off the API Key card
    const apiHost = createMockHost({
      dataDir,
      homeDir,
      config: { authMode: "apiKey" },
    });
    apiHost.ctx.secrets.apiKey = "AIza-test-key";
    const apiRt = new AgyRuntimeManager(apiHost.ctx, {
      adoptLegacy: false,
      release,
      systemCandidates: () => [],
    });
    await apiRt.getStatus({ refresh: true });
    await expect(apiRt.install()).rejects.toThrow("download was interrupted");
    const apiPanel = await apiRt.getStatus();
    expect(apiPanel.setupStage).toBe("ready");
    expect(apiPanel.cards.find((c) => c.id === "cli")?.banner?.tone).toBe("error");
    expect(apiPanel.cards.find((c) => c.id === "account")?.banner).toBeUndefined();

    // Local preferSystemCli: false ignores system agy; true adopts it and hides managed Update button
    const sysBin = path.join(dir, "sys-agy", "agy");
    writeExecutable(sysBin, "#!/bin/sh\necho 'Antigravity CLI 1.6.2'\n");
    const cleanEnv = () => ({ PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: homeDir });

    const hostManagedOnly = createMockHost({ dataDir, homeDir, config: { preferSystemCli: false } });
    const rtManagedOnly = new AgyRuntimeManager(hostManagedOnly.ctx, {
      adoptLegacy: false,
      environment: cleanEnv,
      systemCandidates: () => [sysBin],
    });
    expect(await rtManagedOnly.version()).toBe("1.6.0");
    expect(rtManagedOnly.statusState.cliSource).toBe("managed");

    const hostSystem = createMockHost({ dataDir, homeDir, config: { preferSystemCli: true } });
    const rtSystem = new AgyRuntimeManager(hostSystem.ctx, {
      adoptLegacy: false,
      release,
      environment: cleanEnv,
      systemCandidates: () => [sysBin],
    });
    expect(await rtSystem.version()).toBe("1.6.2");
    expect(await rtSystem.resolveExecutable()).toBe(sysBin);
    expect(rtSystem.statusState.cliSource).toBe("system");
    expect(rtSystem.statusState.resolvedExecutablePath).toBe(sysBin);

    await rtSystem.latestVersion();
    const sysPanel = await rtSystem.getStatus();
    const sysCliCard = sysPanel.cards.find((c) => c.id === "cli")!;
    expect(sysCliCard.actions?.map((a) => a.id)).toEqual(["checkUpdate"]);
    expect(sysCliCard.banner?.tone).toBe("info");
    expect(sysCliCard.rows?.some((r) => r.value === sysBin)).toBe(true);
  });

  test("signIn triggers best-effort models({ refresh: true }) and tolerates transient refresh errors", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const okAgy = path.join(dir, "ok-acp");
    writeExecutable(
      okAgy,
      `#!${process.execPath}
const decoder = new TextDecoder();
let buf = "";
for await (const chunk of Bun.stdin.stream()) {
  buf += decoder.decode(chunk, { stream: true });
  let idx;
  while ((idx = buf.indexOf("\\n")) !== -1) {
    const line = buf.slice(0, idx).trim();
    buf = buf.slice(idx + 1);
    if (!line) continue;
    const msg = JSON.parse(line);
    console.log(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }));
  }
}
`,
    );

    const host = createMockHost({ dataDir, homeDir });
    let refreshCount = 0;
    const rt = new AgyRuntimeManager(host.ctx, {
      binaryPath: okAgy,
      autoWarm: false,
      adoptLegacy: false,
      probeCredential: async () => null,
      runModels: async () => {
        refreshCount++;
        return {
          models: [
            { id: "gemini-3", label: "Gemini 3", efforts: [] },
            { id: "claude-4", label: "Claude 4", efforts: [] },
          ],
          account: "signed@example.com",
        };
      },
    });
    await rt.signIn();
    expect(refreshCount).toBe(1);
    expect(rt.cachedModels?.length).toBe(2);
    expect(rt.statusState.modelsCount).toBe(2);
    expect(rt.statusState.signedIn).toBe(true);
    expect(host.models.length).toBe(1);

    // Transient failure during post-signIn refresh must not fail signIn or set error
    const rtErr = new AgyRuntimeManager(host.ctx, {
      binaryPath: okAgy,
      autoWarm: false,
      adoptLegacy: false,
      probeCredential: async () => null,
      runModels: async () => {
        throw new AgyUnavailable("Temporary network hiccup");
      },
    });
    await rtErr.signIn();
    expect(rtErr.statusState.signedIn).toBe(true);
    expect(rtErr.statusState.error).toBeNull();

    // Remote signIn also triggers best-effort models refresh
    const remoteBin = path.join(dir, "remote-login");
    writeExecutable(remoteBin, "#!/bin/sh\nexit 0\n");
    const remoteHost = createMockHost({
      dataDir: path.join(dir, "r-data"),
      homeDir,
      isRemote: true,
    });
    let remoteRefresh = 0;
    const rtRemote = new AgyRuntimeManager(remoteHost.ctx, {
      binaryPath: remoteBin,
      autoWarm: false,
      adoptLegacy: false,
      runModels: async () => {
        remoteRefresh++;
        return {
          models: [{ id: "gemini-3", label: "Gemini 3", efforts: [] }],
          account: "remote-signed@example.com",
        };
      },
    });
    await rtRemote.signIn();
    expect(remoteRefresh).toBe(1);
    expect(remoteHost.models.length).toBe(1);
    expect(rtRemote.statusState.modelsCount).toBe(1);
  });
});

// --- 7. Status panel (en / zh / vi) ------------------------------------------

describe("status panel", () => {
  test("produces accurate setupStages, masked email, quota groups, and clean trilingual copy", () => {
    const quota = {
      fetchedAt: new Date("2026-12-16T12:00:00Z"),
      description: null,
      groups: [
        {
          name: "Gemini Models",
          description: null,
          buckets: [
            {
              id: "g5",
              window: "5h",
              name: "5h",
              remainingFraction: 0.4,
              resetTime: new Date("2026-12-16T17:00:00Z"),
              description: null,
            },
            {
              id: "gw",
              window: "weekly",
              name: "weekly",
              remainingFraction: 0.8,
              resetTime: null,
              description: null,
            },
          ],
        },
      ],
    };

    expect(buildAgyStatusPanel({ version: null, checked: false }).setupStage).toBe("checking");
    expect(buildAgyStatusPanel({ version: null, checked: true }).setupStage).toBe("needsInstall");
    expect(
      buildAgyStatusPanel({ version: null, installing: true, installProgress: 0.5 }).setupStage,
    ).toBe("installing");
    expect(
      buildAgyStatusPanel({ version: "1.5.40", checked: true, signedIn: false }).setupStage,
    ).toBe("needsSignIn");
    expect(
      buildAgyStatusPanel({ version: "1.5.40", checked: true, signingIn: true }).setupStage,
    ).toBe("signingIn");
    expect(
      buildAgyStatusPanel({ version: null, checked: true, error: "Network error" }).setupStage,
    ).toBe("error");

    const ready = buildAgyStatusPanel({
      version: "1.5.40",
      latestVersion: "1.6.0",
      checked: true,
      signedIn: true,
      account: "alice.smith@gmail.com",
      modelsCount: 3,
      quota,
    });
    expect(ready.setupStage).toBe("ready");
    expect(ready.account).toBe("al***th@gmail.com");
    expect(ready.cards.map((c) => c.id)).toEqual(["cli", "account", "quota"]);
    expect(ready.cards[0]!.actions?.map((a) => a.id)).toEqual(["update"]);
    expect(ready.cards[1]!.actions?.map((a) => a.id)).toEqual([
      "refreshModels",
      "syncCredentials",
      "signOut",
    ]);
    expect(ready.cards[2]!.quotaGroups?.length).toBe(1);
    const b5 = ready.cards[2]!.quotaGroups![0]!.buckets[0]!;
    expect(resolveLocalized(b5.name, "en")).toBe("5 hours");
    expect(resolveLocalized(b5.name, "zh")).toBe("5 小时");
    expect(resolveLocalized(b5.name, "vi")).toBe("5 giờ");

    const snap = buildAgyQuotaSnapshot(quota, "alice.smith@gmail.com");
    expect(snap.account).toBe("al***th@gmail.com");
    expect(snap.updatedAt).toBe(quota.fetchedAt.getTime());

    const list = toModelListResult(
      [{ id: "m1", label: "M1", efforts: ["low", "high", "xhigh"] }],
      "alice@example.com",
    );
    expect(list.effortsByModel?.m1).toEqual([
      { id: "low", label: "Low" },
      { id: "high", label: "High" },
      { id: "xhigh", label: "XHigh" },
    ]);

    // Verify zero forbidden strings across all rendered panels & locales
    const apiMissing = buildAgyStatusPanel({
      version: "1.6.1",
      checked: true,
      authMode: "apiKey",
      apiKeyConfigured: false,
      apiBaseUrl: "https://gateway.example.com",
    });
    expect(apiMissing.setupStage).toBe("needsSignIn");
    expect(apiMissing.cards.map((c) => c.id)).toEqual(["cli", "account"]);
    expect(apiMissing.cards[1]!.actions?.map((a) => a.id)).toEqual(["refreshModels"]);
    expect(apiMissing.cards[1]!.actions?.[0]?.disabled).toBe(true);

    const apiReady = buildAgyStatusPanel({
      version: "1.6.1",
      checked: true,
      authMode: "apiKey",
      apiKeyConfigured: true,
      apiBaseUrl: "https://gateway.example.com",
      account: "API Key (gateway.example.com)",
      modelsCount: 8,
    });
    expect(apiReady.setupStage).toBe("ready");
    expect(apiReady.account).toBe("API Key (gateway.example.com)");
    expect(apiReady.cards.map((c) => c.id)).toEqual(["cli", "account"]);
    expect(apiReady.cards[1]!.actions?.[0]?.disabled).toBe(false);

    const panels = [
      buildAgyStatusPanel({ version: null, checked: false }),
      buildAgyStatusPanel({ version: null, checked: true, isRemote: true, hostName: "dev" }),
      buildAgyStatusPanel({ version: null, installing: true, installProgress: 0.42 }),
      buildAgyStatusPanel({ version: "1.5.40", checked: true, signedIn: false }),
      buildAgyStatusPanel({ version: "1.5.40", checked: true, signingIn: true }),
      ready,
      apiMissing,
      apiReady,
      buildAgyStatusPanel({ version: null, checked: true, error: "offline" }),
    ];
    for (const panel of panels) {
      for (const locale of ["en", "zh", "vi"]) {
        if (panel.setupMessage) {
          expect(FORBIDDEN_COPY.test(resolveLocalized(panel.setupMessage, locale))).toBe(false);
        }
        for (const card of panel.cards) {
          expect(FORBIDDEN_COPY.test(resolveLocalized(card.title, locale))).toBe(false);
          if (card.subtitle) {
            expect(FORBIDDEN_COPY.test(resolveLocalized(card.subtitle, locale))).toBe(false);
          }
          for (const row of card.rows ?? []) {
            expect(FORBIDDEN_COPY.test(resolveLocalized(row.label, locale))).toBe(false);
            expect(FORBIDDEN_COPY.test(resolveLocalized(row.value, locale))).toBe(false);
          }
          for (const action of card.actions ?? []) {
            expect(FORBIDDEN_COPY.test(resolveLocalized(action.label, locale))).toBe(false);
          }
        }
      }
    }
  });
});

describe("API Key / custom gateway mode", () => {
  test("injects env, toggles settings.json safely, filters gateway models, skips quota, and preserves OAuth cache", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const fakeAgy = path.join(dir, "fake-agy");
    writeExecutable(fakeAgy, "#!/bin/sh\necho 1.6.1\n");

    const host = createMockHost({ dataDir, homeDir });
    const settingsDir = path.join(dataDir, "antigravity", "home", "antigravity-cli");
    mkdirSync(settingsDir, { recursive: true });
    const settingsPath = path.join(settingsDir, "settings.json");
    writeFileSync(settingsPath, JSON.stringify({ trustedWorkspaces: ["/tmp"] }, null, 2));

    // Seed an OAuth account cache on disk to prove API Key mode never overwrites it.
    await new AgyAccountCache(path.join(dataDir, "antigravity")).write({
      models: [{ id: "oauth-only-model", label: "OAuth Model", efforts: [] }],
      account: "oauth-user@gmail.com",
    });

    host.ctx.config.authMode = "apiKey";
    host.ctx.config.apiBaseUrl = "https://gateway.example.com///";
    host.ctx.secrets.apiKey = "test-api-key-123";

    let quotaCalled = 0;
    let seenEnv: Record<string, string | undefined> = {};
    const rt = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
      runQuota: async () => {
        quotaCalled++;
        return { groups: [], fetchedAt: new Date() };
      },
      fetchGatewayModels: async ({ apiBaseUrl, apiKey }) => {
        expect(apiBaseUrl).toBe("https://gateway.example.com");
        expect(apiKey).toBe("test-api-key-123");
        return ["gemini-4-neon", "claude-opus-4-6"];
      },
      runModels: async ({ environment }) => {
        seenEnv = environment;
        return {
          models: [
            { id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["low", "high", "xhigh"] },
            { id: "gemini-3.1-pro", label: "Gemini 3.1 Pro", efforts: ["low", "high"] },
          ],
          account: null,
        };
      },
    });

    // Env injection strips trailing slashes and sets both vars
    const env = await rt.runEnvironment();
    expect(env.GEMINI_API_KEY).toBe("test-api-key-123");
    expect(env.GOOGLE_GEMINI_BASE_URL).toBe("https://gateway.example.com");

    // Fetch models writes modelProvider: "gemini" while keeping existing keys, and intersects gateway catalog
    const models = await rt.models({ refresh: true });
    expect(seenEnv.GEMINI_API_KEY).toBe("test-api-key-123");
    expect(seenEnv.GOOGLE_GEMINI_BASE_URL).toBe("https://gateway.example.com");
    expect(models.map((m) => m.id)).toEqual(["gemini-4-neon"]);
    expect(rt.signedInAccount).toBe("API Key (gateway.example.com)");

    const writtenSettings = JSON.parse(readFileSync(settingsPath, "utf8")) as Record<string, unknown>;
    expect(writtenSettings.modelProvider).toBe("gemini");
    expect(writtenSettings.trustedWorkspaces).toEqual(["/tmp"]);

    // OAuth disk cache remains untouched
    const diskCache = new AgyAccountCache(path.join(dataDir, "antigravity")).readSync();
    expect(diskCache?.account).toBe("oauth-user@gmail.com");
    expect(diskCache?.models.map((m) => m.id)).toEqual(["oauth-only-model"]);

    // Quota is a no-op in API Key mode
    const q = await rt.quota({ refresh: true });
    expect(q.groups).toEqual([]);
    expect(quotaCalled).toBe(0);

    // Fingerprint changes when API key changes (forces active transport reconnect)
    const sync1 = await rt.syncCredentials();
    expect(sync1.changed).toBe(false);
    expect(sync1.fingerprint?.startsWith("apikey:")).toBe(true);
    host.ctx.secrets.apiKey = "test-api-key-rotated-456";
    const sync2 = await rt.syncCredentials();
    expect(sync2.changed).toBe(true);
    expect(sync2.switched).toBe(true);
    expect(sync2.fingerprint).not.toBe(sync1.fingerprint);

    // Switching back to OAuth cleans modelProvider: "gemini" and restores OAuth cache
    host.ctx.config.authMode = "oauth";
    rt.handleAuthConfigChanged();
    // Wait briefly for best-effort settings sync
    await new Promise((r) => setTimeout(r, 50));
    const revertedSettings = JSON.parse(readFileSync(settingsPath, "utf8")) as Record<string, unknown>;
    expect(revertedSettings.modelProvider).toBeUndefined();
    expect(revertedSettings.trustedWorkspaces).toEqual(["/tmp"]);
    expect(rt.signedInAccount).toBe("oauth-user@gmail.com");
    expect(rt.cachedModels?.map((m) => m.id)).toEqual(["oauth-only-model"]);
  });

  test("surfaces clear error without OAuth sign-in hijack when API key is missing or rejected", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);

    const fakeAgy = path.join(dir, "fake-agy");
    writeExecutable(fakeAgy, "#!/bin/sh\necho 1.6.1\n");

    const host = createMockHost({ dataDir, homeDir });
    host.ctx.config.authMode = "apiKey";
    host.ctx.config.apiBaseUrl = "https://gateway.example.com";
    host.ctx.secrets.apiKey = "";

    const rt = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
    });

    await expect(rt.models({ refresh: true })).rejects.toThrow("Configure your Gemini API Key");
    try {
      await rt.start(dir);
      throw new Error("expected start to fail");
    } catch (err) {
      expect(err).toBeInstanceOf(AgyUnavailable);
      expect((err as AgyUnavailable).signIn).toBe(false);
    }

    host.ctx.secrets.apiKey = "test-bad-key";
    const rtBad = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
      fetchGatewayModels: async () => {
        throw new AgyUnavailable("API Key is invalid or unauthorized by the gateway.");
      },
    });
    await expect(rtBad.models({ refresh: true })).rejects.toThrow("invalid or unauthorized");
    expect(rtBad.statusState.error).toContain("invalid or unauthorized");
  });
});

describe("AgyAcpTransport", () => {
  test("handles multi-megabyte chunked stdout frames with split CRLF in linear time", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    const workDir = path.join(dir, "work");
    mkdirSync(dataDir);
    mkdirSync(homeDir);
    mkdirSync(workDir);

    const payloadLen = 4 * 1024 * 1024;
    const fakeAgy = path.join(dir, "fake-huge-acp");
    writeExecutable(
      fakeAgy,
      `#!${process.execPath}
const decoder = new TextDecoder();
const encoder = new TextEncoder();
for await (const chunk of Bun.stdin.stream()) {
  if (decoder.decode(chunk).includes("\\n")) break;
}
const payload = JSON.stringify({ jsonrpc: "2.0", id: 1, result: { blob: "B".repeat(${payloadLen}) } });
for (let i = 0; i < payload.length; i += 16 * 1024) {
  await Bun.write(Bun.stdout, encoder.encode(payload.slice(i, i + 16 * 1024)));
}
await Bun.write(Bun.stdout, encoder.encode("\\r"));
await Bun.write(Bun.stdout, encoder.encode("\\n"));
`,
    );

    const host = createMockHost({ dataDir, homeDir });
    const runtime = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
      probeCredential: async () => null,
    });
    try {
      const transport = await runtime.start(workDir);
      const received = new Promise<Record<string, unknown>>((resolve) => {
        transport.onMessage((msg) => resolve(msg));
      });
      transport.write({ jsonrpc: "2.0", id: 1, method: "ping", params: {} });
      const msg = await received;
      const result = msg.result as { blob?: string } | undefined;
      expect(result?.blob?.length).toBe(payloadLen);
      await transport.close();
    } finally {
      await runtime.stopAll();
    }
  });
});

describe("resolveProxyUrl and NO_PROXY", () => {
  test("selects protocol-specific proxy and honors loopback + NO_PROXY rules", () => {
    const env = {
      HTTP_PROXY: "http://127.0.0.1:8080",
      HTTPS_PROXY: "http://127.0.0.1:8443",
      NO_PROXY: "127.0.0.1,localhost,.internal.corp,*.dev.local,100.64.0.0/10,fd7a:115c:a1e0::/48",
    };

    expect(resolveProxyUrl(env, "http://example.com/v1")).toBe("http://127.0.0.1:8080");
    expect(resolveProxyUrl(env, "https://example.com/v1")).toBe("http://127.0.0.1:8443");
    expect(resolveProxyUrl(env, "http://127.0.0.1:9999/v1beta/models")).toBeUndefined();
    expect(resolveProxyUrl(env, "http://localhost:9999/v1beta/models")).toBeUndefined();
    expect(resolveProxyUrl(env, "http://[::1]:9999/v1beta/models")).toBeUndefined();
    expect(resolveProxyUrl(env, "https://api.internal.corp/v1")).toBeUndefined();
    expect(resolveProxyUrl(env, "https://internal.corp/v1")).toBeUndefined();
    expect(resolveProxyUrl(env, "https://gw.dev.local/v1")).toBeUndefined();
    expect(resolveProxyUrl(env, "https://100.100.1.2/v1")).toBeUndefined();
    expect(resolveProxyUrl(env, "https://[fd7a:115c:a1e0::1]/v1")).toBeUndefined();
    expect(resolveProxyUrl({ ...env, NO_PROXY: "*" }, "https://example.com")).toBeUndefined();
  });

  test("AgyRelease evaluates proxyEnv per request URL including redirects", async () => {
    const dir = makeTempDir();
    const dest = path.join(dir, "agy.tar.gz");
    const payload = new TextEncoder().encode("fake-archive-bytes");
    const sha512 = createHash("sha512").update(payload).digest("hex");
    const seenProxies: Array<{ url: string; proxy: string | undefined }> = [];
    const release = new AgyRelease({
      feed: "https://releases.example/feed",
      downloadsPrefix: "https://cdn.example/",
      allowedPrefixes: ["https://cdn.example/", "https://internal.example/"],
      proxyEnv: {
        HTTPS_PROXY: "http://127.0.0.1:7890",
        NO_PROXY: "internal.example",
      },
      fetchFn: async (input, init) => {
        const url = String(input);
        const proxy = (init as RequestInit & { proxy?: string } | undefined)?.proxy;
        seenProxies.push({ url, proxy });
        if (url === "https://cdn.example/agy.tar.gz") {
          return new Response(null, {
            status: 302,
            headers: { location: "https://internal.example/agy.tar.gz" },
          });
        }
        return new Response(payload, {
          status: 200,
          headers: { "content-length": String(payload.byteLength) },
        });
      },
    });

    await release.download(
      {
        version: "1.2.3",
        target: "linux_amd64",
        url: "https://cdn.example/agy.tar.gz",
        sha512,
      },
      dest,
    );
    expect(seenProxies).toEqual([
      {
        url: "https://cdn.example/agy.tar.gz",
        proxy: "http://127.0.0.1:7890",
      },
      {
        url: "https://internal.example/agy.tar.gz",
        proxy: undefined,
      },
    ]);
  });

  test("API Key gateway model discovery bypasses proxy for loopback and NO_PROXY hosts", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    mkdirSync(dataDir);
    mkdirSync(homeDir);
    const fakeAgy = path.join(dir, "fake-agy");
    writeExecutable(
      fakeAgy,
      `#!${process.execPath}
if (process.argv.includes("models")) {
  console.log("gemini-2.5-pro\\tGemini 2.5 Pro");
  process.exit(0);
}
console.log("antigravity 1.0.0");
`,
    );

    const capturedProxyUrls: Array<string | undefined> = [];
    const runWithBaseUrl = async (apiBaseUrl: string) => {
      const host = createMockHost({
        dataDir,
        homeDir,
        config: { authMode: "apiKey", apiBaseUrl },
      });
      host.ctx.secrets = { apiKey: "test-key" };
      host.ctx.proxyEnv = {
        HTTP_PROXY: "http://127.0.0.1:7890",
        HTTPS_PROXY: "http://127.0.0.1:7890",
        NO_PROXY: "127.0.0.1,localhost,.corp.internal",
      };
      const rt = new AgyRuntimeManager(host.ctx, {
        binaryPath: fakeAgy,
        autoWarm: false,
        adoptLegacy: false,
        probeCredential: async () => null,
        fetchGatewayModels: async (opts) => {
          capturedProxyUrls.push(opts.proxyUrl);
          return ["gemini-2.5-pro"];
        },
      });
      await rt.models({ refresh: true });
      await rt.stopAll();
    };

    await runWithBaseUrl("http://127.0.0.1:8088");
    await runWithBaseUrl("https://llm.corp.internal");
    await runWithBaseUrl("https://generativelanguage.googleapis.com");
    expect(capturedProxyUrls).toEqual([
      undefined,
      undefined,
      "http://127.0.0.1:7890",
    ]);
  });

  test("injects per-session BAOCODE_SESSION_ID on runtime.start and redacts BAOCODE_SCHEDULE_TOKEN from diagnostics", async () => {
    const dir = makeTempDir();
    const dataDir = path.join(dir, "data");
    const homeDir = path.join(dir, "home");
    const workDir = path.join(dir, "work");
    const envLog = path.join(dir, "agy-session-env.log");
    mkdirSync(dataDir);
    mkdirSync(homeDir);
    mkdirSync(workDir);

    const secretToken = "sched_secret_9876543210abcdef";
    const fakeAgy = path.join(dir, "fake-agy-sched");
    writeExecutable(
      fakeAgy,
      `#!${process.execPath}
const fs = require("node:fs");
if (process.argv.includes("--version")) {
  console.log("antigravity 1.2.3");
  process.exit(0);
}
fs.appendFileSync(${JSON.stringify(envLog)}, (process.env.BAOCODE_SESSION_ID || "NONE") + "\\n");
process.stderr.write("debug BAOCODE_SCHEDULE_TOKEN=" + (process.env.BAOCODE_SCHEDULE_TOKEN || "") + " raw=" + ${JSON.stringify(secretToken)} + "\\n");
const rl = require("node:readline").createInterface({ input: process.stdin });
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.id != null) {
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: {} }) + "\\n");
  }
});
`,
    );

    const host = createMockHost({
      dataDir,
      homeDir,
      config: { authMode: "apiKey" },
    });
    host.ctx.secrets = { apiKey: "test-gemini-key" };
    host.ctx.env = {
      ...host.ctx.env,
      BAOCODE_SCHEDULE_TOKEN: secretToken,
    };

    const runtime = new AgyRuntimeManager(host.ctx, {
      binaryPath: fakeAgy,
      autoWarm: false,
      adoptLegacy: false,
      probeCredential: async () => null,
    });

    // Warm a session-less spare first; per-session start must NOT reuse it
    // without BAOCODE_SESSION_ID.
    await runtime.warmAndWait();
    const t1 = await runtime.start(workDir, { sessionId: "agy-sess-1" });
    const t2 = await runtime.start(workDir, { sessionId: "agy-sess-2" });
    await Bun.sleep(100);

    const stderr1 = t1.getStderr();
    expect(stderr1).not.toContain(secretToken);
    expect(stderr1).toContain("[REDACTED]");

    const scrubbed = redactAgyDiagnostics(
      `Authorization: Bearer ${secretToken} BAOCODE_SCHEDULE_TOKEN=${secretToken} raw=${secretToken}`,
      [secretToken],
    );
    expect(scrubbed).not.toContain(secretToken);

    await t1.close();
    await t2.close();
    await runtime.stopAll();

    const lines = readFileSync(envLog, "utf8").trim().split("\n");
    expect(lines).toEqual(["NONE", "agy-sess-1", "agy-sess-2"]);
  });
});
