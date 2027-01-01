import 'package:flutter/foundation.dart' show ChangeNotifier, Listenable;

import '../chat/chat_session.dart';
import '../kernel/agent_kernel.dart' show KernelCapability, KernelChoiceKind;
import '../kernel/kernel_types.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../models/codex/codex_service.dart';
import '../models/codex/codex_usage.dart';
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../models/plugin_quota_windows.dart';

typedef _PluginQuotaRef = ({
  KernelPluginManager manager,
  String pluginId,
  String modelId,
  String rawModel,
  String? host,
  InstalledPluginRecord? record,
});

/// A conversation's quota as the phone reads it (see
/// [LinkSessionUpdate.quota]): on a model of ChatGPT/Antigravity Cloud Code
/// accounts, theirs, as the bar under the composer has it (ChatQuotaBar); on a
/// plugin model with quota support, its quota pools; on Claude's own, the
/// plan's limits, as its kernel tells them.
class LinkQuota {
  LinkQuota({
    required this.providers,
    required this.codex,
    KernelPluginManager? Function()? plugins,
  }) : _plugins = plugins ?? (() => KernelPluginManager.current),
       _pluginChanges = _PluginQuotaListenable(
         plugins ?? (() => KernelPluginManager.current),
         trackCurrent: plugins == null,
       );

  final ModelProviders providers;
  final CodexService codex;
  final KernelPluginManager? Function() _plugins;
  final _PluginQuotaListenable _pluginChanges;

  /// Tells when what [of] gives may have changed, but for the session's
  /// own (its limits, its model).
  late final Listenable changes = Listenable.merge([
    providers,
    codex,
    _pluginChanges,
  ]);

  /// The provider of [session]'s model, when it has ChatGPT or Cloud Code
  /// accounts.
  ModelProvider? _provider(ChatSession session) {
    final raw = session.selected(KernelChoiceKind.model);
    if (parsePluginModelRef(raw) != null) return null;
    final ref = parseModelRef(raw);
    return switch (providers.provider(ref?.provider)) {
      final provider?
          when provider.protocol.usesAccounts && provider.accounts.isNotEmpty =>
        provider,
      _ => null,
    };
  }

  /// The plugin of [session]'s model, when it is a `@plugin:` ref with quota
  /// capability or a cached quota snapshot.
  _PluginQuotaRef? _plugin(ChatSession session) {
    final raw = session.selected(KernelChoiceKind.model);
    final ref = parsePluginModelRef(raw);
    if (ref == null) return null;
    final manager = _plugins();
    if (manager == null) return null;
    // Plugins run locally on desktop even for remote SSH/WSL projects.
    const String? host = null;
    final record = manager.findByKernelId(ref.pluginId);
    final canonicalId = record?.id ?? ref.pluginId;
    final hasQuota =
        (record != null &&
            record.enabled &&
            (record.manifest.capabilities.contains(KernelCapability.quota) ||
                record.manifest.capabilities.contains(
                  KernelCapability.accounts,
                ))) ||
        manager.quotaOf(canonicalId, host: host) != null ||
        manager.accountsOf(canonicalId, host: host) != null;
    if (!hasQuota) return null;
    return (
      manager: manager,
      pluginId: canonicalId,
      modelId: ref.modelId,
      rawModel: raw!,
      host: host,
      record: record,
    );
  }

  /// [session]'s quota now; null when it has none told here (another
  /// provider's model, an API key).
  Map<String, Object?>? of(ChatSession session) {
    if (_provider(session) case final provider?) {
      return _accounts(session, provider);
    }
    if (_plugin(session) case final plugin?) {
      return _pluginQuota(session, plugin);
    }
    // Another provider's (or non-quota plugin's) model: its limits are its own.
    if (parseModelRef(session.selected(KernelChoiceKind.model)) != null) {
      return null;
    }
    final limits = session.stats?.limits ?? const <RateLimitWindow>[];
    if (limits.isEmpty) return null;
    final now = DateTime.now();
    final full = [
      for (final limit in limits)
        if (limit.utilization >= 1 && (limit.resetsAt?.isAfter(now) ?? false))
          limit.resetsAt!,
    ];
    final back =
        session.usageLimitResetsAt ??
        full.fold<DateTime?>(
          null,
          (latest, at) => latest == null || at.isAfter(latest) ? at : latest,
        );
    return {
      'provider': session.models?.selected.group?.label ?? 'Claude',
      'back': ?back?.millisecondsSinceEpoch,
      'accounts': [
        {
          'windows': [for (final limit in limits) _limit(limit)],
        },
      ],
    };
  }

