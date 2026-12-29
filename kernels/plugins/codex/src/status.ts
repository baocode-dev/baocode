import { copyFileSync, existsSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { replaceManagedCliDirectory, stageRemote, remoteVersion } from "./remote_install.ts";
import {
  findExecutable,
  killProcessTreeBestEffort,
  parseCliArgs,
  resolveSpawnCommand,
  spawnProcessTree,
  type KernelDefinition,
  type KernelHostContext,
  type LocalizedText,
  type PluginActionResult,
  type PluginActionSpec,
  type PluginQuotaGroup,
  type PluginQuotaSnapshot,
  type PluginStatusCard,
  type PluginStatusPanel,
  type PluginStatusRow,
  type RateLimitWindow,
} from "@baocode/kernel-sdk";
import {
  checkCodexHealth,
  CodexHomeError,
  collectHostSecrets,
  INSTALL_COMMAND,
  managedBinaryPath,
  openCodex,
  parseCodexAuthFile,
  redactDiagnostics,
  resolveCodexBinary,
  resolveEffectiveCodexHome,
} from "./connection.ts";
import {
  hasConflictingProviderExtraArgs,
  resolveCodexAuthConfig,
  type CodexAuthConfig,
} from "./shared_contracts.ts";
import {
  codexAccountStoreFor,
  maskEmail,
  parseCodexAccountResponse,
  parseCodexRateLimitMetadata,
  syncCodexCredentials,
} from "./accounts.ts";

const ACCOUNT_READ_TIMEOUT_MS = 8_000;
const RATE_LIMITS_TIMEOUT_MS = 8_000;
const INSPECT_TIMEOUT_MS = 20_000;
export const CODEX_OAUTH_CALLBACK_PORT = 1455;

function resolveAuthConfigSafe(ctx: KernelHostContext): CodexAuthConfig {
  if (ctx.config && ctx.secrets) return resolveCodexAuthConfig(ctx);
  return resolveCodexAuthConfig({
    ...ctx,
    config: ctx.config ?? {},
    secrets: ctx.secrets ?? {},
  });
}

function t(en: string, zh: string, vi: string): LocalizedText {
  return { en, zh, vi };
}

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value.trim() : undefined;
}

function maskedEmailOrNull(raw: unknown): string | null {
  const value = text(raw);
  if (!value || !/^[^@\s]+@[^@\s]+$/u.test(value)) return null;
  return maskEmail(value);
}

function duration(minutes: unknown, fallback: string): string {
  if (typeof minutes !== "number" || !Number.isSafeInteger(minutes) || minutes <= 0) {
    return fallback;
  }
  if (minutes % 1440 === 0) return `${minutes / 1440}d`;
  if (minutes % 60 === 0) return `${minutes / 60}h`;
  return `${minutes}m`;
}

/** Both account/rateLimits/updated and account/rateLimits/read use this shape. */
export function rateLimitWindows(raw: unknown): RateLimitWindow[] {
  const snapshot = object(raw);
  const windows: RateLimitWindow[] = [];
  for (const key of ["primary", "secondary"]) {
    const { usedPercent, windowDurationMins, resetsAt } = object(snapshot[key]);
    if (typeof usedPercent !== "number" || !Number.isFinite(usedPercent)) continue;
    const reset = typeof resetsAt === "number" ? resetsAt * 1000 : NaN;
    windows.push({
      label: duration(windowDurationMins, key),
      utilization: Math.min(100, Math.max(0, usedPercent)) / 100,
      ...(reset > 0 && Number.isFinite(new Date(reset).getTime()) ? { resetsAt: reset } : {}),
    });
  }
  return windows;
}

export function parseCodexQuotaGroups(result: Record<string, unknown>): PluginQuotaGroup[] {
  return quotaGroups(result);
}

function quotaGroups(result: Record<string, unknown>): PluginQuotaGroup[] {
  // The single rateLimits field usually mirrors an entry in the keyed view.
  const groups = new Map<string, PluginQuotaGroup>();
  const add = (key: string, raw: unknown) => {
    const snapshot = object(raw);
    const id = text(snapshot.limitId) ?? key;
    const windows = rateLimitWindows(snapshot);
    if (!windows.length || groups.has(id)) return;
    groups.set(id, {
      name: text(snapshot.limitName) ?? (id === "codex" ? "Codex" : id),
      // The Dart quota picker matches the model slug (spaces instead of
      // hyphens) or falls back to the family name in this description.
      description:
        text(snapshot.normalModelSlug)?.replaceAll("-", " ") ??
        (id === "codex" ? "ChatGPT" : null),
      buckets: windows.map(({ label, utilization, resetsAt }, i) => ({
        id: `${id}:${label}:${i}`,
        window: label,
        name: label,
        remainingFraction: 1 - utilization,
        resetTime: resetsAt === undefined ? null : new Date(resetsAt).toISOString(),
      })),
    });
  };
  for (const [key, value] of Object.entries(object(result.rateLimitsByLimitId))) add(key, value);
  if (!groups.size || text(object(result.rateLimits).limitId)) add("codex", result.rateLimits);
  return [...groups.values()];
}

interface Status {
  panel: PluginStatusPanel;
  quota: PluginQuotaSnapshot;
  quotaError?: boolean;
}

interface PendingInspection {
  pluginDataDir: string;
  config: object | undefined;
  env: object | undefined;
  secrets: object | undefined;
  authFingerprint: string;
  task: Promise<Status>;
}

const latestVersions = new WeakMap<KernelHostContext, string>();
const latestVersionsByDir = new Map<string, string>();
const activeActions = new WeakSet<KernelHostContext>();
const inspectionsByDir = new Map<string, PendingInspection>();
const inspectionsByCtx = new WeakMap<KernelHostContext, PendingInspection>();

function getLatestVersion(ctx: KernelHostContext): string | undefined {
  const dir = ctx.pluginDataDir?.trim();
  if (dir) return latestVersionsByDir.get(dir);
  return latestVersions.get(ctx);
}

