import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/conversation_usage_view.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 11, 1, 12);
  late UsageLedger ledger;

  void call(String session, {String model = 'glm-5', int input = 1000000}) =>
      ledger.record(
        UsageCall(
          at: now.subtract(const Duration(minutes: 5)),
          duration: const Duration(seconds: 2),
          status: 200,
          provider: 'gw',
          model: model,
          session: session,
          sessionTitle: 'The $session',
          input: input,
        ),
      );

  setUp(() {
    ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    UsagePrices.current = UsagePrices({
      '*/glm-5': const ModelPrice(input: 1, output: 2),
    });
    UsageLedger.workersOf['test'] = (session) => [
      if (session == 'lead') ...['parser', 'docs'],
    ];
  });

  tearDown(() {
    UsageLedger.workersOf.remove('test');
    UsagePrices.current = UsagePrices();
    ledger.dispose();
  });

  /// What is read of the ledger comes between frames.
  Future<void> settle(
    WidgetTester tester, [
    Duration by = Duration.zero,
  ]) async {
    await tester.pump(by);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  /// Off the screen, and what the ledger was still to write written.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> show(WidgetTester tester, String session) async {
    final chat = ChatSession(historyCount: 0);
    addTearDown(chat.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: ConversationUsageView(
            session: chat,
            sessionId: session,
            ledger: ledger,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('a lead\'s page has what its workers took with it, each apart, '
      'as they go on; a worker\'s has its own alone', (tester) async {
    call('lead');
    call('parser', input: 2000000);
    call('other');
    await show(tester, 'lead');
    expect(find.text(r'With its workers · $3.00'), findsOneWidget);
    expect(find.text('3M tokens · 2 conversations'), findsOneWidget);
    expect(find.text('The parser', findRichText: true), findsOneWidget);
    expect(find.text('The other', findRichText: true), findsNothing);

    // Another at it, on a model with no price: said to be left out.
    call('docs', model: 'free');
    await settle(tester, const Duration(milliseconds: 300));
    await settle(tester, const Duration(seconds: 2));
    expect(find.text(r'With its workers · $3.00'), findsOneWidget);
    expect(
      find.text('4M tokens · 3 conversations · 1 call unpriced'),
      findsOneWidget,
    );

    await show(tester, 'parser');
    expect(find.textContaining('With its workers'), findsNothing);
    await close(tester);
  });

  testWidgets('nothing of them before one of them called', (tester) async {
    call('lead');
    await show(tester, 'lead');
    expect(find.textContaining('With its workers'), findsNothing);
    await close(tester);
  });
}
