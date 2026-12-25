import { existsSync, mkdirSync, mkdtempSync, renameSync, rmSync } from "node:fs";
import { join, resolve } from "node:path";
import { stageRemote, remoteVersion } from "./remote_install.ts";
import {
  findExecutable,
  resolveSpawnCommand,
  type KernelDefinition,
  type KernelHostContext,
  type LocalizedText,
  type PluginActionResult,
  type PluginActionSpec,
  type PluginQuotaGroup,
  type PluginQuotaSnapshot,
  type PluginStatusCard,
  type PluginStatusPanel,
  type RateLimitWindow,
} from "@baocode/kernel-sdk";
import {
  checkCodexHealth,
  CodexHomeError,
  INSTALL_COMMAND,
  managedBinaryPath,
  openCodex,
  parseCodexAuthFile,
  redactDiagnostics,
  resolveCodexBinary,
  resolveEffectiveCodexHome,
} from "./connection.ts";

const ACCOUNT_READ_TIMEOUT_MS = 8_000;
const RATE_LIMITS_TIMEOUT_MS = 8_000;
const INSPECT_TIMEOUT_MS = 20_000;

function t(en: string, zh: string, vi: string): LocalizedText {
  return { en, zh, vi };
}

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown> : {};
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value.trim() : undefined;
}

function maskedEmail(raw: unknown): string | null {
  const parts = text(raw)?.match(/^([^@\s])[^@\s]*(@[^@\s]+)$/u);
  return parts ? `${parts[1]}***${parts[2]}` : null;
}

