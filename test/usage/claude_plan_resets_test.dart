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

UsageQuota history(List<String> types) => UsageQuota(
  windows: [
    for (final type in types)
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

void main() {
  testWidgets('each reset follows its own usage detail', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app(
        UsageQuotaSection(
          quota: history(['five_hour', 'seven_day']),
          limits: [
            for (final label in ['5-hour limit', 'Weekly limit'])
              RateLimitWindow(label, 0, resetsAt: DateTime.utc(2099)),
          ],
        ),
      ),
    );
    final details = find.textContaining('used in this time');
    final resets = find.textContaining('Next reset:');
    expect(details, findsNWidgets(2));
    expect(resets, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      expect(
        tester.widget<Text>(resets.at(i)).style,
        tester.widget<Text>(details.at(i)).style,
      );
      final bottom = tester.getBottomLeft(details.at(i));
      final top = tester.getTopLeft(resets.at(i));
      expect(top.dx, closeTo(bottom.dx, 1));
      expect(top.dy, closeTo(bottom.dy, 1));
    }
  });

  testWidgets('only the two account reset times are shown in device time', (
    tester,
  ) async {
    final five = DateTime.utc(2099, 12, 1, 22);
    final week = five.add(const Duration(days: 5));
    final fable = five.add(const Duration(days: 3));
    Map<String, Object?> window(DateTime at) => {
      'utilization': 5,
      'resets_at': at.toIso8601String(),
    };
    final reading = ClaudeCodeKernel.accountWindows({
      'rate_limits': {
        'five_hour': window(five),
        'seven_day': window(week),
        'model_scoped': [
          {'display_name': 'Opus', ...window(five)},
          {'display_name': 'Fable', ...window(fable)},
        ],
      },
    })!;
    Future<void> show(
      List<RateLimitWindow> r, {
      List<String> types = const ['five_hour', 'seven_day'],
    }) => tester.pumpWidget(
      app(UsageQuotaSection(quota: history(types), limits: r)),
    );
    await show(reading);
    for (final at in [five, week]) {
      expect(find.textContaining(localLabel(at)), findsOneWidget);
    }
    expect(find.textContaining(localLabel(fable)), findsNothing);
    await show([
      RateLimitWindow('5-hour limit', 0, resetsAt: DateTime(2001)),
      RateLimitWindow('Weekly limit', 0, resetsAt: week),
    ]);
    expect(find.textContaining('Next reset:'), findsOneWidget);
    expect(find.textContaining(localLabel(week)), findsOneWidget);
    await show(reading, types: ['five_hour']);
    expect(find.text('Weekly limit'), findsNothing);
    expect(find.textContaining('Next reset:'), findsOneWidget);
    await show([]);
    expect(find.text('Weekly limit'), findsOneWidget);
    expect(find.textContaining('Next reset:'), findsNothing);
  });

  testWidgets(
    'empty history keeps the original empty view even with a live reset',
    (tester) async {
      final workspace = Workspace(
        projects: const [Project('local', '/project')],
      );
      final ledger = UsageLedger(MemoryUsageStorage());
      addTearDown(ledger.dispose);
      final requests = <String, Completer<List<RateLimitWindow>>>{};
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
      requests['ssh://example/']!.complete([
        RateLimitWindow('Weekly limit', 0, resetsAt: DateTime.utc(2099)),
      ]);
      await tester.pump();
      local.complete(const []);
      await tester.pump();
      expect(find.byType(UsageQuotaSection), findsNothing);
      final previous = requests['ssh://example/'];
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is UsageIconButton && w.tooltip == 'Refresh',
        ),
      );
      await tester.pump();
      final refreshed = requests['ssh://example/']!;
      expect(refreshed, isNot(same(previous)));
      refreshed.complete(const []);
      await tester.pump();
      await tester.pump();
      expect(find.byType(UsageQuotaSection), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