  /// Asked again: the accounts', [force]d however lately they were
  /// learned; the plan's only [force]d, as the user asks (with no agent
  /// running, its kernel starts one to ask), and at most so often.
  Future<void> refresh(ChatSession session, {bool force = true}) async {
    if (_provider(session) case final provider?) {
      await codex.refreshUsage(provider, force: force);
    } else if (_plugin(session) case final plugin?) {
      final supportsAccounts =
          (plugin.record?.manifest.capabilities.contains(
                KernelCapability.accounts,
              ) ??
              false) ||
          plugin.manager.accountsOf(plugin.pluginId, host: plugin.host) != null;
      if (supportsAccounts) {
        await plugin.manager.refreshPluginAccounts(
          plugin.pluginId,
          refresh: force,
          host: plugin.host,
        );
      } else {
        await plugin.manager.refreshPluginQuota(
          plugin.pluginId,
          force: force,
          host: plugin.host,
        );
      }
    } else if (force &&
        parseModelRef(session.selected(KernelChoiceKind.model)) == null) {
      await session.refreshUsage();
    }
  }

  /// Switches the active account of [session]'s multi-account plugin to
  /// [accountId]. Returns null when [session]'s model does not support
  /// account activation.
  Future<PluginAccountActionResult?> activateAccount(
    ChatSession session,
    String accountId,
  ) async {
    final trimmed = accountId.trim();
    if (trimmed.isEmpty) return null;
    final plugin = _plugin(session);
    if (plugin == null) return null;
    final snapshot = plugin.manager.accountsOf(
      plugin.pluginId,
      host: plugin.host,
    );
    final supportsAccounts =
        (plugin.record?.manifest.capabilities.contains(
              KernelCapability.accounts,
            ) ??
            false) ||
        snapshot != null;
    if (!supportsAccounts) return null;
    final canActivate =
        snapshot?.canActivate ??
        plugin.record?.manifest.accounts?.canActivate ??
        true;
    if (!canActivate) return null;
    return plugin.manager.runPluginAccountAction(
      plugin.pluginId,
      action: 'activate',
      accountId: trimmed,
      host: plugin.host,
    );
  }

  /// Changes the account load-balancing strategy of [session]'s plugin or
  /// multi-account upstream provider to [strategy]. Returns null when
  /// [session]'s model does not support account balancing.
  Future<PluginAccountActionResult?> setBalance(
    ChatSession session,
    String strategy,
  ) async {
    final trimmed = strategy.trim();
    if (trimmed.isEmpty) return null;
    if (_plugin(session) case final plugin?) {
      final supportsAccounts =
          (plugin.record?.manifest.capabilities.contains(
                KernelCapability.accounts,
              ) ??
              false) ||
          plugin.manager.accountsOf(plugin.pluginId, host: plugin.host) != null;
      if (!supportsAccounts) return null;
      return plugin.manager.runPluginAccountAction(
        plugin.pluginId,
        action: 'setBalance',
        strategy: trimmed,
        host: plugin.host,
      );
    }
    if (_provider(session) case final provider?) {
      final parsed = AccountBalance.values
          .where((value) => value.id == trimmed)
          .firstOrNull;
      if (parsed == null) return null;
      if (provider.balance != parsed) {
        await providers.save(provider.copyWith(balance: parsed));
      }
      return const PluginAccountActionResult(ok: true);
    }
    return null;
  }

