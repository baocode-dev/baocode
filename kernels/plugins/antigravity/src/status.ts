import type {
  KernelOption,
  LocalizedText,
  ModelListResult,
  PluginActionSpec,
  PluginQuotaBucket,
  PluginQuotaGroup,
  PluginQuotaSnapshot,
  PluginStatusBadge,
  PluginStatusCard,
  PluginStatusPanel,
  PluginStatusRow,
} from "@baocode/kernel-sdk";
import {
  type AgyModel,
  type AgyQuota,
  type AgyQuotaBucket,
  isAgyQuotaEmpty,
} from "./cli.ts";
import { maskEmail } from "./credentials.ts";

export type AgySetupStage =
  | "idle"
  | "checking"
  | "needsInstall"
  | "installing"
  | "needsSignIn"
  | "signingIn"
  | "ready"
  | "error";

export type AgyCliSource = "managed" | "system" | "custom" | "none";

export interface AgyStatusState {
  version: string | null;
  latestVersion?: string | null;
  checked?: boolean;
  installing?: boolean;
  /** Download/install progress in `[0, 1]`, or `null` when indeterminate. */
  installProgress?: number | null;
  installMessage?: LocalizedText | null;
  /** `true` when signed in, `false` when known signed out, `null`/`undefined` when unknown. */
  signedIn?: boolean | null;
  signingIn?: boolean;
  account?: string | null;
  modelsCount?: number;
  models?: readonly AgyModel[] | null;
  quota?: AgyQuota | null;
  refreshingModels?: boolean;
  refreshingQuota?: boolean;
  checkingUpdate?: boolean;
  syncingCredentials?: boolean;
  /** Account/auth/model error shown on the Account or API Key card. */
  error?: string | null;
  /** CLI install/update/check error scoped strictly to the CLI card. */
  cliError?: string | null;
  quotaError?: string | null;
  isRemote?: boolean;
  hostName?: string | null;
  binaryPathOverride?: string | null;
  /** Which CLI binary source is currently active. */
  cliSource?: AgyCliSource;
  /** Resolved path of the active CLI executable when detected. */
  resolvedExecutablePath?: string | null;
  preferSystemCli?: boolean;
  authMode?: "oauth" | "apiKey";
  apiKeyConfigured?: boolean;
  apiBaseUrl?: string | null;
  now?: Date;
}

function t(en: string, zh: string, vi: string): Record<string, string> {
  return { en, zh, vi };
}

function formatEffortLabel(effort: string): string {
  if (!effort) return effort;
  if (effort.toLowerCase() === "xhigh") return "XHigh";
  return effort[0]!.toUpperCase() + effort.slice(1);
}

/** Converts Antigravity models into the Wire Protocol v2 `ModelListResult`. */
export function toModelListResult(
  models: readonly AgyModel[],
  account?: string | null,
): ModelListResult {
  const options: KernelOption[] = [];
  const effortsByModel: Record<string, KernelOption[]> = {};
  for (const model of models) {
    options.push({ id: model.id, label: model.label });
    if (model.efforts.length > 0) {
      effortsByModel[model.id] = model.efforts.map((effort) => ({
        id: effort,
        label: formatEffortLabel(effort),
      }));
    }
  }
  return {
    models: options,
    effortsByModel,
    defaultEfforts: [],
    account: account ?? null,
  };
}

/** Localized display label for a quota bucket window (`5h`, `daily`, `weekly`). */
export function formatQuotaWindowLabel(bucket: AgyQuotaBucket): LocalizedText {
  switch (bucket.window.toLowerCase().trim()) {
    case "5h":
    case "five_hour":
      return t("5 hours", "5 小时", "5 giờ");
    case "daily":
    case "24h":
    case "1d":
      return t("1 day", "1 天", "1 ngày");
    case "weekly":
    case "7d":
      return t("Weekly", "每周", "Hàng tuần");
    default: {
      const w = bucket.window.trim();
      return w || bucket.name || t("Quota", "额度", "Hạn mức");
    }
  }
}