function duration(minutes: unknown, fallback: string): string {
  if (typeof minutes !== "number" || !Number.isSafeInteger(minutes) || minutes <= 0) return fallback;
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
      description: text(snapshot.normalModelSlug)?.replaceAll("-", " ") ??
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

const latestVersions = new WeakMap<KernelHostContext, string>();
const activeActions = new WeakSet<KernelHostContext>();
const inspections = new WeakMap<KernelHostContext, { config: object; env: object; task: Promise<Status> }>();

const refresh: PluginActionSpec = {
  id: "refresh", icon: "refresh", label: t("Refresh", "刷新", "Làm mới"),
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
  return !!ctx.pluginDataDir && !text(ctx.config.binaryPath) &&
    (!binary || resolve(binary) === resolve(managedBinaryPath(ctx)));
}

function newerVersion(current: string | null | undefined, latest?: string): boolean {
  const version = current?.match(/\b\d+\.\d+\.\d+(?:-[\w.-]+)?/)?.[0];
  return !!latest && !!version && Bun.semver.order(latest, version) > 0;
}

async function cliPanel(ctx: KernelHostContext): Promise<PluginStatusPanel> {
  const binary = resolveCodexBinary(ctx);
  const health = await checkCodexHealth(ctx);
  const version = health.version ?? null;
  const latest = latestVersions.get(ctx);
  const managed = canManage(ctx, binary);
  const outdated = newerVersion(version, latest);
  const missing = !binary && managed;
  const actions: PluginActionSpec[] = [];
  if (managed && (missing || outdated || health.status === "failed")) {
    actions.push({
      id: missing ? "install" : "update", icon: "cloud-download", style: "primary",
      label: missing ? t("Install", "安装", "Cài đặt") : t("Update", "更新", "Cập nhật"),
      confirm: t(
        "Install the latest @openai/codex with npm in this plugin's data folder?",
        "使用 npm 将最新版 @openai/codex 安装到本插件的数据目录？",
        "Cài @openai/codex mới nhất bằng npm trong thư mục dữ liệu của plugin?",
      ),
    });
  } else if (binary) {
    actions.push({
      id: "checkUpdate", icon: "refresh",
      label: t("Check for updates", "检查更新", "Kiểm tra cập nhật"),
    });
  }
  actions.push(refresh);
  const cards: PluginStatusCard[] = [{
    id: "cli", title: "Codex CLI", actions,
    rows: [
      { label: t("Version", "版本", "Phiên bản"), value: version ?? "—", monospace: true },
      ...(latest ? [{ label: t("Latest", "最新版", "Mới nhất"), value: latest, monospace: true }] : []),
      ...(binary ? [{ label: "CLI", value: binary, monospace: true }] : []),
      ...(missing ? [{ label: t("Terminal", "终端安装", "Terminal"), value: INSTALL_COMMAND,
        copyValue: INSTALL_COMMAND, monospace: true }] : []),
    ],
    ...(outdated && !managed ? { banner: {
      tone: "info" as const,
      message: t("Update Codex with its original installer.", "请通过原安装渠道更新 Codex。", "Cập nhật Codex bằng trình cài đặt ban đầu."),
    } } : {}),
  }];
  const panel: PluginStatusPanel = { cards, version, latestVersion: latest ?? null };
  if (health.status !== "ready") {
    panel.setupStage = missing ? "needsInstall" : "error";
    panel.setupMessage = missing
      ? t("Install Codex CLI to get started.", "请先安装 Codex CLI。", "Cài đặt Codex CLI để bắt đầu.")
      : t("Check the configured Codex executable.", "请检查配置的 Codex 可执行文件。", "Kiểm tra tệp thực thi Codex đã cấu hình.");
  }
  return panel;
}

function addAccountCard(panel: PluginStatusPanel, result: Record<string, unknown>): boolean {
  const account = object(result.account);
  const provider = text(account.type);
  if (!provider && result.account !== null) throw new Error("Invalid account/read response");
  const needsLogin = !provider && result.requiresOpenaiAuth !== false;
  panel.setupStage = needsLogin ? "needsSignIn" : "ready";
  panel.account = maskedEmail(account.email);
  const signIn = t("Sign in with ChatGPT", "使用 ChatGPT 登录", "Đăng nhập với ChatGPT");
  if (needsLogin) panel.setupMessage = signIn;
  const accountActions: PluginActionSpec[] = [];
  if (needsLogin) {
    accountActions.push({ id: "signIn", label: signIn, icon: "account", style: "primary" });
  } else {
    accountActions.push({ id: "refreshModels", label: t("Refresh models", "刷新模型", "Làm mới mô hình"), icon: "refresh" });
    if (provider === "chatgpt" || provider === "apiKey") accountActions.push({
      id: "signOut", icon: "sign-out", style: "danger",
      label: t("Sign out", "退出登录", "Đăng xuất"),
      confirm: t(
        "Sign out of Codex on this host? This also signs out the CLI in your terminal.",
        "要退出当前主机的 Codex 账号吗？终端中的 Codex CLI 也会退出。",
        "Đăng xuất Codex trên máy này? CLI trong terminal cũng sẽ đăng xuất.",
      ),
    });
  }
  panel.cards.push({
    id: "account", title: t("Account", "账号", "Tài khoản"), actions: accountActions,
    rows: [
      { label: t("Sign-in", "登录方式", "Đăng nhập"),
        value: needsLogin ? t("Not signed in", "未登录", "Chưa đăng nhập")
          : panel.account ?? (provider === "chatgpt" ? "ChatGPT" : provider === "apiKey" ? "API key" :
              provider ?? t("Custom provider", "自定义服务商", "Nhà cung cấp tùy chỉnh")) },
      ...(text(account.planType) ? [{ label: t("Plan", "套餐", "Gói"), value: text(account.planType)! }] : []),
    ],
  });
  return provider === "chatgpt";
}

function quotaCard(quota: PluginQuotaSnapshot, result?: Record<string, unknown>): PluginStatusCard {
  const card: PluginStatusCard = {
    id: "quota", title: t("Plan usage", "套餐用量", "Mức sử dụng gói"),
    quotaGroups: quota.groups,
    actions: [{ id: "refreshQuota", icon: "refresh", label: t("Refresh quota", "刷新额度", "Làm mới hạn mức") }],
  };
  if (!result) {
    card.banner = { tone: "warning", message: quotaFailure };
    return card;
  }
  // Percentage windows alone cannot determine whether the backend permits use.
  if (result.ordinaryUsageAllowed === false) {
    card.banner = {
      tone: "warning",
      message: t("Included plan usage is unavailable.", "当前套餐内额度不可用。", "Hạn mức trong gói hiện không khả dụng."),
    };
  } else if (!quota.groups.length) {
    card.banner = {
      tone: "info",
      message: t("No windows reported.", "当前没有可显示的额度窗口。", "Không có dữ liệu hạn mức."),
    };
  }
  const credits = object(object(result.rateLimits).credits);
  const balance = credits.unlimited === true
    ? t("Unlimited", "不限量", "Không giới hạn")
    : credits.hasCredits === true ? text(credits.balance) : undefined;
  const count = object(result.rateLimitResetCredits).availableCount;
  card.rows = [
    ...(balance ? [{ label: t("Credits", "剩余点数", "Tín dụng"), value: balance }] : []),
    ...(typeof count === "number" && Number.isInteger(count) && count >= 0 ? [{
      label: t("Available resets", "可用重置次数", "Lượt đặt lại còn lại"), value: String(count),
    }] : []),
  ];
  return card;
}

function fallbackAccountReadFromLocalAuth(
  ctx: KernelHostContext,
): Record<string, unknown> | null {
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
  const panel = await cliPanel(ctx);
  const quota: PluginQuotaSnapshot = { groups: [], updatedAt: Date.now() };
  if (panel.setupStage) return { panel, quota };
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
          error: redactDiagnostics(readErr instanceof Error ? readErr.message : String(readErr)),
        });
        result = fallback;
      }
      const subscription = addAccountCard(panel, result);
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
      error: redactDiagnostics(err instanceof Error ? err.message : String(err)),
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
  const pending = inspections.get(ctx);
  if (pending && pending.config === ctx.config && pending.env === ctx.env) return pending.task;
  const { config, env } = ctx;
  const task: Promise<Status> = inspect(ctx, AbortSignal.timeout(INSPECT_TIMEOUT_MS)).then((status) => {
    // Logging out or switching the CLI while an old usage RPC was pending
    // must not republish the previous account's quota.
    if (inspections.get(ctx)?.task !== task || config !== ctx.config || env !== ctx.env) {
      return readStatus(ctx);
    }
    return status;
  }).finally(() => {
    if (inspections.get(ctx)?.task === task) inspections.delete(ctx);
  });
  inspections.set(ctx, { config, env, task });
  return task;
}

