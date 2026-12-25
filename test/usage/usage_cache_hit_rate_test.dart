import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/usage_context.dart';
import 'package:baocode/usage/ui/usage_sections.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(
  DateTime at, {
  String provider = 'trae',
  String model = 'deepseek-v4.1-flash-max',
  int input = 20000,
  int cacheRead = 0,
  int cacheWrite = 0,
}) => UsageCall(
  at: at,
  duration: const Duration(seconds: 1),
  status: 200,
  provider: provider,
  model: model,
  session: 's1',
  input: input,
  output: 100,
  cacheRead: cacheRead,
  cacheWrite: cacheWrite,
  context: const UsageContext(system: 5000, user: 15000),
);

Widget _app(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Material(
    child: SizedBox(
      width: 900,
      height: 700,
      child: SingleChildScrollView(child: child),
    ),
  ),
);

void main() {
  testWidgets(
    'overview and context header show dash when cache is not reported',
    (tester) async {
      final now = DateTime(2026, 11, 20, 10);
      final calls = [_call(now), _call(now.add(const Duration(minutes: 1)))];
      final summary = UsageSummary.of(calls, const UsageFilter(), now: now);

      await tester.pumpWidget(
        _app(
          Column(
            children: [
              UsageOverview(summary: summary),
              UsageContextSection(summary: summary),
            ],
          ),
        ),
      );

      expect(find.text('Cache hit rate'), findsOneWidget);
      expect(find.text('Not reported'), findsOneWidget);
      expect(find.text('0.0%'), findsNothing);
      expect(find.textContaining('— cached'), findsOneWidget);
      expect(find.textContaining('0% cached'), findsNothing);
    },
  );

  testWidgets(
    'overview and context header show 0% when cache write is reported',
    (tester) async {
      final now = DateTime(2026, 11, 20, 10);
      final calls = [
        _call(
          now,
          provider: 'anthropic',
          model: 'claude-sonnet',
          input: 100,
          cacheWrite: 19900,
        ),
      ];
      final summary = UsageSummary.of(calls, const UsageFilter(), now: now);

      await tester.pumpWidget(
        _app(
          Column(
            children: [
              UsageOverview(summary: summary),
              UsageContextSection(summary: summary),
            ],
          ),
        ),
      );

      expect(find.text('Cache hit rate'), findsOneWidget);
      expect(find.text('0.0%'), findsOneWidget);
      expect(find.text('Not reported'), findsNothing);
      expect(find.textContaining('0% cached'), findsOneWidget);
    },
  );
}