  Map<String, Object?> _pluginQuota(
    ChatSession session,
    _PluginQuotaRef plugin,
  ) {
    final manager = plugin.manager;
    final accountsSnapshot = manager.accountsOf(
      plugin.pluginId,
      host: plugin.host,
    );
    final options = <KernelOption>[
      ...manager.cachedModelsOf(plugin.pluginId, host: plugin.host),
      ...?session.models?.options,
    ];
    final providerName =
        plugin.record?.manifest.label ??
        manager.endpointOf(plugin.pluginId)?.label ??
        plugin.pluginId;
    final now = DateTime.now();

    if (accountsSnapshot != null && accountsSnapshot.accounts.isNotEmpty) {
      final activeId = accountsSnapshot.activeAccount?.id;
      final canActivate =
          (accountsSnapshot.canActivate ??
              plugin.record?.manifest.accounts?.canActivate ??
              true) &&
          accountsSnapshot.accounts.length > 1;
      final balanceOptions = accountsSnapshot.effectiveBalanceOptions(
        plugin.record?.manifest.accounts,
      );
      DateTime? backAt;
      var allLimited = true;
      final accountPayloads = <Map<String, Object?>>[];
      for (final account in accountsSnapshot.accounts) {
        final acctQuota = account.quotaSnapshot;
        final windows = acctQuota == null
            ? const <CodexWindow>[]
            : pluginQuotaWindowsFor(
                acctQuota,
                plugin.rawModel,
                options: options,
              );
        final windowUntil = pluginQuotaLimitedUntil(windows, now);
        final explicitUntil = account.limitedUntilDateTime;
        final until =
            explicitUntil != null &&
                explicitUntil.isAfter(now) &&
                (windowUntil == null || explicitUntil.isAfter(windowUntil))
            ? explicitUntil
            : windowUntil;
        final isOff =
            !account.enabled || account.status == PluginAccountStatus.signedOut;
        if (!isOff) {
          if (until == null) {
            allLimited = false;
          } else if (backAt == null || until.isBefore(backAt)) {
            backAt = until;
          }
        }
        accountPayloads.add({
          'id': account.id,
          'name': maskPluginAccount(account.label),
          'plan': ?account.plan,
          if (account.id == activeId) 'current': true,
          if (isOff) 'off': true,
          'until': ?until?.millisecondsSinceEpoch,
          'error': ?account.error,
          'at': ?account.quotaUpdatedAt,
          'windows': [
            for (final window in windows)
              {
                'minutes': ?window.minutes,
                'name': ?window.name,
                'left': window.leftPercent.round(),
                'resets': ?window.resetsAt?.millisecondsSinceEpoch,
              },
          ],
        });
      }
      return {
        'provider': providerName,
        'back': ?(allLimited ? backAt?.millisecondsSinceEpoch : null),
        if (canActivate) 'canActivate': true,
        if (balanceOptions.length > 1) ...{
          'balance': accountsSnapshot.balanceStrategy,
          'balanceOptions': [
            for (final option in balanceOptions)
              {'id': option.id, 'label': option.label.toJson()},
          ],
        },
        'accounts': accountPayloads,
      };
    }

    final quota = manager.quotaOf(plugin.pluginId, host: plugin.host);
    final windows = quota == null
        ? const <CodexWindow>[]
        : pluginQuotaWindowsFor(quota, plugin.rawModel, options: options);
    final until = pluginQuotaLimitedUntil(windows, now);
    final rawAccount =
        quota?.account?.trim() ??
        manager.statusOf(plugin.pluginId, host: plugin.host)?.account?.trim();
    final account = rawAccount != null && rawAccount.isNotEmpty
        ? maskPluginAccount(rawAccount)
        : null;
    final error = manager.quotaError(plugin.pluginId, host: plugin.host);
    return {
      'provider': providerName,
      'back': ?until?.millisecondsSinceEpoch,
      'accounts': [
        {
          'name': ?account,
          'until': ?until?.millisecondsSinceEpoch,
          'error': ?error,
          'at': ?quota?.updatedAt,
          'windows': [
            for (final window in windows)
              {
                'minutes': ?window.minutes,
                'name': ?window.name,
                'left': window.leftPercent.round(),
                'resets': ?window.resetsAt?.millisecondsSinceEpoch,
              },
          ],
        },
      ],
    };
  }

