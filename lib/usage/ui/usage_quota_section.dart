import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../kernel/kernel_types.dart';
import '../usage_quota.dart';
import '../usage_query.dart';
import 'usage_charts.dart';
import 'usage_style.dart';

/// Settings → Usage's Claude plan: what Claude Code's own calls in the time
/// shown took of each of its limits, how they stand now, the readings over
/// the time; and what a share of the week's came to. None without a
/// reading (no call on a plan in the time).
class UsageQuotaSection extends StatelessWidget {
  const UsageQuotaSection({
    super.key,
    required this.quota,
    this.showResets = false,
    this.reading,
    this.checking = false,
  });

  final UsageQuota? quota;
  final bool showResets;
  final ClaudePlanReading? reading;
  final bool checking;

  static String label(BuildContext context, String type) {
    final l10n = context.l10n;
    return switch (type) {
      'five_hour' => l10n.ustatQuotaFiveHour,
      'seven_day' => l10n.ustatQuotaWeek,
      'seven_day_opus' => l10n.ustatQuotaWeekOf('Opus'),
      'seven_day_sonnet' => l10n.ustatQuotaWeekOf('Sonnet'),
      _ => type,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final windows = quota?.windows ?? const <UsageQuotaWindow>[];
    final per = quota?.tokensPerPercent;
    final lines = [
      for (final (i, window) in windows.indexed)
        UsageLine(
          label: label(context, window.type),
          color: UsagePalette.series(i),
          area: window.type == 'seven_day',
          // As it stood till the next reading: a step, a fall where it
          // started over, not a slope between them.
          points: [
            for (final (j, point) in window.points.indexed) ...[
              if (j > 0)
                (
                  x: point.at.millisecondsSinceEpoch.toDouble(),
                  y: window.points[j - 1].value * 100,
                ),
              (
                x: point.at.millisecondsSinceEpoch.toDouble(),
                y: point.value * 100,
              ),
            ],
          ],
        ),
    ];
    return UsageCard(
      title: l10n.ustatQuota,
      subtitle: windows.isEmpty ? null : l10n.ustatQuotaDetail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showResets) ...[
            Text(
              '${l10n.ustatNextResets} (${DateTime.now().timeZoneName})',
              style: UsageText.label,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 28,
              runSpacing: 10,
              children: [
                for (final (key, title) in [
                  ('5-hour limit', l10n.ustatQuotaFiveHour),
                  ('Weekly limit', l10n.ustatQuotaWeek),
                  ('Weekly Fable limit', l10n.ustatQuotaWeekOf('Fable')),
                ])
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: UsageText.muted),
                      Text(_resetText(context, key), style: UsageText.label),
                    ],
                  ),
              ],
            ),
            if (windows.isNotEmpty) const SizedBox(height: 14),
          ],
          if (windows.isNotEmpty)
            Wrap(
              spacing: 28,
              runSpacing: 10,
              children: [
                for (final (i, window) in windows.indexed)
                  _Stat(
                    color: UsagePalette.series(i),
                    label: label(context, window.type),
                    value: UsageFormat.percent(window.now),
                    // What it took; one that started over, its highest.
                    detail: window.resets > 0
                        ? l10n.ustatQuotaPeak(
                            UsageFormat.percent(window.peak),
                            window.resets,
                          )
                        : l10n.ustatQuotaUsed(UsageFormat.percent(window.used)),
                  ),
              ],
            ),
          if (lines.any((line) => line.points.length > 1)) ...[
            const SizedBox(height: 12),
            UsageLineChart(
              height: 140,
              lines: lines,
              format: (v) => '${v.toStringAsFixed(0)}%',
              xLabel: (x) {
                final at = DateTime.fromMillisecondsSinceEpoch(x.round());
                return '${UsageFormat.day(at)} ${UsageFormat.clock(at)}';
              },
            ),
          ],
          if (per != null) ...[
            const SizedBox(height: 10),
            Text(
              [
                l10n.ustatQuotaPerPercent(UsageFormat.tokens(per)),
                if (quota?.costPerPercent?.text case final cost?)
                  l10n.ustatQuotaPerPercentCost(cost),
              ].join('  ·  '),
              style: UsageText.muted,
            ),
          ],
        ],
      ),
    );
  }

  String _resetText(BuildContext context, String key) {
    final l10n = context.l10n;
    if (checking) return l10n.usageCheckingLimits;
    if (reading?.signedOut ?? false) return l10n.ustatSignInForReset;
    final at = reading?.windows
        ?.where((w) => w.label == key)
        .firstOrNull
        ?.resetsAt
        ?.toLocal();
    if (at == null) return l10n.ustatResetUnavailable;
    if (!at.isAfter(DateTime.now())) return l10n.ustatResetPending;
    return '${UsageFormat.day(at)} ${UsageFormat.clock(at)}';
  }

  /// Whether [summary]'s calls tell of a plan's limits.
  static UsageQuota? of(UsageSummary summary) {
    final quota = UsageQuota.of(summary.calls);
    return quota.isEmpty ? null : quota;
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.color,
    required this.label,
    required this.value,
    required this.detail,
  });

  final Color color;
  final String label;
  final String value;
  final String detail;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 6),
          Text(label, style: UsageText.label),
        ],
      ),
      const SizedBox(height: 3),
      Text(value, style: UsageText.value),
      Text(detail, style: UsageText.faint),
    ],
  );
}