function setLatestVersion(ctx: KernelHostContext, version: string): void {
  const dir = ctx.pluginDataDir?.trim();
  if (dir) {
    latestVersionsByDir.set(dir, version);
  } else {
    latestVersions.set(ctx, version);
  }
}

function clearLatestVersion(ctx: KernelHostContext): void {
  latestVersions.delete(ctx);
  const dir = ctx.pluginDataDir?.trim();
  if (dir) latestVersionsByDir.delete(dir);
}

function getPendingInspection(ctx: KernelHostContext): PendingInspection | undefined {
  const dir = ctx.pluginDataDir?.trim();
  return dir ? inspectionsByDir.get(dir) : inspectionsByCtx.get(ctx);
}

function setPendingInspection(ctx: KernelHostContext, entry: PendingInspection): void {
  const dir = ctx.pluginDataDir?.trim();
  if (dir) {
    inspectionsByDir.set(dir, entry);
  } else {
    inspectionsByCtx.set(ctx, entry);
  }
}

export function invalidateStatusInspection(ctx: KernelHostContext): void {
  const dir = ctx.pluginDataDir?.trim();
  if (dir) inspectionsByDir.delete(dir);
  inspectionsByCtx.delete(ctx);
}

const refresh: PluginActionSpec = {
  id: "refresh",
  icon: "refresh",
  label: t("Refresh", "刷新", "Làm mới"),
};
const failure = t(
  "Could not read Codex account status. Check the CLI path, arguments and configuration.",
  "无法读取 Codex 账号状态，请检查 CLI 路径、参数和配置。",
  "Không đọc được tài khoản Codex. Hãy kiểm tra đường dẫn, đối số và cấu hình CLI.",
);
const quotaFailure = t(
  "Codex quota is unavailable. Check your connection and try again.",
  "暂时无法获取 Codex 额度，请检查网络并重试。",
  "Không thể lấy hạn mức Codex. Kiểm tra kết nối và thử lại.",
);
const installFailure = t(
  "Could not install Codex. Check npm and network access, or run `npm install -g @openai/codex` in a terminal.",
  "安装失败。请检查 npm 和网络，或在终端中运行 npm install -g @openai/codex。",
  "Không cài được Codex. Kiểm tra npm và kết nối hoặc chạy npm install -g @openai/codex.",
);

function canManage(ctx: KernelHostContext, binary: string | null): boolean {
  return (
    !!ctx.pluginDataDir &&
    !text(ctx.config.binaryPath) &&
    (!binary || resolve(binary) === resolve(managedBinaryPath(ctx)))
  );
}

function newerVersion(current: string | null | undefined, latest?: string): boolean {
  const version = current?.match(/\b\d+\.\d+\.\d+(?:-[\w.-]+)?/)?.[0];
  return !!latest && !!version && Bun.semver.order(latest, version) > 0;
}

async function checkBinaryOnlyHealth(ctx: KernelHostContext, binaryPathOverride?: string) {
  const config: Record<string, unknown> = {
    ...ctx.config,
    authMode: "oauth",
    ...(binaryPathOverride ? { binaryPath: binaryPathOverride } : {}),
  };
  return checkCodexHealth({ ...ctx, config });
}

async function cliPanel(ctx: KernelHostContext): Promise<PluginStatusPanel> {
  const binary = resolveCodexBinary(ctx);
  const health = await checkBinaryOnlyHealth(ctx);
  const version = health.version ?? null;
  const latest = getLatestVersion(ctx);
  const managed = canManage(ctx, binary);
  const outdated = newerVersion(version, latest);
  const missing = !binary && managed;
  const actions: PluginActionSpec[] = [];
  if (managed && (missing || outdated || health.status === "failed")) {
    actions.push({
      id: missing ? "install" : "update",
      icon: "cloud-download",
      style: "primary",
      label: missing ? t("Install", "安装", "Cài đặt") : t("Update", "更新", "Cập nhật"),
      confirm: t(
        "Install the latest @openai/codex with npm in this plugin's data folder?",
        "使用 npm 将最新版 @openai/codex 安装到本插件的数据目录？",
        "Cài @openai/codex mới nhất bằng npm trong thư mục dữ liệu của plugin?",
      ),
    });
  } else if (binary) {
    actions.push({
      id: "checkUpdate",
      icon: "refresh",
      label: t("Check for updates", "检查更新", "Kiểm tra cập nhật"),
    });
  }
  actions.push(refresh);

  const cliBanner =
    outdated && latest
      ? managed
        ? {
            tone: "info" as const,
            message: t(
              `Codex CLI ${latest} is available (current: ${version ?? "unknown"}). Click Update to upgrade.`,
              `Codex CLI 新版本 ${latest} 已发布（当前：${version ?? "未知"}），点击「更新」即可升级。`,
              `Codex CLI ${latest} đã sẵn sàng (hiện tại: ${version ?? "không rõ"}). Nhấn Cập nhật để nâng cấp.`,
            ),
          }
        : {
            tone: "info" as const,
            message: t(
              `Codex CLI ${latest} is available (current: ${version ?? "unknown"}). Update Codex with its original installer.`,
              `Codex CLI 新版本 ${latest} 已发布（当前：${version ?? "未知"}），请通过原安装渠道更新 Codex。`,
              `Codex CLI ${latest} đã sẵn sàng (hiện tại: ${version ?? "không rõ"}). Cập nhật Codex bằng trình cài đặt ban đầu.`,
            ),
          }
      : undefined;

  const cards: PluginStatusCard[] = [
    {
      id: "cli",
      title: "Codex CLI",
      actions,
      rows: [
        { label: t("Version", "版本", "Phiên bản"), value: version ?? "—", monospace: true },
        ...(latest ? [{ label: t("Latest", "最新版", "Mới nhất"), value: latest, monospace: true }] : []),
        ...(binary ? [{ label: "CLI", value: binary, monospace: true }] : []),
        ...(missing
          ? [
              {
                label: t("Terminal", "终端安装", "Terminal"),
                value: INSTALL_COMMAND,
                copyValue: INSTALL_COMMAND,
                monospace: true,
              },
            ]
          : []),
      ],
      ...(cliBanner ? { banner: cliBanner } : {}),
    },
  ];
  const panel: PluginStatusPanel = { cards, version, latestVersion: latest ?? null };
  if (health.status !== "ready") {
    panel.setupStage = missing ? "needsInstall" : "error";
    panel.setupMessage = missing
      ? t("Install Codex CLI to get started.", "请先安装 Codex CLI。", "Cài đặt Codex CLI để bắt đầu.")
      : t(
          "Check the configured Codex executable.",
          "请检查配置的 Codex 可执行文件。",
          "Kiểm tra tệp thực thi Codex đã cấu hình.",
        );
  }
  return panel;
}

