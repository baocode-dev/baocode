import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../usage_ledger.dart';
import '../usage_prices.dart';
import '../usage_query.dart';
import '../usage_record.dart';
import 'usage_charts.dart';
import 'usage_sections.dart';
import 'usage_style.dart';

/// What [session] took together with the conversations that work for it
/// ([UsageLedger.workersOf]), each one's share: on top of its usage page,
/// which has its own calls alone. Nothing until one of them called.
///
/// It follows them by itself, for the page under it not to be built again
/// with each of their calls.
class UsageWorkersCard extends StatefulWidget {
  const UsageWorkersCard({
    super.key,
    required this.session,
    required this.ledger,
  });

  final String session;
  final UsageLedger ledger;

  @override
  State<UsageWorkersCard> createState() => _UsageWorkersCardState();
}

class _UsageWorkersCardState extends State<UsageWorkersCard>
    with AutomaticKeepAliveClientMixin {
  List<UsageCall> _calls = const [];
  UsageSummary? _summary;
  Timer? _reload;

  /// The ledger as last read.
  (int, int)? _read;
  (int, int) get _now => (widget.ledger.version, widget.ledger.settingsVersion);

  /// Scrolled out of view too: read again as it comes back, it would push
  /// the page down.
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.ledger.addListener(_changed);
    UsagePrices.current.addListener(_repriced);
    unawaited(_load());
  }

  @override
  void dispose() {
    _reload?.cancel();
    widget.ledger.removeListener(_changed);
    UsagePrices.current.removeListener(_repriced);
    super.dispose();
  }

  /// Many at work call many times a second: summed up every other second.
  void _changed() {
    if (_now == _read) return;
    _reload ??= Timer(const Duration(seconds: 2), () {
      _reload = null;
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    final ledger = widget.ledger;
    _read = _now;
    final sessions = UsageLedger.withWorkers(widget.session);
    final calls = sessions.length < 2
        ? const <UsageCall>[]
        : await ledger.ofSessions(sessions);
    if (!mounted) return;
    _calls = ledger.shown(calls);
    _repriced();
  }

  void _repriced() =>
      setState(() => _summary = UsageSummary.of(_calls, const UsageFilter()));

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final summary = _summary;
    if (summary == null ||
        summary.bySession.keys.every((id) => id == widget.session)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final UsageTotals(:cost, :total) = summary.totals;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: UsageRankCard(
        summary: summary,
        title: [l10n.ustatWithWorkers, ?cost.text].join(' · '),
        subtitle: [
          l10n.ustatWithWorkersDetail(
            UsageFormat.tokens(total),
            summary.bySession.length,
          ),
          // What the cost leaves out.
          if (!cost.isEmpty && cost.unpriced > 0)
            l10n.ustatCostUnpriced(cost.unpriced),
        ].join(' · '),
        builder: (context, byCost) => UsageRankList(
          moreLabel: (n) => l10n.ustatShowAll(n),
          lessLabel: l10n.ustatShowLess,
          items: UsageRanking(summary.bySession.values, byCost: byCost).items(
            (group, rank) => rankOf(
              context,
              group,
              rank: rank,
              label: UsageLedger.titleOf?.call(group.key),
            ),
          ),
        ),
      ),
    );
  }
}
