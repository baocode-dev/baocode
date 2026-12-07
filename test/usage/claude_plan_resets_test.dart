import 'dart:async';

import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/usage_dashboard.dart';
import 'package:baocode/usage/ui/usage_filters.dart';
import 'package:baocode/usage/ui/usage_quota_section.dart';
import 'package:baocode/usage/ui/usage_style.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_quota.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: child),
);

String localLabel(DateTime at) =>
    '${UsageFormat.day(at.toLocal())} ${UsageFormat.clock(at.toLocal())}';

void main() {
  testWidgets('each reset follows its own usage detail', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final quota = UsageQuota(
      windows: [
        for (final type in ['five_hour', 'seven_day'])
          UsageQuotaWindow(
            type: type,
            now: .1,
            used: .1,
            peak: .1,
            resets: 0,
            points: const [],
          ),
      ],
    );
    await tester.pumpWidget(
      app(UsageQuotaSection(quota: quota, showResets: true)),
    );
    final details = find.textContaining('used in this time');
    final resets = find.text('Next reset: Not available');
    expect(details, findsNWidgets(2));
    expect(resets, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      final bottom = tester.getBottomLeft(details.at(i));
      final top = tester.getTopLeft(resets.at(i));
      expect(top.dx, closeTo(bottom.dx, 1));
      expect(top.dy, closeTo(bottom.dy, 1));
    }
    final weekly = tester.getBottomLeft(resets.last);
    final fable = tester.getTopLeft(
      find.text('Fable next reset: Not available'),
    );
    expect(fable.dx, closeTo(weekly.dx, 1));
    expect(fable.dy, closeTo(weekly.dy, 1));
  });

  testWidgets('account windows show device times and match Fable by name', (
    tester,
  ) async {
    final five = DateTime.utc(2099, 12, 1, 22);
    final week = five.add(const Duration(days: 5));
    final fable = five.add(const Duration(days: 3));
    Map<String, Object?> window(DateTime at) => {
      'utilization': 5,
      'resets_at': at.toIso8601String(),
    };
    final reading = ClaudePlanReading(
      windows: ClaudeCodeKernel.accountWindows({
        'rate_limits': {
          'five_hour': window(five),
          'seven_day': window(week),
          'model_scoped': [
            {'display_name': 'Opus', ...window(five)},
            {'display_name': 'Fable', ...window(fable)},
          ],
        },
      }),
    );
    Future<void> show(ClaudePlanReading r) => tester.pumpWidget(
      app(UsageQuotaSection(quota: null, showResets: true, reading: r)),
    );
    await show(reading);
    for (final at in [five, week, fable]) {
      expect(find.textContaining(localLabel(at)), findsOneWidget);
    }
    await show(
      ClaudePlanReading(
        windows: [
          RateLimitWindow('5-hour limit', 0, resetsAt: DateTime(2001)),
          RateLimitWindow('Weekly limit', 0, resetsAt: week),
        ],
      ),
    );
    expect(find.textContaining('Not available'), findsOneWidget);
    expect(find.textContaining('Awaiting update'), findsOneWidget);
    expect(find.textContaining(localLabel(week)), findsOneWidget);
    await show(const ClaudePlanReading(signedOut: true));
    expect(find.textContaining('Sign in to view'), findsNWidgets(3));
  });

  testWidgets(
    'empty history shows the selected host and ignores late results',
    (tester) async {
      final workspace = Workspace(
        projects: const [Project('local', '/project')],
      );
      final ledger = UsageLedger(MemoryUsageStorage());
      addTearDown(ledger.dispose);
      final requests = <String, Completer<ClaudePlanReading>>{};
      await tester.pumpWidget(
        app(
          UsageSettingsPage(
            workspace: workspace,
            ledger: ledger,
            readPlan: (cwd) => (requests[cwd] = Completer()).future,
          ),
        ),
      );
      await tester.pump();
      final local = requests.values.single;
      workspace.addSshHost('example');
      workspace.sidebarHost = 'example';
      await tester.pump();
      requests['ssh://example/']!.complete(
        const ClaudePlanReading(signedOut: true),
      );
      await tester.pump();
      local.complete(const ClaudePlanReading());
      await tester.pump();
      expect(find.textContaining('Sign in to view'), findsNWidgets(3));
      final previous = requests['ssh://example/'];
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is UsageIconButton && w.tooltip == 'Refresh',
        ),
      );
      await tester.pump();
      final refreshed = requests['ssh://example/']!;
      expect(refreshed, isNot(same(previous)));
      refreshed.complete(const ClaudePlanReading(windows: []));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Not available'), findsNWidgets(3));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