function localizedBaseUrlError(error: string): LocalizedText {
  if (/embedded credentials/i.test(error)) {
    return t(
      error,
      "自定义网关地址不能包含内嵌凭据（user:pass@）。",
      "URL cổng API không được chứa thông tin đăng nhập nhúng.",
    );
  }
  if (/https:\/\//i.test(error)) {
    return t(
      error,
      "自定义网关地址必须使用 https://（仅本机回环地址允许 http://）。",
      "URL cổng API phải dùng https:// (chỉ cho phép http:// với loopback cục bộ).",
    );
  }
  return t(
    error,
    "自定义网关地址格式无效，请填写合法的 HTTPS URL。",
    "URL cổng API không hợp lệ. Vui lòng nhập URL HTTPS hợp lệ.",
  );
}

function buildApiKeyStatus(
  ctx: KernelHostContext,
  panel: PluginStatusPanel,
  auth: CodexAuthConfig,
): Status {
  const keyConfigured = Boolean(auth.apiKey);
  const hasUrlError = Boolean(auth.baseUrlError);
  const extraArgs = parseCliArgs(
    typeof ctx.config.extraArgs === "string" ? ctx.config.extraArgs : undefined,
  );
  const hasArgConflict = hasConflictingProviderExtraArgs(extraArgs);
  const conflictError = t(
    "Extra arguments conflict with API Key / Custom Gateway provider settings.",
    "附加参数与 API Key / 自定义网关配置冲突（请移除 model_provider / baocode_custom / forced_login_method / cli_auth_credentials_store）。",
    "Tham số bổ sung xung đột với cấu hình API Key / Cổng tùy chỉnh.",
  );
  const safeEndpoint = hasUrlError
    ? redactDiagnostics(auth.apiBaseUrl ?? "", collectHostSecrets(ctx))
    : redactDiagnostics(auth.effectiveBaseUrl, collectHostSecrets(ctx));

  let displayAccount: string | null = null;
  if (keyConfigured && !hasUrlError && !hasArgConflict) {
    try {
      displayAccount = auth.apiBaseUrl ? new URL(auth.effectiveBaseUrl).host : "OpenAI API";
    } catch {
      displayAccount = "OpenAI API";
    }
  }

  panel.account = displayAccount;
  if (hasUrlError) {
    panel.setupStage = "error";
    panel.setupMessage = localizedBaseUrlError(auth.baseUrlError!);
  } else if (hasArgConflict) {
    panel.setupStage = "error";
    panel.setupMessage = conflictError;
  } else if (!keyConfigured) {
    panel.setupStage = "needsSignIn";
    panel.setupMessage = t(
      "Enter an OpenAI or gateway API key in plugin settings.",
      "请在插件设置中填写 OpenAI 或自定义网关 API Key。",
      "Nhập API Key OpenAI hoặc cổng tùy chỉnh trong cài đặt plugin.",
    );
  } else {
    panel.setupStage = "ready";
  }

  const badge = hasUrlError
    ? { label: t("Invalid URL", "地址无效", "URL không hợp lệ"), tone: "error" as const }
    : hasArgConflict
      ? { label: t("Config conflict", "参数冲突", "Xung đột cấu hình"), tone: "error" as const }
      : !keyConfigured
        ? { label: t("API Key required", "未配置密钥", "Cần API Key"), tone: "warning" as const }
        : { label: t("Configured", "已配置", "Đã cấu hình"), tone: "success" as const };

  const rows: PluginStatusRow[] = [
    {
      label: t("Auth mode", "认证方式", "Phương thức"),
      value: t("API Key / Custom Gateway", "API Key / 自定义网关", "API Key / Cổng tùy chỉnh"),
    },
    {
      label: "API Key",
      value: keyConfigured
        ? t("Configured", "已配置", "Đã cấu hình")
        : t("Not set", "未设置", "Chưa thiết lập"),
    },
    {
      label: t("Endpoint", "有效端点", "Điểm cuối"),
      value: safeEndpoint || auth.effectiveBaseUrl,
      monospace: true,
    },
  ];

  const banner = hasUrlError
    ? { tone: "error" as const, message: localizedBaseUrlError(auth.baseUrlError!) }
    : hasArgConflict
      ? { tone: "error" as const, message: conflictError }
      : !keyConfigured
        ? {
            tone: "warning" as const,
            message: t(
              "Configure an API Key in plugin settings to use API Key mode.",
              "请在插件设置中填写 API Key 后再使用此模式。",
              "Cấu hình API Key trong cài đặt plugin để sử dụng chế độ này.",
            ),
          }
        : undefined;

  panel.cards.push({
    id: "account",
    title: t("API Key / Custom Gateway", "API Key / 自定义网关", "API Key / Cổng tùy chỉnh"),
    subtitle: t(
      "Authenticating via isolated API Key gateway. Saved OAuth accounts remain untouched.",
      "当前通过隔离环境的 API Key / 自定义网关认证，不影响已保存的 OAuth 账号。",
      "Đang xác thực qua cổng API Key cô lập. Các tài khoản OAuth đã lưu không bị ảnh hưởng.",
    ),
    badge,
    rows,
    ...(banner ? { banner } : {}),
    actions: [
      {
        id: "refreshModels",
        label: t("Refresh models", "刷新模型", "Làm mới mô hình"),
        icon: "refresh",
        disabled: !keyConfigured || hasUrlError || hasArgConflict,
      },
    ],
  });

  const quota: PluginQuotaSnapshot = {
    account: panel.account,
    groups: [],
    updatedAt: Date.now(),
  };
  return { panel, quota };
}

