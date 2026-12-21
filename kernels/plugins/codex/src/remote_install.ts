import { createHash, randomUUID } from "node:crypto";
import { createReadStream } from "node:fs";
import { chmod, mkdir, readFile, stat, unlink } from "node:fs/promises";
import { dirname, join } from "node:path";
import type { KernelHostContext } from "@baocode/kernel-sdk";

const REGISTRY = "https://registry.npmjs.org/@openai/codex/";

// Remote ServerPlugins resolves a relative destination under its asset root.
// Never ask the host to write into a managed executable directory directly.
async function uploaded<T>(
  ctx: KernelHostContext,
  signal: AbortSignal,
  suffix: string,
  consume: (path: string) => Promise<T>,
  sha512?: string,
): Promise<T> {
  signal.throwIfAborted();
  const name = randomUUID() + (sha512 ? ".tgz" : ".json");
  const { path } = await ctx.downloadAsset({
    url: REGISTRY + suffix,
    destPath: "codex/" + name,
    allowedPrefixes: [REGISTRY],
    sha512,
  });
  try {
    signal.throwIfAborted();
    const size = (await stat(path)).size;
    if (!size || size > (sha512 ? 256 : 1) * 1024 * 1024) throw Error("Invalid Codex asset size");
    if (sha512) {
      const hash = createHash("sha512");
      for await (const part of createReadStream(path)) {
        signal.throwIfAborted();
        hash.update(part);
      }
      if (hash.digest("hex") !== sha512) throw Error("Codex package integrity check failed");
    }
    return await consume(path);
  } finally {
    await unlink(path).catch(() => {});
  }
}

async function metadata(ctx: KernelHostContext, signal: AbortSignal, tag: string) {
  return uploaded(ctx, signal, tag, async (path) => {
    const meta = JSON.parse(await readFile(path, "utf8"));
    if (meta?.name !== "@openai/codex" || typeof meta.version !== "string")
      throw Error("Invalid Codex metadata");
    return meta as { version: string; dist?: { tarball?: string; integrity?: string } };
  });
}

export async function remoteVersion(ctx: KernelHostContext, signal: AbortSignal) {
  const { version } = await metadata(ctx, signal, "latest");
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw Error("Invalid stable Codex version");
  return version;
}

/** A remote host may have neither npm nor registry access. The official
 * platform package includes native helpers and runs without a node shim. */
export async function stageRemote(ctx: KernelHostContext, root: string, signal: AbortSignal) {
  const cpu = process.arch === "arm64" ? "aarch64" : process.arch === "x64" ? "x86_64" : null;
  const os =
    process.platform === "darwin"
      ? "apple-darwin"
      : process.platform === "linux"
        ? "unknown-linux-musl"
        : process.platform === "win32"
          ? "pc-windows-msvc"
          : null;
  if (!cpu || !os) throw Error("Unsupported Codex platform");
  const version = await remoteVersion(ctx, signal);
  const tag = version + "-" + process.platform + "-" + process.arch;
  const meta = await metadata(ctx, signal, tag);
  const suffix = "-/codex-" + tag + ".tgz";
  const sri = meta.dist?.integrity?.match(/^sha512-([A-Za-z0-9+/]{86}==)$/);
  if (meta.version !== tag || meta.dist?.tarball !== REGISTRY + suffix || !sri)
    throw Error("Unexpected Codex distribution");
  const digest = Buffer.from(sri[1], "base64").toString("hex");
  const prefix = "package/vendor/" + cpu + "-" + os + "/";
  await uploaded(
    ctx,
    signal,
    suffix,
    async (path) => {
      // Bun.Archive.files returns regular files only. Materialize vetted names
      // in the private empty staging tree and never execute install scripts.
      const entries = await new Bun.Archive(await Bun.file(path).arrayBuffer()).files(
        prefix + "**",
      );
      let total = 0;
      for (const [name, file] of entries) {
        signal.throwIfAborted();
        const relative = name.slice(prefix.length);
        if (
          !name.startsWith(prefix) ||
          !relative.split("/").every((s) => /^[a-zA-Z0-9_.+-]+$/.test(s) && s !== "." && s !== "..")
        ) {
          throw Error("Unsafe Codex archive path");
        }
        total += file.size;
        if (total > 1024 * 1024 * 1024) throw Error("Codex archive too large");
        const destination = join(root, relative);
        await mkdir(dirname(destination), { recursive: true });
        await Bun.write(destination, file);
        if (/^(bin|codex-path)\//.test(relative) || relative.includes("/bin/"))
          await chmod(destination, 0o755);
      }
    },
    digest,
  );
  return version;
}
