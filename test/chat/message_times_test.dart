import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/message_times.dart';
import 'package:baocode/chat/selection/chat_selection.dart';
import 'package:baocode/chat/widgets/agent_message_card.dart';
import 'package:baocode/chat/widgets/copy_button.dart';
import 'package:baocode/chat/widgets/message_time.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/ide/ide_color_theme_picker.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/settings/pages/appearance_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingSettings extends UserSettings {
  _RecordingSettings() : super('/unused/settings.json');

  final written = <String, Object?>{};

  @override
  Future<void> update(String key, Object? value) async {
    written[key] = value;
  }
}

class _FakeThemes extends ChangeNotifier implements IdeColorThemeController {
  @override
  List<IdeColorThemeEntry> get colorThemes => const [];

  @override
  String get colorThemeId => 'Dark 2026';

  @override
  Future<void> setColorTheme(String id, {bool preview = false}) async {}

  @override
  Future<void> restoreColorThemePreview() async {}
}

class _Feed extends ChangeNotifier implements ChatFeed {
  _Feed(this.items);

  final List<ChatItem> items;

  @override
  int get itemCount => items.length;
  @override
  ChatItem itemAt(int index) => items[index];
  @override
  bool get isStreaming => false;
  @override
  bool get isUnprompted => false;
  @override
  bool get canEditMessages => false;
  @override
  ({int index, ComposerDraft draft})? get editing => null;
  @override
  set editing(({int index, ComposerDraft draft})? value) {}
  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}
  @override
  VoidCallback? moveToBackgroundAt(int index) => null;
  @override
  VoidCallback? stopAt(int index) => null;
}

Future<void> _pump(WidgetTester tester, Widget child, {Locale? locale}) =>
    tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    );

