import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/widgets/activity_row.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/rolling_text.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reads the phrase currently rendered by [ActivityRow] (stripping its
/// trailing animated dots).
String _activityPhrase(WidgetTester tester) {
  final rich = tester.widget<RichText>(
    find.descendant(
      of: find.byType(ActivityRow),
      matching: find.byType(RichText),
    ),
  );
  final full = rich.text.toPlainText();
  return full.endsWith('...') ? full.substring(0, full.length - 3) : full;
}

void main() {
  Future<void> pumpActivity(
    WidgetTester tester,
    String label, {
    bool whimsical = false,
    bool visible = true,
    Duration? minDisplayDuration = const Duration(milliseconds: 1600),
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(
          body: SizedBox(
            width: 600,
            child: ActivityRow(
              label: label,
              whimsical: whimsical,
              visible: visible,
              minDisplayDuration: minDisplayDuration,
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'ActivityRow holds each step for minDisplayDuration and skips intermediates',
    (tester) async {
      await pumpActivity(tester, 'Reading a.dart');
      await tester.pump(const Duration(milliseconds: 300));
      expect(_activityPhrase(tester), 'Reading a.dart');

      // Rapid burst arrives before the 1600ms hold finishes: skips b.dart and
      // keeps only the latest step ("Searching needle") pending.
      await pumpActivity(tester, 'Reading b.dart');
      await tester.pump(const Duration(milliseconds: 100));
      await pumpActivity(tester, 'Searching needle');
      await tester.pump(const Duration(milliseconds: 800));
      expect(_activityPhrase(tester), 'Reading a.dart');

      // Once 1600ms elapses, jumps directly to the latest pending step.
      await tester.pump(const Duration(milliseconds: 500));
      expect(_activityPhrase(tester), 'Searching needle');

      // After holding past 1600ms with nothing pending, the next step starts
      // typing immediately.
      await tester.pump(const Duration(milliseconds: 1700));
      await pumpActivity(tester, 'Running flutter test');
      await tester.pump();
      expect(_activityPhrase(tester), 'Running flutter test');

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ActivityRow skips intermediate folded steps during dwell and never re-types on status flip',
    (tester) async {
      Future<void> pumpSteps(List<ActivityStep> steps) => tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 600,
              child: ActivityRow(
                label: '正在思考',
                whimsical: false,
                visible: true,
                steps: steps,
                minDisplayDuration: const Duration(milliseconds: 1600),
              ),
            ),
          ),
        ),
      );

      // Turn starts waiting (no steps yet).
      await pumpSteps(const []);
      await tester.pump(const Duration(milliseconds: 600));
      expect(_activityPhrase(tester), '正在思考');

      // First step arrives after initial placeholder dwell: starts typing right away.
      await pumpSteps(const [(id: 1, text: '已读取 a.dart', since: null)]);
      await tester.pump();
      expect(_activityPhrase(tester), '已读取 a.dart');

      // Burst arrives during 1600ms hold: intermediate b.dart is skipped, only
      // latest ("正在运行 flutter test") waits pending.
      await tester.pump(const Duration(milliseconds: 400));
      await pumpSteps(const [
        (id: 1, text: '已读取 a.dart', since: null),
        (id: 2, text: '已读取 b.dart', since: null),
        (id: 3, text: '正在运行 flutter test', since: null),
      ]);
      await tester.pump(const Duration(milliseconds: 800));
      expect(_activityPhrase(tester), '已读取 a.dart');

      // After 1600ms total hold, advances directly to step 3 (skipping step 2).
      await tester.pump(const Duration(milliseconds: 500));
      expect(_activityPhrase(tester), '正在运行 flutter test');

      // Step 3 finishes (running -> succeeded) with same id: stays steady
      // instead of re-typing.
      await pumpSteps(const [
        (id: 1, text: '已读取 a.dart', since: null),
        (id: 2, text: '已读取 b.dart', since: null),
        (id: 3, text: '已运行 flutter test', since: null),
      ]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_activityPhrase(tester), '正在运行 flutter test');

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ActivityRow live thinking displays elapsed seconds and re-types only the duration suffix',
    (tester) async {
      final startedAt = DateTime.now().subtract(const Duration(seconds: 6));
      Future<void> pumpSteps(List<ActivityStep> steps) => tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 600,
              child: ActivityRow(
                label: '正在思考',
                whimsical: false,
                visible: true,
                steps: steps,
                minDisplayDuration: const Duration(milliseconds: 1600),
              ),
            ),
          ),
        ),
      );

      await pumpSteps([(id: #thought, text: '正在思考', since: startedAt)]);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_activityPhrase(tester), anyOf('正在思考 6秒', '正在思考 7秒'));

      // Incoming tool step during live thinking still advances after 1600ms
      // (per-second suffix re-typing never starves pending step dwell).
      await pumpSteps([
        (id: #thought, text: '正在思考', since: startedAt),
        (id: #read, text: '正在读取 main.dart', since: null),
      ]);
      await tester.pump(const Duration(milliseconds: 1300));
      expect(_activityPhrase(tester), '正在读取 main.dart');

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ActivityRow with reduced motion skips queue and updates immediately',
    (tester) async {
      await pumpActivity(tester, 'Reading a.dart', disableAnimations: true);
      expect(find.text('Reading a.dart'), findsOneWidget);
      await pumpActivity(tester, 'Reading b.dart', disableAnimations: true);
      expect(find.text('Reading b.dart'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('chatItemPlainText localizes WebSearch and ToolSearch labels', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final en = lookupAppLocalizations(const Locale('en'));

    const search = ToolCallItem(
      kind: ToolKind.web,
      tool: 'WebSearch',
      label: 'Searching the web',
      target: 'AI papers 2026',
      status: ToolStatus.running,
    );
    expect(chatItemPlainText(search, l10n: zh), '正在搜索网页 AI papers 2026');
    expect(
      chatItemPlainText(search, l10n: en),
      'Searching the web AI papers 2026',
    );

    const lookup = ToolCallItem(
      kind: ToolKind.search,
      tool: 'ToolSearch',
      label: 'Looking up tools',
      target: 'browser',
      status: ToolStatus.running,
    );
    expect(chatItemPlainText(lookup, l10n: zh), '正在查找工具 browser');
    expect(chatItemPlainText(lookup, l10n: en), 'Looking up tools browser');
  });

  testWidgets(
    'compact StepsFoldLine merges search/list into run and rolls live digits',
    (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      final tally1 = StepTally()
        ..counts[StepAction.read] = 25
        ..counts[StepAction.search] = 6
        ..counts[StepAction.list] = 2
        ..counts[StepAction.run] = 1
        ..thought = 7;

      expect(
        StepsFoldLine.text(tally1, l10n: zh, compact: true),
        '读取 25 个文件，运行 9 条命令 · 思考 7秒',
      );
      expect(
        StepsFoldLine.text(tally1, l10n: zh, compact: false),
        '读取 25 个文件，搜索 6 次，列出 2 个目录，运行 1 条命令 · 思考 7秒',
      );

      Widget buildFold(StepTally tally) => MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: StepsFoldLine(
            tally: tally,
            compact: true,
            live: true,
            expanded: false,
            onToggle: () {},
          ),
        ),
      );

      await tester.pumpWidget(buildFold(tally1));
      expect(
        tester
            .widgetList<RollingText>(find.byType(RollingText))
            .map((r) => r.text),
        ['25', '9', '7秒'],
      );

      final tally2 = StepTally()
        ..counts[StepAction.read] = 26
        ..counts[StepAction.search] = 6
        ..counts[StepAction.list] = 2
        ..counts[StepAction.run] = 2
        ..thought = 9;
      await tester.pumpWidget(buildFold(tally2));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widgetList<RollingText>(find.byType(RollingText))
            .map((r) => r.text),
        ['26', '10', '9秒'],
      );

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'live TurnFooter rolls cost and combined ledger + stream tokens',
    (tester) async {
      const price = ModelPrice(input: 3, output: 15);
      final summary = TurnUsageSummary()
        ..add(
          UsageCall(
            at: DateTime.now(),
            duration: const Duration(seconds: 2),
            status: 200,
            provider: 'anthropic',
            model: 'claude-sonnet',
            input: 100000,
            output: 500,
          ),
          price,
        );

      Widget buildFooter(int streamedOutput) => MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: TurnFooter(
            live: TurnOutput(tokens: streamedOutput, tokensPerSecond: 42),
            since: DateTime.now().subtract(const Duration(seconds: 12)),
            cost: summary.cost,
            ledgerUsage: summary,
          ),
        ),
      );

      await tester.pumpWidget(buildFooter(500));
      expect(
        tester
            .widgetList<RollingText>(find.byType(RollingText))
            .map((r) => r.text),
        containsAll([r'$0.307', '100.50k tokens']),
      );

      // Additional live-streamed output tokens increment the combined total smoothly.
      await tester.pumpWidget(buildFooter(740));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widgetList<RollingText>(find.byType(RollingText))
            .map((r) => r.text),
        contains('100.74k tokens'),
      );

      await tester.pumpWidget(const SizedBox());
    },
  );
}