function addAccountCard(
  panel: PluginStatusPanel,
  result: Record<string, unknown>,
  ctx: KernelHostContext,
): boolean {
  const account = object(result.account);
  const provider = text(account.type);
  if (!provider && result.account !== null) throw new Error("Invalid account/read response");
  const parsed = parseCodexAccountResponse(result);
  const needsLogin = parsed.signedOut;
  panel.setupStage = needsLogin ? "needsSignIn" : "ready";
  panel.account = maskedEmailOrNull(parsed.email ?? account.email);
  const signInLabel = t("Sign in with ChatGPT", "使用 ChatGPT 登录", "Đăng nhập với ChatGPT");
  if (needsLogin) panel.setupMessage = signInLabel;

  const isRemote = Boolean(ctx.hostInfo?.isRemote);
  const syncAction: PluginActionSpec = {
    id: "syncCredentials",
    icon: "sync",
    style: "default",
    label: t("Sync credentials", "同步本地凭据", "Đồng bộ thông tin đăng nhập"),
  };

  const accountActions: PluginActionSpec[] = [];
  if (needsLogin) {
    accountActions.push({ id: "signIn", label: signInLabel, icon: "account", style: "primary" });
    if (isRemote) accountActions.push(syncAction);
  } else {
    accountActions.push({
      id: "refreshModels",
      label: t("Refresh models", "刷新模型", "Làm mới mô hình"),
      icon: "refresh",
    });
    if (isRemote) accountActions.push(syncAction);
    if (provider === "chatgpt" || provider === "apiKey") {
      accountActions.push({
        id: "signOut",
        icon: "sign-out",
        style: "danger",
        label: t("Sign out", "退出登录", "Đăng xuất"),
        confirm: t(
          "Sign out of Codex on this host? This also signs out the CLI in your terminal.",
          "要退出当前主机的 Codex 账号吗？终端中的 Codex CLI 也会退出。",
          "Đăng xuất Codex trên máy này? CLI trong terminal cũng sẽ đăng xuất.",
        ),
      });
    }
  }

  const signInDisplay = needsLogin
    ? t("Not signed in", "未登录", "Chưa đăng nhập")
    : panel.account ??
      (provider === "chatgpt"
        ? "ChatGPT"
        : provider === "apiKey"
          ? "API key"
          : provider === "amazonBedrock"
            ? parsed.usesCodexManagedCredentials
              ? "Amazon Bedrock (Managed)"
              : "Amazon Bedrock"
            : provider === "gcp"
              ? "Google Cloud (GCP)"
              : (provider ?? t("Custom provider", "自定义服务商", "Nhà cung cấp tùy chỉnh")));

  const rows: PluginStatusRow[] = [
    { label: t("Sign-in", "登录方式", "Đăng nhập"), value: signInDisplay },
    ...(parsed.plan ? [{ label: t("Plan", "套餐", "Gói"), value: parsed.plan }] : []),
    ...(parsed.workspaceName
      ? [{ label: t("Workspace", "工作区", "Không gian làm việc"), value: parsed.workspaceName }]
      : []),
  ];

  panel.cards.push({
    id: "account",
    title: t("Account", "账号", "Tài khoản"),
    actions: accountActions,
    rows,
  });
  return provider === "chatgpt";
}

function quotaCard(quota: PluginQuotaSnapshot, result?: Record<string, unknown>): PluginStatusCard {
  const card: PluginStatusCard = {
    id: "quota",
    title: t("Plan usage", "套餐用量", "Mức sử dụng gói"),
    quotaGroups: quota.groups,
    actions: [
      { id: "refreshQuota", icon: "refresh", label: t("Refresh quota", "刷新额度", "Làm mới hạn mức") },
    ],
  };
  if (!result) {
    card.banner = { tone: "warning", message: quotaFailure };
    return card;
  }
  const meta = parseCodexRateLimitMetadata(result);
  // Percentage windows alone cannot determine whether the backend permits use.
  if (result.ordinaryUsageAllowed === false) {
    card.banner = {
      tone: "warning",
      message: t(
        "Included plan usage is unavailable.",
        "当前套餐内额度不可用。",
        "Hạn mức trong gói hiện không khả dụng.",
      ),
    };
  } else if (meta.spendControlReached === true) {
    card.banner = {
      tone: "warning",
      message: t(
        "Spend control limit reached.",
        "已达到消费控制上限。",
        "Đã đạt giới hạn kiểm soát chi tiêu.",
      ),
    };
  } else if (!quota.groups.length) {
    card.banner = {
      tone: "info",
      message: t("No windows reported.", "当前没有可显示的额度窗口。", "Không có dữ liệu hạn mức."),
    };
  }
  const credits = object(object(result.rateLimits).credits);
  const balance =
    credits.unlimited === true
      ? t("Unlimited", "不限量", "Không giới hạn")
      : credits.hasCredits === true
        ? text(credits.balance)
        : undefined;
  const count = object(result.rateLimitResetCredits).availableCount;
  const rows: PluginStatusRow[] = [
    ...(balance ? [{ label: t("Credits", "剩余点数", "Tín dụng"), value: balance }] : []),
    ...(typeof count === "number" && Number.isInteger(count) && count >= 0
      ? [
          {
            label: t("Available resets", "可用重置次数", "Lượt đặt lại còn lại"),
            value: String(count),
          },
        ]
      : []),
  ];
  if (meta.individualLimit && !meta.individualLimit.unlimited) {
    const unitLabel = meta.individualLimit.unit === "usd" ? "$" : "";
    const suffix = meta.individualLimit.unit === "credit" ? " credits" : "";
    rows.push({
      label: t("Spend limit", "个人消费上限", "Giới hạn chi tiêu"),
      value: `${unitLabel}${meta.individualLimit.used} / ${unitLabel}${meta.individualLimit.limit}${suffix}`,
      monospace: true,
    });
  }
  card.rows = rows;
  return card;
}

