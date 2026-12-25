import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../ide/ide_hover.dart';
import '../../kernel/agent_kernel.dart' show KernelCapability;
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../models/codex/codex_quota_format.dart' show quotaResets;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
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
    this.groupLabel = '',
    this.windowKey = '',
    this.windowLabel = '',
    required this.remainingPercent,
    required this.slices,
    this.earliestReset,
  });

  final String key;
  final String label;
  final String groupLabel;
  final String windowKey;
  final String windowLabel;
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

String _localizedWindowLabel(AppLocalizations l10n, PluginAggregatedPool pool) {
  final named = pool.windowLabel.trim();
  final key = pool.windowKey.toLowerCase().trim();
  if (named.isNotEmpty &&
      named.toLowerCase() != key &&
      named != '5h' &&
      named != 'Weekly' &&
      named != '1d') {
    return named;
  }
  return switch (key) {
    '5h' || 'five_hour' => l10n.modelsQuotaHours(5),
    'weekly' || '7d' => l10n.modelsQuotaWeek,
    'daily' || '24h' || '1d' => l10n.modelsQuotaDays(1),
    _ => named.isNotEmpty ? named : pool.label,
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
  final meta =
      <String, ({String label, String group, String key, String win})>{};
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
          meta[poolKey] = (
            label: displayLabel,
            group: groupLabel,
            key: winRaw,
            win: winLabel,
          );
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
    final info = meta[key]!;
    pools.add(
      PluginAggregatedPool(
        key: key,
        label: info.label,
        groupLabel: info.group,
        windowKey: info.key,
        windowLabel: info.win,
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
          manager.refreshPluginAccounts(pluginId).catchError((Object _) => null),
        );
      }
    });
  }

  Future<void> _refreshAll(
    KernelPluginManager manager,
    List<InstalledPluginRecord> plugins,
  ) async {
    await Future.wait([
      for (final plugin in plugins)
        manager
            .startPluginAccountAction(
              plugin.id,
              action: 'refreshQuota',
              recordOutcome: false,
            )
            .catchError((Object _) => null),
    ]);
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
    final isRefreshing = withAccounts.any(
      (entry) =>
          manager.runningActionOf(entry.record.id)?.trackingId ==
              'account:refreshQuota' ||
          manager.isLoadingAccounts(entry.record.id),
    );
    final refreshButton = IdeActionButton(
      icon: Codicons.refresh,
      iconSize: 13,
      spinning: isRefreshing,
      tooltip: l10n.modelsRefreshQuota,
      onPressed: isRefreshing
          ? null
          : () => unawaited(
              _refreshAll(manager, [for (final e in withAccounts) e.record]),
            ),
    );

    if (withAccounts.length == 1) {
      final only = withAccounts.single;
      return UsageCard(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: _PluginPoolBlock(
          manager: manager,
          record: only.record,
          snapshot: only.snapshot,
          locale: locale,
          now: now,
          sectionTitle: l10n.modelsAccounts,
          trailingAction: refreshButton,
        ),
      );
    }

    return UsageCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(l10n.modelsAccounts, style: UsageText.heading)),
              refreshButton,
            ],
          ),
          const SizedBox(height: 6),
          for (final (i, entry) in withAccounts.indexed) ...[
            if (i > 0) ...[
              const SizedBox(height: 7),
              Container(height: 1, color: UsagePalette.grid),
              const SizedBox(height: 7),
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

class _PoolGroup {
  const _PoolGroup({required this.title, required this.pools});

  final String title;
  final List<PluginAggregatedPool> pools;
}

List<_PoolGroup> _groupPools(List<PluginAggregatedPool> pools) {
  final order = <String>[];
  final labels = <String, String>{};
  final byGroup = <String, List<PluginAggregatedPool>>{};
  for (final pool in pools) {
    final key = pool.groupLabel.toLowerCase();
    if (!byGroup.containsKey(key)) {
      order.add(key);
      labels[key] = pool.groupLabel;
      byGroup[key] = [];
    }
    byGroup[key]!.add(pool);
  }
  return [
    for (final key in order)
      _PoolGroup(title: labels[key]!, pools: byGroup[key]!),
  ];
}

class _PluginPoolBlock extends StatefulWidget {
  const _PluginPoolBlock({
    required this.manager,
    required this.record,
    required this.snapshot,
    required this.locale,
    required this.now,
    this.sectionTitle,
    this.trailingAction,
  });

  final KernelPluginManager manager;
  final InstalledPluginRecord record;
  final PluginAccountsSnapshot snapshot;
  final String locale;
  final DateTime now;
  final String? sectionTitle;
  final Widget? trailingAction;

  @override
  State<_PluginPoolBlock> createState() => _PluginPoolBlockState();
}

class _PluginPoolBlockState extends State<_PluginPoolBlock> {
  String? _hoveredAccountId;

  void _setHoveredAccount(String? accountId) {
    if (_hoveredAccountId == accountId) return;
    setState(() => _hoveredAccountId = accountId);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final record = widget.record;
    final snapshot = widget.snapshot;
    final locale = widget.locale;
    final now = widget.now;

    final pluginLabel = record.manifest.labelFor(locale);
    final iconBuilder = buildPluginIcon(
      record.manifest.icon,
      packageDir: widget.manager.installDirOf(record.id),
    );
    final pools = aggregatePluginQuotaPools(snapshot, locale: locale, now: now);
    final multiAccount = snapshot.accounts.length > 1;
    final activeId = snapshot.activeAccount?.id;
    final singleAccount = multiAccount ? null : snapshot.accounts.first;

    String? strategyLabel;
    if (multiAccount) {
      final balanceOptions = snapshot.effectiveBalanceOptions(
        record.manifest.accounts,
      );
      for (final opt in balanceOptions) {
        if (opt.id == snapshot.balanceStrategy) {
          strategyLabel = opt.label.resolve(locale);
          break;
        }
      }
    }

    // Align account legend dot colors with the 1-based enabled slice indices.
    final enabledColorIndex = <String, int>{};
    var slot = 0;
    for (final account in snapshot.accounts) {
      if (account.enabled && account.status != PluginAccountStatus.signedOut) {
        enabledColorIndex[account.id] = slot++;
      }
    }

    void activate(String accountId) => unawaited(
      widget.manager.runPluginAccountAction(
        record.id,
        action: 'activate',
        accountId: accountId,
      ),
    );

    final singleTrailing = singleAccount == null
        ? null
        : !singleAccount.enabled
        ? l10n.modelsAccountDisabled
        : pools.isEmpty
        ? l10n.modelsAccountQuotaUnknown
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (widget.sectionTitle case final title?) ...[
              Text(title, style: UsageText.heading),
              const SizedBox(width: 8),
              Container(width: 1, height: 11, color: UsagePalette.grid),
              const SizedBox(width: 8),
            ],
            if (iconBuilder != null) ...[
              iconBuilder(13, AppColors.text),
              const SizedBox(width: 6),
            ],
            Text(
              pluginLabel,
              style: UsageText.body.copyWith(fontWeight: FontWeight.w600),
            ),
            if (singleAccount != null) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  singleAccount.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UsageText.muted,
                ),
              ),
              if (singleTrailing != null) ...[
                const SizedBox(width: 8),
                Text(singleTrailing, style: UsageText.faint),
              ],
            ] else ...[
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 4,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (strategyLabel != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(strategyLabel, style: UsageText.faint),
                      ),
                    for (final account in snapshot.accounts)
                      _AccountLegendChip(
                        color: switch (enabledColorIndex[account.id]) {
                          final idx? => UsagePalette.series(idx),
                          null => AppColors.textFaint,
                        },
                        label: account.label,
                        isActive: account.id == activeId,
                        highlighted: _hoveredAccountId == account.id,
                        enabled:
                            account.enabled &&
                            account.status != PluginAccountStatus.signedOut,
                        disabledLabel: l10n.modelsAccountDisabled,
                        onHoverChanged:
                            account.enabled &&
                                account.status != PluginAccountStatus.signedOut
                            ? (hovered) => _setHoveredAccount(
                                hovered ? account.id : null,
                              )
                            : null,
                        onTap:
                            account.id == activeId ||
                                !account.enabled ||
                                account.status == PluginAccountStatus.signedOut
                            ? null
                            : () => activate(account.id),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                l10n.modelsAccountCount(snapshot.accounts.length),
                style: UsageText.faint,
              ),
            ],
            if (widget.trailingAction case final action?) ...[
              const SizedBox(width: 6),
              action,
            ],
          ],
        ),
        if (pools.isNotEmpty) ...[
          const SizedBox(height: 5),
          _CompactQuotaTable(
            groups: _groupPools(pools),
            pluginLabel: pluginLabel,
            locale: locale,
            multiAccount: multiAccount,
            hoveredAccountId: _hoveredAccountId,
            onHoverAccount: multiAccount ? _setHoveredAccount : null,
            now: now,
          ),
        ] else if (multiAccount) ...[
          const SizedBox(height: 4),
          Text(l10n.modelsAccountQuotaUnknown, style: UsageText.faint),
        ],
      ],
    );
  }
}

