import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../ide/ide_hover.dart';
import '../../ide/ide_spinning.dart';
import '../../kernel/agent_kernel.dart' show KernelCapability;
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../models/codex/codex_quota_format.dart' show quotaResets;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import 'usage_charts.dart';
import 'usage_style.dart';

/// One account's slice inside an aggregated [PluginAggregatedPool].
class PluginPoolAccountSlice {
  const PluginPoolAccountSlice({
    required this.index,
    required this.account,
    required this.remainingFraction,
    this.resetAt,
  });

  /// 1-based display index among enabled accounts.
  final int index;
  final PluginAccountInfo account;
  final double remainingFraction;
  final DateTime? resetAt;

  int get remainingPercent => (remainingFraction * 100).clamp(0, 100).round();
}

/// Aggregated quota pool across all enabled accounts for one window
/// (e.g. `Gemini · 5h`, `Gemini · Weekly`, `Codex · 5h`).
class PluginAggregatedPool {
  const PluginAggregatedPool({
    required this.key,
    required this.label,
    required this.remainingPercent,
    required this.slices,
    this.earliestReset,
  });

  final String key;
  final String label;
  final int remainingPercent;
  final List<PluginPoolAccountSlice> slices;
  final DateTime? earliestReset;
}

String _bucketWindowLabel(PluginQuotaBucket bucket, String locale) {
  final named = bucket.name.resolve(locale).trim();
  if (named.isNotEmpty && named != bucket.window) return named;
  return switch (bucket.window.toLowerCase().trim()) {
    '5h' || 'five_hour' => '5h',
    'weekly' || '7d' => 'Weekly',
    'daily' || '24h' || '1d' => '1d',
    final other when other.isNotEmpty => other,
    _ => named,
  };
}