export async function signInCodexHome(
  ctx: KernelHostContext,
  codexHome: string | undefined,
  signal: AbortSignal,
  progressActionId = "signIn",
): Promise<void> {
  // The app-server owns the browser callback, token exchange and credential store.
  // Device authorization avoids forwarding a callback listener over SSH.
  const remote = ctx.hostInfo?.isRemote;
  const type = remote ? "chatgptDeviceCode" : "chatgpt";
  const deadline = AbortSignal.any([signal, AbortSignal.timeout(5 * 60_000)]);
  const startup = new AbortController();
  let loginId: string | undefined;
  let complete!: (ok: boolean) => void;
  const finished = new Promise<boolean>((resolve) => { complete = resolve; });
  const early = new Map<string, boolean>();
  const abort = () => {
    if (!loginId) startup.abort();
    complete(false);
  };
  deadline.throwIfAborted();
  deadline.addEventListener("abort", abort, { once: true });
  let client: Awaited<ReturnType<typeof openCodex>> | undefined;
  let success = false;
  try {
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
    const url = new URL(String(remote ? login.verificationUrl : login.authUrl));
    if (url.origin !== "https://auth.openai.com" || url.username || url.password) {
      throw new Error("Unrecognized Codex sign-in URL");
    }
    const code = text(login.userCode);
    if (remote && !code) throw new Error("Missing device code");
    ctx.reportActionProgress(progressActionId, null, remote
      ? t(`Enter ${code} at auth.openai.com`, `在 auth.openai.com 输入 ${code}`, `Nhập ${code} tại auth.openai.com`)
      : t("Continue in your browser…", "请在浏览器中继续登录…", "Tiếp tục trong trình duyệt…"));
    if (early.has(loginId)) complete(early.get(loginId)!);
    if (!await Promise.race([ctx.openUrl(url.href), finished])) throw new Error("Could not open sign-in");
    success = await finished;
    if (!success) throw new Error("Sign-in failed");
  } finally {
    deadline.removeEventListener("abort", abort);
    if (client && loginId && !success && !client.isClosed) {
      await client.request("account/login/cancel", { loginId }, 1000).catch(() => {});
    }
    await client?.close();
  }
}

async function signIn(ctx: KernelHostContext, signal: AbortSignal): Promise<void> {
  await signInCodexHome(ctx, undefined, signal, "signIn");
}

async function npm(ctx: KernelHostContext, args: string[], signal: AbortSignal): Promise<string> {
  const executable = findExecutable("npm", { env: ctx.env });
  if (!executable) throw new Error("npm not found");
  signal.throwIfAborted();
  mkdirSync(ctx.pluginDataDir, { recursive: true });
  // Run inside isolated pluginDataDir so project .npmrc cannot hijack the package,
  // while preserving the user's own global ~/.npmrc and proxy/mirror settings.
  const spawnSpec = resolveSpawnCommand(
    executable,
    [...args, "--ignore-scripts", "--fetch-retries=1"],
    { env: ctx.env },
  );
  const proc = Bun.spawn([spawnSpec.command, ...spawnSpec.args], {
    cwd: ctx.pluginDataDir,
    env: ctx.env,
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
    windowsHide: true,
  });
  const abort = () => { try { proc.kill("SIGKILL"); } catch { /* already exited */ } };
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
        ...(stderr.trim() ? { stderr: redactDiagnostics(stderr.trim()).slice(-2000) } : {}),
      });
      throw new Error("npm failed");
    }
    return stdout.trim();
  } finally {
    signal.removeEventListener("abort", abort);
  }
}

