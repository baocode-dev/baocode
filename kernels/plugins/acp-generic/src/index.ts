import { createAcpKernel, type AcpLaunchSpec } from "@baocode/kernel-acp";
import { findExecutable, parseCliArgs, type KernelHostContext } from "@baocode/kernel-sdk";

const HOMEPAGE = "https://agentclientprotocol.com";
const CONFIGURE_MESSAGE = "Configure the ACP command in Customize → Plugins";

export const ACP_GENERIC_CAPABILITIES = [
  "model",
  "mode",
  "effort",
  "commands",
  "context",
  "images",
  "watchEdits",
  "catalog",
] as const;

function readCommand(ctx: KernelHostContext): string | undefined {
  const raw = ctx.config.command;
  return typeof raw === "string" && raw.trim().length > 0 ? raw.trim() : undefined;
}

export function parseEnvJson(
  raw: unknown,
): { ok: true; env: Record<string, string> } | { ok: false; error: string } {
  if (raw === undefined || raw === null) {
    return { ok: true, env: {} };
  }
  if (typeof raw !== "string") {
    return { ok: false, error: "envJson must be a JSON object string." };
  }
  const trimmed = raw.trim();
  if (trimmed.length === 0) {
    return { ok: true, env: {} };
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(trimmed);
  } catch (err) {
    return {
      ok: false,
      error: err instanceof Error ? err.message : "Invalid JSON.",
    };
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    return {
      ok: false,
      error: "Expected a JSON object mapping variable names to strings.",
    };
  }
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(parsed as Record<string, unknown>)) {
    if (key.length === 0 || key.includes("\0") || key.includes("=")) {
      return { ok: false, error: `Invalid environment variable name "${key}".` };
    }
    if (typeof value !== "string") {
      return {
        ok: false,
        error: `Environment variable "${key}" must have a string value.`,
      };
    }
    env[key] = value;
  }
  return { ok: true, env };
}

function resolveGenericLaunch(ctx: KernelHostContext, cwd: string): AcpLaunchSpec {
  const command = readCommand(ctx);
  if (!command) {
    throw new Error(CONFIGURE_MESSAGE);
  }
  const envResult = parseEnvJson(ctx.config.envJson);
  if (!envResult.ok) {
    throw new Error(`Invalid envJson: ${envResult.error}`);
  }
  const executable = findExecutable(command, {
    configuredPath: command,
    env: { ...ctx.env, ...envResult.env },
  });
  if (!executable) {
    throw new Error(`${command} not found`);
  }
  const args = parseCliArgs(
    typeof ctx.config.args === "string" ? ctx.config.args : undefined,
  );
  return {
    command: executable,
    args,
    cwd,
    env: envResult.env,
  };
}

export default createAcpKernel({
  id: "acp-generic",
  binary: "",
  binaryConfigKey: "command",
  argsConfigKey: "args",
  homepage: HOMEPAGE,
  loginHint: CONFIGURE_MESSAGE,
  versionArgs: ["--version"],
  capabilities: [...ACP_GENERIC_CAPABILITIES],
  env(ctx) {
    const parsed = parseEnvJson(ctx.config.envJson);
    return parsed.ok ? parsed.env : {};
  },
  resolveLaunch: resolveGenericLaunch,
});
