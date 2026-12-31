import { existsSync } from "node:fs";
import {
  defineKernel,
  type AuxiliaryPromptParams,
  type CredentialSyncResult,
  type HealthCheckResult,
  type KernelCapability,
  type KernelDefinition,
  type KernelHostContext,
  type KernelSessionContext,
  type LocalizedText,
  type ModelListResult,
  type PluginAccountActionResult,
  type PluginAccountSelectParams,
  type PluginAccountSelectResult,
  type PluginAccountsSnapshot,
  type PluginActionResult,
  type PluginQuotaSnapshot,
  type PluginStatusPanel,
} from "@baocode/kernel-sdk";
import { maskEmail } from "./credentials.ts";
import { generateAgyImage } from "./image_generation.ts";
import {
  AgyRuntimeManager,
  AgyUnavailable,
  type AgyRuntimeOptions,
} from "./runtime.ts";
import { buildAgyQuotaSnapshot, toModelListResult } from "./status.ts";
import {
  readSwarmSnapshotSync,
  readSwarmWorkerTranscript,
} from "./swarm_watcher.ts";
import {
  AgyTransport,
  runAgyAuxiliaryPrompt,
  type AgyTransportTimings,
  type RunAuxiliaryPromptOptions,
} from "./transport.ts";

export const ANTIGRAVITY_CAPABILITIES: readonly KernelCapability[] = [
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
];

function t(en: string, zh: string, vi: string): LocalizedText {
  return { en, zh, vi };
}

const SIGN_IN_REQUIRED_TEXT: LocalizedText = t(
  "Sign in to Antigravity in Plugins → Antigravity.",
  "请在「插件 → Antigravity」中登录。",
  "Hãy đăng nhập Antigravity trong Plugin → Antigravity.",
);

function errorMessage(err: unknown): string {
  if (err instanceof AgyUnavailable) {
    if (err.signIn) {
      return "Sign in to Antigravity in Plugins → Antigravity.";
    }
    return err.toString();
  }
  return err instanceof Error ? err.message : String(err);
}

function localizedErrorMessage(err: unknown): LocalizedText {
  if (err instanceof AgyUnavailable && err.signIn) {
    return SIGN_IN_REQUIRED_TEXT;
  }
  return errorMessage(err);
}

function isAbortError(err: unknown): boolean {
  return (
    err instanceof Error &&
    (err.name === "AbortError" || err.message.toLowerCase().includes("cancel"))
  );
}

/** Structural subset of `AgyRuntimeManager` used by the plugin entrypoint (supports mocking in tests). */
export type AntigravityRuntimeLike = Pick<
  AgyRuntimeManager,
  | "brainDir"
  | "home"
  | "root"
  | "isApiKeyMode"
  | "handleAuthConfigChanged"
  | "version"
  | "latestVersion"
  | "install"
  | "start"
  | "warm"
  | "dropSpare"
  | "models"
  | "cachedModels"
  | "signedInAccount"
  | "quota"
  | "cachedQuota"
  | "signIn"
  | "signOut"
  | "deleteSession"
  | "syncCredentials"
  | "stopAll"
  | "exportLocalCredentials"
  | "getStatus"
  | "getAccounts"
  | "addAccount"
  | "activateAccount"
  | "removeAccount"
  | "setAccountEnabled"
  | "renameAccount"
  | "reorderAccounts"
  | "setBalanceStrategy"
  | "refreshAccountQuota"
  | "selectAccount"
  | "prepareSessionAccount"
  | "ensureTurnAccount"
  | "failoverAccount"
> & {
  handleCliConfigChanged?: () => void;
};

export interface CreateAntigravityKernelOptions {
  /** Override runtime instantiation (primarily for tests). */
  createRuntime?: (
    ctx: KernelHostContext,
    opts?: AgyRuntimeOptions,
  ) => AntigravityRuntimeLike;
  /** Default options forwarded to `AgyRuntimeManager`. */
  runtimeOptions?: AgyRuntimeOptions;
  /** Timing overrides forwarded to every `AgyTransport` session. */
  timings?: AgyTransportTimings;
  /** Timeout overrides forwarded to `runAgyAuxiliaryPrompt`. */
  auxiliaryOptions?: RunAuxiliaryPromptOptions;
}

/**
 * Builds the `@baocode/kernel-antigravity` Wire Protocol v2 plugin definition.
 */
