import { createAcpKernel, type AcpLaunchPurpose } from "@baocode/kernel-acp";
import {
  findExecutable,
  parseCliArgs,
  type KernelHostContext,
} from "@baocode/kernel-sdk";

const BINARY = "agent";
const ALTERNATE_BINARIES = ["cursor-agent"];
const INSTALL_COMMAND = "curl https://cursor.com/install -fsS | bash";
const LOGIN_HINT =
  "Run `agent login` (or `cursor-agent login`), or set CURSOR_API_KEY.";
const HOMEPAGE = "https://cursor.com/cli";
const TRUST_FLAGS = new Set(["--trust", "--yolo", "-f", "--force"]);

export const CURSOR_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  const apiKey = ctx.secrets.apiKey?.trim();
  return apiKey ? { CURSOR_API_KEY: apiKey } : {};
}

export default createAcpKernel({
  id: "cursor",
  binary: BINARY,
  alternateBinaries: ALTERNATE_BINARIES,
  args: ["acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...CURSOR_CAPABILITIES],
  env: buildEnv,
  resolveLaunch(ctx, cwd, _settings, purpose?: AcpLaunchPurpose) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string" &&
      ctx.config.binaryPath.trim().length > 0
        ? ctx.config.binaryPath.trim()
        : undefined;
    const command = findExecutable(BINARY, {
      configuredPath,
      alternates: ALTERNATE_BINARIES,
      env: ctx.env,
    });
    if (!command) {
      throw new Error(
        `${configuredPath ?? BINARY} not found. Install with: ${INSTALL_COMMAND}`,
      );
    }
    const extra = parseCliArgs(
      ctx.config.extraArgs as string | string[] | undefined,
    );
    // Only pass `--trust` when opening a session: Cursor CLI persists
    // `~/.cursor/projects/<slug>/.workspace-trusted` on startup even for
    // `session/list`, which works without `--trust`.
    const shouldTrust =
      purpose === "session" &&
      ctx.config.trustWorkspace !== false &&
      !extra.some((arg) => TRUST_FLAGS.has(arg));
    return {
      command,
      args: shouldTrust ? ["--trust", "acp", ...extra] : ["acp", ...extra],
      cwd,
      env: buildEnv(ctx),
    };
  },
});
