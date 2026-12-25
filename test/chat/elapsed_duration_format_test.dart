import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/side_panel/terminal_preview.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptyFiles implements IdeFileService {
  @override
  Future<String> read(String path, {bool force = false}) async => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

KernelTask _task(KernelTaskKind kind, Duration elapsed) => KernelTask(
  id: 'task-1',
  description: 'Subagent work',
  kind: kind,
  status: CommandStatus.running,
  startedAt: DateTime.now().subtract(elapsed),
  outputFile: kind == KernelTaskKind.command ? '/tmp/out.log' : null,
);

void main() {
  testWidgets('ActivityStrip formats elapsed durations over 1m and 1h', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        ActivityStrip(
          tasks: [_task(KernelTaskKind.agent, const Duration(seconds: 45))],
          changes: const [],
          onKeep: () {},
        ),
      ),
    );
    expect(find.text('Running · 45s'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        ActivityStrip(
          tasks: [
            _task(
              KernelTaskKind.agent,
              const Duration(minutes: 1, seconds: 23),
            ),
          ],
          changes: const [],
          onKeep: () {},
        ),
      ),
    );
    expect(find.text('Running · 1m 23s'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        ActivityStrip(
          tasks: [
            _task(
              KernelTaskKind.agent,
              const Duration(hours: 1, minutes: 2, seconds: 5),
            ),
          ],
          changes: const [],
          onKeep: () {},
        ),
      ),
    );
    expect(find.text('Running · 1h 2m'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        ActivityStrip(
          tasks: [
            _task(
              KernelTaskKind.agent,
              const Duration(hours: 1, minutes: 2, seconds: 5),
            ),
          ],
          changes: const [],
          onKeep: () {},
        ),
        locale: const Locale('zh'),
      ),
    );
    expect(find.text('运行中 · 1小时2分'), findsOneWidget);
  });

  testWidgets('TerminalPreview formats elapsed durations over 1m and 1h', (
    tester,
  ) async {
    final files = _EmptyFiles();
    for (final (elapsed, expected) in const [
      (Duration(seconds: 45), 'Running · 45s'),
      (Duration(minutes: 1, seconds: 23), 'Running · 1m 23s'),
      (Duration(hours: 1, minutes: 2, seconds: 5), 'Running · 1h 2m'),
    ]) {
      await tester.pumpWidget(
        _wrap(
          TerminalPreview(
            key: ValueKey(expected),
            task: _task(KernelTaskKind.command, elapsed),
            files: files,
            onStop: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining(expected), findsOneWidget);
    }
  });
}
