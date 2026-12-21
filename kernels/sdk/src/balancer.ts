import type {
  BuiltinAccountBalanceStrategy,
  PluginAccountBalanceOption,
  PluginAccountInfo,
  PluginAccountSelectResult,
  PluginAccountsManifest,
} from "./types.ts";

/** Built-in declarative load-balancing strategies with trilingual metadata. */
export const BUILTIN_ACCOUNT_BALANCE_STRATEGIES: Readonly<
  Record<BuiltinAccountBalanceStrategy, PluginAccountBalanceOption>
> = Object.freeze({
  manual: {
    id: "manual",
    label: {
      en: "Manual",
      zh: "手动指定",
      vi: "Thủ công",
    },
    description: {
      en: "Always use the selected active account without automatic switching.",
      zh: "始终使用当前手动选中的账号，不自动切换。",
      vi: "Luôn dùng tài khoản đang chọn mà không tự động chuyển.",
    },
  },
  "fill-first": {
    id: "fill-first",
    label: {
      en: "Fill first",
      zh: "优先用完第一个",
      vi: "Dùng hết tài khoản đầu",
    },
    description: {
      en: "Use the first available account in order until it hits its limit, then move to the next.",
      zh: "按顺序优先使用第一个可用账号，达到限额后再切换到下一个。",
      vi: "Dùng tài khoản khả dụng đầu tiên theo thứ tự cho tới khi hết hạn mức rồi chuyển sang tài khoản tiếp theo.",
    },
  },
  "round-robin": {
    id: "round-robin",
    label: {
      en: "Round robin",
      zh: "轮询分配",
      vi: "Xoay vòng",
    },
    description: {
      en: "Assign each new conversation to the next enabled account and keep it sticky.",
      zh: "为每个新对话轮流分配下一个可用账号，并在同一对话内保持粘性。",
      vi: "Gán mỗi cuộc trò chuyện mới cho tài khoản khả dụng tiếp theo và giữ cố định trong phiên.",
    },
  },
  "most-remaining": {
    id: "most-remaining",
    label: {
      en: "Most remaining",
      zh: "剩余额度最多",
      vi: "Còn nhiều hạn mức nhất",
    },
    description: {
      en: "Pick the enabled account with the highest remaining quota for each new conversation.",
      zh: "为每个新对话优先选择当前剩余额度最高的可用账号。",
      vi: "Chọn tài khoản khả dụng còn nhiều hạn mức nhất cho mỗi cuộc trò chuyện mới.",
    },
  },
});

export function isBuiltinBalanceStrategy(
  id: string,
): id is BuiltinAccountBalanceStrategy {
  return Object.prototype.hasOwnProperty.call(
    BUILTIN_ACCOUNT_BALANCE_STRATEGIES,
    id,
  );
}

/**
 * Builds the ordered list of balance strategy options from a manifest's
 * `accounts` declaration (combining declared built-in strategies and any
 * plugin-defined custom strategies, deduplicated by id).
 */
export function buildBalanceOptions(
  manifest?: PluginAccountsManifest | null,
): PluginAccountBalanceOption[] {
  const seen = new Set<string>();
  const out: PluginAccountBalanceOption[] = [];

  const builtinIds: BuiltinAccountBalanceStrategy[] =
    manifest?.strategies && manifest.strategies.length > 0
      ? manifest.strategies
      : ["manual"];

  for (const id of builtinIds) {
    if (!isBuiltinBalanceStrategy(id) || seen.has(id)) continue;
    seen.add(id);
    out.push(BUILTIN_ACCOUNT_BALANCE_STRATEGIES[id]);
  }

  for (const custom of manifest?.customStrategies ?? []) {
    const id = custom.id.trim();
    if (!id || seen.has(id)) continue;
    seen.add(id);
    out.push({
      ...custom,
      id,
      custom: true,
    });
  }

  return out;
}

/**
 * Whether `account` is currently eligible to serve a request at `nowMs`.
 * Checks `enabled`, `status`, `limitedUntil`, and exhausted quota buckets.
 */