/** Converts an {@link AgyQuota} snapshot into a Wire Protocol v2 `PluginQuotaSnapshot`. */
export function buildAgyQuotaSnapshot(
  quota: AgyQuota,
  account?: string | null,
): PluginQuotaSnapshot {
  const groups: PluginQuotaGroup[] = quota.groups.map((group) => ({
    name: group.name,
    description: group.description,
    buckets: group.buckets.map(
      (bucket): PluginQuotaBucket => ({
        id: bucket.id,
        window: bucket.window,
        name: formatQuotaWindowLabel(bucket),
        remainingFraction: bucket.remainingFraction,
        resetTime: bucket.resetTime ? bucket.resetTime.toISOString() : null,
        description: bucket.description,
      }),
    ),
  }));
  const trimmedAccount = account?.trim();
  return {
    account: trimmedAccount ? maskEmail(trimmedAccount) : null,
    updatedAt: quota.fetchedAt.getTime(),
    groups,
  };
}

function resolveSetupStage(state: AgyStatusState): AgySetupStage {
  if (state.installing) return "installing";
  if (state.signingIn) return "signingIn";
  if (state.checked === false) return "checking";
  if ((state.cliError?.trim() || state.error?.trim()) && state.version === null) {
    return "error";
  }
  if (state.version === null) return "needsInstall";
  if (state.authMode === "apiKey") {
    if (!state.apiKeyConfigured) return "needsSignIn";
    if (state.error?.trim()) return "error";
    return "ready";
  }
  if (state.signedIn === false) return "needsSignIn";
  if (state.signedIn === true) return "ready";
  if (state.error?.trim()) return "error";
  return "idle";
}

function buildSetupMessage(
  stage: AgySetupStage,
  state: AgyStatusState,
): LocalizedText | undefined {
  const host = state.isRemote && state.hostName?.trim()
    ? state.hostName.trim()
    : null;
  switch (stage) {
    case "checking":
      return t(
        "Checking Antigravity CLI status…",
        "正在检查 Antigravity CLI 状态…",
        "Đang kiểm tra trạng thái Antigravity CLI…",
      );
    case "needsInstall":
      return host
        ? t(
            `Antigravity CLI is not installed on ${host}. Install it directly or transfer it from this device.`,
            `未在 ${host} 上检测到 Antigravity CLI。可尝试直连下载，或在无法直连时由本机下载并传输。`,
            `Antigravity CLI chưa được cài trên ${host}. Có thể tải trực tiếp hoặc tải về máy này rồi chuyển lên.`,
          )
        : t(
            "Antigravity CLI is not installed. Click Install to download the official build.",
            "尚未安装 Antigravity CLI。点击安装以下载官方版本。",
            "Chưa cài đặt Antigravity CLI. Nhấn Cài đặt để tải bản chính thức.",
          );
    case "installing": {
      if (state.installMessage) return state.installMessage;
      const pct =
        typeof state.installProgress === "number" &&
        Number.isFinite(state.installProgress)
          ? Math.max(0, Math.min(100, Math.round(state.installProgress * 100)))
          : null;
      if (host) {
        return pct !== null
          ? t(
              `Installing Antigravity CLI on ${host}… ${pct}%`,
              `正在 ${host} 上安装 Antigravity CLI… ${pct}%`,
              `Đang cài Antigravity CLI trên ${host}… ${pct}%`,
            )
          : t(
              `Installing Antigravity CLI on ${host}…`,
              `正在 ${host} 上安装 Antigravity CLI…`,
              `Đang cài Antigravity CLI trên ${host}…`,
            );
      }
      return pct !== null
        ? t(
            `Installing… ${pct}%`,
            `正在安装… ${pct}%`,
            `Đang cài đặt… ${pct}%`,
          )
        : t("Installing…", "正在安装…", "Đang cài đặt…");
    }
    case "needsSignIn":
      if (state.authMode === "apiKey") {
        return t(
          "Configure your Gemini API Key below to use API Key / custom gateway mode.",
          "请在下方配置 Gemini API Key 以使用 API Key / 自定义网关模式。",
          "Hãy cấu hình Gemini API Key bên dưới để dùng chế độ API Key / cổng tùy chỉnh.",
        );
      }
      return host
        ? t(
            `Antigravity CLI on ${host} is not signed in. Sign in with Google in your browser to continue.`,
            `${host} 上的 Antigravity CLI 尚未登录。在浏览器中完成 Google 授权后即可继续对话。`,
            `Antigravity CLI trên ${host} chưa đăng nhập. Mở trang đăng nhập Google trong trình duyệt để tiếp tục.`,
          )
        : t(
            "Sign in with your Google account to use Antigravity.",
            "请登录 Google 账号以使用 Antigravity。",
            "Đăng nhập bằng tài khoản Google để sử dụng Antigravity.",
          );
    case "signingIn":
      return t(
        "Waiting for Google sign-in in the browser…",
        "等待浏览器完成 Google 登录…",
        "Đang chờ đăng nhập Google trong trình duyệt…",
      );
    case "error": {
      const msg =
        state.version === null
          ? state.cliError?.trim() || state.error?.trim()
          : state.error?.trim();
      if (msg) return msg;
      return host
        ? t(
            `Antigravity on ${host} is unavailable.`,
            `${host} 上的 Antigravity 暂不可用。`,
            `Antigravity trên ${host} không khả dụng.`,
          )
        : t(
            "Antigravity is unavailable.",
            "Antigravity 暂不可用。",
            "Antigravity không khả dụng.",
          );
    }
    case "ready":
      return undefined;
    case "idle":
      return undefined;
  }
}