function fallbackAccountReadFromLocalAuth(
  ctx: KernelHostContext,
): Record<string, unknown> | null {
  if (resolveAuthConfigSafe(ctx).authMode === "apiKey") return null;
  const codexHome = resolveEffectiveCodexHome(ctx);
  if (!codexHome) return null;
  const parsed = parseCodexAuthFile(join(codexHome, "auth.json"));
  if (!parsed?.authType) return null;
  if (parsed.authType === "apiKey") {
    return { requiresOpenaiAuth: true, account: { type: "apiKey" } };
  }
  return {
    requiresOpenaiAuth: true,
    account: {
      type: "chatgpt",
      ...(parsed.email ? { email: parsed.email } : {}),
      ...(parsed.plan ? { planType: parsed.plan } : {}),
    },
  };
}

async function inspect(ctx: KernelHostContext, signal: AbortSignal): Promise<Status> {
  const auth = resolveAuthConfigSafe(ctx);
  const panel = await cliPanel(ctx);
  const quota: PluginQuotaSnapshot = { groups: [], updatedAt: Date.now() };
  if (panel.setupStage) return { panel, quota };
  if (auth.authMode === "apiKey") {
    return buildApiKeyStatus(ctx, panel, auth);
  }
  try {
    signal.throwIfAborted();
    const client = await openCodex(ctx, signal);
    try {
      let result: Record<string, unknown>;
      try {
        result = await client.request(
          "account/read",
          { refreshToken: false },
          ACCOUNT_READ_TIMEOUT_MS,
        );
      } catch (readErr) {
        // Newer codex-cli (0.167+) runs online workspace routing discovery
        // inside `account/read` even with `refreshToken: false`. When it times
        // out or fails transiently while local auth.json already holds a valid
        // session, fall back to local metadata so status & quota stay usable.
        const fallback = fallbackAccountReadFromLocalAuth(ctx);
        if (!fallback || signal.aborted) throw readErr;
        ctx.log?.("warn", "Codex account/read failed; falling back to local auth.json", {
          error: redactDiagnostics(
            readErr instanceof Error ? readErr.message : String(readErr),
            collectHostSecrets(ctx),
          ),
        });
        result = fallback;
      }
      const subscription = addAccountCard(panel, result, ctx);
      quota.account = panel.account;
      if (!subscription) return { panel, quota };
      // Usage can fail independently of local authentication.
      const limits = await client
        .request("account/rateLimits/read", undefined, RATE_LIMITS_TIMEOUT_MS)
        .catch(() => undefined);
      if (limits) {
        quota.groups = quotaGroups(limits);
        quota.updatedAt = Date.now();
      }
      panel.cards.push(quotaCard(quota, limits));
      return { panel, quota, quotaError: !limits };
    } finally {
      await client.close();
    }
  } catch (err) {
    ctx.log?.("warn", "Codex account inspection failed", {
      error: redactDiagnostics(
        err instanceof Error ? err.message : String(err),
        collectHostSecrets(ctx),
      ),
    });
    panel.setupStage = "error";
    panel.setupMessage =
      err instanceof CodexHomeError
        ? t(
            err.message,
            "CODEX_HOME 必须指向当前主机上已存在的目录。",
            "CODEX_HOME phải trỏ tới thư mục hiện có trên máy này.",
          )
        : failure;
    return { panel, quota };
  }
}

// The manager requests panel and quota concurrently after account changes.
// Share only the in-flight call, never cached credentials or account data.
function readStatus(ctx: KernelHostContext): Promise<Status> {
  const auth = resolveAuthConfigSafe(ctx);
  const pluginDataDir = ctx.pluginDataDir?.trim() ?? "";
  const pending = getPendingInspection(ctx);
  if (
    pending &&
    pending.pluginDataDir === pluginDataDir &&
    pending.config === ctx.config &&
    pending.env === ctx.env &&
    pending.secrets === ctx.secrets &&
    pending.authFingerprint === auth.configFingerprint
  ) {
    return pending.task;
  }
  const { config, env, secrets } = ctx;
  const authFingerprint = auth.configFingerprint;
  const task: Promise<Status> = inspect(ctx, AbortSignal.timeout(INSPECT_TIMEOUT_MS))
    .then((status) => {
      // Logging out or switching the CLI/auth while an old usage RPC was pending
      // must not republish the previous account's quota.
      const currentAuth = resolveAuthConfigSafe(ctx);
      if (
        getPendingInspection(ctx)?.task !== task ||
        pluginDataDir !== (ctx.pluginDataDir?.trim() ?? "") ||
        config !== ctx.config ||
        env !== ctx.env ||
        secrets !== ctx.secrets ||
        authFingerprint !== currentAuth.configFingerprint
      ) {
        return readStatus(ctx);
      }
      return status;
    })
    .finally(() => {
      if (getPendingInspection(ctx)?.task === task) invalidateStatusInspection(ctx);
    });
  setPendingInspection(ctx, { pluginDataDir, config, env, secrets, authFingerprint, task });
  return task;
}

async function probeRemoteLoopback(
  ctx: KernelHostContext,
  deadline: AbortSignal,
): Promise<{ localPort: number; id: string } | null> {
  if (typeof ctx.forwardLoopback !== "function") return null;
  return new Promise<{ localPort: number; id: string } | null>((resolvePromise, rejectPromise) => {
    if (deadline.aborted) {
      rejectPromise(deadline.reason ?? new Error("Aborted"));
      return;
    }
    const onAbort = () => rejectPromise(deadline.reason ?? new Error("Aborted"));
    deadline.addEventListener("abort", onAbort, { once: true });
    ctx.forwardLoopback(CODEX_OAUTH_CALLBACK_PORT).then(
      (res) => {
        deadline.removeEventListener("abort", onAbort);
        if (deadline.aborted) {
          if (res?.id) void ctx.closeLoopback?.(res.id).catch(() => {});
          rejectPromise(deadline.reason ?? new Error("Aborted"));
          return;
        }
        resolvePromise(res);
      },
      (err) => {
        deadline.removeEventListener("abort", onAbort);
        rejectPromise(err);
      },
    );
  });
}