async function install(ctx: KernelHostContext, actionId: string, signal: AbortSignal): Promise<void> {
  const target = join(ctx.pluginDataDir, "codex-cli");
  mkdirSync(ctx.pluginDataDir, { recursive: true });
  const work = mkdtempSync(join(ctx.pluginDataDir, ".codex-install-"));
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
    const health = await checkCodexHealth({ ...ctx, config: { ...ctx.config, binaryPath: staged } });
    signal.throwIfAborted();
    if (
      health.status !== "ready" ||
      !health.version?.startsWith("codex-cli ") ||
      (expectedVersion && health.version !== "codex-cli " + expectedVersion) ||
      !canManage(ctx, resolveCodexBinary(ctx))
    ) {
      throw new Error("Staged Codex is not usable");
    }
    // Only swap after validation. Keep the previous copy if a rollback fails.
    if (existsSync(target)) renameSync(target, backup);
    try {
      renameSync(next, target);
    } catch (err) {
      if (existsSync(backup)) {
        keepBackup = true;
        renameSync(backup, target);
        keepBackup = false;
      }
      throw err;
    }
    latestVersions.delete(ctx);
  } finally {
    if (!keepBackup) rmSync(work, { recursive: true, force: true });
  }
}

const refreshAll = { refreshStatus: true, refreshModels: true, refreshQuota: true };

async function action(ctx: KernelHostContext, id: string, signal: AbortSignal): Promise<PluginActionResult> {
  switch (id) {
    case "install":
    case "update":
      if (!canManage(ctx, resolveCodexBinary(ctx))) {
        return { ok: false, message: t("Externally managed CLI.", "请使用原安装渠道管理 CLI。", "CLI do bên ngoài quản lý.") };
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
      latestVersions.set(ctx, latest);
      return {
        ok: true, refreshStatus: true, data: { latestVersion: latest },
        message: t(`Latest stable Codex: ${latest}`, `Codex 最新稳定版为 ${latest}`, `Codex ổn định mới nhất: ${latest}`),
      };
    }
    case "signIn":
      await signIn(ctx, signal);
      ctx.reportQuotaUpdated(null);
      return { ok: true, ...refreshAll };
    case "signOut": {
      const client = await openCodex(ctx, AbortSignal.any([signal, AbortSignal.timeout(15_000)]));
      try {
        await client.request("account/logout");
      } finally {
        await client.close();
      }
      ctx.reportQuotaUpdated(null);
      return { ok: true, ...refreshAll };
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
      return { ok: false, message: t("Unsupported action.", "不支持此操作。", "Thao tác không được hỗ trợ.") };
  }
}

export const codexStatusHooks = {
  async getStatus(ctx: KernelHostContext): Promise<PluginStatusPanel> {
    const { panel, quota } = await readStatus(ctx);
    ctx.reportQuotaUpdated(quota);
    return panel;
  },
  async getQuota(ctx: KernelHostContext): Promise<PluginQuotaSnapshot> {
    const { quota, quotaError, panel } = await readStatus(ctx);
    if (quotaError) throw new Error("Codex quota is unavailable");
    if (panel.setupStage === "error") throw new Error("Could not read Codex account status");
    return quota;
  },
  async runAction(ctx, id, _params, signal): Promise<PluginActionResult> {
    if (activeActions.has(ctx)) {
      return { ok: false, message: t("Another action is running.", "已有操作正在进行。", "Đang chạy thao tác khác.") };
    }
    activeActions.add(ctx);
    try {
      signal.throwIfAborted();
      ctx.reportActionProgress(id, null);
      const result = await action(ctx, id, signal);
      if (result.ok) {
        inspections.delete(ctx);
        ctx.reportActionProgress(id, 1);
      }
      return result;
    } catch (err) {
      // Keep UI messages generic, but log redacted diagnostics for troubleshooting.
      ctx.log?.("warn", `Codex plugin action "${id}" failed`, {
        aborted: signal.aborted,
        error: redactDiagnostics(err instanceof Error ? err.message : String(err)),
      });
      const message = signal.aborted ? t("Cancelled.", "已取消。", "Đã hủy.")
        : id === "install" || id === "update" ? installFailure
        : id === "checkUpdate" ? t("Check npm and your network.", "请检查 npm 和网络连接。", "Kiểm tra npm và kết nối mạng.")
        : id === "signIn" ? t("Sign-in failed. Try `codex login` on this host.", "登录失败。请尝试在该主机运行 codex login。", "Đăng nhập thất bại. Thử codex login trên máy này.")
        : failure;
      return { ok: false, message, refreshStatus: true };
    } finally {
      activeActions.delete(ctx);
    }
  },
} satisfies Pick<KernelDefinition, "getStatus" | "getQuota" | "runAction">;
