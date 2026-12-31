import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpStrip(
    WidgetTester tester,
    List<KernelTask> tasks, {
    double width = 600,
    String? Function(KernelTask task)? detailOf,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: width,
            child: ActivityStrip(
              tasks: tasks,
              changes: const [],
              onKeep: () {},
              detailOf: detailOf,
            ),
          ),
        ),
      ),
    ),
  );

  KernelTask task({
    String id = 't1',
    required String description,
    KernelTaskKind kind = KernelTaskKind.agent,
    String? model,
  }) => KernelTask(
    id: id,
    description: description,
    kind: kind,
    status: CommandStatus.running,
    startedAt: DateTime(2026, 1, 1, 12),
    model: model,
  );

  testWidgets('a task row shows its short model label beside the description, '
      'faint and truncated, with the full id on hover', (tester) async {
    await pumpStrip(tester, [
      task(description: 'Read a.txt', model: 'claude-sonnet-5-5'),
    ]);
    final model = find.text('· Sonnet 5.5');
    expect(model, findsOneWidget);
    expect(find.text('· claude-sonnet-5-5'), findsNothing);
    final hover = tester.widget<IdeHover>(
      find.ancestor(of: model, matching: find.byType(IdeHover)),
    );
    expect(hover.message, 'claude-sonnet-5-5');
    final label = tester.widget<Text>(model);
    expect(label.maxLines, 1);
    expect(label.overflow, TextOverflow.ellipsis);

    // Date-stamped Claude model IDs also shorten cleanly while hovering the
    // full raw model ID.
    await pumpStrip(tester, [
      task(description: 'Read b.txt', model: 'claude-haiku-4-5-20251001'),
    ]);
    final haiku = find.text('· Haiku 4.5');
    expect(haiku, findsOneWidget);
    final haikuHover = tester.widget<IdeHover>(
      find.ancestor(of: haiku, matching: find.byType(IdeHover)),
    );
    expect(haikuHover.message, 'claude-haiku-4-5-20251001');
  });

  testWidgets('a task without a model shows no model text, and never the '
      'session model', (tester) async {
    await pumpStrip(tester, [task(description: 'Read a.txt')]);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && (widget.data?.startsWith('· ') ?? false),
      ),
      findsNothing,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is IdeHover && widget.message != null,
      ),
      findsNothing,
    );
  });

  testWidgets('a long model id truncates and never overflows in a narrow '
      'pane, with or without detail', (tester) async {
    const long = 'claude-subagent-model-that-is-really-quite-long';
    for (final detail in [null, 'Reading game.js']) {
      await pumpStrip(
        tester,
        [task(description: 'Compare the games', model: long)],
        width: 360,
        detailOf: detail == null ? null : (_) => detail,
      );
      expect(tester.takeException(), isNull, reason: 'detail=$detail');
      expect(find.text('· $long'), findsOneWidget);
      final size = tester.getSize(find.text('· $long'));
      final pane = tester.getSize(find.byType(ActivityStrip));
      expect(size.width, lessThanOrEqualTo(pane.width));
    }
  });

  testWidgets('a short model takes only its own width, leaving the rest '
      'of the row to the description', (tester) async {
    await pumpStrip(tester, [
      task(
        description: 'A description long enough to want the space',
        model: 'haiku',
      ),
    ]);
    final model = find.text('· haiku');
    expect(model, findsOneWidget);
    // The description keeps the space the model does not take: its text
    // is shown whole (not ellipsized away) because the model row shrinks
    // to its content (mainAxisSize.min).
    final description = find.text(
      'A description long enough to want the space',
    );
    expect(description, findsOneWidget);
    final box = tester.getRect(model);
    final desc = tester.getRect(description);
    expect(box.left, greaterThanOrEqualTo(desc.right));
  });

  testWidgets('a blank model renders nothing, even alongside detail', (
    tester,
  ) async {
    await pumpStrip(tester, [
      task(description: 'Read a.txt', model: '   '),
    ], detailOf: (_) => 'Reading');
    expect(find.text('· Reading'), findsOneWidget);
    expect(find.text('· '), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is IdeHover && widget.message != null,
      ),
      findsNothing,
    );
  });

  testWidgets('model and detail have a 6px gap between them', (tester) async {
    await pumpStrip(tester, [
      task(description: 'Read a.txt', model: 'haiku'),
    ], detailOf: (_) => 'Reading');
    final modelRect = tester.getRect(find.text('· haiku'));
    final detailRect = tester.getRect(find.text('· Reading'));
    expect(detailRect.left - modelRect.right, closeTo(6, 0.5));
  });

  testWidgets('a command task row shows no model and uses default UI font', (
    tester,
  ) async {
    await pumpStrip(tester, [
      task(description: 'Run the tests', kind: KernelTaskKind.command),
    ]);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && (widget.data?.startsWith('· ') ?? false),
      ),
      findsNothing,
    );
    final shimmer = tester.widget<ShimmerText>(
      find.ancestor(
        of: find.text('Run the tests'),
        matching: find.byType(ShimmerText),
      ),
    );
    expect(shimmer.style?.fontFamily, isNull);
    expect(shimmer.style?.fontFamilyFallback, isNull);
  });

  testWidgets('running command/task/handed labels render with ShimmerText while '
      'waiting and settled handed rows stay static', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 600,
              child: ActivityStrip(
                tasks: [
                  for (var i = 1; i <= 4; i++)
                    task(
                      id: 'cmd-$i',
                      description: 'flutter test $i',
                      kind: KernelTaskKind.command,
                    ),
                ],
                handed: const [
                  HandedConversation(
                    id: 'h-run',
                    title: 'Running worker',
                    status: HandedStatus.running,
                  ),
                  HandedConversation(
                    id: 'h-wait',
                    title: 'Waiting worker',
                    status: HandedStatus.waiting,
                  ),
                  HandedConversation(
                    id: 'h-done',
                    title: 'Done worker',
                    status: HandedStatus.done,
                  ),
                ],
                changes: const [],
                onKeep: () {},
              ),
            ),
          ),
        ),
      ),
    );

    // Running command rows and grouped running tasks header use ShimmerText.
    expect(
      find.ancestor(
        of: find.text('flutter test 1'),
        matching: find.byType(ShimmerText),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('4 background tasks running'),
        matching: find.byType(ShimmerText),
      ),
      findsOneWidget,
    );

    // Running handed conversation shimmers; waiting and done ones stay static.
    expect(
      find.ancestor(
        of: find.text('Running worker'),
        matching: find.byType(ShimmerText),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('Waiting worker'),
        matching: find.byType(ShimmerText),
      ),
      findsNothing,
    );
    expect(
      find.ancestor(
        of: find.text('Done worker'),
        matching: find.byType(ShimmerText),
      ),
      findsNothing,
    );
  });
}