export async function signInCodexHome(
  ctx: KernelHostContext,
  codexHome: string | undefined,
  signal: AbortSignal,
  progressActionId = "signIn",
): Promise<void> {
  // On remote hosts, probe loopback forwarding for port 1455 first: only when
  // the host binds the exact same port (1455) can OpenAI's fixed redirect_uri
  // complete browser OAuth; otherwise fall back to chatgptDeviceCode.
  const remote = Boolean(ctx.hostInfo?.isRemote);
  const deadline = AbortSignal.any([signal, AbortSignal.timeout(5 * 60_000)]);
  const startup = new AbortController();
  let loginId: string | undefined;
  let complete!: (ok: boolean) => void;
  const finished = new Promise<boolean>((resolvePromise) => {
    complete = resolvePromise;
  });
  const early = new Map<string, boolean>();
  const abort = () => {
    if (!loginId) startup.abort();
    complete(false);
  };
  deadline.throwIfAborted();
  deadline.addEventListener("abort", abort, { once: true });
  let forwarded: { localPort: number; id: string } | null = null;
  let useDeviceCode = remote;
  let client: Awaited<ReturnType<typeof openCodex>> | undefined;
  let success = false;
  try {
    if (remote && typeof ctx.forwardLoopback === "function") {
      try {
        const res = await probeRemoteLoopback(ctx, deadline);
        if (res && typeof res.id === "string" && typeof res.localPort === "number") {
          forwarded = res;
          useDeviceCode = res.localPort !== CODEX_OAUTH_CALLBACK_PORT;
        }
      } catch (err) {
        if (deadline.aborted) throw err;
        useDeviceCode = true;
      }
      deadline.throwIfAborted();
    }

    const type = useDeviceCode ? "chatgptDeviceCode" : "chatgpt";
    client = await openCodex(ctx, startup.signal, {
      ...(codexHome ? { codexHome } : {}),
      onNotification(method, params) {
        if (method !== "account/login/completed" || typeof params.loginId !== "string") return;
        // A notification can arrive in the same read as the start reply.
        if (!loginId) early.set(params.loginId, params.success === true);
        else if (params.loginId === loginId) complete(params.success === true);
      },
      onExit: () => complete(false),
    });
    const login = await client.request("account/login/start", { type }, 30_000);
    loginId = text(login.loginId);
    deadline.throwIfAborted();
    if (login.type !== type || !loginId) throw new Error("Invalid login response");
    const url = new URL(String(useDeviceCode ? login.verificationUrl : login.authUrl));
    if (url.origin !== "https://auth.openai.com" || url.username || url.password) {
      throw new Error("Unrecognized Codex sign-in URL");
    }
    const code = text(login.userCode);
    if (useDeviceCode && !code) throw new Error("Missing device code");
    ctx.reportActionProgress(
      progressActionId,
      null,
      useDeviceCode
        ? t(
            `Enter ${code} at auth.openai.com`,
            `在 auth.openai.com 输入 ${code}`,
            `Nhập ${code} tại auth.openai.com`,
          )
        : t("Continue in your browser…", "请在浏览器中继续登录…", "Tiếp tục trong trình duyệt…"),
    );
    if (early.has(loginId)) complete(early.get(loginId)!);
    if (!(await Promise.race([ctx.openUrl(url.href), finished]))) {
      throw new Error("Could not open sign-in");
    }
    success = await finished;
    if (!success) throw new Error("Sign-in failed");
  } finally {
    deadline.removeEventListener("abort", abort);
    if (client && loginId && !success && !client.isClosed) {
      await client.request("account/login/cancel", { loginId }, 1000).catch(() => {});
    }
    await client?.close();
    if (forwarded?.id) {
      await ctx.closeLoopback?.(forwarded.id).catch(() => {});
    }
  }
}

async function signIn(ctx: KernelHostContext, signal: AbortSignal): Promise<void> {
  if (!ctx.pluginDataDir) {
    await signInCodexHome(ctx, undefined, signal, "signIn");
    return;
  }
  const store = codexAccountStoreFor(ctx);
  const stagingHome = mkdtempSync(join(tmpdir(), "baocode-codex-signin-"));
  try {
    const activeHome = store.activeAccountId ? store.slotCodexHome(store.activeAccountId) : "";
    const userHome = (ctx.env.HOME ?? ctx.env.USERPROFILE ?? homedir()).trim();
    const ambientHome =
      (ctx.env.CODEX_HOME ?? "").trim() || (userHome ? join(userHome, ".codex") : "");
    const configSource =
      activeHome && existsSync(join(activeHome, "config.toml"))
        ? join(activeHome, "config.toml")
        : ambientHome && existsSync(join(ambientHome, "config.toml"))
          ? join(ambientHome, "config.toml")
          : "";
    if (configSource) {
      copyFileSync(configSource, join(stagingHome, "config.toml"));
    }

    await signInCodexHome(ctx, stagingHome, signal, "signIn");
    const slot = store.upsertFromCodexHome(stagingHome, { makeActive: true });
    const snapshot = store.toSnapshot();
    ctx.reportAccountsUpdated?.(snapshot);
    if (slot) {
      store.emitAccountChanged({ reason: "add", accountId: slot.id });
    }
  } finally {
    rmSync(stagingHome, { recursive: true, force: true });
  }
}

async function signOut(ctx: KernelHostContext, signal: AbortSignal): Promise<void> {
  const store = ctx.pluginDataDir ? codexAccountStoreFor(ctx) : null;
  const activeId = store?.activeAccountId ?? null;
  const activeHome = store && activeId ? store.slotCodexHome(activeId) : undefined;
  const targetHome = activeHome && existsSync(activeHome) ? activeHome : undefined;
  const client = await openCodex(
    ctx,
    AbortSignal.any([signal, AbortSignal.timeout(15_000)]),
    targetHome ? { codexHome: targetHome } : {},
  );
  try {
    await client.request("account/logout");
  } finally {
    await client.close();
  }
  if (store) {
    if (activeId) {
      store.markSlotSignedOut(activeId, "Signed out", collectHostSecrets(ctx));
      store.emitAccountChanged({ reason: "signOut", accountId: activeId });
    }
    ctx.reportAccountsUpdated?.(store.toSnapshot());
  }
}

