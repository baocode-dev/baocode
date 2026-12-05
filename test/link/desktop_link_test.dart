import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:bao_link/bao_link.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart' show ComposerMessage;
import 'package:baocode/chat/chat_width.dart';
import 'package:baocode/chat/composer/composer_surface.dart';
import 'package:baocode/chat/widgets/chat_minimap.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/main.dart';
import 'package:baocode/settings/app_locale.dart';
import 'package:baocode/settings/app_settings.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_link_platform.dart';

void main() {
  late _SharedPlatform clientPlatform;
  late _SharedPlatform hostPlatform;
  late LinkHost client;
  late LinkHost host;
  late Workspace clientWorkspace;
  late Workspace workspace;
  late AgentThread thread;
  late _ApprovalKernel kernel;

  Future<void> setUpLinks({
    bool disposeClientWorkspace = true,
    List<Project> projects = const [Project('BaoCode', '/project')],
  }) async {
    final network = MemoryLinkNetwork();
    hostPlatform = _SharedPlatform(network, 'Studio');
    clientPlatform = _SharedPlatform(network, 'Laptop');
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'fixture',
      label: 'Fixture',
      description: '',
      icon: Icons.bolt,
      create: (_) => kernel = _ApprovalKernel(descriptor),
    );
    workspace = Workspace(projects: projects, kernels: [descriptor]);
    clientWorkspace = Workspace(kernels: [descriptor]);
    thread = workspace.startAgent(workspace.projects.first);
    thread.session.attach();
    thread.session.send(const ComposerMessage(text: 'Work before pairing'));
    host = LinkHost(workspace: workspace, platform: hostPlatform);
    client = LinkHost(workspace: clientWorkspace, platform: clientPlatform);
    await host.load();
    await client.load();
    addTearDown(() {
      client.dispose();
      host.dispose();
      if (disposeClientWorkspace) clientWorkspace.dispose();
      workspace.dispose();
    });
  }

  testWidgets(
    'paste a link, continue the hosted chat with Enter, then approve',
    (tester) async {
      await setUpLinks(disposeClientWorkspace: false);
      await tester.pump();
      final offer = (await host.beginDesktopPairing())!;
      final locale = AppLocale();
      addTearDown(locale.dispose);
      await tester.pumpWidget(
        BaoCodeApp(
          workspace: clientWorkspace,
          settings: AppSettings(locale: locale, link: client),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('This Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect to a computer'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, offer.uri);
      await tester.pump();
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      final pending = host.desktopPending!;
      expect(find.text('Compare security codes'), findsOneWidget);
      for (final code in pending.code.toSet()) {
        expect(find.text(code), findsWidgets);
      }
      await tester.tap(find.text('Codes match'));
      await tester.pump();
      expect(
        find.text('Waiting for Studio to allow the connection…'),
        findsOneWidget,
      );
      expect(host.desktopClients, isEmpty);
      expect(host.phones, isEmpty);

      host.approveDesktopPairing();
      await tester.pumpAndSettle();
      final title = thread.title;
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.text('Running on Studio'), findsOneWidget);
      final historyView = tester.widget<ChatHistoryView>(
        find.byType(ChatHistoryView),
      );
      expect(historyView.maxContentWidth, ChatWidth.current.value);
      expect(historyView.minimap, ChatMinimap.enabled.value);
      final composer = find.widgetWithText(
        TextField,
        'Continue this conversation…',
      );
      expect(
        find.ancestor(of: composer, matching: find.byType(ComposerSurface)),
        findsOneWidget,
      );
      final remote = client.desktops.session!;
      expect(remote.ready, isTrue);
      expect(remote.itemCount, greaterThan(0));
      final history = [
        for (var i = 0; i < remote.itemCount; i++) remote.itemAt(i),
      ];
      expect(
        history.whereType<UserMessageItem>().map((item) => item.text),
        contains('Work before pairing'),
      );
      expect(
        history.whereType<AssistantTextItem>().map((item) => item.text),
        contains('Already worked here.'),
      );

      await tester.showKeyboard(composer);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'nihao',
          selection: TextSelection.collapsed(offset: 5),
          composing: TextRange(start: 0, end: 5),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(kernel.sent, hasLength(1));

      await tester.enterText(composer, 'Continue on Studio');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(kernel.sent, hasLength(1));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(kernel.sent.last.text, 'Continue on Studio');
      expect(find.text('Awaiting approval'), findsWidgets);
      expect(find.text('flutter test test/link/'), findsOneWidget);
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(kernel.decisions, [ApprovalDecision.allowOnce]);
      expect(remote.interaction, isNull);
      expect(find.text('flutter test test/link/'), findsNothing);
      expect(clientWorkspace.threads, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      client.desktops.selectHost(null);
      unawaited(host.setDesktopEnabled(false));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'starts a chat in a selected project on the linked computer',
    (tester) async {
      const emptyProject = Project('Empty project', '/other');
      await setUpLinks(
        disposeClientWorkspace: false,
        projects: const [Project('BaoCode', '/project'), emptyProject],
      );
      await tester.pump();
      final offer = (await host.beginDesktopPairing())!;
      final pairing = await client.desktops.beginPairing(offer.uri);
      host.approveDesktopPairing();
      await client.desktops.confirmPairing(pairing);
      final locale = AppLocale();
      addTearDown(locale.dispose);
      await tester.pumpWidget(
        BaoCodeApp(
          workspace: clientWorkspace,
          settings: AppSettings(locale: locale, link: client),
        ),
      );
      await tester.pumpAndSettle();

      Finder row(String title) =>
          find.descendant(of: find.byType(Sidebar), matching: find.text(title));

      expect(row(emptyProject.name), findsOneWidget);
      await tester.tap(row('New Chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(emptyProject.path));
      await tester.pumpAndSettle();

      final draft = client.desktops.session!;
      expect(draft.ready, isTrue);
      expect(draft.itemCount, 0);
      expect(draft.draftProject, emptyProject.path);
      expect(
        client.desktops.state!.sessions.map((s) => s.id),
        isNot(contains(draft.id)),
      );
      expect(workspace.current, isNull);
      expect(find.text('New chat in Empty project'), findsOneWidget);
      final composer = find.widgetWithText(
        TextField,
        'Write the first message…',
      );
      await tester.enterText(composer, 'First chat on Studio');
      await tester.pump();
      await tester.tap(find.byTooltip('Send message (Enter)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(kernel.sent.single.text, 'First chat on Studio');
      expect(workspace.threads.last.project, emptyProject);
      expect(draft.draftProject, isNull);
      expect(row('First chat on Studio'), findsOneWidget);
      expect(clientWorkspace.threads, isEmpty);

      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
      expect(find.textContaining('/project'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(row('BaoCode')));
      addTearDown(mouse.removePointer);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('New chat in BaoCode'));
      await tester.pumpAndSettle();
      expect(client.desktops.session?.draftProject, '/project');
      expect(client.desktops.session?.ready, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      client.desktops.selectHost(null);
      unawaited(host.setDesktopEnabled(false));
      await tester.pumpAndSettle();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('shows recent sessions with per-project expansion and search', (
    tester,
  ) async {
    await setUpLinks(disposeClientWorkspace: false);
    await tester.pump();
    final project = workspace.projects.single;
    final now = DateTime.now();
    for (var i = 1; i <= 7; i++) {
      final session = workspace.startAgent(project);
      workspace.rename(session, 'Hosted session $i');
      session.updatedAt = now.subtract(Duration(days: i));
    }

    final offer = (await host.beginDesktopPairing())!;
    final pairing = await client.desktops.beginPairing(offer.uri);
    host.approveDesktopPairing();
    await client.desktops.confirmPairing(pairing);
    final locale = AppLocale();
    addTearDown(locale.dispose);
    await tester.pumpWidget(
      BaoCodeApp(
        workspace: clientWorkspace,
        settings: AppSettings(locale: locale, link: client),
      ),
    );
    await tester.pumpAndSettle();

    Finder row(String title) =>
        find.descendant(of: find.byType(Sidebar), matching: find.text(title));

    expect(row('Hosted session 4'), findsOneWidget);
    expect(row('Hosted session 5'), findsNothing);
    expect(row('Hosted session 7'), findsNothing);
    await tester.tap(row('Show more (3)'));
    await tester.pumpAndSettle();
    expect(row('Hosted session 7'), findsOneWidget);
    await tester.tap(row('Hosted session 7'));
    await tester.pumpAndSettle();
    await tester.tap(row('Show less'));
    await tester.pumpAndSettle();
    expect(row('Hosted session 7'), findsOneWidget);
    expect(row('Hosted session 5'), findsNothing);
    expect(row('Show more (2)'), findsOneWidget);

    await tester.tap(row(project.name));
    await tester.pumpAndSettle();
    expect(row('Hosted session 7'), findsNothing);
    await tester.tap(row('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'session 5');
    await tester.pumpAndSettle();
    expect(row('Hosted session 5'), findsOneWidget);
    expect(row('Hosted session 7'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Close the search'));
    await tester.pumpAndSettle();
    expect(row('Hosted session 5'), findsNothing);
    await tester.tap(row(project.name));
    await tester.pumpAndSettle();
    expect(row('Hosted session 7'), findsOneWidget);
    expect(row('Show more (2)'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    client.desktops.selectHost(null);
    unawaited(host.setDesktopEnabled(false));
    await tester.pumpAndSettle();
  });

  test('persists a directional pairing, reconnects the selected session and revokes access', () async {
    await setUpLinks();
    await pumpEventQueue();
    final offer = (await host.beginDesktopPairing())!;
    final pairing = await client.desktops.beginPairing(offer.uri);
    expect(pairing.code, host.desktopPending!.code);
    host.approveDesktopPairing();
    expect(host.desktopClients, isEmpty);
    await client.desktops.confirmPairing(pairing);
    await pumpEventQueue();
    expect(
      client.desktops.state!.sessions.single.id,
      WorkspaceBridge.idOf(thread),
    );
    expect(host.desktopClients, {client.id: 'Laptop'});
    expect(host.desktopOffer, isNull);
    expect(host.desktops.hosts, isEmpty);
    expect(client.desktopEnabled, isFalse);
    expect(hostPlatform.advertised, isEmpty);

    client.desktops.openSession(WorkspaceBridge.idOf(thread));
    await pumpEventQueue();
    final selected = client.desktops.session!;
    expect(selected.ready, isTrue);
    await host.setDesktopEnabled(false);
    await pumpEventQueue();
    expect(client.desktops.connected, isFalse);
    expect(selected.ready, isFalse);
    await host.setDesktopEnabled(true);
    client.desktops.reconnect();
    await pumpEventQueue();
    expect(client.desktops.session, same(selected));
    expect(selected.ready, isTrue);

    expect(
      await client.desktops.createSession(
        client.desktops.state!.projects.single,
      ),
      isTrue,
    );
    await pumpEventQueue();
    final draft = client.desktops.session!;
    expect(draft.id, isNot(selected.id));
    expect(draft.ready, isTrue);
    await host.setDesktopEnabled(false);
    await pumpEventQueue();
    expect(draft.ready, isFalse);
    await host.setDesktopEnabled(true);
    client.desktops.reconnect();
    await pumpEventQueue();
    expect(client.desktops.session, same(draft));
    expect(draft.ready, isTrue);
    expect(
      client.desktops.state!.sessions.map((s) => s.id),
      isNot(contains(draft.id)),
    );

    final reopened = LinkHost(
      workspace: clientWorkspace,
      platform: clientPlatform,
    );
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.desktops.hosts.single.id, host.id);

    host.forgetDesktopClient(client.id);
    await pumpEventQueue();
    expect(client.desktops.host, isNull);
    expect(client.desktops.hosts, isEmpty);
    expect(host.desktopClients, isEmpty);
  });

  test(
    'rejects phone invitations for desktop pairing and limits desktop requests',
    () async {
      await setUpLinks();
      await pumpEventQueue();
      final phoneOffer = (await host.beginPairing())!;
      await host.setDesktopEnabled(true);
      await expectLater(
        client.desktops.beginPairing(phoneOffer.uri),
        throwsA(
          isA<LinkRemoteException>().having(
            (error) => error.code,
            'code',
            LinkErrors.badToken,
          ),
        ),
      );
      expect(host.desktopPending, isNull);
      expect(host.offer, same(phoneOffer));

      final offer = (await host.beginDesktopPairing())!;
      final desktopIdentity = LinkIdentity.generate();
      final node = hostPlatform.phone(desktopIdentity);
      addTearDown(node.close);
      final desktop = await LinkPeer.connect(await node.connect(offer.address));
      addTearDown(desktop.close);
      await desktop.call(LinkMethods.hello, {
        'client': desktopLinkClient,
        'name': 'Desktop',
        'token': encodeKey(offer.token),
      });
      final blocked = throwsA(
        isA<LinkRemoteException>().having(
          (error) => error.code,
          'code',
          LinkErrors.unknown,
        ),
      );
      await expectLater(
        desktop.call(LinkMethods.state),
        throwsA(
          isA<LinkRemoteException>().having(
            (error) => error.code,
            'code',
            LinkErrors.unpaired,
          ),
        ),
      );
      host.approveDesktopPairing();
      await desktop.call(LinkMethods.confirm);

      await expectLater(desktop.call(LinkMethods.screenStatus), blocked);
      await expectLater(
        desktop.call(LinkMethods.files, {'project': '/project'}),
        blocked,
      );
      await expectLater(
        desktop.call(LinkMethods.answer, {
          'session': WorkspaceBridge.idOf(thread),
          'request': 'approval',
          'answer': {'t': 'approval', 'decision': 'allowAlways'},
        }),
        blocked,
      );
      await expectLater(
        desktop.call(LinkMethods.send, {
          'project': '/project',
          'text': 'Create a new chat',
        }),
        throwsA(isA<LinkRemoteException>()),
      );
      expect(workspace.threads, [thread]);
      expect(host.phones, isEmpty);

      final notFound = throwsA(
        isA<LinkRemoteException>().having(
          (error) => error.code,
          'code',
          LinkErrors.notFound,
        ),
      );
      await expectLater(
        desktop.call(LinkMethods.draft, {'project': '/unshared'}),
        notFound,
      );
      final unlisted = workspace.startAgent(workspace.projects.single);
      await expectLater(
        desktop.call(LinkMethods.open, {
          'session': WorkspaceBridge.idOf(unlisted),
        }),
        notFound,
      );
    },
  );
}

class _SharedPlatform extends FakeLinkPlatform {
  _SharedPlatform(this._network, this.name);

  final MemoryLinkNetwork _network;
  final String name;

  @override
  MemoryLinkNetwork get network => _network;

  @override
  Future<DeviceInfo> device() async =>
      DeviceInfo(name: name, kind: 'mac', system: 'macOS');
}

class _ApprovalKernel implements AgentKernel {
  _ApprovalKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final sent = <KernelTurn>[];
  final decisions = <ApprovalDecision>[];
  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  String? get sessionId => null;

  @override
  void send(KernelTurn turn) {
    sent.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
    _events.add(
      ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)),
    );
    if (sent.length == 1) {
      _events.add(
        ItemUpserted(
          ++_seq,
          'history',
          const AssistantTextItem('Already worked here.'),
        ),
      );
      _events.add(TurnEnded(++_seq, turn.id));
      return;
    }
    _events.add(
      InteractionRequested(
        ++_seq,
        const ApprovalRequest(
          id: 'approval',
          title: 'Run the link tests?',
          toolName: 'Shell',
          preview: CommandPreview('flutter test test/link/'),
        ),
      ),
    );
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    if (answer is ApprovalAnswer) decisions.add(answer.decision);
    _events.add(InteractionResolved(++_seq, requestId));
    _events.add(TurnEnded(++_seq, sent.last.id));
  }

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() => unawaited(_events.close());

  @override
  Future<void> get stopped => Future.value();
}
