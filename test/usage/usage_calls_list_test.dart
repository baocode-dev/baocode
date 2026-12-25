import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/usage_calls.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(DateTime at, String model) => UsageCall(
  at: at,
  duration: const Duration(seconds: 1),
  status: 200,
  provider: 'relay',
  model: model,
  session: 's1',
  input: 100,
  output: 50,
);

Widget _app(
  List<UsageCall> calls,
  UsageLedger ledger, {
  List<UsageCall> underway = const [],
}) => MaterialApp(
  locale: const Locale('zh'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Material(
    child: SingleChildScrollView(
      child: UsageCallsList(
        calls: calls,
        underway: underway,
        ledger: ledger,
        showSession: false,
      ),
    ),
  ),
);

void main() {
  testWidgets('a call opened stays open as the calls are read again', (
    tester,
  ) async {
    final now = DateTime(2026, 11, 1, 16);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    addTearDown(ledger.dispose);
    ledger
      ..record(_call(now, 'model-a'))
      ..record(_call(now.add(const Duration(seconds: 5)), 'model-b'));
    final first = await tester.runAsync(() => ledger.ofSession('s1'));
    await tester.pumpWidget(_app(first!, ledger));

    // The older one opened.
    await tester.tap(find.byType(UsageClassTag).last);
    await tester.pump();
    expect(find.byType(UsageCallDetail), findsOneWidget);
    final opened = tester.element(find.byType(UsageCallDetail));

    // A newer call kept: the same ones read again, one more above them.
    // Read from their files (another day's, or after a restart) they are
    // new objects, as decoded here: the row open stays open by its key.
    ledger.record(_call(now.add(const Duration(seconds: 9)), 'model-c'));
    final again = [
      for (final call in (await tester.runAsync(() => ledger.ofSession('s1')))!)
        UsageCall.decode(call.encode())!,
    ];
    expect(again, hasLength(3));
    expect(identical(again[0], first[0]), isFalse);
    await tester.pumpWidget(_app(again, ledger));

    expect(find.byType(UsageCallDetail), findsOneWidget);
    expect(tester.element(find.byType(UsageCallDetail)), same(opened));
    // The ledger's telling and writing.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a call under way shows above the rest, how far it is, and '
      'does not open', (tester) async {
    // As narrow as the side panel's.
    tester.view
      ..physicalSize = const Size(480, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 1, 16);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    addTearDown(ledger.dispose);
    UsageCall underway({Duration? firstToken}) => UsageCall(
      at: now.add(const Duration(seconds: 30)),
      duration: const Duration(minutes: 5, seconds: 10),
      firstToken: firstToken,
      status: 0,
      provider: 'relay',
      model: 'model-live',
      session: 's1',
    );
    await tester.pumpWidget(
      _app([_call(now, 'model-a')], ledger, underway: [underway()]),
    );
    expect(find.textContaining('请求中'), findsOneWidget);
    expect(find.textContaining('5m 10s'), findsOneWidget);
    // Above the call kept.
    expect(
      tester.getTopLeft(find.textContaining('model-live')).dy,
      lessThan(tester.getTopLeft(find.textContaining('model-a')).dy),
    );
    await tester.tap(find.byType(UsageClassTag).first);
    await tester.pump();
    expect(find.byType(UsageCallDetail), findsNothing);

    await tester.pumpWidget(
      _app(
        [_call(now, 'model-a')],
        ledger,
        underway: [underway(firstToken: const Duration(seconds: 23))],
      ),
    );
    expect(find.textContaining('输出中'), findsOneWidget);
    expect(find.textContaining('首字 23s'), findsOneWidget);

    // Its first, alone.
    await tester.pumpWidget(_app(const [], ledger, underway: [underway()]));
    expect(find.textContaining('请求中'), findsOneWidget);
  });

  testWidgets('a call Claude Code gave up on shows as cancelled, not as '
      'failed', (tester) async {
    tester.view
      ..physicalSize = const Size(480, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 1, 16);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    addTearDown(ledger.dispose);
    final cancelled = UsageCall(
      at: now,
      duration: const Duration(minutes: 10),
      status: UsageCall.cancelledStatus,
      provider: 'relay',
      model: 'model-gone',
      session: 's1',
    );
    expect(cancelled.cancelled, isTrue);
    expect(cancelled.failed, isFalse);
    await tester.pumpWidget(_app([cancelled], ledger));
    expect(find.textContaining('已取消'), findsOneWidget);
    expect(find.textContaining('499'), findsNothing);
  });

  testWidgets('same-millisecond calls have distinct keys and open state', (
    tester,
  ) async {
    final at = DateTime(2026, 11, 30, 18, 0, 0, 123);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => at);
    addTearDown(ledger.dispose);

    UsageCall aux(DateTime time, {int output = 50}) => UsageCall(
      at: time,
      duration: const Duration(milliseconds: 400),
      status: 200,
      provider: 'relay',
      model: 'model-a',
      session: 's1',
      requestClass: UsageClass.auxiliary,
      input: 100,
      output: output,
    );

    final initial = [
      aux(at.subtract(const Duration(seconds: 5)), output: 1),
      aux(at, output: 10),
      aux(at, output: 20),
      aux(at.add(const Duration(seconds: 5)), output: 30),
    ];
    await tester.pumpWidget(_app(initial, ledger));
    expect(tester.takeException(), isNull);

    // Opening one of the two same-millisecond calls opens only that row.
    await tester.tap(find.byType(UsageClassTag).at(1));
    await tester.pump();
    expect(find.byType(UsageCallDetail), findsOneWidget);
    final opened = tester.element(find.byType(UsageCallDetail));

    // A newer call arrives and shifts the list: no duplicate-key error and
    // the opened same-millisecond row stays open.
    final shifted = [
      for (final call in [
        ...initial.skip(1),
        aux(at.add(const Duration(seconds: 10)), output: 40),
      ])
        UsageCall.decode(call.encode())!,
    ];
    await tester.pumpWidget(_app(shifted, ledger));
    expect(tester.takeException(), isNull);
    expect(find.byType(UsageCallDetail), findsOneWidget);
    expect(tester.element(find.byType(UsageCallDetail)), same(opened));
  });

  testWidgets('underway and kept calls sharing a timestamp do not collide', (
    tester,
  ) async {
    final at = DateTime(2026, 11, 30, 18, 0, 0, 456);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => at);
    addTearDown(ledger.dispose);

    final kept = _call(at, 'model-a');
    final live = UsageCall(
      at: at,
      duration: const Duration(seconds: 1),
      status: 0,
      provider: 'relay',
      model: 'model-a',
      session: 's1',
    );
    await tester.pumpWidget(_app([kept], ledger, underway: [live, live]));
    expect(tester.takeException(), isNull);
    expect(find.byType(UsageClassTag), findsNWidgets(3));
  });

  testWidgets('wide row keeps horizontal spacing between adjacent numeric '
      'columns including output and duration', (tester) async {
    // Narrow wide-table layout (wide == true, barColumn == false).
    tester.view
      ..physicalSize = const Size(720, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final at = DateTime(2026, 12, 18, 10, 0);
    final ledger = UsageLedger(MemoryUsageStorage(), clock: () => at);
    addTearDown(ledger.dispose);

    final call = UsageCall(
      at: at,
      duration: const Duration(minutes: 2, seconds: 17),
      status: 200,
      provider: 'openai',
      model: 'gpt-6.3-astra',
      session: 's1',
      input: 9548,
      cacheRead: 1800000,
      output: 4733,
    );
    await tester.pumpWidget(_app([call], ledger));
    expect(tester.takeException(), isNull);

    // Column cells (right-aligned SizedBoxes inside the header and row) must
    // stay aligned with the header and separated by at least 8px.
    final inputHeader = tester.getRect(find.text('输入'));
    final cacheHeader = tester.getRect(find.text('缓存读取'));
    final outputHeader = tester.getRect(find.text('输出'));
    final durationHeader = tester.getRect(find.text('总耗时'));
    final totalHeader = tester.getRect(find.text('合计'));
    final costHeader = tester.getRect(find.text('费用'));

    expect(cacheHeader.left - inputHeader.right, greaterThanOrEqualTo(8));
    expect(outputHeader.left - cacheHeader.right, greaterThanOrEqualTo(8));
    expect(durationHeader.left - outputHeader.right, greaterThanOrEqualTo(8));
    expect(totalHeader.left - durationHeader.right, greaterThanOrEqualTo(8));
    expect(costHeader.left - totalHeader.right, greaterThanOrEqualTo(8));

    final outputCell = tester.getRect(find.text('4,733'));
    final durationCell = tester.getRect(find.text('2m 17s'));
    final totalCell = tester.getRect(find.text('1.8M').last);
    final costCell = tester.getRect(find.text('—'));

    expect(durationCell.left - outputCell.right, greaterThanOrEqualTo(8));
    expect(durationCell.width, greaterThanOrEqualTo(50));
    expect(durationCell.right, equals(durationHeader.right));
    expect(outputCell.right, equals(outputHeader.right));
    expect(totalCell.right, equals(totalHeader.right));
    expect(costCell.left - totalCell.right, greaterThanOrEqualTo(8));
    expect(costCell.right, equals(costHeader.right));
  });
}