async function npm(ctx: KernelHostContext, args: string[], signal: AbortSignal): Promise<string> {
  const pluginDataDir = ctx.pluginDataDir?.trim();
  if (!pluginDataDir) {
    throw new Error("Codex plugin is not initialized yet: missing pluginDataDir.");
  }
  const executable = findExecutable("npm", { env: ctx.env });
  if (!executable) throw new Error("npm not found");
  signal.throwIfAborted();
  mkdirSync(pluginDataDir, { recursive: true });
  // Run inside isolated pluginDataDir so project .npmrc cannot hijack the package,
  // while preserving the user's own global ~/.npmrc and proxy/mirror settings.
  const spawnSpec = resolveSpawnCommand(
    executable,
    [...args, "--ignore-scripts", "--fetch-retries=1"],
    { env: ctx.env },
  );
  const proc = spawnProcessTree([spawnSpec.command, ...spawnSpec.args], {
    cwd: pluginDataDir,
    env: ctx.env,
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
    windowsHide: true,
  });
  const abort = () => {
    killProcessTreeBestEffort(proc, { signal: "SIGKILL" });
  };
  signal.addEventListener("abort", abort, { once: true });
  try {
    const [code, stdout, stderr] = await Promise.all([
      proc.exited,
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
    ]);
    signal.throwIfAborted();
    if (code !== 0) {
      ctx.log?.("warn", "Codex npm command failed", {
        subcommand: args[0],
        code,
        ...(stderr.trim()
          ? { stderr: redactDiagnostics(stderr.trim(), collectHostSecrets(ctx)).slice(-2000) }
          : {}),
      });
      throw new Error("npm failed");
    }
    return stdout.trim();
  } finally {
    signal.removeEventListener("abort", abort);
  }
}

async function install(ctx: KernelHostContext, actionId: string, signal: AbortSignal): Promise<void> {
  const pluginDataDir = ctx.pluginDataDir?.trim();
  if (!pluginDataDir) {
    throw new Error("Codex plugin is not initialized yet: missing pluginDataDir.");
  }
  const target = join(pluginDataDir, "codex-cli");
  mkdirSync(pluginDataDir, { recursive: true });
  const work = mkdtempSync(join(pluginDataDir, ".codex-install-"));
  const next = join(work, "next");
  const backup = join(work, "previous");
  let keepBackup = false;
  try {
    mkdirSync(next);
    let expectedVersion: string | undefined;
    try {
      await npm(
        ctx,
        [
          "install",
          "--prefix",
          next,
          "--global=false",
          "--no-audit",
          "--no-fund",
          "--no-save",
          "--no-package-lock",
          "--include=optional",
          "@openai/codex@latest",
        ],
        AbortSignal.any([signal, AbortSignal.timeout(ctx.hostInfo?.isRemote ? 90_000 : 180_000)]),
      );
    } catch (error) {
      if (!ctx.hostInfo?.isRemote || signal.aborted || !ctx.downloadAsset) throw error;
      ctx.reportActionProgress(
        actionId,
        null,
        t("Downloading on desktop…", "正在通过桌面端下载…", "Đang tải qua máy tính…"),
      );
      rmSync(next, { recursive: true, force: true });
      mkdirSync(next);
      expectedVersion = await stageRemote(
        ctx,
        next,
        AbortSignal.any([signal, AbortSignal.timeout(180_000)]),
      );
    }
    ctx.reportActionProgress(actionId, 0.9, t("Checking CLI…", "正在验证 CLI…", "Kiểm tra CLI…"));
    const staged = managedBinaryPath(ctx, next);
    const health = await checkBinaryOnlyHealth(ctx, staged);
    signal.throwIfAborted();
    if (
      health.status !== "ready" ||
      !health.version?.startsWith("codex-cli ") ||
      (expectedVersion && health.version !== "codex-cli " + expectedVersion) ||
      !canManage(ctx, resolveCodexBinary(ctx))
    ) {
      throw new Error("Staged Codex is not usable");
    }
    // Replace the managed CLI via the shared maintenance lock: stops active
    // clients (surfacing stop failures), blocks new spawns, swaps
    // atomically, and clears cached default_mode_request_user_input failures.
    const swapped = await replaceManagedCliDirectory(target, next, backup);
    keepBackup = swapped.keepBackup;
    clearLatestVersion(ctx);
  } finally {
    if (!keepBackup && !(existsSync(backup) && !existsSync(target))) {
      rmSync(work, { recursive: true, force: true });
    }
  }
}

const refreshAll = { refreshStatus: true, refreshModels: true, refreshQuota: true };

