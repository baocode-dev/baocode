import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/notifications/attention_host.dart';
import 'package:baocode/notifications/attention_service.dart';
import 'package:baocode/notifications/attention_settings.dart';
import 'package:baocode/workspace/workspace.dart';

/// Records what the service asks of the system.
class _FakeHost implements AttentionHost {
  final List<({String id, String title, String body})> notifications = [];
  final List<Object> sounds = [];
  int attentionRequests = 0;
  int? badge;
  final List<TrayState?> trays = [];
  bool trayDelivered = true;
  void Function(String? id)? openHandler;

  @override
  Future<void> notify({
    required String id,
    required String title,
    required String body,
  }) async => notifications.add((id: id, title: title, body: body));

  @override
  Future<void> playSound({String? path, Uint8List? bytes}) async =>
      sounds.add(path ?? bytes!);

  @override
  Future<void> requestAttention() async => attentionRequests++;

  @override
  Future<void> setBadge(int count) async => badge = count;

  @override
  Future<bool> setTray(TrayState? state) async {
    trays.add(state);
    return trayDelivered;
  }

  @override
  Future<bool> ensureTray() async => trayDelivered;

  @override
  Future<void> quit() async {}

  @override
  Future<String?> pickSound() async => null;

  @override
  set onOpen(void Function(String? id)? handler) => openHandler = handler;
}

AgentThread _thread(Workspace workspace, String title) =>
    workspace.threads.firstWhere((thread) => thread.title == title);