export function createAntigravityKernel(
  options: CreateAntigravityKernelOptions = {},
): KernelDefinition {
  let runtime: AntigravityRuntimeLike | null = null;
  let unsubConfig: (() => void) | null = null;
  let lastBinaryPath: string | null = null;
  let lastPreferSystemCli = false;
  let lastProxyKey = "";
  let lastAuthKey = "";

  const authConfigKey = (
    config: Record<string, unknown>,
    secrets: Record<string, string>,
  ): string =>
    JSON.stringify({
      authMode: config.authMode === "apiKey" ? "apiKey" : "oauth",
      apiBaseUrl:
        typeof config.apiBaseUrl === "string" ? config.apiBaseUrl.trim() : "",
      apiKey: typeof secrets.apiKey === "string" ? secrets.apiKey.trim() : "",
    });

  const ensureRuntime = (ctx: KernelHostContext): AntigravityRuntimeLike => {
    if (runtime) return runtime;
    if (!options.runtimeOptions?.root && !ctx.dataDir?.trim()) {
      throw new Error(
        "Antigravity plugin is not initialized yet (missing dataDir).",
      );
    }
    const factory =
      options.createRuntime ??
      ((hostCtx, opts) => new AgyRuntimeManager(hostCtx, opts));
    runtime = factory(ctx, options.runtimeOptions);
    lastBinaryPath =
      typeof ctx.config.binaryPath === "string" ? ctx.config.binaryPath : null;
    lastPreferSystemCli = Boolean(ctx.config.preferSystemCli);
    lastProxyKey = JSON.stringify(ctx.proxyEnv ?? {});
    lastAuthKey = authConfigKey(ctx.config ?? {}, ctx.secrets ?? {});
    if (typeof ctx.onConfigUpdated === "function") {
      unsubConfig = ctx.onConfigUpdated((update) => {
        const nextBinary =
          typeof update.config.binaryPath === "string"
            ? update.config.binaryPath
            : null;
        const nextPreferSystemCli = Boolean(update.config.preferSystemCli);
        const nextProxyKey = JSON.stringify(update.proxyEnv ?? {});
        const nextAuthKey = authConfigKey(
          update.config ?? {},
          update.secrets ?? {},
        );
        const cliChanged =
          nextBinary !== lastBinaryPath ||
          nextPreferSystemCli !== lastPreferSystemCli;
        const authChanged = nextAuthKey !== lastAuthKey;
        const proxyChanged = nextProxyKey !== lastProxyKey;
        if (cliChanged || proxyChanged || authChanged) {
          lastBinaryPath = nextBinary;
          lastPreferSystemCli = nextPreferSystemCli;
          lastProxyKey = nextProxyKey;
          lastAuthKey = nextAuthKey;
          let handled = false;
          if (cliChanged && typeof runtime?.handleCliConfigChanged === "function") {
            runtime.handleCliConfigChanged();
            handled = true;
          }
          if (authChanged && typeof runtime?.handleAuthConfigChanged === "function") {
            runtime.handleAuthConfigChanged();
            handled = true;
          }
          if (!handled) {
            runtime?.dropSpare();
          }
          if (proxyChanged) {
            for (const transport of new Set(AgyTransport.running.values())) {
              transport.recycleForProxyChange();
            }
          }
        }
      });
    }
    return runtime;
  };

  return defineKernel({
    capabilities: [...ANTIGRAVITY_CAPABILITIES],

    initialize(ctx: KernelHostContext): void {
      ensureRuntime(ctx);
    },

    async shutdown(): Promise<void> {
      unsubConfig?.();
      unsubConfig = null;
      const live = new Set(AgyTransport.running.values());
      await Promise.allSettled([...live].map((transport) => transport.end()));
      AgyTransport.running.clear();
      const activeRuntime = runtime;
      runtime = null;
      if (activeRuntime) {
        await activeRuntime.stopAll();
      }
    },

    async checkHealth(ctx: KernelHostContext): Promise<HealthCheckResult> {
      const rt = ensureRuntime(ctx);
      try {
        const version = await rt.version();
        if (!version) {
          return {
            status: "failed",
            message: "Antigravity is not installed",
            detail: "Install it in Plugins → Antigravity.",
          };
        }
        return {
          status: "ready",
          version,
        };
      } catch (err) {
        return {
          status: "failed",
          message: errorMessage(err),
        };
      }
    },

    async getStatus(
      ctx: KernelHostContext,
      opts?: { refresh?: boolean },
    ): Promise<PluginStatusPanel> {
      const rt = ensureRuntime(ctx);
      return rt.getStatus(opts);
    },

    async runAction(
      ctx: KernelHostContext,
      actionId: string,
      params: Record<string, unknown>,
      signal: AbortSignal,
    ): Promise<PluginActionResult> {
      const rt = ensureRuntime(ctx);
      // Internal image-provider action, not a button on the plugin status panel.
      if (actionId === "generateImage") return generateAgyImage(rt, params, signal);
      try {
        switch (actionId) {
          case "install":
          case "update": {
            // `AgyRuntimeManager.install` emits rich localized action progress itself.
            const onProgress =
              rt instanceof AgyRuntimeManager
                ? undefined
                : (progress: number) => {
                    ctx.reportActionProgress(
                      actionId,
                      Number.isFinite(progress) ? progress : null,
                    );
                  };
            const build = await rt.install(onProgress, signal);
            ctx.reportActionProgress(actionId, 1);
            return {
              ok: true,
              message:
                actionId === "update"
                  ? t(
                      `Updated Antigravity to ${build.version}.`,
                      `已将 Antigravity 更新至 ${build.version}。`,
                      `Đã cập nhật Antigravity lên ${build.version}.`,
                    )
                  : t(
                      `Installed Antigravity ${build.version}.`,
                      `已安装 Antigravity ${build.version}。`,
                      `Đã cài đặt Antigravity ${build.version}.`,
                    ),
              refreshStatus: true,
              refreshModels: true,
              data: { version: build.version },
            };
          }

          case "checkUpdate": {
            const [current, latest] = await Promise.all([
              rt.version(),
              rt.latestVersion(signal),
            ]);
            const upToDate = current !== null && current === latest;
            return {
              ok: true,
              message: upToDate
                ? t(
                    `Antigravity ${latest} is up to date.`,
                    `Antigravity ${latest} 已是最新版本。`,
                    `Antigravity ${latest} đã là phiên bản mới nhất.`,
                  )
                : t(
                    `Antigravity ${latest} is available.`,
                    `发现新版本 Antigravity ${latest}。`,
                    `Đã có phiên bản mới Antigravity ${latest}.`,
                  ),
              refreshStatus: true,
              data: { version: current, latestVersion: latest, upToDate },
            };
          }

          case "signIn": {
            await rt.signIn(signal);
            const account = rt.signedInAccount;
            const masked = account ? maskEmail(account) : null;
            return {
              ok: true,
              message: masked
                ? t(
                    `Signed in as ${masked}.`,
                    `已登录：${masked}。`,
                    `Đã đăng nhập với ${masked}.`,
                  )
                : t(
                    "Signed in to Antigravity.",
                    "已登录 Antigravity。",
                    "Đã đăng nhập Antigravity.",
                  ),
              refreshStatus: true,
              refreshModels: true,
              refreshQuota: true,
            };
          }

          case "signOut": {
            await rt.signOut();
            rt.dropSpare();
            return {
              ok: true,
              message: t(
                "Signed out of Antigravity.",
                "已退出 Antigravity 登录。",
                "Đã đăng xuất khỏi Antigravity.",
              ),
              refreshStatus: true,
              refreshModels: true,
              refreshQuota: true,
            };
          }

          case "refreshModels": {
            const models = await rt.models({ refresh: true });
            return {
              ok: true,
              message: t(
                `Loaded ${models.length} models.`,
                `已加载 ${models.length} 个模型。`,
                `Đã tải ${models.length} mô hình.`,
              ),
              refreshStatus: true,
              refreshModels: true,
              data: { count: models.length },
            };
          }

          case "refreshQuota": {
            const quota = await rt.quota({ refresh: true });
            return {
              ok: true,
              message: t(
                "Usage refreshed.",
                "用量已刷新。",
                "Đã làm mới hạn mức.",
              ),
              refreshStatus: true,
              refreshQuota: true,
              data: { groups: quota.groups.length },
            };
          }

          case "syncCredentials": {
            const res = await rt.syncCredentials(undefined, { explicit: true });
            const masked = res.account ? maskEmail(res.account) : null;
            return {
              ok: true,
              message: res.switched
                ? masked
                  ? t(
                      `Switched account to ${masked}.`,
                      `已切换账号至 ${masked}。`,
                      `Đã chuyển tài khoản sang ${masked}.`,
                    )
                  : t(
                      "Account switched.",
                      "账号已切换。",
                      "Đã chuyển tài khoản.",
                    )
                : res.changed
                  ? t(
                      "Credentials synced.",
                      "凭据已同步。",
                      "Đã đồng bộ thông tin đăng nhập.",
                    )
                  : t(
                      "Credentials are already up to date.",
                      "凭据已是最新。",
                      "Thông tin đăng nhập đã là mới nhất.",
                    ),
              refreshStatus: true,
              refreshModels: Boolean(res.changed),
              refreshQuota: Boolean(res.changed),
              data: res,
            };
          }

          default:
            return {
              ok: false,
              message: t(
                `Unknown action: ${actionId}`,
                `未知操作：${actionId}`,
                `Thao tác không xác định: ${actionId}`,
              ),
            };
        }
      } catch (err) {
        if (signal.aborted || isAbortError(err)) {
          return {
            ok: false,
            message: t("Cancelled.", "已取消。", "Đã hủy."),
            refreshStatus: true,
          };
        }
        return {
          ok: false,
          message: localizedErrorMessage(err),
          refreshStatus: true,
        };
      }
    },

    async getModels(
      ctx: KernelHostContext,
      opts?: { refresh?: boolean },
    ): Promise<ModelListResult> {
      const rt = ensureRuntime(ctx);
      const models = await rt.models({ refresh: opts?.refresh === true });
      return toModelListResult(models, rt.signedInAccount);
    },

    async getQuota(
      ctx: KernelHostContext,
      opts?: { refresh?: boolean },
    ): Promise<PluginQuotaSnapshot> {
      const rt = ensureRuntime(ctx);
      const quota = await rt.quota({ refresh: opts?.refresh === true });
      return buildAgyQuotaSnapshot(quota, rt.signedInAccount);
    },

    accounts: {
      async list(
        ctx: KernelHostContext,
        opts?: { refresh?: boolean },
      ): Promise<PluginAccountsSnapshot> {
        const rt = ensureRuntime(ctx);
        return rt.getAccounts(opts);
      },

      async add(
        ctx: KernelHostContext,
        params: Record<string, unknown>,
        signal: AbortSignal,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const label =
            typeof params.label === "string" && params.label.trim().length > 0
              ? params.label.trim()
              : undefined;
          const res = await rt.addAccount(signal, { label });
          const display = res.account?.email
            ? maskEmail(res.account.email)
            : res.account?.label ?? null;
          return {
            ok: true,
            message: display
              ? t(
                  `Added account ${display}.`,
                  `已添加账号：${display}。`,
                  `Đã thêm tài khoản ${display}.`,
                )
              : t(
                  "Added Antigravity account.",
                  "已添加 Antigravity 账号。",
                  "Đã thêm tài khoản Antigravity.",
                ),
            refreshStatus: true,
            refreshModels: true,
            refreshQuota: true,
            accounts: res.accounts,
          };
        } catch (err) {
          if (signal.aborted || isAbortError(err)) {
            return {
              ok: false,
              message: t("Cancelled.", "已取消。", "Đã hủy."),
            };
          }
          return {
            ok: false,
            message: localizedErrorMessage(err),
          };
        }
      },

      async activate(
        ctx: KernelHostContext,
        accountId: string,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.activateAccount(accountId);
          const active = accounts.accounts.find((a) => a.id === accountId);
          const label = active?.label ?? accountId;
          return {
            ok: true,
            message: t(
              `Switched account to ${label}.`,
              `已切换账号至 ${label}。`,
              `Đã chuyển sang tài khoản ${label}.`,
            ),
            refreshStatus: true,
            refreshModels: true,
            refreshQuota: true,
            accounts,
          };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async remove(
        ctx: KernelHostContext,
        accountId: string,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const res = await rt.removeAccount(accountId);
          return {
            ok: true,
            message: t(
              `Removed account ${res.removedLabel}.`,
              `已移除账号 ${res.removedLabel}。`,
              `Đã xóa tài khoản ${res.removedLabel}.`,
            ),
            refreshStatus: true,
            refreshModels: true,
            refreshQuota: true,
            accounts: res.accounts,
          };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async setEnabled(
        ctx: KernelHostContext,
        accountId: string,
        enabled: boolean,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.setAccountEnabled(accountId, enabled);
          return { ok: true, accounts };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async rename(
        ctx: KernelHostContext,
        accountId: string,
        label: string,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.renameAccount(accountId, label);
          return { ok: true, accounts };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async reorder(
        ctx: KernelHostContext,
        order: string[],
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.reorderAccounts(order);
          return { ok: true, accounts };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async refreshQuota(
        ctx: KernelHostContext,
        accountId?: string,
        signal?: AbortSignal,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.refreshAccountQuota(accountId, signal);
          return {
            ok: true,
            message: t(
              "Usage refreshed.",
              "用量已刷新。",
              "Đã làm mới hạn mức.",
            ),
            refreshStatus: true,
            refreshQuota: true,
            accounts,
          };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async setBalance(
        ctx: KernelHostContext,
        strategy: string,
      ): Promise<PluginAccountActionResult> {
        const rt = ensureRuntime(ctx);
        try {
          const accounts = await rt.setBalanceStrategy(strategy);
          return { ok: true, accounts };
        } catch (err) {
          return { ok: false, message: localizedErrorMessage(err) };
        }
      },

      async selectAccount(
        ctx: KernelHostContext,
        params: PluginAccountSelectParams,
      ): Promise<PluginAccountSelectResult> {
        const rt = ensureRuntime(ctx);
        return rt.selectAccount(params);
      },
    },

    async auxiliaryPrompt(
      ctx: KernelHostContext,
      params: AuxiliaryPromptParams,
      signal: AbortSignal,
    ): Promise<{ text: string; usage?: Record<string, unknown> }> {
      const rt = ensureRuntime(ctx);
      return runAgyAuxiliaryPrompt(rt, params, signal, options.auxiliaryOptions);
    },

    async forgetSession(
      ctx: KernelHostContext,
      params: { sessionId: string; remoteSessionId?: string },
    ): Promise<void> {
      const rt = ensureRuntime(ctx);
      await AgyTransport.forget(params.sessionId, rt, {
        remoteSessionId: params.remoteSessionId,
      });
    },

    async syncCredentials(
      ctx: KernelHostContext,
    ): Promise<CredentialSyncResult> {
      const rt = ensureRuntime(ctx);
      return rt.syncCredentials();
    },

    warm(ctx: KernelHostContext): void {
      const rt = ensureRuntime(ctx);
      rt.warm();
    },

    async restoreSwarm(
      ctx: KernelHostContext,
      params: { sessionId: string; remoteSessionId?: string },
    ): Promise<Record<string, unknown> | null> {
      const rt = ensureRuntime(ctx);
      const liveAgyId = AgyTransport.running.get(
        params.sessionId,
      )?.currentAgySessionId;
      const swarmId =
        params.remoteSessionId?.trim() ||
        liveAgyId ||
        params.sessionId.trim();
      if (!swarmId) return null;
      const snapshot = readSwarmSnapshotSync(rt.brainDir, swarmId);
      return snapshot ? snapshot.toJson() : null;
    },

    async readSwarmTranscript(
      ctx: KernelHostContext,
      params: { conversationId: string },
    ): Promise<Record<string, unknown>[]> {
      const rt = ensureRuntime(ctx);
      const steps = await readSwarmWorkerTranscript(
        rt.brainDir,
        params.conversationId,
      );
      return steps.map((step) => step.toJson());
    },

    async exportLocalCredentials(
      ctx: KernelHostContext,
    ): Promise<Record<string, unknown> | null> {
      const rt = ensureRuntime(ctx);
      return rt.exportLocalCredentials();
    },

    async createSession(ctx: KernelSessionContext): Promise<AgyTransport> {
      const rt = ensureRuntime(ctx.host);
      const cwd = ctx.cwd;
      if (cwd && !existsSync(cwd)) {
        throw new Error(`The folder ${cwd} is gone`);
      }
      if ((await rt.version()) === null) {
        throw new Error(
          "Antigravity is not installed. Install it in Plugins → Antigravity.",
        );
      }
      if (
        !rt.isApiKeyMode &&
        ctx.accountId &&
        typeof rt.prepareSessionAccount === "function"
      ) {
        const switched = await rt.prepareSessionAccount(ctx.accountId);
        if (switched.switched && switched.toAccount) {
          ctx.emit.accountSwitched({
            account: maskEmail(switched.toAccount),
            fromAccount: switched.fromAccount
              ? maskEmail(switched.fromAccount)
              : null,
            name: "Antigravity",
          });
        }
      }
      return new AgyTransport(ctx, {
        runtime: rt,
        brainDir: rt.brainDir,
        timings: options.timings,
      });
    },
  });
}

export default createAntigravityKernel();