export function isAccountAvailable(
  account: PluginAccountInfo,
  nowMs: number = Date.now(),
): boolean {
  if (!account.enabled) return false;
  if (account.status === "signedOut") return false;
  if (
    typeof account.limitedUntil === "number" &&
    Number.isFinite(account.limitedUntil) &&
    account.limitedUntil > nowMs
  ) {
    return false;
  }
  return true;
}

/**
 * Computes the highest used fraction (`0..1`) across all active (non-reset)
 * quota buckets on `account`, or `null` when no quota data is available.
 */
export function defaultAccountUsedFraction(
  account: PluginAccountInfo,
  nowMs: number = Date.now(),
): number | null {
  const groups = account.quotaGroups;
  if (!groups || groups.length === 0) return null;
  let maxUsed: number | null = null;
  for (const group of groups) {
    for (const bucket of group.buckets) {
      if (!Number.isFinite(bucket.remainingFraction)) continue;
      let used = Math.max(0, Math.min(1, 1 - bucket.remainingFraction));
      if (bucket.resetTime) {
        const resetMs = Date.parse(bucket.resetTime);
        if (Number.isFinite(resetMs) && resetMs <= nowMs) {
          used = 0;
        }
      }
      if (maxUsed === null || used > maxUsed) {
        maxUsed = used;
      }
    }
  }
  return maxUsed;
}

export type AccountBalanceCustomResolver = (input: {
  accounts: readonly PluginAccountInfo[];
  available: readonly PluginAccountInfo[];
  activeAccountId?: string | null;
  sessionId?: string;
  model?: string;
  nowMs: number;
  usedFraction: (account: PluginAccountInfo) => number | null;
}) => PluginAccountSelectResult | string | null;

export interface AccountBalancePickOptions {
  accounts: readonly PluginAccountInfo[];
  strategy: string;
  activeAccountId?: string | null;
  sessionId?: string;
  model?: string;
  exclude?: ReadonlySet<string> | readonly string[];
  nowMs?: number;
  /** Optional model-aware availability check (overrides default check). */
  isAvailable?: (
    account: PluginAccountInfo,
    model: string | undefined,
    nowMs: number,
  ) => boolean;
  /** Optional model-aware used-fraction evaluator (`0..1`, or `null` if unknown). */
  usedFraction?: (
    account: PluginAccountInfo,
    model: string | undefined,
    nowMs: number,
  ) => number | null;
}

/**
 * Stateful account load balancer supporting BaoCode's built-in declarative
 * strategies (`manual`, `fill-first`, `round-robin`, `most-remaining`) as well
 * as plugin-registered custom strategy resolvers, with per-session sticky
 * affinity.
 */
export class AccountBalancer {
  static readonly maxRememberedSessions = 2_000;

  private readonly sticky = new Map<string, string>();
  private readonly customResolvers = new Map<
    string,
    AccountBalanceCustomResolver
  >();
  private turn = 0;

  constructor(
    customResolvers?: Record<string, AccountBalanceCustomResolver>,
  ) {
    if (customResolvers) {
      for (const [id, fn] of Object.entries(customResolvers)) {
        this.registerStrategy(id, fn);
      }
    }
  }

  /** Registers or overrides a custom load-balancing strategy resolver. */
  registerStrategy(
    id: string,
    resolver: AccountBalanceCustomResolver,
  ): void {
    const trimmed = id.trim();
    if (!trimmed) return;
    this.customResolvers.set(trimmed, resolver);
  }

  /** Selects an account and advances stateful counters / session affinity. */
  pick(opts: AccountBalancePickOptions): PluginAccountSelectResult {
    return this.choose(opts, true);
  }

  /** Previews which account `pick` would choose without mutating state. */
  peek(opts: AccountBalancePickOptions): PluginAccountSelectResult {
    return this.choose(opts, false);
  }

  /** Drops sticky session bindings pointing at `accountId`. */
  forgetAccount(accountId: string): void {
    for (const [sessionId, bound] of this.sticky) {
      if (bound === accountId) {
        this.sticky.delete(sessionId);
      }
    }
  }

  /** Drops sticky binding for a specific `sessionId`. */
  forgetSession(sessionId: string): void {
    this.sticky.delete(sessionId);
  }