  Map<String, Object?> _accounts(ChatSession session, ModelProvider provider) {
    final model = parseModelRef(session.selected(KernelChoiceKind.model))
        ?.model;
    final current = codex
        .accountForModel(provider, session: session.sessionId, model: model)
        ?.id;
    return {
      'provider': provider.name,
      'back': ?codex.backAtFor(provider, model: model)?.millisecondsSinceEpoch,
      if (provider.accounts.length > 1) ...{
        'balance': provider.balance.id,
        'balanceOptions': [
          for (final balance in AccountBalance.values)
            if (builtinPluginAccountBalanceOptions[balance.id]
                case final option?)
              {'id': option.id, 'label': option.label.toJson()},
        ],
      },
      'accounts': [
        for (final account in provider.accounts)
          if (codex.usage(provider.id, account.id) case final usage)
            {
              'name': account.displayName,
              'plan': ?(usage?.plan ?? account.plan),
              if (account.id == current) 'current': true,
              if (!account.enabled || codex.signedOut(provider.id, account.id))
                'off': true,
              'until': ?codex
                  .limitedUntilFor(provider.id, account.id, model: model)
                  ?.millisecondsSinceEpoch,
              'error': ?codex.error(provider.id, account.id),
              'at': ?usage?.at.millisecondsSinceEpoch,
              'windows': [
                // Those of the conversation's model, where an account's
                // quota is of some (Antigravity's groups).
                for (final window
                    in usage?.windowsFor(model) ?? const <CodexWindow>[])
                  {
                    'minutes': ?window.minutes,
                    'name': ?window.name,
                    'left': window.leftPercent.round(),
                    'resets': ?window.resetsAt?.millisecondsSinceEpoch,
                  },
              ],
            },
      ],
    };
  }

  /// A limit as Claude Code names it (`5-hour limit`, `Weekly Opus
  /// limit`): how long, and of what, for the phone to say in its words.
  static Map<String, Object?> _limit(RateLimitWindow limit) {
    final label = limit.label;
    final scoped = RegExp(r'^Weekly (.+) limit$').firstMatch(label);
    final resets = limit.resetsAt;
    // Past its reset, the window starts over.
    final over = resets != null && !resets.isAfter(DateTime.now());
    return {
      ...switch (label) {
        '5-hour limit' => {'minutes': 300},
        'Weekly limit' => {'minutes': 10080},
        _ when scoped != null => {'minutes': 10080, 'name': scoped.group(1)},
        _ => {'name': label},
      },
      'left': over
          ? 100
          : ((1 - limit.utilization) * 100).clamp(0, 100).round(),
      'resets': ?resets?.millisecondsSinceEpoch,
    };
  }
}

/// Bridges [KernelPluginManager.quotaChanges] (and optional swaps of
/// [KernelPluginManager.current]) to a [Listenable], subscribing only while it
/// has active listeners.
class _PluginQuotaListenable extends ChangeNotifier {
  _PluginQuotaListenable(this._read, {required this.trackCurrent});

  final KernelPluginManager? Function() _read;
  final bool trackCurrent;
  KernelPluginManager? _attached;
  Listenable? _quotaChanges;

  void _sync({bool notify = false}) {
    final next = _read();
    if (!identical(_attached, next)) {
      _detach();
      _attached = next;
      if (next != null) {
        _quotaChanges = next.quotaChanges;
        _quotaChanges!.addListener(notifyListeners);
      }
      if (notify) notifyListeners();
    }
  }

  void _detach() {
    _quotaChanges?.removeListener(notifyListeners);
    _quotaChanges = null;
    _attached = null;
  }

  void _onCurrentChanged() => _sync(notify: true);

  @override
  void addListener(void Function() listener) {
    final had = hasListeners;
    super.addListener(listener);
    if (!had && hasListeners) {
      if (trackCurrent) {
        KernelPluginManager.currentChanges.addListener(_onCurrentChanged);
      }
      _sync();
    }
  }

  @override
  void removeListener(void Function() listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      if (trackCurrent) {
        KernelPluginManager.currentChanges.removeListener(_onCurrentChanged);
      }
      _detach();
    }
  }
}