/// Aggregates matching quota buckets across all enabled accounts in [snapshot].
List<PluginAggregatedPool> aggregatePluginQuotaPools(
  PluginAccountsSnapshot snapshot, {
  String locale = 'en',
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  final enabledAccounts = [
    for (final account in snapshot.accounts)
      if (account.enabled && account.status != PluginAccountStatus.signedOut)
        account,
  ];
  if (enabledAccounts.isEmpty) return const [];

  final order = <String>[];
  final labels = <String, String>{};
  final byKey = <String, List<PluginPoolAccountSlice>>{};

  for (final (idx, account) in enabledAccounts.indexed) {
    final slotNumber = idx + 1;
    for (final group in account.quotaGroups) {
      final groupLabel = group.name.resolve(locale).trim();
      for (final bucket in group.buckets) {
        final winRaw = bucket.window.toLowerCase().trim();
        final poolKey = '${groupLabel.toLowerCase()}::$winRaw';
        final winLabel = _bucketWindowLabel(bucket, locale);
        final displayLabel = groupLabel.isEmpty
            ? winLabel
            : '$groupLabel · $winLabel';
        if (!byKey.containsKey(poolKey)) {
          order.add(poolKey);
          labels[poolKey] = displayLabel;
          byKey[poolKey] = [];
        }
        final reset = bucket.resetDateTime?.toLocal();
        final over = reset != null && !reset.isAfter(current);
        final remaining = over ? 1.0 : bucket.remainingFraction.clamp(0.0, 1.0);
        byKey[poolKey]!.add(
          PluginPoolAccountSlice(
            index: slotNumber,
            account: account,
            remainingFraction: remaining,
            resetAt: over ? null : reset,
          ),
        );
      }
    }
  }

  final pools = <PluginAggregatedPool>[];
  for (final key in order) {
    final slices = byKey[key]!;
    if (slices.isEmpty) continue;
    final sum = slices.fold<double>(0, (acc, s) => acc + s.remainingFraction);
    final avgPercent = ((sum / slices.length) * 100).clamp(0, 100).round();
    DateTime? earliest;
    for (final slice in slices) {
      final reset = slice.resetAt;
      if (reset == null || !reset.isAfter(current)) continue;
      if (slice.remainingFraction >= 1.0) continue;
      if (earliest == null || reset.isBefore(earliest)) earliest = reset;
    }
    pools.add(
      PluginAggregatedPool(
        key: key,
        label: labels[key] ?? key,
        remainingPercent: avgPercent,
        slices: List.unmodifiable(slices),
        earliestReset: earliest,
      ),
    );
  }
  return pools;
}

/// Aggregated multi-account quota view embedded in Settings → Usage, pooling
/// quotas across enabled accounts for every installed multi-account kernel
/// plugin (Antigravity, Codex, or third-party plugins).
class UsagePluginAccountsSection extends StatefulWidget {
  const UsagePluginAccountsSection({super.key, this.manager});

  final KernelPluginManager? manager;

  @override
  State<UsagePluginAccountsSection> createState() =>
      _UsagePluginAccountsSectionState();
}

class _UsagePluginAccountsSectionState
    extends State<UsagePluginAccountsSection> {
  final Set<String> _fetched = {};
  final Set<String> _refreshing = {};
  KernelPluginManager? _fetchedFor;

  void _ensureLoaded(
    KernelPluginManager manager,
    List<InstalledPluginRecord> plugins,
  ) {
    if (!identical(_fetchedFor, manager)) {
      _fetchedFor = manager;
      _fetched.clear();
    }
    final toFetch = <String>[];
    for (final plugin in plugins) {
      if (manager.accountsOf(plugin.id) != null ||
          manager.isLoadingAccounts(plugin.id) ||
          !_fetched.add(plugin.id)) {
        continue;
      }
      toFetch.add(plugin.id);
    }
    if (toFetch.isEmpty) return;
    // Defer past build so synchronous loading notifications never trigger
    // markNeedsBuild() during the active frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_fetchedFor, manager)) return;
      for (final pluginId in toFetch) {
        if (manager.accountsOf(pluginId) != null ||
            manager.isLoadingAccounts(pluginId)) {
          continue;
        }
        unawaited(
          manager
              .refreshPluginAccounts(pluginId)
              .catchError((Object _) => null),
        );
      }
    });
  }

  Future<void> _refreshAll(
    KernelPluginManager manager,
    List<InstalledPluginRecord> plugins,
  ) async {
    final ids = [for (final p in plugins) p.id];
    setState(() => _refreshing.addAll(ids));
    try {
      await Future.wait([
        for (final id in ids)
          manager
              .runPluginAccountAction(id, action: 'refreshQuota')
              .catchError(
                (Object _) => const PluginAccountActionResult(ok: false),
              ),
      ]);
    } finally {
      if (mounted) setState(() => _refreshing.removeAll(ids));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: KernelPluginManager.currentChanges,
    builder: (context, _) {
      final manager = widget.manager ?? KernelPluginManager.current;
      if (manager == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: Listenable.merge([manager, manager.quotaChanges]),
        builder: (context, _) => _build(context, manager),
      );
    },
  );

  Widget _build(BuildContext context, KernelPluginManager manager) {
    final plugins = [
      for (final record in manager.enabledPlugins)
        if (record.manifest.capabilities.contains(KernelCapability.accounts) ||
            record.manifest.accounts != null ||
            manager.accountsOf(record.id) != null)
          record,
    ];
    if (plugins.isEmpty) return const SizedBox.shrink();
    _ensureLoaded(manager, plugins);

    final withAccounts = [
      for (final record in plugins)
        if (manager.accountsOf(record.id) case final snap?
            when snap.accounts.isNotEmpty)
          (record: record, snapshot: snap),
    ];
    if (withAccounts.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final now = DateTime.now();
    final isRefreshing = _refreshing.isNotEmpty;

    return UsageCard(
      title: l10n.modelsAccounts,
      trailing: IdeActionButton(
        icon: Codicons.refresh,
        iconSize: 13,
        iconWidget: isRefreshing
            ? IdeSpinning(
                Icon(Codicons.sync, size: 13, color: AppColors.textFaint),
              )
            : null,
        tooltip: l10n.modelsRefreshQuota,
        onPressed: isRefreshing
            ? null
            : () => unawaited(
                _refreshAll(manager, [for (final e in withAccounts) e.record]),
              ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, entry) in withAccounts.indexed) ...[
            if (i > 0) ...[
              const SizedBox(height: 14),
              Container(height: 1, color: UsagePalette.grid),
              const SizedBox(height: 14),
            ],
            _PluginPoolBlock(
              manager: manager,
              record: entry.record,
              snapshot: entry.snapshot,
              locale: locale,
              now: now,
            ),
          ],
        ],
      ),
    );
  }
}

class _PluginPoolBlock extends StatelessWidget {
  const _PluginPoolBlock({
    required this.manager,
    required this.record,
    required this.snapshot,
    required this.locale,
    required this.now,
  });

