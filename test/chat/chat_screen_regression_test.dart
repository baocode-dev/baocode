import 'dart:async';

import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _HistoryStubKernel implements AgentKernel, LoadsHistory {
  _HistoryStubKernel(this.descriptor, {this.loadingHistory = false});

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  Future<void> get stopped => Future.value();

  @override
  String? get sessionId => 'stub-history-session';

  @override
  bool loadingHistory;

  @override
  bool get hasEarlierHistory => false;

  @override
  bool get loadingEarlier => false;

  @override
  Future<void> loadEarlier() async {}

  @override
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) async => const [];

  @override
  Future<bool> loadUntil(String promptUuid) async => false;

  void addHistoryItem(ChatItem item, {String? id}) {
    _events.add(ItemUpserted(++_seq, id ?? 'item-$_seq', item));
  }

  void finishLoading() {
    loadingHistory = false;
    _events.add(KernelInfoChanged(++_seq));
  }

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

(ChatSession, _HistoryStubKernel) _makeSession(
  OrchestratorStore store, {
  bool loadingHistory = false,
}) {
  late final _HistoryStubKernel kernel;
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'stub-hist',
    label: 'Stub',
    icon: Icons.smart_toy,
    description: '',
    create: (_) =>
        kernel = _HistoryStubKernel(descriptor, loadingHistory: loadingHistory),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: const KernelContext(cwd: '/workspace/reg'),
    historyCount: 0,
    orchestratorStore: store,
    orchestratorSessionStore: OrchestratorSessionStore(
      storage: MemoryOrchestratorSessionStorage(),
    ),
  );
  return (session, kernel);
}

void main() {
  testWidgets(
    'history loading overlay unmounts as soon as items arrive and ChatHistoryView stays outside LayoutBuilder',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final (session, kernel) = _makeSession(store, loadingHistory: true);
      addTearDown(() {
        if (!session.isDisposed) session.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: session, title: 'Fix Button Layout'),
        ),
      );
      await tester.pump();

      // ChatHistoryView (with its GlobalKey) must not sit inside a
      // LayoutBuilder build scope.
      final historyFinder = find.byType(ChatHistoryView);
      expect(historyFinder, findsOneWidget);
      expect(
        find.ancestor(of: historyFinder, matching: find.byType(LayoutBuilder)),
        findsNothing,
      );

      // Loading indicator stays hidden before the 300ms delay, then shows.
      expect(find.text('Loading conversation…'), findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Loading conversation…'), findsOneWidget);

      // Once replayed items arrive (even before loadingHistory flips false),
      // the loading overlay must disappear instead of floating over messages.
      kernel.addHistoryItem(const UserMessageItem(text: 'Hello history'));
      kernel.addHistoryItem(const AssistantTextItem('Loaded response'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Hello history'), findsWidgets);
      expect(find.text('Loaded response'), findsOneWidget);
      expect(find.text('Loading conversation…'), findsNothing);

      kernel.finishLoading();
      await tester.pump();
      expect(find.text('Loading conversation…'), findsNothing);
    },
  );

  testWidgets(
    'ChatScreen safely switches when widget.session is replaced after previous session is disposed',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final (first, firstKernel) = _makeSession(store);
      final (second, secondKernel) = _makeSession(store);
      addTearDown(() {
        if (!first.isDisposed) first.dispose();
        if (!second.isDisposed) second.dispose();
      });

      firstKernel.addHistoryItem(
        const UserMessageItem(text: 'First session msg'),
      );
      secondKernel.addHistoryItem(
        const UserMessageItem(text: 'Second session msg'),
      );

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(key: key, session: first, title: 'Chat'),
        ),
      );
      await tester.pump();
      expect(find.text('First session msg'), findsWidgets);

      // Dispose the old session before updating the widget to the new session.
      first.dispose();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(key: key, session: second, title: 'Chat'),
        ),
      );
      await tester.pump();

      expect(find.text('Second session msg'), findsWidgets);
      expect(errors, isEmpty);
    },
  );
}