class _AccountLegendChip extends StatelessWidget {
  const _AccountLegendChip({
    required this.color,
    required this.label,
    required this.isActive,
    required this.highlighted,
    required this.enabled,
    required this.disabledLabel,
    this.onHoverChanged,
    this.onTap,
  });

  final Color color;
  final String label;
  final bool isActive;
  final bool highlighted;
  final bool enabled;
  final String disabledLabel;
  final ValueChanged<bool>? onHoverChanged;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(5);
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: UsageText.muted.copyWith(
              fontWeight: isActive ? FontWeight.w600 : null,
              color: enabled
                  ? (isActive ? AppColors.text : AppColors.textMuted)
                  : AppColors.textFaint,
            ),
          ),
        ),
        if (isActive) ...[
          const SizedBox(width: 4),
          Icon(Codicons.check, size: 10, color: color),
        ] else if (!enabled) ...[
          const SizedBox(width: 4),
          Text(disabledLabel, style: UsageText.faint),
        ],
      ],
    );

    Widget chip = HoverBuilder(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) {
        final hoverFill = (hovered || highlighted) && enabled;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered && onTap != null,
            selected: isActive,
            enabled: onTap != null,
            showSelectedOutline: false,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            borderRadius: radius,
            fallbackDecoration: BoxDecoration(
              color: isActive
                  ? AppColors.text.withValues(alpha: hoverFill ? 0.09 : 0.06)
                  : hoverFill
                  ? AppColors.hover
                  : Colors.transparent,
              borderRadius: radius,
            ),
            child: content,
          ),
        );
      },
    );
    if (onHoverChanged != null) {
      chip = MouseRegion(
        onEnter: (_) => onHoverChanged!(true),
        onExit: (_) => onHoverChanged!(false),
        child: chip,
      );
    }
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      selected: isActive,
      label: label,
      child: chip,
    );
  }
}