void main() {
  tearDown(() => MessageTimes.shown.value = true);

  group('MessageTimes setting', () {
    test('defaults to on and omits true from settings.json', () {
      expect(MessageTimes.parse(null), isTrue);
      expect(MessageTimes.parse(true), isTrue);
      expect(MessageTimes.parse(false), isFalse);
      expect(MessageTimes.setting(true), isNull);
      expect(MessageTimes.setting(false), isFalse);
    });

    test('follows setting changes', () {
      final changes = ValueNotifier(0);
      addTearDown(changes.dispose);
      Object? value = false;
      MessageTimes.follow(changes, () => value);
      expect(MessageTimes.shown.value, isFalse);
      value = null;
      changes.value++;
      expect(MessageTimes.shown.value, isTrue);
    });
  });

  group('MessageTimes formatting', () {
    final now = DateTime(2026, 11, 29, 15, 30);

    test('formats compact timestamps by recency in local time', () {
      expect(
        MessageTimes.formatShort(DateTime(2026, 11, 29, 9, 5), now: now),
        '09:05',
      );
      expect(
        MessageTimes.formatShort(DateTime(2026, 10, 28, 10, 24), now: now),
        '10-28 10:24',
      );
      expect(
        MessageTimes.formatShort(DateTime(2025, 12, 31, 23, 59), now: now),
        '2025-12-31 23:59',
      );
    });

    test('converts UTC timestamps to local time', () {
      final utc = DateTime.utc(2026, 11, 29, 2, 15, 9);
      final local = utc.toLocal();
      expect(MessageTimes.formatFull(utc), MessageTimes.formatFull(local));
      expect(
        MessageTimes.formatShort(utc, now: local),
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}',
      );
    });

    test('formats full timestamp with seconds and date dividers', () {
      final t = DateTime(2026, 11, 29, 10, 24, 35);
      expect(MessageTimes.formatFull(t), '2026-11-29 10:24:35');
      expect(MessageTimes.formatFullDate(t), '2026-11-29');

      expect(
        MessageTimes.formatDateDivider(DateTime(2026, 11, 29, 8, 0), now: now),
        'Today',
      );
      expect(
        MessageTimes.formatDateDivider(DateTime(2026, 11, 28, 22, 0), now: now),
        'Yesterday',
      );
      expect(
        MessageTimes.formatDateDivider(DateTime(2026, 10, 28, 12, 0), now: now),
        'Oct 28',
      );
      expect(
        MessageTimes.formatDateDivider(DateTime(2025, 12, 31, 12, 0), now: now),
        'Dec 31, 2025',
      );
    });

    testWidgets('formats Chinese date dividers accurately', (tester) async {
      late AppLocalizations zh;
      await _pump(
        tester,
        Builder(
          builder: (context) {
            zh = context.l10n;
            return const SizedBox.shrink();
          },
        ),
        locale: const Locale('zh', 'CN'),
      );
      expect(
        MessageTimes.formatDateDivider(
          DateTime(2026, 11, 29, 8, 0),
          now: now,
          l10n: zh,
        ),
        '今天',
      );
      expect(
        MessageTimes.formatDateDivider(
          DateTime(2026, 11, 28, 22, 0),
          now: now,
          l10n: zh,
        ),
        '昨天',
      );
      expect(
        MessageTimes.formatDateDivider(
          DateTime(2026, 10, 28, 12, 0),
          now: now,
          l10n: zh,
        ),
        '10月28日',
      );
      expect(
        MessageTimes.formatDateDivider(
          DateTime(2025, 12, 31, 12, 0),
          now: now,
          l10n: zh,
        ),
        '2025年12月31日',
      );
    });

    testWidgets('AppearanceSettingsPage toggles MessageTimes.shown and writes '
        'settings.json', (tester) async {
      tester.view
        ..physicalSize = const Size(900, 2400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final themes = _FakeThemes();
      final settings = _RecordingSettings();
      addTearDown(themes.dispose);
      addTearDown(settings.dispose);
      await _pump(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: AppearanceSettingsPage(
            themes: themes,
            changes: themes,
            settings: settings,
          ),
        ),
      );
      await tester.pump();

      final label = find.text('Message Times');
      expect(label, findsOneWidget);
      expect(MessageTimes.shown.value, isTrue);

      await tester.tap(label);
      await tester.pump();
      expect(MessageTimes.shown.value, isFalse);
      expect(settings.written[MessageTimes.settingKey], isFalse);

      await tester.tap(label);
      await tester.pump();
      expect(MessageTimes.shown.value, isTrue);
      expect(settings.written.containsKey(MessageTimes.settingKey), isTrue);
      expect(settings.written[MessageTimes.settingKey], isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 20));
    });
  });

  group('MessageTimeLabel', () {
    testWidgets('shows short format, has full tooltip, and toggles on tap', (
      tester,
    ) async {
      final now = DateTime(2026, 11, 29, 15, 0);
      final at = DateTime(2026, 11, 29, 10, 24, 35);
      await _pump(
        tester,
        Center(
          child: MessageTimeLabel(at: at, now: now),
        ),
      );

      expect(find.text('10:24'), findsOneWidget);
      expect(find.text('2026-11-29 10:24:35'), findsNothing);

      final hover = tester.widget<IdeHover>(find.byType(IdeHover));
      expect(hover.message, '2026-11-29 10:24:35');

      await tester.tap(find.text('10:24'));
      await tester.pump();
      expect(find.text('2026-11-29 10:24:35'), findsOneWidget);

      await tester.tap(find.text('2026-11-29 10:24:35'));
      await tester.pump();
      expect(find.text('10:24'), findsOneWidget);
    });
  });

  group('ChatHistoryView timestamps and date dividers', () {
    testWidgets('shows assistant time, omits user bubble time, and hides '
        'single-day date dividers', (tester) async {
      final now = DateTime.now();
      final sent = DateTime(now.year, now.month, now.day, 8, 15, 10);
      final replied = DateTime(now.year, now.month, now.day, 8, 16, 42);
      final feed = _Feed([
        UserMessageItem(
          text: 'Hello',
          sentAt: sent,
          worked: const Duration(seconds: 92),
          finishedAt: replied,
        ),
        AssistantTextItem('Hi there', at: replied),
      ]);
      addTearDown(feed.dispose);

      await _pump(tester, ChatHistoryView(feed: feed));
      await tester.pumpAndSettle();

      expect(find.text('08:15'), findsNothing);
      expect(find.text('08:16'), findsOneWidget);
      expect(find.byType(DateDivider), findsNothing);
      expect(find.byType(TurnFooter), findsOneWidget);

      // Toggling the setting off hides timestamps immediately.
      MessageTimes.shown.value = false;
      await tester.pump();
      expect(find.text('08:15'), findsNothing);
      expect(find.text('08:16'), findsNothing);

      // Toggling back on restores assistant timestamps only.
      MessageTimes.shown.value = true;
      await tester.pump();
      expect(find.text('08:15'), findsNothing);
      expect(find.text('08:16'), findsOneWidget);
    });

    testWidgets('inserts date dividers across days and hides them when off', (
      tester,
    ) async {
      final day1Sent = DateTime(2025, 12, 31, 23, 50, 0);
      final day1Reply = DateTime(2025, 12, 31, 23, 51, 0);
      final day2Sent = DateTime(2026, 1, 1, 0, 10, 0);
      final day2Reply = DateTime(2026, 1, 1, 0, 11, 0);
      final feed = _Feed([
        UserMessageItem(
          text: 'Last year message',
          sentAt: day1Sent,
          worked: const Duration(minutes: 1),
          finishedAt: day1Reply,
        ),
        AssistantTextItem('Happy New Year', at: day1Reply),
        UserMessageItem(
          text: 'New year message',
          sentAt: day2Sent,
          worked: const Duration(minutes: 1),
          finishedAt: day2Reply,
        ),
        AssistantTextItem('Welcome to 2026', at: day2Reply),
      ]);
      addTearDown(feed.dispose);

      await _pump(tester, ChatHistoryView(feed: feed));
      await tester.pumpAndSettle();

      expect(find.byType(DateDivider), findsNWidgets(2));
      expect(find.text('Dec 31, 2025'), findsOneWidget);
      expect(find.text('Jan 1'), findsOneWidget);
      expect(find.text('2025-12-31 23:50'), findsNothing);
      expect(find.text('2025-12-31 23:51'), findsOneWidget);

      MessageTimes.shown.value = false;
      await tester.pump();
      expect(find.byType(DateDivider), findsNothing);
      expect(find.byType(MessageTimeLabel), findsNothing);
    });

    testWidgets('shows timestamp on AgentMessageCard and standalone '
        'AssistantTextItem', (tester) async {
      final agentTime = DateTime(2025, 6, 15, 14, 30);
      final replyTime = DateTime(2025, 6, 15, 14, 32);
      final feed = _Feed([
        UserMessageItem(
          text: 'Task finished',
          fromAgent: 'worker-1',
          sentAt: agentTime,
        ),
        AssistantTextItem('Acknowledged.', at: replyTime),
      ]);
      addTearDown(feed.dispose);

      var forkedAt = -1;
      await _pump(
        tester,
        ChatHistoryView(
          feed: feed,
          forkAfter: (index) =>
              () => forkedAt = index,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AgentMessageCard), findsOneWidget);
      expect(find.text('2025-06-15 14:30'), findsOneWidget);
      expect(find.text('2025-06-15 14:32'), findsOneWidget);
      expect(find.byType(TurnFooter), findsOneWidget);
      expect(find.byType(CopyButton), findsOneWidget);
      final forkHover = find.byWidgetPredicate(
        (w) => w is IdeHover && w.message == 'Fork from here',
      );
      expect(forkHover, findsOneWidget);
      await tester.tap(forkHover);
      expect(forkedAt, 1);

      // Turning timestamps off hides the time label while keeping copy/fork.
      MessageTimes.shown.value = false;
      await tester.pump();
      expect(find.text('2025-06-15 14:32'), findsNothing);
      expect(find.byType(CopyButton), findsOneWidget);
      expect(forkHover, findsOneWidget);
    });

    testWidgets('unprompted follow-up replies show copy, fork, time, and '
        'stats while mid-turn commentary has no footer', (tester) async {
      final now = DateTime.now();
      final sent = DateTime(now.year, now.month, now.day, 10, 0);
      final firstAt = DateTime(now.year, now.month, now.day, 10, 11);
      final followUpAt = DateTime(now.year, now.month, now.day, 10, 25);
      final feed = _Feed([
        UserMessageItem(
          text: 'Build and check links',
          sentAt: sent,
          worked: const Duration(minutes: 11),
          finishedAt: firstAt,
          usage: const TurnUsage(
            inputTokens: 100000,
            outputTokens: 2000,
            tokensPerSecond: 74.52,
            costUsd: 0.835,
          ),
        ),
        const AssistantTextItem('Checking build status...'),
        const ToolCallItem(kind: ToolKind.command, target: 'start build'),
        AssistantTextItem(
          'Initial summary for user.',
          at: firstAt,
          finalReply: true,
        ),
        const ToolCallItem(
          kind: ToolKind.command,
          target: 'Get test build download links',
        ),
        AssistantTextItem(
          'Build artifacts are ready.',
          at: followUpAt,
          finalReply: true,
          worked: const Duration(seconds: 24),
          usage: const TurnUsage(
            inputTokens: 50000,
            outputTokens: 600,
            tokensPerSecond: 62.10,
            costUsd: 0.12,
          ),
        ),
      ]);
      addTearDown(feed.dispose);

      final forkedIndices = <int>[];
      await _pump(
        tester,
        ChatHistoryView(
          feed: feed,
          forkAfter: (index) =>
              () => forkedIndices.add(index),
        ),
      );
      await tester.pumpAndSettle();

      // Both the initial reply and the unprompted follow-up get full footers,
      // while the mid-turn commentary before the first tool call gets none.
      expect(find.byType(TurnFooter), findsNWidgets(2));
      expect(find.byType(CopyButton), findsNWidgets(2));
      expect(find.text('10:11'), findsOneWidget);
      expect(find.text('10:25'), findsOneWidget);
      expect(find.text('24s'), findsOneWidget);
      expect(find.text('62.10 tok/s'), findsOneWidget);
      expect(find.text(r'$0.12'), findsOneWidget);

      final forkButtons = find.byWidgetPredicate(
        (w) => w is IdeHover && w.message == 'Fork from here',
      );
      expect(forkButtons, findsNWidgets(2));
      await tester.tap(forkButtons.last);
      expect(forkedIndices, [5]);
    });

    testWidgets('timestamps and date dividers are excluded from text copy', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1000, 1200);
      addTearDown(tester.view.reset);

      final feed = _Feed([
        UserMessageItem(
          text: 'First day prompt',
          sentAt: DateTime(2025, 12, 31, 10, 0),
          worked: const Duration(seconds: 5),
          finishedAt: DateTime(2025, 12, 31, 10, 0, 5),
        ),
        AssistantTextItem(
          'First day answer',
          at: DateTime(2025, 12, 31, 10, 0, 5),
        ),
        UserMessageItem(
          text: 'Second day prompt',
          sentAt: DateTime(2026, 1, 1, 11, 0),
          worked: const Duration(seconds: 5),
          finishedAt: DateTime(2026, 1, 1, 11, 0, 5),
        ),
        AssistantTextItem(
          'Second day answer',
          at: DateTime(2026, 1, 1, 11, 0, 5),
        ),
      ]);
      addTearDown(feed.dispose);

      await _pump(tester, ChatHistoryView(feed: feed));
      await tester.pumpAndSettle();

      final controller = tester
          .renderObject<RenderChatSelectionItem>(
            find.byType(ChatSelectionItem).first,
          )
          .controller;
      for (var index = 0; index < feed.itemCount; index++) {
        final built = controller.builtItems[index];
        expect(built, isNotNull);
        expect(built!.text().copy(null, null), controller.plainTextOf(index));
      }
    });
  });

  group('History replay and ChatCodec preserve original timestamps', () {
    test('ClaudeTranslator replays original sentAt, finishedAt and assistant '
        'timestamps', () {
      var seq = 0;
      final transcript = Transcript();
      final translator = ClaudeTranslator(
        nextSeq: () => ++seq,
        emit: transcript.apply,
      )..replaying = true;

      const userIso = '2025-10-28T02:24:00.000Z';
      const assistantIso = '2025-10-28T02:25:15.000Z';
      translator.translate({
        'type': 'user',
        'uuid': 'u1',
        'timestamp': userIso,
        'message': {'role': 'user', 'content': 'Original question'},
      });
      translator.translate({
        'type': 'assistant',
        'uuid': 'a1',
        'timestamp': assistantIso,
        'message': {
          'id': 'msg-1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Original answer'},
          ],
        },
      });
      translator.endReplay();

      expect(transcript.length, 2);
      final user = transcript.itemAt(0) as UserMessageItem;
      final assistant = transcript.itemAt(1) as AssistantTextItem;
      expect(user.sentAt, DateTime.parse(userIso).toLocal());
      expect(user.finishedAt, DateTime.parse(assistantIso).toLocal());
      expect(assistant.at, DateTime.parse(assistantIso).toLocal());
    });

    test('ClaudeTranslator preserves finishedAt when keptTurns matches', () {
      var seq = 0;
      final transcript = Transcript();
      final translator =
          ClaudeTranslator(nextSeq: () => ++seq, emit: transcript.apply)
            ..replaying = true
            ..keptTurns = {
              'u1': (worked: const Duration(seconds: 42), usage: null),
            };

      const userIso = '2025-10-28T02:24:00.000Z';
      const assistantIso = '2025-10-28T02:24:42.000Z';
      translator.translate({
        'type': 'user',
        'uuid': 'u1',
        'timestamp': userIso,
        'message': {'role': 'user', 'content': 'Question'},
      });
      translator.translate({
        'type': 'assistant',
        'uuid': 'a1',
        'timestamp': assistantIso,
        'message': {
          'id': 'msg-1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Answer'},
          ],
        },
      });
      translator.endReplay();

      final user = transcript.itemAt(0) as UserMessageItem;
      expect(user.worked, const Duration(seconds: 42));
      expect(user.finishedAt, DateTime.parse(assistantIso).toLocal());
    });

    test('Transcript records TurnEnded finishedAt', () {
      final transcript = Transcript();
      final sent = DateTime(2026, 11, 29, 10, 0);
      final done = DateTime(2026, 11, 29, 10, 1, 30);
      transcript.apply(TurnStarted(1, 't1'));
      transcript.apply(
        ItemUpserted(2, 't1', UserMessageItem(text: 'hi', sentAt: sent)),
      );
      transcript.apply(
        TurnEnded(
          3,
          't1',
          worked: const Duration(seconds: 90),
          finishedAt: done,
        ),
      );
      final user = transcript.itemAt(0) as UserMessageItem;
      expect(user.sentAt, sent);
      expect(user.finishedAt, done);
    });

    test('ChatCodec round-trips finishedAt and AssistantTextItem stats', () {
      final sent = DateTime(2026, 11, 29, 10, 0);
      final finished = DateTime(2026, 11, 29, 10, 1);
      final user = ChatCodec.decode(
        ChatCodec.encode(
          UserMessageItem(text: 'hello', sentAt: sent, finishedAt: finished),
        ),
      ) as UserMessageItem;
      expect(user.sentAt, sent);
      expect(user.finishedAt, finished);

      final assistant = ChatCodec.decode(
        ChatCodec.encode(
          AssistantTextItem(
            'world',
            at: finished,
            finalReply: true,
            worked: const Duration(seconds: 19),
            usage: const TurnUsage(
              inputTokens: 4000,
              outputTokens: 320,
              tokensPerSecond: 58.4,
              costUsd: 0.031,
            ),
          ),
        ),
      ) as AssistantTextItem;
      expect(assistant.text, 'world');
      expect(assistant.at, finished);
      expect(assistant.finalReply, isTrue);
      expect(assistant.worked, const Duration(seconds: 19));
      expect(assistant.usage?.inputTokens, 4000);
      expect(assistant.usage?.outputTokens, 320);
      expect(assistant.usage?.tokensPerSecond, 58.4);
      expect(assistant.usage?.costUsd, 0.031);
    });

    test('ClaudeTranslator continues prompt turn on task-notification and '
        'keeps unprompted stats when no prompt precedes it', () {
      // 1. Under a user prompt: <task-notification> continues the same turn,
      // demoting intermediate finalReply and rolling duration onto the prompt.
      var seq = 0;
      final transcript = Transcript();
      final translator = ClaudeTranslator(
        nextSeq: () => ++seq,
        emit: transcript.apply,
      )..replaying = true;

      translator
        ..translate({
          'type': 'user',
          'uuid': 'u1',
          'timestamp': '2026-11-30T02:00:00.000Z',
          'message': {'role': 'user', 'content': 'Start build'},
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a1',
          'timestamp': '2026-11-30T02:01:00.000Z',
          'message': {
            'id': 'm1',
            'role': 'assistant',
            'stop_reason': 'end_turn',
            'content': [
              {'type': 'text', 'text': 'Build started.'},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'uuid': 'tn1',
          'timestamp': '2026-11-30T02:14:30.000Z',
          'message': {
            'role': 'user',
            'content':
                '<task-notification>\n<task-id>b1</task-id>\n'
                '<status>completed</status>\n</task-notification>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a2',
          'timestamp': '2026-11-30T02:14:55.000Z',
          'message': {
            'id': 'm2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Download links ready.'},
            ],
          },
        })
        ..endReplay();

      final user = transcript.itemAt(0) as UserMessageItem;
      final first = transcript.itemAt(1) as AssistantTextItem;
      final followUp = transcript.itemAt(2) as AssistantTextItem;
      expect(user.worked, const Duration(minutes: 14, seconds: 55));
      expect(first.finalReply, isFalse);
      expect(first.worked, isNull);
      expect(followUp.finalReply, isTrue);
      expect(followUp.worked, isNull);

      // 2. With keptTurns keyed by the prompt uuid: restores exact total stats.
      var seq2 = 0;
      final transcript2 = Transcript();
      final translator2 =
          ClaudeTranslator(nextSeq: () => ++seq2, emit: transcript2.apply)
            ..replaying = true
            ..keptTurns = {
              'u1': (
                worked: const Duration(seconds: 77),
                usage: const TurnUsage(
                  inputTokens: 9000,
                  outputTokens: 500,
                  tokensPerSecond: 77.2,
                  costUsd: 0.055,
                ),
              ),
            };
      translator2
        ..translate({
          'type': 'user',
          'uuid': 'u1',
          'timestamp': '2026-11-30T02:00:00.000Z',
          'message': {'role': 'user', 'content': 'Start build'},
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a1',
          'timestamp': '2026-11-30T02:01:00.000Z',
          'message': {
            'id': 'm1',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Build started.'},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'uuid': 'tn1',
          'timestamp': '2026-11-30T02:14:30.000Z',
          'message': {
            'role': 'user',
            'content':
                '<task-notification>\n<task-id>b1</task-id>\n'
                '<status>completed</status>\n</task-notification>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a2',
          'timestamp': '2026-11-30T02:14:55.000Z',
          'message': {
            'id': 'm2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Download links ready.'},
            ],
          },
        })
        ..endReplay();

      final restoredUser = transcript2.itemAt(0) as UserMessageItem;
      expect(restoredUser.worked, const Duration(seconds: 77));
      expect(restoredUser.usage?.tokensPerSecond, 77.2);
      expect(restoredUser.usage?.costUsd, 0.055);
      expect(restoredUser.usage?.totalTokens, 9500);

      // 3. Without a preceding prompt (e.g. paginated head): unprompted
      // task-notification restores keptTurns on the follow-up reply itself.
      var seq3 = 0;
      final transcript3 = Transcript();
      final translator3 =
          ClaudeTranslator(nextSeq: () => ++seq3, emit: transcript3.apply)
            ..replaying = true
            ..keptTurns = {
              'a2': (
                worked: const Duration(seconds: 17),
                usage: const TurnUsage(
                  inputTokens: 9000,
                  outputTokens: 500,
                  tokensPerSecond: 77.2,
                  costUsd: 0.055,
                ),
              ),
            };
      translator3
        ..translate({
          'type': 'user',
          'uuid': 'tn1',
          'timestamp': '2026-11-30T02:14:30.000Z',
          'message': {
            'role': 'user',
            'content':
                '<task-notification>\n<task-id>b1</task-id>\n'
                '<status>completed</status>\n</task-notification>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a2',
          'timestamp': '2026-11-30T02:14:55.000Z',
          'message': {
            'id': 'm2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Download links ready.'},
            ],
          },
        })
        ..endReplay();

      final restored = transcript3.itemAt(0) as AssistantTextItem;
      expect(restored.worked, const Duration(seconds: 17));
      expect(restored.usage?.tokensPerSecond, 77.2);
      expect(restored.usage?.costUsd, 0.055);
      expect(restored.usage?.totalTokens, 9500);
    });
  });
}