  /** Resets all sticky session bindings and round-robin turn counters. */
  reset(): void {
    this.sticky.clear();
    this.turn = 0;
  }

  private choose(
    opts: AccountBalancePickOptions,
    take: boolean,
  ): PluginAccountSelectResult {
    const nowMs = opts.nowMs ?? Date.now();
    const excluded =
      opts.exclude instanceof Set
        ? opts.exclude
        : new Set(opts.exclude ?? []);
    const checkAvailable =
      opts.isAvailable ??
      ((account: PluginAccountInfo, _model: string | undefined, now: number) =>
        isAccountAvailable(account, now));
    const evalUsed =
      opts.usedFraction ??
      ((account: PluginAccountInfo, _model: string | undefined, now: number) =>
        defaultAccountUsedFraction(account, now));

    const available = opts.accounts.filter(
      (account) =>
        !excluded.has(account.id) && checkAvailable(account, opts.model, nowMs),
    );

    const strategy = (opts.strategy || "manual").trim() || "manual";

    // Custom strategy registered on this balancer takes precedence.
    const custom = this.customResolvers.get(strategy);
    if (custom) {
      const raw = custom({
        accounts: opts.accounts,
        available,
        activeAccountId: opts.activeAccountId,
        sessionId: opts.sessionId,
        model: opts.model,
        nowMs,
        usedFraction: (account) => evalUsed(account, opts.model, nowMs),
      });
      if (raw === null) {
        return { accountId: null, strategy };
      }
      const res: PluginAccountSelectResult =
        typeof raw === "string"
          ? { accountId: raw, strategy }
          : { ...raw, strategy: raw.strategy ?? strategy };
      if (take && opts.sessionId && res.accountId) {
        this.remember(opts.sessionId, res.accountId);
      }
      return res;
    }

    if (available.length === 0) {
      return { accountId: null, strategy, reason: "no_available_account" };
    }

    if (strategy === "manual") {
      const active = opts.activeAccountId
        ? available.find((a) => a.id === opts.activeAccountId)
        : undefined;
      if (active) {
        return { accountId: active.id, strategy };
      }
      // If active account is excluded or unavailable in manual mode, only fall
      // back to the explicitly active account if it exists and is not excluded
      // (even when limited, manual mode honors user selection unless disabled).
      const explicit = opts.activeAccountId
        ? opts.accounts.find(
            (a) =>
              a.id === opts.activeAccountId &&
              !excluded.has(a.id) &&
              a.enabled &&
              a.status !== "signedOut",
          )
        : undefined;
      if (explicit) {
        return { accountId: explicit.id, strategy };
      }
      return { accountId: available[0]!.id, strategy };
    }

    if (strategy === "fill-first") {
      return { accountId: available[0]!.id, strategy };
    }

    // Sticky strategies (`round-robin`, `most-remaining`): preserve session affinity.
    if (opts.sessionId) {
      const kept = this.sticky.get(opts.sessionId);
      if (kept) {
        const hit = available.find((a) => a.id === kept);
        if (hit) {
          return { accountId: hit.id, strategy, reason: "sticky" };
        }
      }
    }

    let picked: PluginAccountInfo;
    if (strategy === "most-remaining") {
      picked = available.reduce((best, next) => {
        const bestUsed = evalUsed(best, opts.model, nowMs) ?? 0;
        const nextUsed = evalUsed(next, opts.model, nowMs) ?? 0;
        return nextUsed < bestUsed ? next : best;
      });
    } else {
      // `round-robin` (and fallback for unknown declarative strategy names).
      const idx = this.turn % available.length;
      if (take) this.turn++;
      picked = available[idx]!;
    }

    if (take && opts.sessionId) {
      this.remember(opts.sessionId, picked.id);
    }
    return { accountId: picked.id, strategy };
  }

  private remember(sessionId: string, accountId: string): void {
    this.sticky.delete(sessionId);
    this.sticky.set(sessionId, accountId);
    if (this.sticky.size > AccountBalancer.maxRememberedSessions) {
      const oldest = this.sticky.keys().next().value;
      if (oldest !== undefined) {
        this.sticky.delete(oldest);
      }
    }
  }
}