/// Dense single-line quota rows matching UsageRankList's compact rhythm:
/// wide desktop places the group label and up to two window meters inline on
/// one row; medium widths place windows side-by-side under the group label;
/// narrow panes stack one meter per line.
class _CompactQuotaTable extends StatelessWidget {
  const _CompactQuotaTable({
    required this.groups,
    required this.pluginLabel,
    required this.locale,
    required this.multiAccount,
    required this.hoveredAccountId,
    required this.onHoverAccount,
    required this.now,
  });

  final List<_PoolGroup> groups;
  final String pluginLabel;
  final String locale;
  final bool multiAccount;
  final String? hoveredAccountId;
  final ValueChanged<String?>? onHoverAccount;
  final DateTime now;

  static const _inlineGroupMinWidth = 640.0;
  static const _twoBucketMinWidth = 440.0;
  static const _groupLabelWidth = 144.0;
  static const _bucketGap = 14.0;

  double get _windowLabelWidth =>
      locale.toLowerCase().startsWith('zh') ? 34.0 : 44.0;

  bool _showTitle(_PoolGroup group) {
    final heading = group.title.trim();
    return heading.isNotEmpty &&
        heading.toLowerCase() != pluginLabel.trim().toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasAnyTitle = groups.any(_showTitle);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final inlineWithTitle = width >= _inlineGroupMinWidth;
        final twoBucketsPerRow = width >= _twoBucketMinWidth;
        final barWidth = multiAccount
            ? (width >= 760 ? 96.0 : 80.0)
            : (width >= 760 ? 84.0 : 68.0);

        Widget buildMeter(PluginAggregatedPool pool) {
          final win = _localizedWindowLabel(l10n, pool);
          final reset = pool.earliestReset;
          final resetText = reset != null && reset.isAfter(now)
              ? quotaResets(l10n, reset, now)
              : null;
          final percentColor = pool.remainingPercent <= 10
              ? UsagePalette.error
              : null;

          return Row(
            children: [
              SizedBox(
                width: _windowLabelWidth,
                child: Text(
                  win,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UsageText.faint,
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: barWidth,
                child: _PoolProgressBar(
                  pool: pool,
                  multiAccount: multiAccount,
                  hoveredAccountId: hoveredAccountId,
                  onHoverAccount: onHoverAccount,
                  now: now,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 34,
                child: Text(
                  '${pool.remainingPercent}%',
                  textAlign: TextAlign.right,
                  style: UsageText.tabular.copyWith(
                    fontWeight: FontWeight.w600,
                    color: percentColor,
                  ),
                ),
              ),
              if (resetText != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: IdeHover(
                    message: resetText,
                    child: Text(
                      resetText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UsageText.faint,
                    ),
                  ),
                ),
              ] else
                const Spacer(),
            ],
          );
        }

        Widget buildBucketRow(List<PluginAggregatedPool> pair) {
          if (pair.length == 1) {
            return Row(
              children: [
                Expanded(child: buildMeter(pair.first)),
                if (twoBucketsPerRow) ...[
                  const SizedBox(width: _bucketGap),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: buildMeter(pair[0])),
              const SizedBox(width: _bucketGap),
              Expanded(child: buildMeter(pair[1])),
            ],
          );
        }

        final rows = <Widget>[];
        for (final (gIdx, group) in groups.indexed) {
          final showTitle = _showTitle(group);
          final heading = group.title.trim();
          final step = twoBucketsPerRow ? 2 : 1;

          if (gIdx > 0) {
            rows.add(
              SizedBox(height: inlineWithTitle && hasAnyTitle ? 3 : 5),
            );
          }

          if (showTitle && !inlineWithTitle) {
            rows.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  heading,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UsageText.body.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
            );
          }

          for (var i = 0; i < group.pools.length; i += step) {
            if (i > 0) rows.add(const SizedBox(height: 3));
            final chunk = group.pools.sublist(
              i,
              i + step > group.pools.length ? group.pools.length : i + step,
            );
            final meterRow = step == 2
                ? buildBucketRow(chunk)
                : buildMeter(chunk.first);

            if (inlineWithTitle && hasAnyTitle) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      SizedBox(
                        width: _groupLabelWidth,
                        child: i == 0 && showTitle
                            ? Text(
                                heading,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: UsageText.body,
                              )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: meterRow),
                    ],
                  ),
                ),
              );
            } else {
              rows.add(
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: meterRow,
                ),
              );
            }
          }
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        );
      },
    );
  }
}

