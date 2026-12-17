import { createAcpKernel } from "@baocode/kernel-acp";
import { findExecutable, parseCliArgs } from "@baocode/kernel-sdk";

const BINARY = "qwen";
const INSTALL_COMMAND = "npm install -g @qwen-code/qwen-code";
const LOGIN_HINT =
  "Run `qwen` in a terminal to sign in with Qwen OAuth, or configure your model provider API key.";
const HOMEPAGE = "https://github.com/QwenLM/qwen-code";

export const QWEN_CODE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

export default createAcpKernel({
  id: "qwen-code",
  binary: BINARY,
  args: ["--acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...QWEN_CODE_CAPABILITIES],
  resolveLaunch(ctx, cwd) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string"
        ? ctx.config.binaryPath
        : undefined;
    const command = findExecutable(BINARY, { configuredPath, env: ctx.env });
    if (!command) {
      throw new Error(`${BINARY} not found. Install with: ${INSTALL_COMMAND}`);
    }
    const acpFlag =
      ctx.config.useLegacyAcpFlag === true ? "--experimental-acp" : "--acp";
    const extra = parseCliArgs(
      typeof ctx.config.extraArgs === "string"
        ? ctx.config.extraArgs
        : undefined,
    );
    return {
      command,
      args: [acpFlag, ...extra],
      cwd,
    };
  },
});
