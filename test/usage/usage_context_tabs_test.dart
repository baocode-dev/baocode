import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/usage_charts.dart';
import 'package:baocode/usage/ui/usage_context.dart';
import 'package:baocode/usage/ui/usage_filters.dart';
import 'package:baocode/usage/ui/usage_style.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(DateTime at, {String? agentId, String? agentType}) => UsageCall(
  at: at,
  duration: const Duration(seconds: 1),
  status: 200,
  provider: 'relay',
  model: 'claude-opus-5-5',
  session: 's1',
  requestClass: agentId == null ? UsageClass.main : UsageClass.subagent,
  agentId: agentId,
  agentType: agentType,
  input: 1000,
  cacheRead: 8000,
  output: 200,
);

UsageSummary _summaryWithSubagents(int subagentCount) {
  final start = DateTime(2026, 12, 25, 10);
  var at = start;
  final calls = <UsageCall>[_call(at)];
  for (var i = 0; i < subagentCount; i++) {
    at = at.add(const Duration(seconds: 5));
    final id = 'sub${i.toString().padLeft(3, '0')}';
    calls.add(_call(at, agentId: id, agentType: 'general-purpose'));
  }
  return UsageSummary.of(calls, const UsageFilter(), now: at);
}

Widget _app(
  Widget child, {
  double width = 760,
  Locale locale = const Locale('zh'),
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Material(
    child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        height: 800,
        child: SingleChildScrollView(child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('few subagents fitting in two rows do not show expand toggle', (
    tester,
  ) async {
    final summary = _summaryWithSubagents(3);
    await tester.pumpWidget(
      _app(
        UsageContextSection(
          summary: summary,
          agentLabel: (agent) => 'general-purpose · $agent',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主代理').hitTestable(), findsOneWidget);
    expect(find.text('general-purpose · sub002').hitTestable(), findsOneWidget);
    expect(find.text('显示全部 4 项').hitTestable(), findsNothing);
    expect(find.text('收起'), findsNothing);

    // Same 4 agents on a narrow panel overflow two rows and show the toggle.
    await tester.pumpWidget(
      _app(
        UsageContextSection(
          summary: summary,
          agentLabel: (agent) => 'general-purpose · $agent',
        ),
        width: 240,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('显示全部 4 项').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'many subagents collapse to two rows, expand with bounded scroll, and pin selected on collapse',
    (tester) async {
      final summary = _summaryWithSubagents(80);
      await tester.pumpWidget(
        _app(
          UsageContextSection(
            summary: summary,
            agentLabel: (agent) => 'general-purpose · $agent',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tabsFinder = find.byType(UsageTabs<String>);
      expect(tabsFinder, findsOneWidget);

      // Collapsed: at most two 24px rows + 4px runSpacing = 52px.
      final collapsedHeight = tester.getSize(tabsFinder).height;
      expect(collapsedHeight, lessThanOrEqualTo(52));
      expect(find.text('主代理').hitTestable(), findsOneWidget);
      expect(find.text('显示全部 81 项').hitTestable(), findsOneWidget);
      expect(find.text('general-purpose · sub075').hitTestable(), findsNothing);

      // Expand: bounded height scroll area + persistent collapse button.
      await tester.tap(find.text('显示全部 81 项'));
      await tester.pumpAndSettle();

      expect(find.text('收起').hitTestable(), findsOneWidget);
      // Bounded scroll body (220) + 6 gap + 24 toggle = 250.
      expect(tester.getSize(tabsFinder).height, lessThanOrEqualTo(255));
      expect(tester.getSize(tabsFinder).height, greaterThan(collapsedHeight));

      // Scroll to a distant subagent and pick it.
      final targetLabel = find.text('general-purpose · sub075');
      await tester.scrollUntilVisible(
        targetLabel,
        150,
        scrollable: find
            .descendant(of: tabsFinder, matching: find.byType(Scrollable))
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(targetLabel);
      await tester.pumpAndSettle();

      // Collapse again: returns to two rows while keeping both main and the
      // selected distant subagent visible.
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();

      expect(tester.getSize(tabsFinder).height, lessThanOrEqualTo(52));
      expect(find.text('显示全部 81 项').hitTestable(), findsOneWidget);
      expect(find.text('主代理').hitTestable(), findsOneWidget);
      expect(
        find.text('general-purpose · sub075').hitTestable(),
        findsOneWidget,
      );

      // Switching back to main agent drops the distant subagent from the folded rows.
      await tester.tap(find.text('主代理'));
      await tester.pumpAndSettle();
      expect(find.text('general-purpose · sub075').hitTestable(), findsNothing);
    },
  );

  testWidgets(
    'caches derived columns and timestamps across unchanged rebuilds and '
    'invalidates on summary or locale change',
    (tester) async {
      final start = DateTime(2026, 12, 25, 10);
      final calls3 = [
        _call(start),
        UsageCall(
          at: start.add(const Duration(minutes: 1)),
          duration: const Duration(seconds: 1),
          status: 200,
          provider: 'relay',
          model: 'claude-opus-5-5',
          session: 's1',
          requestClass: UsageClass.main,
          compacted: true,
          input: 1200,
          cacheRead: 4000,
          output: 200,
        ),
        _call(start.add(const Duration(minutes: 2))),
      ];
      final summary1 = UsageSummary.of(
        calls3,
        const UsageFilter(),
        now: start.add(const Duration(minutes: 2)),
      );

      var formatCalls = 0;
      String countingWhen(DateTime at, {DateTime? now}) {
        formatCalls++;
        return UsageFormat.when(at, now: now);
      }

      await tester.pumpWidget(
        _app(
          UsageContextSection(
            summary: summary1,
            height: 170,
            formatWhen: countingWhen,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(formatCalls, 3);
      final chart1 = tester.widget<UsageColumnChart>(
        find.byType(UsageColumnChart),
      );
      expect(chart1.columns, hasLength(3));
      expect(chart1.marks[1], '压缩后的第一次请求');

      // Parent rebuild with identical summary (different height) reuses cache.
      await tester.pumpWidget(
        _app(
          UsageContextSection(
            summary: summary1,
            height: 190,
            formatWhen: countingWhen,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(formatCalls, 3);
      final chart2 = tester.widget<UsageColumnChart>(
        find.byType(UsageColumnChart),
      );
      expect(identical(chart1.columns, chart2.columns), isTrue);
      expect(identical(chart1.marks, chart2.marks), isTrue);

      // Stepping to previous request triggers internal setState without
      // recomputing columns or timestamps.
      await tester.tap(find.byTooltip('上一次请求'));
      await tester.pumpAndSettle();

      expect(formatCalls, 3);
      final chart3 = tester.widget<UsageColumnChart>(
        find.byType(UsageColumnChart),
      );
      expect(identical(chart1.columns, chart3.columns), isTrue);

      // Switching locale invalidates localized marks cleanly.
      await tester.pumpWidget(
        _app(
          UsageContextSection(
            summary: summary1,
            height: 190,
            formatWhen: countingWhen,
          ),
          locale: const Locale('en'),
        ),
      );
      await tester.pumpAndSettle();

      expect(formatCalls, 6);
      final chartEn = tester.widget<UsageColumnChart>(
        find.byType(UsageColumnChart),
      );
      expect(identical(chart1.columns, chartEn.columns), isFalse);
      expect(chartEn.marks[1], 'First after compacting');

      // Passing a new summary invalidates both grouping and column caches.
      final summary2 = UsageSummary.of(
        [...calls3, _call(start.add(const Duration(minutes: 3)))],
        const UsageFilter(),
        now: start.add(const Duration(minutes: 3)),
      );
      await tester.pumpWidget(
        _app(
          UsageContextSection(
            summary: summary2,
            height: 190,
            formatWhen: countingWhen,
          ),
          locale: const Locale('en'),
        ),
      );
      await tester.pumpAndSettle();

      expect(formatCalls, 10);
      final chartUpdated = tester.widget<UsageColumnChart>(
        find.byType(UsageColumnChart),
      );
      expect(chartUpdated.columns, hasLength(4));
      expect(identical(chartEn.columns, chartUpdated.columns), isFalse);
    },
  );
}