async function action(
  ctx: KernelHostContext,
  id: string,
  signal: AbortSignal,
): Promise<PluginActionResult> {
  switch (id) {
    case "install":
    case "update":
      if (!canManage(ctx, resolveCodexBinary(ctx))) {
        return {
          ok: false,
          message: t(
            "Externally managed CLI.",
            "请使用原安装渠道管理 CLI。",
            "CLI do bên ngoài quản lý.",
          ),
        };
      }
      await install(ctx, id, signal);
      return { ok: true, ...refreshAll };
    case "checkUpdate": {
      const latest = await npm(
        ctx,
        ["view", "@openai/codex@latest", "version"],
        AbortSignal.any([signal, AbortSignal.timeout(ctx.hostInfo?.isRemote ? 8_000 : 20_000)]),
      ).catch((error) => {
        if (!ctx.hostInfo?.isRemote || signal.aborted || !ctx.downloadAsset) throw error;
        return remoteVersion(ctx, AbortSignal.any([signal, AbortSignal.timeout(15_000)]));
      });
      if (!/^\d+\.\d+\.\d+$/.test(latest)) throw new Error("Invalid version");
      setLatestVersion(ctx, latest);
      return {
        ok: true,
        refreshStatus: true,
        data: { latestVersion: latest },
        message: t(
          `Latest stable Codex: ${latest}`,
          `Codex 最新稳定版为 ${latest}`,
          `Codex ổn định mới nhất: ${latest}`,
        ),
      };
    }
    case "signIn":
      if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
        return {
          ok: false,
          message: t(
            "Switch Authentication mode to Codex Account (OAuth) to sign in with ChatGPT.",
            "请先将认证方式切回「Codex 账号（OAuth）」再使用 ChatGPT 登录。",
            "Chuyển chế độ xác thực sang Tài khoản Codex (OAuth) để đăng nhập ChatGPT.",
          ),
        };
      }
      await signIn(ctx, signal);
      ctx.reportQuotaUpdated(null);
      return { ok: true, ...refreshAll };
    case "signOut":
      if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
        return {
          ok: false,
          message: t(
            "API Key mode does not use OAuth sign-out.",
            "API Key 模式不使用 OAuth 退出登录。",
            "Chế độ API Key không dùng đăng xuất OAuth.",
          ),
        };
      }
      await signOut(ctx, signal);
      ctx.reportQuotaUpdated(null);
      return { ok: true, ...refreshAll };
    case "syncCredentials": {
      if (resolveAuthConfigSafe(ctx).authMode === "apiKey") {
        return {
          ok: false,
          message: t(
            "API Key mode does not sync OAuth credentials.",
            "API Key 模式无需同步 OAuth 凭据。",
            "Chế độ API Key không đồng bộ thông tin đăng nhập OAuth.",
          ),
        };
      }
      const synced = await syncCodexCredentials(ctx);
      if (synced.changed) {
        ctx.reportQuotaUpdated(null);
        return {
          ok: true,
          ...refreshAll,
          data: synced,
          message: synced.account
            ? t(
                `Synced credentials for ${synced.account}.`,
                `已同步账号凭据：${synced.account}。`,
                `Đã đồng bộ tài khoản ${synced.account}.`,
              )
            : t(
                "Synced local credentials.",
                "已同步本地凭据。",
                "Đã đồng bộ thông tin đăng nhập cục bộ.",
              ),
        };
      }
      if (synced.fingerprint) {
        return {
          ok: true,
          refreshStatus: true,
          data: synced,
          message: t(
            "Credentials are already up to date.",
            "凭据已是最新，无需更新。",
            "Thông tin đăng nhập đã là mới nhất.",
          ),
        };
      }
      return {
        ok: false,
        data: synced,
        message: t(
          "No local Codex credentials available to sync.",
          "未检测到可同步的本地 Codex 凭据。",
          "Không tìm thấy thông tin đăng nhập Codex cục bộ để đồng bộ.",
        ),
      };
    }
    case "refreshModels":
      return { ok: true, refreshModels: true, refreshStatus: true };
    case "refresh":
    case "refreshQuota": {
      const { panel, quota, quotaError } = await inspect(
        ctx,
        AbortSignal.any([signal, AbortSignal.timeout(INSPECT_TIMEOUT_MS)]),
      );
      signal.throwIfAborted();
      ctx.reportStatusUpdated(panel);
      ctx.reportQuotaUpdated(quota);
      if (panel.setupStage === "error") return { ok: false, message: panel.setupMessage };
      if (quotaError) return { ok: false, message: quotaFailure };
      return { ok: true, refreshModels: id === "refresh" && panel.setupStage === "ready" };
    }
    default:
      return {
        ok: false,
        message: t("Unsupported action.", "不支持此操作。", "Thao tác không được hỗ trợ."),
      };
  }
}

export const codexStatusHooks = {
  async getStatus(ctx: KernelHostContext, _opts?: { refresh?: boolean }): Promise<PluginStatusPanel> {
    const { panel, quota } = await readStatus(ctx);
    ctx.reportQuotaUpdated(quota);
    return panel;
  },
  async getQuota(ctx: KernelHostContext, _opts?: { refresh?: boolean }): Promise<PluginQuotaSnapshot> {
    const { quota, quotaError, panel } = await readStatus(ctx);
    if (quotaError) throw new Error("Codex quota is unavailable");
    if (panel.setupStage === "error") throw new Error("Could not read Codex account status");
    return quota;
  },
  async runAction(ctx, id, _params, signal): Promise<PluginActionResult> {
    if (activeActions.has(ctx)) {
      return {
        ok: false,
        message: t("Another action is running.", "已有操作正在进行。", "Đang chạy thao tác khác."),
      };
    }
    activeActions.add(ctx);
    try {
      signal.throwIfAborted();
      ctx.reportActionProgress(id, null);
      const result = await action(ctx, id, signal);
      if (result.ok) {
        invalidateStatusInspection(ctx);
        ctx.reportActionProgress(id, 1);
      }
      return result;
    } catch (err) {
      // Keep UI messages generic, but log redacted diagnostics for troubleshooting.
      ctx.log?.("warn", `Codex plugin action "${id}" failed`, {
        aborted: signal.aborted,
        error: redactDiagnostics(
          err instanceof Error ? err.message : String(err),
          collectHostSecrets(ctx),
        ),
      });
      const message = signal.aborted
        ? t("Cancelled.", "已取消。", "Đã hủy.")
        : id === "install" || id === "update"
          ? installFailure
          : id === "checkUpdate"
            ? t("Check npm and your network.", "请检查 npm 和网络连接。", "Kiểm tra npm và kết nối mạng.")
            : id === "signIn"
              ? t(
                  "Sign-in failed. Try `codex login` on this host.",
                  "登录失败。请尝试在该主机运行 codex login。",
                  "Đăng nhập thất bại. Thử codex login trên máy này.",
                )
              : failure;
      return { ok: false, message, refreshStatus: true };
    } finally {
      activeActions.delete(ctx);
    }
  },
} satisfies Pick<KernelDefinition, "getStatus" | "getQuota" | "runAction">;
