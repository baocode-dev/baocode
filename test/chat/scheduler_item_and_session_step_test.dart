import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/widgets/session_step.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('StepFolds breaks work folds on SchedulerItem and marks it standing out '
      'of work', () {
    final scheduler = SchedulerItem(
      path: '/state/schedulers/abc.scheduler',
      round: 1,
      writes: 2,
    );
    expect(standsOutOfWork(scheduler), isTrue);

    final items = <ChatItem>[
      const UserMessageItem(
        text: 'Design a team',
        worked: Duration(seconds: 12),
      ),
      const ToolCallItem(kind: ToolKind.read, target: 'pubspec.yaml'),
      scheduler,
      const ToolCallItem(kind: ToolKind.read, target: 'lib/main.dart'),
      const ToolCallItem(kind: ToolKind.search, target: 'Router'),
      const AssistantTextItem('Here is the blueprint.', finalReply: true),
    ];

    final folds = StepFolds.of(items.length, (i) => items[i], live: false);
    // SchedulerItem itself is NEVER folded into a work fold.
    expect(folds.workAt(2), isNull);
    // Steps AFTER SchedulerItem still fold normally.
    final postFold = folds.workAt(3);
    expect(postFold, isNotNull);
    expect(postFold!.start, 3);
    expect(postFold.end, 5);
  });

  test('sessionIdsOf extracts readable short names (with or without spaces) '
      'and session_merge targets', () {
    expect(
      sessionIdsOf(
        const ToolCallItem(
          kind: ToolKind.other,
          tool: 'session_new',
          target: '后端',
          output: 'Started: 后端 in app, on Sonnet 5 (sonnet).',
        ),
      ),
      ['后端'],
    );
    expect(
      sessionIdsOf(
        const ToolCallItem(
          kind: ToolKind.other,
          tool: 'session_new',
          target: 'Backend Dev',
          output: 'Started: Backend Dev in app.',
        ),
      ),
      ['Backend Dev'],
    );
    expect(
      sessionIdsOf(
        const ToolCallItem(
          kind: ToolKind.other,
          tool: 'session_merge',
          target: '后端',
          input: {'session': '后端'},
        ),
      ),
      ['后端'],
    );
  });

  testWidgets('SessionStep renders merge verbs in EN/ZH and role fallback '
      'while session_new is running', (tester) async {
    final host = _FakeLinkHost({'后端': '后端'});

    Future<void> pumpStep(Locale locale, ToolCallItem item) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SessionLinks(
              host: host,
              child: SessionStep(item: item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // EN session_merge done
    await pumpStep(
      const Locale('en'),
      const ToolCallItem(
        kind: ToolKind.other,
        tool: 'session_merge',
        target: '后端',
        input: {'session': '后端'},
        status: ToolStatus.succeeded,
        output: 'Merged 后端 (branch orch/backend) into app.',
      ),
    );
    expect(find.textContaining('Merged'), findsOneWidget);
    expect(find.textContaining('后端'), findsOneWidget);

    // ZH session_merge running
    await pumpStep(
      const Locale('zh'),
      const ToolCallItem(
        kind: ToolKind.other,
        tool: 'session_merge',
        target: '后端',
        input: {'session': '后端'},
        status: ToolStatus.running,
      ),
    );
    expect(find.textContaining('正在合并'), findsOneWidget);

    // EN session_new running with role (no title yet) shows role name.
    await pumpStep(
      const Locale('en'),
      const ToolCallItem(
        kind: ToolKind.other,
        tool: 'session_new',
        target: 'backend',
        input: {'role': '后端', 'text': 'build api'},
        status: ToolStatus.running,
      ),
    );
    expect(find.textContaining('Starting'), findsOneWidget);
    expect(find.textContaining('后端'), findsOneWidget);

    // Direct l10n sanity check
    expect(englishLocalizations.sessionStepDone('merge'), 'Merged');
    expect(englishLocalizations.sessionStepRunning('merge'), 'Merging');
  });
}

class _FakeLinkHost extends ChangeNotifier implements SessionLinkHost {
  _FakeLinkHost(this.titles);

  final Map<String, String> titles;
  final List<String> opened = [];

  @override
  Listenable get statuses => this;

  @override
  String? titleOf(String id) => titles[id];

  @override
  HandedStatus? statusOf(String id) =>
      titles.containsKey(id) ? HandedStatus.done : null;

  @override
  String? modelOf(String id) => null;

  @override
  void open(String id) => opened.add(id);

  @override
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session) =>
      ValueNotifier(const []);
}
