import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../kernel/agent_kernel.dart' show KernelCapability;
import '../../kernel/kernel_types.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../l10n/l10n.dart';
import '../../models/plugin_quota_windows.dart' show pluginQuotaWindowsFor;
import '../../theme/codicons.dart';
import '../chat_session.dart';
import 'composer_picker.dart';

/// Compact account and load-balance switcher rendered in the chat composer
/// bottom toolbar whenever the active model/kernel belongs to a plugin with
/// [KernelCapability.accounts].
class PluginAccountPicker extends StatefulWidget {
  const PluginAccountPicker({
    super.key,
    required this.session,
    this.tapRegionGroupId,
    this.focusNode,
  });

  final ChatSession session;
  final Object? tapRegionGroupId;
  final FocusNode? focusNode;

  @override
  State<PluginAccountPicker> createState() => _PluginAccountPickerState();
}

class _PluginAccountPickerState extends State<PluginAccountPicker> {
  static const _accountPrefix = 'acct:';
  static const _balancePrefix = 'bal:';

  final Set<String> _requested = {};
  KernelPluginManager? _requestedFor;

  String? _activePluginId(KernelPluginManager manager) {
    final rawModel = widget.session.models?.selected.id;
    final ref = parsePluginModelRef(rawModel);
    final candidateId = ref?.pluginId ?? widget.session.kernel.id;
    final record = manager.findByKernelId(candidateId);
    if (record == null || !record.enabled) return null;
    final supportsAccounts =
        record.manifest.capabilities.contains(KernelCapability.accounts) ||
        record.manifest.accounts != null ||
        manager.accountsOf(record.id) != null;
    return supportsAccounts ? record.id : null;
  }

  void _maybeFetchAccounts(KernelPluginManager manager, String pluginId) {
    if (!identical(_requestedFor, manager)) {
      _requestedFor = manager;
      _requested.clear();
    }
    if (manager.accountsOf(pluginId) != null ||
        manager.isLoadingAccounts(pluginId) ||
        !_requested.add(pluginId)) {
      return;
    }
    // Defer past the active build pass: IoKernelPluginManager synchronously
    // notifies listeners when marking accounts loading, which would otherwise
    // trigger setState()/markNeedsBuild() during build across ChatSession and
    // ChatQuotaBar.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_requestedFor, manager)) return;
      if (manager.accountsOf(pluginId) != null ||
          manager.isLoadingAccounts(pluginId)) {
        return;
      }
      unawaited(
        manager.refreshPluginAccounts(pluginId).catchError((Object _) => null),
      );
    });
  }

  String? _accountSummary(
    PluginAccountInfo account,
    String? rawModel,
    String locale,
    DateTime now,
  ) {
    final l10n = context.l10n;
    final limitedUntil = account.limitedUntilDateTime;
    if (limitedUntil != null && limitedUntil.isAfter(now)) {
      return l10n.modelsAccountLimited;
    }
    final quota = account.quotaSnapshot;
    if (quota != null) {
      final windows = pluginQuotaWindowsFor(quota, rawModel, locale: locale);
      if (windows.isNotEmpty) {
        final minLeft = windows
            .map((w) => w.leftPercent)
            .reduce((a, b) => a < b ? a : b)
            .clamp(0, 100)
            .round();
        return '$minLeft%';
      }
    }
    if (!account.enabled) return l10n.modelsAccountDisabled;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.session.isDisposed) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: KernelPluginManager.currentChanges,
      builder: (context, _) {
        if (widget.session.isDisposed) return const SizedBox.shrink();
        final manager = KernelPluginManager.current;
        if (manager == null) return const SizedBox.shrink();
        return ListenableBuilder(
          listenable: Listenable.merge([
            widget.session,
            manager,
            manager.quotaChanges,
          ]),
          builder: (context, _) {
            if (widget.session.isDisposed) return const SizedBox.shrink();
            return _buildPicker(context, manager);
          },
        );
      },
    );
  }

  Widget _buildPicker(BuildContext context, KernelPluginManager manager) {
    final pluginId = _activePluginId(manager);
    if (pluginId == null) return const SizedBox.shrink();
    _maybeFetchAccounts(manager, pluginId);

    final snapshot = manager.accountsOf(pluginId);
    if (snapshot == null || snapshot.accounts.isEmpty) {
      return const SizedBox.shrink();
    }

    final record = manager.findByKernelId(pluginId);
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final now = DateTime.now();
    final rawModel = widget.session.models?.selected.id;
    final active = snapshot.activeAccount ?? snapshot.accounts.first;
    final balanceOptions = snapshot.effectiveBalanceOptions(
      record?.manifest.accounts,
    );
    final currentStrategy = snapshot.balanceStrategy;

    final accountsGroup = KernelOptionGroup('accounts', l10n.modelsAccounts);
    final balanceGroup = KernelOptionGroup('balance', l10n.modelsBalance);

    final options = <KernelOption>[
      for (final account in snapshot.accounts)
        KernelOption(
          '$_accountPrefix${account.id}',
          account.label,
          Codicons.account,
          _accountSummary(account, rawModel, locale, now) ?? '',
          caution:
              account.limitedUntilDateTime != null &&
              account.limitedUntilDateTime!.isAfter(now),
          group: accountsGroup,
        ),
      if (balanceOptions.length > 1)
        for (final strategy in balanceOptions)
          KernelOption(
            '$_balancePrefix${strategy.id}',
            strategy.label.resolve(locale),
            Codicons.arrowSwap,
            strategy.id == currentStrategy ? '✓' : '',
            group: balanceGroup,
          ),
    ];

    final selectedOption = options.firstWhere(
      (o) => o.id == '$_accountPrefix${active.id}',
      orElse: () => options.first,
    );

    return ComposerPicker(
      resetScope: widget.session,
      options: options,
      selected: selectedOption,
      label: active.label,
      descriptionAside: true,
      alwaysShowGroups: balanceOptions.length > 1,
      title: record?.manifest.labelFor(locale) ?? l10n.modelsAccounts,
      tooltip: '${l10n.modelsAccounts}: ${active.label}',
      menuWidth: 256,
      tapRegionGroupId: widget.tapRegionGroupId,
      focusNode: widget.focusNode,
      pillIconBuilder: (size, color) =>
          Icon(Codicons.account, size: size, color: color),
      footers: [
        (
          label: l10n.modelsRefreshQuota,
          icon: Codicons.refresh,
          onTap: () => unawaited(
            manager.runPluginAccountAction(pluginId, action: 'refreshQuota'),
          ),
        ),
      ],
      onSelected: (option) {
        if (option.id.startsWith(_accountPrefix)) {
          final targetId = option.id.substring(_accountPrefix.length);
          if (targetId != active.id) {
            unawaited(
              manager.runPluginAccountAction(
                pluginId,
                action: 'activate',
                accountId: targetId,
              ),
            );
          }
        } else if (option.id.startsWith(_balancePrefix)) {
          final nextStrategy = option.id.substring(_balancePrefix.length);
          if (nextStrategy != currentStrategy) {
            unawaited(
              manager.runPluginAccountAction(
                pluginId,
                action: 'setBalance',
                strategy: nextStrategy,
              ),
            );
          }
        }
      },
    );
  }
}
