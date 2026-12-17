import { createAcpKernel } from "@baocode/kernel-acp";
import {
  findExecutable,
  parseCliArgs,
  type KernelHostContext,
} from "@baocode/kernel-sdk";

const BINARY = "auggie";
const INSTALL_COMMAND = "npm install -g @augmentcode/auggie";
const LOGIN_HINT =
  "Run `auggie login` (or `auggie auth login` on v1.x) in a terminal, or configure AUGMENT_SESSION_AUTH.";
const HOMEPAGE = "https://augmentcode.com";

export const AUGGIE_CAPABILITIES = [
  "model",
  "mode",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function buildEnv(ctx: KernelHostContext): Record<string, string | undefined> {
  const sessionAuth = ctx.secrets.sessionAuth?.trim();
  return sessionAuth ? { AUGMENT_SESSION_AUTH: sessionAuth } : {};
}

export default createAcpKernel({
  id: "auggie",
  binary: BINARY,
  args: ["--acp"],
  binaryConfigKey: "binaryPath",
  argsConfigKey: "extraArgs",
  installCommand: INSTALL_COMMAND,
  loginHint: LOGIN_HINT,
  homepage: HOMEPAGE,
  versionArgs: ["--version"],
  capabilities: [...AUGGIE_CAPABILITIES],
  env: buildEnv,
  resolveLaunch(ctx, cwd, settings) {
    const configuredPath =
      typeof ctx.config.binaryPath === "string"
        ? ctx.config.binaryPath
        : undefined;
    const command = findExecutable(BINARY, { configuredPath, env: ctx.env });
    if (!command) {
      throw new Error(`${BINARY} not found. Install with: ${INSTALL_COMMAND}`);
    }
    const args: string[] = ["--acp"];
    if (cwd) {
      args.push("-w", cwd);
    }
    const model =
      settings.model?.trim() ||
      (typeof ctx.config.model === "string" ? ctx.config.model.trim() : "");
    if (model) {
      args.push("--model", model);
    }
    if (ctx.config.askOnly === true) {
      args.push("--ask");
    }
    const tokenFile =
      typeof ctx.config.tokenFile === "string"
        ? ctx.config.tokenFile.trim()
        : "";
    if (tokenFile) {
      args.push("--augment-token-file", tokenFile);
    }
    args.push(
      ...parseCliArgs(
        typeof ctx.config.extraArgs === "string"
          ? ctx.config.extraArgs
          : undefined,
      ),
    );
    return {
      command,
      args,
      cwd,
      env: buildEnv(ctx),
    };
  },
});