Future<void> _runUntilQuestion(WidgetTester tester, ChatSession session) async {
  for (var i = 0; i < 400 && session.pendingInteraction == null; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(session.pendingInteraction, isNotNull);
}

Future<void> _runUntilDone(WidgetTester tester, ChatSession session) async {
  for (var i = 0; i < 200 && session.isStreaming; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(session.isStreaming, isFalse);
}

const _answer = QuestionAnswer([
  ['随内容自动增高，最多 8 行'],
]);

void main() {
  late Workspace workspace;
  late _FakeHost host;
  late AttentionService service;
  var settings = const AttentionSettings();
  var focused = true;
  final opened = <AgentThread>[];

  void start() {
    workspace = Workspace.mock();
    host = _FakeHost();
    service = AttentionService(
      workspace: workspace,
      host: host,
      settings: () => settings,
      l10n: () => englishLocalizations,
      onOpen: opened.add,
      focused: () => focused,
    )..start();
    addTearDown(service.dispose);
  }

  setUp(() {
    settings = const AttentionSettings();
    focused = true;
    opened.clear();
  });

  testWidgets('notifies of a background agent that asks, then finishes', (
    tester,
  ) async {
    start();
    // One mock agent starts unread.
    expect(host.badge, 1);
    expect(host.trays.last!.dot, isTrue);

    final background = _thread(workspace, 'Rate limit per API key');
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await tester.pump();
    expect(host.trays.last!.labels['running'], '1 running');

    await _runUntilQuestion(tester, background.session);
    expect(host.notifications, hasLength(1));
    final asked = host.notifications.single;
    expect(asked.title, 'Rate limit per API key');
    expect(asked.body, startsWith('Needs your input'));
    expect(host.attentionRequests, 1);
    expect(host.sounds, hasLength(1));
    expect(host.sounds.single, isA<Uint8List>());
    expect(host.badge, 2);
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');

    background.session.answer(_answer);
    await _runUntilDone(tester, background.session);
    expect(background.status, ThreadStatus.unread);
    expect(host.notifications, hasLength(2));
    expect(host.notifications.last.body, startsWith('Finished'));
    // A finish does not bounce the Dock icon.
    expect(host.attentionRequests, 1);
    expect(host.badge, 2);
    expect(host.trays.last!.waiting, isEmpty);

    // Clicked: the agent opens.
    host.openHandler!(asked.id);
    expect(opened, [background]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a turn whose end is no news is seen as it ends, without a '
      'word; its question is told of all the same', (tester) async {
    start();
    final background = _thread(workspace, 'Rate limit per API key');
    workspace.endsQuietly = (thread) => identical(thread, background);
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, background.session);
    expect(host.notifications, hasLength(1));
    expect(host.badge, 2);

    background.session.answer(_answer);
    await _runUntilDone(tester, background.session);
    expect(background.status, ThreadStatus.idle);
    expect(host.notifications, hasLength(1));
    expect(host.sounds, hasLength(1));
    expect(host.badge, 1, reason: 'the one unread from the start');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('notifies of a plan put to the user, to start or change', (
    tester,
  ) async {
    start();
    final planner = _thread(workspace, 'Rate limit per API key');
    final modes = planner.session.modes!;
    modes.onSelected(modes.options.firstWhere((mode) => mode.id == 'plan'));
    await tester.pump();
    planner.session.send(const ComposerMessage(text: '加一个限流'));
    // Still at work once the plan is put: not waiting on the user yet.
    var putWhileRunning = false;
    for (var i = 0; i < 200 && planner.session.isStreaming; i++) {
      if (planner.session.awaitingPlan != null) {
        putWhileRunning = true;
        expect(planner.status, ThreadStatus.running);
        expect(host.notifications, isEmpty);
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(planner.session.isStreaming, isFalse);
    expect(putWhileRunning, isTrue);

    // The turn ended on a plan awaiting the user's go-ahead: told of like
    // a question, not as merely finished.
    expect(planner.session.awaitingPlan, isNotNull);
    expect(planner.status, ThreadStatus.needsInput);
    expect(host.notifications, hasLength(1));
    expect(host.notifications.single.body, 'Plan ready for review');
    expect(host.sounds, hasLength(1));
    expect(host.attentionRequests, 1);
    expect(host.badge, 2);
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the agent in view notifies only while the window is not in '
      'front', (tester) async {
    start();
    final shown = workspace.selected;
    shown.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, shown.session);
    expect(host.notifications, isEmpty);
    expect(host.sounds, isEmpty);

    // Away from the window: its turn ends unseen, and is told of.
    focused = false;
    service.refresh();
    workspace.windowActive = false;
    shown.session.answer(_answer);
    await _runUntilDone(tester, shown.session);
    expect(host.notifications, hasLength(1));
    expect(shown.status, ThreadStatus.unread);

    // Back at the window, what is in view is seen.
    focused = true;
    workspace.windowActive = true;
    expect(shown.status, ThreadStatus.idle);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('follows the settings', (tester) async {
    settings = const AttentionSettings(
      events: {AttentionEvent.finished},
      sound: NotificationSoundValue.none,
      when: NotifyWhen.always,
      tray: false,
    );
    start();
    expect(host.trays, isEmpty);
    final shown = workspace.selected;
    shown.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, shown.session);
    // Not for a question; no Dock bounce.
    expect(host.notifications, isEmpty);
    expect(host.attentionRequests, 0);
    shown.session.answer(_answer);
    await _runUntilDone(tester, shown.session);
    // Always: even the agent in view; without a sound.
    expect(host.notifications, hasLength(1));
    expect(host.sounds, isEmpty);

    // Off: the count stays.
    settings = const AttentionSettings(enabled: false);
    final background = _thread(workspace, 'Rate limit per API key');
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, background.session);
    expect(host.notifications, hasLength(1));
    expect(host.badge, 2);
    // The tray, now on, shows it waiting.
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');
    background.session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a bot's conversation is neither told of nor counted", (
    tester,
  ) async {
    start();
    final bot = _thread(workspace, 'Rate limit per API key');
    final folder = bot.project.path;
    workspace.agentSetup = (path) => path == folder
        ? AgentSetup(workspace: () => const KernelWorkspace(folders: []))
        : null;
    service.refresh();
    final badge = host.badge;
    bot.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, bot.session);
    expect(host.notifications, isEmpty);
    expect(host.badge, badge);
    expect(host.trays.last!.waiting, isEmpty);
    bot.session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('retries setTray after an undelivered update', (tester) async {
    workspace = Workspace.mock();
    host = _FakeHost()..trayDelivered = false;
    service = AttentionService(
      workspace: workspace,
      host: host,
      settings: () => settings,
      l10n: () => englishLocalizations,
      onOpen: opened.add,
      focused: () => focused,
    )..start();
    addTearDown(service.dispose);
    await tester.pump();
    expect(host.trays, hasLength(1));

    // A failed delivery does not lock in _trayShown: the next refresh retries
    // even when the TrayState itself did not change (#1107).
    host.trayDelivered = true;
    service.refresh();
    await tester.pump();
    expect(host.trays, hasLength(2));

    // Once delivered, an identical refresh is deduplicated as usual.
    service.refresh();
    await tester.pump();
    expect(host.trays, hasLength(2));
  });

  test('settings from settings.json', () {
    final defaults = AttentionSettings.parse(const {});
    expect(defaults.enabled, isTrue);
    expect(defaults.sound, NotificationSoundValue.microwave);
    expect(defaults.when, NotifyWhen.unfocused);
    expect(defaults.events, AttentionEvent.values.toSet());
    expect(defaults.tray, isTrue);

    final set = AttentionSettings.parse(const {
      'notifications.enabled': false,
      'notifications.sound': 'system:Glass',
      'notifications.when': 'always',
      'notifications.events': ['finished', 'bogus'],
      'tray.enabled': false,
    });
    expect(set.enabled, isFalse);
    expect(NotificationSoundValue.systemName(set.sound), 'Glass');
    expect(set.when, NotifyWhen.always);
    expect(set.events, {AttentionEvent.finished});
    expect(set.tray, isFalse);
    expect(set.notifies(AttentionEvent.finished), isFalse);

    expect(AttentionSettings.encodeEvents(AttentionEvent.values.toSet()), null);
    expect(AttentionSettings.encodeEvents({}), isEmpty);
    expect(NotificationSoundValue.isFile('/tmp/a.wav'), isTrue);
    expect(NotificationSoundValue.isFile('microwave'), isFalse);
    expect(
      NotificationSoundValue.isFile(NotificationSoundValue.manOhYeah),
      isFalse,
    );
    expect(
      NotificationSoundValue.isFile(NotificationSoundValue.gulpGulpGulpGulp),
      isFalse,
    );
  });
}
