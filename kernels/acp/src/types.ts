import type {
  HealthCheckResult,
  KernelCapability,
  KernelCommand,
  KernelHostContext,
  KernelOption,
  KernelStatePatch,
  ProjectRecord,
} from "@baocode/kernel-sdk";

export type AcpLaunchPurpose = "session" | "catalog" | "health";

export interface AcpLaunchSpec {
  command: string;
  args: string[];
  env?: Record<string, string | undefined>;
  cwd?: string;
}

export interface AcpKernelOptions {
  id: string;
  binary: string;
  args?: string[];
  alternateBinaries?: string[];
  binaryConfigKey?: string;
  argsConfigKey?: string;
  installCommand?: string;
  loginHint?: string;
  homepage?: string;
  env?: (ctx: KernelHostContext) => Record<string, string | undefined>;
  resolveLaunch?: (
    ctx: KernelHostContext,
    cwd: string,
    settings: Record<string, string>,
    purpose?: AcpLaunchPurpose,
  ) => Promise<AcpLaunchSpec> | AcpLaunchSpec;
  defaultModes?: KernelOption[];
  defaultModels?: KernelOption[];
  defaultCommands?: KernelCommand[];
  versionArgs?: string[];
  listSessions?: (
    ctx: KernelHostContext,
    cwd?: string,
  ) => Promise<ProjectRecord[]>;
  checkAuth?: (
    ctx: KernelHostContext,
    executable: string,
  ) => Promise<HealthCheckResult | null>;
  capabilities?: KernelCapability[];
  parseConfigOptions?: (raw: unknown) => Partial<KernelStatePatch>;
  initClientInfo?: { name: string; version: string };
  skipBriefInjection?: boolean;
  skipMcpServers?: boolean;
  protocolMode?: "events" | "claude-stream";
  /** Silence threshold (ms) before an active turn without running tools is treated as stalled. */
  stallAfterMs?: number;
  /** Silence threshold (ms) before an active turn with running tools/terminals is treated as stalled. */
  toolStallAfterMs?: number;
  /** Watchdog poll interval (ms) during an active turn. */
  stallCheckEveryMs?: number;
  /** Wall-clock jump tolerance (ms) used to ignore OS sleep/wake gaps. */
  sleepToleranceMs?: number;
  /** Grace window (ms) after `session/cancel` before force-closing a stuck ACP client. */
  cancelGraceMs?: number;
}

export type AcpPermissionOptionKind =
  | "allow_once"
  | "allow_always"
  | "reject_once"
  | "reject_always";

export interface AcpPermissionOption {
  optionId: string;
  name: string;
  kind?: AcpPermissionOptionKind | string;
}

export interface AcpClientOptions {
  command: string;
  args: string[];
  cwd?: string;
  env?: Record<string, string | undefined>;
  defaultTimeoutMs?: number;
  maxStderrLines?: number;
  onRequest?: (
    method: string,
    params: Record<string, unknown>,
  ) => Promise<unknown> | unknown;
  onNotification?: (method: string, params: Record<string, unknown>) => void;
  onRawNotification?: (method: string, params: Record<string, unknown>) => void;
  onLog?: (level: "debug" | "info" | "warn" | "error", message: string) => void;
}

export interface AcpRequestOptions {
  /** Override timeout in milliseconds. Pass `0` to disable timeout. */
  timeoutMs?: number;
}