class _PoolProgressBar extends StatelessWidget {
  const _PoolProgressBar({
    required this.pool,
    required this.multiAccount,
    required this.hoveredAccountId,
    required this.onHoverAccount,
    required this.now,
  });

  final PluginAggregatedPool pool;
  final bool multiAccount;
  final String? hoveredAccountId;
  final ValueChanged<String?>? onHoverAccount;
  final DateTime now;

  static const _barHeight = 5.0;

  Color _healthColor(double remainingFraction) {
    if (remainingFraction <= 0.10) return UsagePalette.error;
    if (remainingFraction <= 0.30) return AppColors.caution;
    return UsagePalette.series(0);
  }

  Widget _track(double fraction, Color fill, {double opacity = 1.0}) {
    final frac = fraction.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: _barHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppColors.text.withValues(alpha: 0.08)),
            if (frac > 0)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: frac,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill.withValues(alpha: opacity),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!multiAccount && pool.slices.length == 1) {
      final frac = pool.slices.first.remainingFraction.clamp(0.0, 1.0);
      return _track(frac, _healthColor(frac));
    }
    final l10n = context.l10n;
    return Row(
      children: [
        for (final (i, slice) in pool.slices.indexed) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            child: MouseRegion(
              onEnter: onHoverAccount == null
                  ? null
                  : (_) => onHoverAccount!(slice.account.id),
              onExit: onHoverAccount == null
                  ? null
                  : (_) => onHoverAccount!(null),
              child: IdeHover(
                message: [
                  slice.account.label,
                  '${slice.remainingPercent}%',
                  if (slice.resetAt case final reset? when reset.isAfter(now))
                    quotaResets(l10n, reset, now),
                ].join(' · '),
                child: _track(
                  slice.remainingFraction,
                  UsagePalette.series(slice.index - 1),
                  opacity:
                      hoveredAccountId == null ||
                          hoveredAccountId == slice.account.id
                      ? 1.0
                      : 0.35,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
