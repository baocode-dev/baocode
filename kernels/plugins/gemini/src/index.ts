import { createAcpKernel } from "@baocode/kernel-acp";
import { findExecutable, parseCliArgs, type KernelHostContext } from "@baocode/kernel-sdk";

const BINARY = "gemini";
const INSTALL_COMMAND = "npm install -g @google/gemini-cli";
const LOGIN_HINT = "Run `gemini` in a terminal to sign in with Google, or set GEMINI_API_KEY.";
const HOMEPAGE = "https://github.com/google-gemini/gemini-cli";

export const GEMINI_CAPABILITIES = [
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
  return apiKey ? { GEMINI_API_KEY: apiKey } : {};
}

export default createAcpKernel({
  id: "gemini",
  binary: BINARY,
  args: ["--acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...GEMINI_CAPABILITIES],
  env: buildEnv,
  resolveLaunch(ctx, cwd) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string" && ctx.config.binaryPath.trim().length > 0
        ? ctx.config.binaryPath.trim()
        : undefined;
    const command = findExecutable(BINARY, { configuredPath, env: ctx.env });
    if (!command) {
      throw new Error(`${configuredPath ?? BINARY} not found. Install with: ${INSTALL_COMMAND}`);
    }
    const acpFlag = ctx.config.useLegacyAcpFlag === true ? "--experimental-acp" : "--acp";
    const extra = parseCliArgs(
      typeof ctx.config.extraArgs === "string" ? ctx.config.extraArgs : undefined,
    );
    return {
      command,
      args: [acpFlag, ...extra],
      cwd,
      env: buildEnv(ctx),
    };
  },
});