/**
 * Builds the rich trilingual `PluginStatusPanel` matching `AgySettingsGroup`
 * and driving `RemotePluginSetupCard` via `setupStage`.
 */
export function buildAgyStatusPanel(state: AgyStatusState): PluginStatusPanel {
  const version = state.version;
  const latest = state.latestVersion ?? null;
  const isExternalCli =
    state.cliSource === "system" ||
    state.cliSource === "custom" ||
    Boolean(state.binaryPathOverride?.trim()) ||
    version === "system" ||
    version === "custom";
  const outdated =
    version !== null &&
    latest !== null &&
    version !== "system" &&
    version !== "custom" &&
    latest !== version;
  const canManagedUpdate = version !== null && outdated && !isExternalCli;
  const rawAccount = state.account?.trim() ?? "";
  const maskedAccount = rawAccount ? maskEmail(rawAccount) : null;
  const modelsCount =
    state.modelsCount !== undefined
      ? state.modelsCount
      : (state.models?.length ?? 0);
  const stage = resolveSetupStage(state);
  const setupMessage = buildSetupMessage(stage, state);
  const busy = Boolean(state.installing || state.signingIn);
  const cliErrorText =
    state.cliError?.trim() ||
    (version === null ? state.error?.trim() : "") ||
    "";

  // --- CLI Card ---
  const cliRows: PluginStatusRow[] = [];
  let cliBadge: PluginStatusBadge;
  if (state.installing) {
    cliBadge = {
      label: t("Installing", "安装中", "Đang cài"),
      tone: "accent",
    };
  } else if (version !== null) {
    cliBadge = outdated
      ? {
          label: t("Update available", "有新版本", "Có bản cập nhật"),
          tone: "warning",
        }
      : {
          label: t("Installed", "已安装", "Đã cài đặt"),
          tone: "success",
        };
  } else if (state.checked === false) {
    cliBadge = {
      label: t("Checking", "检查中", "Đang kiểm tra"),
      tone: "neutral",
    };
  } else {
    cliBadge = {
      label: t("Not installed", "未安装", "Chưa cài đặt"),
      tone: "warning",
    };
  }

  cliRows.push({
    label: t("Version", "版本", "Phiên bản"),
    value:
      version !== null
        ? version
        : state.checked === false
          ? t("Checking…", "正在检查…", "Đang kiểm tra…")
          : t("Not installed", "未安装", "Chưa cài đặt"),
    monospace: version !== null,
  });

  if (latest !== null) {
    cliRows.push({
      label: t("Latest", "最新版本", "Mới nhất"),
      value: outdated
        ? t(`Version ${latest} is out`, `有新版本 ${latest}`, `Đã có phiên bản ${latest}`)
        : latest,
      monospace: !outdated,
    });
  }

  if (state.binaryPathOverride?.trim()) {
    cliRows.push({
      label: t("Custom CLI path", "自定义 CLI 路径", "Đường dẫn CLI tùy chỉnh"),
      value: state.binaryPathOverride.trim(),
      monospace: true,
    });
  } else if (
    state.cliSource === "system" &&
    state.resolvedExecutablePath?.trim()
  ) {
    cliRows.push({
      label: t("System CLI", "系统 CLI", "CLI hệ thống"),
      value: state.resolvedExecutablePath.trim(),
      monospace: true,
    });
  }

  const cliActions: PluginActionSpec[] = [];
  if (version === null) {
    cliActions.push({
      id: "install",
      label: t("Install", "安装", "Cài đặt"),
      icon: "cloud-download",
      style: "primary",
      disabled: busy || state.checked === false,
      busyLabel: t("Installing…", "正在安装…", "Đang cài đặt…"),
    });
  } else if (canManagedUpdate) {
    cliActions.push({
      id: "update",
      label: t("Update", "更新", "Cập nhật"),
      icon: "cloud-download",
      style: "primary",
      disabled: busy,
      busyLabel: t("Updating…", "正在更新…", "Đang cập nhật…"),
    });
  } else {
    cliActions.push({
      id: "checkUpdate",
      label: t("Check for updates", "检查更新", "Kiểm tra cập nhật"),
      icon: "refresh",
      style: "default",
      disabled: busy || Boolean(state.checkingUpdate),
      busyLabel: t("Checking…", "正在检查…", "Đang kiểm tra…"),
    });
  }

  const cliBanner: PluginStatusCard["banner"] = cliErrorText
    ? {
        tone: "error" as const,
        message: cliErrorText,
        actions: [
          {
            id:
              version === null
                ? "install"
                : canManagedUpdate
                  ? "update"
                  : "checkUpdate",
            label: t("Retry", "重试", "Thử lại"),
            icon: "refresh",
            style: "primary" as const,
            disabled: busy || Boolean(state.checkingUpdate),
          },
        ],
      }
    : outdated && isExternalCli && latest !== null
      ? {
          tone: "info" as const,
          message: t(
            `Version ${latest} is available. Update your external Antigravity CLI via its original installer (for example, run \`agy\` in a terminal).`,
            `已有新版本 ${latest}。请通过原安装渠道更新当前外部 Antigravity CLI（例如在终端运行 agy 触发自更新）。`,
            `Đã có phiên bản ${latest}. Hãy cập nhật Antigravity CLI bên ngoài qua trình cài đặt gốc (ví dụ chạy agy trong terminal).`,
          ),
        }
      : undefined;

  const cliCard: PluginStatusCard = {
    id: "cli",
    title: "Antigravity CLI",
    subtitle: isExternalCli
      ? t(
          "Using an external Antigravity CLI on this host. Communicates exclusively over the official Agent Client Protocol (ACP).",
          "当前复用本机外部 Antigravity CLI。仅通过官方 ACP 协议通信。",
          "Đang dùng Antigravity CLI bên ngoài trên máy này. Chỉ giao tiếp qua giao thức ACP chính thức.",
        )
      : t(
          "Google's official Antigravity CLI, installed and updated automatically. Communicates exclusively over the official Agent Client Protocol (ACP).",
          "Google 官方的 Antigravity CLI，自动安装并保持最新。仅通过官方 ACP 协议通信。",
          "Antigravity CLI chính thức của Google, được cài đặt và cập nhật tự động. Chỉ giao tiếp qua giao thức ACP chính thức.",
        ),
    badge: cliBadge,
    rows: cliRows,
    ...(state.installing
      ? {
          progress: {
            value:
              typeof state.installProgress === "number" &&
              Number.isFinite(state.installProgress)
                ? Math.max(0, Math.min(1, state.installProgress))
                : null,
            label: setupMessage,
          },
        }
      : {}),
    ...(cliBanner ? { banner: cliBanner } : {}),
    actions: cliActions,
  };

  const cards: PluginStatusCard[] = [cliCard];

  // --- Account & Models Card (when installed) ---
  if (version !== null && state.authMode === "apiKey") {
    const keyConfigured = Boolean(state.apiKeyConfigured);
    const baseUrl = state.apiBaseUrl?.trim() || null;
    const apiKeyBadge: PluginStatusBadge = state.refreshingModels
      ? {
          label: t("Refreshing", "刷新中", "Đang làm mới"),
          tone: "neutral",
        }
      : keyConfigured
        ? {
            label: t("Configured", "已配置", "Đã cấu hình"),
            tone: "success",
          }
        : {
            label: t("API Key required", "未配置密钥", "Cần API Key"),
            tone: "warning",
          };

    const apiKeyRows: PluginStatusRow[] = [
      {
        label: "API Key",
        value: keyConfigured
          ? t("Configured", "已配置", "Đã cấu hình")
          : t("Not set", "未设置", "Chưa thiết lập"),
      },
      {
        label: t("Gateway", "网关地址", "Cổng API"),
        value:
          baseUrl ??
          t(
            "Google Official (Default)",
            "Google 官方（默认）",
            "Chính thức Google (Mặc định)",
          ),
        monospace: baseUrl !== null,
      },
      {
        label: t("Models", "模型", "Mô hình"),
        value: state.refreshingModels
          ? t("Refreshing…", "正在刷新…", "Đang làm mới…")
          : keyConfigured
            ? t(
                `${modelsCount} available`,
                `${modelsCount} 个可用`,
                `${modelsCount} khả dụng`,
              )
            : "0",
      },
    ];

    cards.push({
      id: "account",
      title: t(
        "Gemini API Key",
        "Gemini API Key 认证",
        "Xác thực Gemini API Key",
      ),
      subtitle: t(
        "Authenticating via Gemini API Key. Saved Google accounts remain intact; ACP mode supports built-in Gemini models.",
        "当前使用 Gemini API Key / 自定义网关认证，不影响已保存的 Google 账号；ACP 模式支持内置 Gemini 系列模型。",
        "Đang xác thực bằng Gemini API Key. Tài khoản Google đã lưu không bị ảnh hưởng; chế độ ACP hỗ trợ các mô hình Gemini tích hợp.",
      ),
      badge: apiKeyBadge,
      rows: apiKeyRows,
      ...(state.error?.trim()
        ? {
            banner: {
              tone: "error" as const,
              message: state.error.trim(),
            },
          }
        : {}),
      actions: [
        {
          id: "refreshModels",
          label: t("Refresh models", "刷新模型", "Làm mới mô hình"),
          icon: "refresh",
          style: keyConfigured ? "default" : "primary",
          disabled: busy || !keyConfigured || Boolean(state.refreshingModels),
          busyLabel: t("Refreshing…", "正在刷新…", "Đang làm mới…"),
        },
      ],
    });
  } else if (version !== null) {
    let accountBadge: PluginStatusBadge;
    let accountValue: LocalizedText;
    if (state.signingIn) {
      accountBadge = {
        label: t("Signing in", "登录中", "Đang đăng nhập"),
        tone: "accent",
      };
      accountValue = t(
        "Waiting for the browser…",
        "等待浏览器完成登录…",
        "Đang chờ trình duyệt…",
      );
    } else if (state.signedIn === true) {
      accountBadge = {
        label: t("Signed in", "已登录", "Đã đăng nhập"),
        tone: "success",
      };
      accountValue = maskedAccount
        ? maskedAccount
        : t("Signed in", "已登录", "Đã đăng nhập");
    } else if (state.signedIn === false) {
      accountBadge = {
        label: t("Not signed in", "未登录", "Chưa đăng nhập"),
        tone: "warning",
      };
      accountValue = t("Not signed in", "未登录", "Chưa đăng nhập");
    } else if (state.refreshingModels || state.syncingCredentials) {
      accountBadge = {
        label: t("Checking", "检查中", "Đang kiểm tra"),
        tone: "neutral",
      };
      accountValue = t(
        "Checking account…",
        "正在检查账号状态…",
        "Đang kiểm tra tài khoản…",
      );
    } else {
      accountBadge = {
        label: t("Unknown", "未知", "Chưa rõ"),
        tone: "neutral",
      };
      accountValue = maskedAccount ?? t("Not checked", "未检查", "Chưa kiểm tra");
    }

    const accountRows: PluginStatusRow[] = [
      {
        label: t("Account", "账号", "Tài khoản"),
        value: accountValue,
      },
      {
        label: t("Models", "模型", "Mô hình"),
        value: state.refreshingModels
          ? t("Refreshing…", "正在刷新…", "Đang làm mới…")
          : state.signedIn === true
            ? t(
                `${modelsCount} available`,
                `${modelsCount} 个可用`,
                `${modelsCount} khả dụng`,
              )
            : "0",
      },
    ];

    const accountActions: PluginActionSpec[] = [];
    if (state.signedIn === true) {
      accountActions.push(
        {
          id: "refreshModels",
          label: t("Refresh models", "刷新模型", "Làm mới mô hình"),
          icon: "refresh",
          style: "default",
          disabled: busy || Boolean(state.refreshingModels),
          busyLabel: t("Refreshing…", "正在刷新…", "Đang làm mới…"),
        },
        {
          id: "syncCredentials",
          label: t("Sync", "同步凭据", "Đồng bộ"),
          icon: "sync",
          style: "default",
          disabled: busy || Boolean(state.syncingCredentials),
          busyLabel: t("Syncing…", "正在同步…", "Đang đồng bộ…"),
        },
        {
          id: "signOut",
          label: t("Sign Out", "退出登录", "Đăng xuất"),
          icon: "sign-out",
          style: "danger",
          disabled: busy,
          confirm: t(
            "Sign out of Antigravity? Your terminal Antigravity CLI login will not be affected.",
            "确定退出 Antigravity 登录吗？不会影响终端里的 Antigravity CLI 登录状态。",
            "Đăng xuất khỏi Antigravity? Phiên đăng nhập Antigravity CLI trong terminal không bị ảnh hưởng.",
          ),
        },
      );
    } else {
      accountActions.push(
        {
          id: "signIn",
          label: t("Sign In", "登录", "Đăng nhập"),
          icon: "account",
          style: "primary",
          disabled: busy || Boolean(state.refreshingModels),
          busyLabel: t("Waiting for browser…", "等待浏览器…", "Đang chờ trình duyệt…"),
        },
        {
          id: "syncCredentials",
          label: t("Sync", "同步凭据", "Đồng bộ"),
          icon: "sync",
          style: "default",
          disabled: busy || Boolean(state.syncingCredentials),
          busyLabel: t("Syncing…", "正在同步…", "Đang đồng bộ…"),
        },
        {
          id: "refreshModels",
          label: t("Refresh models", "刷新模型", "Làm mới mô hình"),
          icon: "refresh",
          style: "default",
          disabled: busy || Boolean(state.refreshingModels),
          busyLabel: t("Refreshing…", "正在刷新…", "Đang làm mới…"),
        },
      );
    }

    cards.push({
      id: "account",
      title: t("Google Account", "Google 账号", "Tài khoản Google"),
      subtitle: t(
        "Reuses your terminal Antigravity CLI login when available. Signing in or adding accounts here stores credentials separately so your terminal login stays untouched.",
        "优先复用本机终端的 Antigravity CLI 登录状态；在此登录或添加账号会将凭据独立保存，不影响终端里的登录。",
        "Tự động dùng lại phiên đăng nhập Antigravity CLI trên máy khi có sẵn. Đăng nhập hoặc thêm tài khoản tại đây sẽ lưu thông tin riêng, không ảnh hưởng đến terminal.",
      ),
      badge: accountBadge,
      rows: accountRows,
      ...(state.signingIn
        ? {
            progress: {
              value: null,
              label: t(
                "Waiting for the browser…",
                "等待浏览器完成登录…",
                "Đang chờ trình duyệt…",
              ),
            },
          }
        : {}),
      ...(state.error?.trim()
        ? {
            banner: {
              tone: "error" as const,
              message: state.error.trim(),
            },
          }
        : {}),
      actions: accountActions,
    });

    // --- Quota Card (when signed in) ---
    if (state.signedIn === true) {
      const quota = state.quota;
      const hasQuota = quota != null && !isAgyQuotaEmpty(quota);
      const snapshot = hasQuota
        ? buildAgyQuotaSnapshot(quota, rawAccount || null)
        : null;
      const quotaRows: PluginStatusRow[] = [];
      if (hasQuota) {
        quotaRows.push({
          label: t("Last updated", "上次更新", "Cập nhật lần cuối"),
          value: quota.fetchedAt.toISOString(),
          monospace: true,
        });
      } else if (state.refreshingQuota) {
        quotaRows.push({
          label: t("Status", "状态", "Trạng thái"),
          value: t("Checking quota…", "正在获取额度…", "Đang kiểm tra hạn mức…"),
        });
      } else if (!state.quotaError) {
        quotaRows.push({
          label: t("Status", "状态", "Trạng thái"),
          value: t(
            "Quota has not been checked yet. Click Refresh to fetch.",
            "尚未查询额度，点击刷新获取当前用量。",
            "Chưa kiểm tra hạn mức. Bấm Làm mới để xem.",
          ),
        });
      }

      cards.push({
        id: "quota",
        title: t("Plan usage", "套餐用量", "Mức sử dụng gói"),
        subtitle: t(
          "Runs the official CLI's local /usage command with zero model calls or token cost. Results are cached locally and refreshed only on demand.",
          "调用官方 CLI 内置的本地 /usage 指令查询配额，不触发模型推理、不消耗 token。结果缓存于本地，仅按需刷新。",
          "Chạy lệnh cục bộ /usage của CLI chính thức, không gọi mô hình hay tốn token. Kết quả được lưu đệm và chỉ làm mới theo yêu cầu.",
        ),
        ...(snapshot ? { quotaGroups: snapshot.groups } : {}),
        rows: quotaRows,
        ...(state.quotaError?.trim()
          ? {
              banner: {
                tone: "error" as const,
                message: state.quotaError.trim(),
              },
            }
          : {}),
        actions: [
          {
            id: "refreshQuota",
            label: t("Refresh quota", "刷新用量", "Làm mới hạn mức"),
            icon: "refresh",
            style: "default",
            disabled: busy || Boolean(state.refreshingQuota),
            busyLabel: t("Refreshing…", "正在刷新…", "Đang làm mới…"),
          },
        ],
      });
    }
  }

  return {
    setupStage: stage,
    ...(setupMessage !== undefined ? { setupMessage } : {}),
    cards,
    account: maskedAccount,
    version,
    latestVersion: latest,
  };
}
