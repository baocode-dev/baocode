import { createAcpKernel } from "@baocode/kernel-acp";
import {
  findExecutable,
  parseCliArgs,
  type KernelHostContext,
} from "@baocode/kernel-sdk";

const BINARY = "vibe-acp";
const INSTALL_COMMAND = "uv tool install --python 3.14 mistral-vibe";
const LOGIN_HINT =
  "Run `vibe` in a terminal to complete setup, or set MISTRAL_API_KEY.";
const HOMEPAGE = "https://github.com/mistralai/mistral-vibe";
const EXTRA_DIRS = ["~/.mistral/bin"];

export const MISTRAL_VIBE_CAPABILITIES = [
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
  return apiKey ? { MISTRAL_API_KEY: apiKey } : {};
}

export default createAcpKernel({
  id: "mistral-vibe",
  binary: BINARY,
  args: [],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...MISTRAL_VIBE_CAPABILITIES],
  env: buildEnv,
  resolveLaunch(ctx, cwd) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string"
        ? ctx.config.binaryPath
        : undefined;
    const command = findExecutable(BINARY, {
      configuredPath,
      env: ctx.env,
      extraDirs: EXTRA_DIRS,
    });
    if (!command) {
      throw new Error(`${BINARY} not found. Install with: ${INSTALL_COMMAND}`);
    }
    const extra = parseCliArgs(
      typeof ctx.config.extraArgs === "string"
        ? ctx.config.extraArgs
        : undefined,
    );
    return {
      command,
      args: extra,
      cwd,
      env: buildEnv(ctx),
    };
  },
});