  final KernelPluginManager manager;
  final InstalledPluginRecord record;
  final PluginAccountsSnapshot snapshot;
  final String locale;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final iconBuilder = buildPluginIcon(
      record.manifest.icon,
      packageDir: manager.installDirOf(record.id),
    );
    final pools = aggregatePluginQuotaPools(snapshot, locale: locale, now: now);
    final balanceOptions = snapshot.effectiveBalanceOptions(
      record.manifest.accounts,
    );
    String? strategyLabel;
    for (final opt in balanceOptions) {
      if (opt.id == snapshot.balanceStrategy) {
        strategyLabel = opt.label.resolve(locale);
        break;
      }
    }
    final activeId = snapshot.activeAccount?.id;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (iconBuilder != null) ...[
              iconBuilder(15, AppColors.text),
              const SizedBox(width: 6),
            ],
            Text(record.manifest.labelFor(locale), style: UsageText.heading),
            if (strategyLabel != null) ...[
              const SizedBox(width: 8),
              Text(strategyLabel, style: UsageText.faint),
            ],
            const Spacer(),
            Text(
              l10n.modelsAccountCount(snapshot.accounts.length),
              style: UsageText.faint,
            ),
          ],
        ),
        if (pools.isNotEmpty) ...[
          for (final pool in pools) ...[
            const SizedBox(height: 12),
            _PoolMeterBlock(
              pool: pool,
              activeAccountId: activeId,
              now: now,
              onActivate: (accountId) => unawaited(
                manager.runPluginAccountAction(
                  record.id,
                  action: 'activate',
                  accountId: accountId,
                ),
              ),
            ),
          ],
        ] else ...[
          const SizedBox(height: 8),
          for (final (idx, account) in snapshot.accounts.indexed) ...[
            if (idx > 0) const SizedBox(height: 4),
            _AccountSummaryLine(
              index: idx + 1,
              color: UsagePalette.series(idx),
              label: account.label,
              isActive: account.id == activeId,
              trailing: account.enabled
                  ? l10n.modelsAccountQuotaUnknown
                  : l10n.modelsAccountDisabled,
              onTap: account.id == activeId || !account.enabled
                  ? null
                  : () => unawaited(
                      manager.runPluginAccountAction(
                        record.id,
                        action: 'activate',
                        accountId: account.id,
                      ),
                    ),
            ),
          ],
        ],
      ],
    );
  }
}

class _PoolMeterBlock extends StatelessWidget {
  const _PoolMeterBlock({
    required this.pool,
    required this.activeAccountId,
    required this.now,
    required this.onActivate,
  });

  final PluginAggregatedPool pool;
  final String? activeAccountId;
  final DateTime now;
  final ValueChanged<String> onActivate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                pool.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UsageText.body.copyWith(fontWeight: FontWeight.w500),
              ),
            ),
            if (pool.earliestReset case final reset?) ...[
              Text(quotaResets(l10n, reset, now), style: UsageText.faint),
              const SizedBox(width: 10),
            ],
            Text(
              '${pool.remainingPercent}%',
              style: UsageText.tabular.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            for (final (i, slice) in pool.slices.indexed) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: _AccountSegmentBar(
                  index: slice.index,
                  remainingFraction: slice.remainingFraction,
                  color: UsagePalette.series(slice.index - 1),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        for (final (i, slice) in pool.slices.indexed) ...[
          if (i > 0) const SizedBox(height: 3),
          _AccountSummaryLine(
            index: slice.index,
            color: UsagePalette.series(slice.index - 1),
            label: slice.account.label,
            isActive: slice.account.id == activeAccountId,
            trailing: [
              '${slice.remainingPercent}%',
              if (slice.resetAt case final reset? when reset.isAfter(now))
                quotaResets(l10n, reset, now),
            ].join(' · '),
            onTap: slice.account.id == activeAccountId
                ? null
                : () => onActivate(slice.account.id),
          ),
        ],
      ],
    );
  }
}

class _AccountSegmentBar extends StatelessWidget {
  const _AccountSegmentBar({
    required this.index,
    required this.remainingFraction,
    required this.color,
  });

  final int index;
  final double remainingFraction;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final frac = remainingFraction.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 14,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppColors.text.withValues(alpha: 0.08)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: frac,
              child: ColoredBox(color: color.withValues(alpha: 0.55)),
            ),
            Center(
              child: Text(
                '$index',
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountSummaryLine extends StatelessWidget {
  const _AccountSummaryLine({
    required this.index,
    required this.color,
    required this.label,
    required this.isActive,
    required this.trailing,
    this.onTap,
  });

  final int index;
  final Color color;
  final String label;
  final bool isActive;
  final String trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      children: [
        Container(
          width: 16,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            '$index',
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UsageText.body.copyWith(
                    fontWeight: isActive ? FontWeight.w600 : null,
                  ),
                ),
              ),
              if (isActive) ...[
                const SizedBox(width: 5),
                Icon(Codicons.check, size: 11, color: color),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(trailing, style: UsageText.tabular),
      ],
    );
    final isOptical = ThemeSurfaceStyle.current != null;
    if (!isOptical) {
      if (onTap == null) return row;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: row,
        ),
      );
    }
    const rowPadding = EdgeInsets.symmetric(horizontal: 6, vertical: 3);
    if (onTap == null) {
      return Padding(padding: rowPadding, child: row);
    }
    final radius = BorderRadius.circular(5);
    return Semantics(
      button: true,
      selected: isActive,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered,
            selected: isActive,
            showSelectedOutline: false,
            padding: rowPadding,
            borderRadius: radius,
            child: row,
          ),
        ),
      ),
    );
  }
}
