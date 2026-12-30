import 'dart:async';

import 'package:baocode/chat/chat_width.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/customize/agent_plugins_pane.dart'
    show PluginDetailFrame;
import 'package:baocode/customize/plugins_view.dart' show CompactSearchField;
import 'package:baocode/settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors;
import 'package:baocode/workspace/workspace_page_header.dart'
    show WorkspaceSearchHeader;
import 'package:baocode/forge/forge_accounts.dart';
import 'package:baocode/icons/brand_logos.dart' show BaoCodeLogo;
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/stash/stash_ai.dart';
import 'package:baocode/stash/stash_controller.dart';
import 'package:baocode/stash/stash_disk.dart';
import 'package:baocode/stash/stash_host.dart';
import 'package:baocode/stash/stash_note.dart';
import 'package:baocode/stash/stash_note_editor.dart';
import 'package:baocode/stash/stash_store.dart';
import 'package:baocode/sidebar/sidebar.dart' show SidebarIconButton;
import 'package:baocode/stash/stash_thread_view.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/stash/stash_view.dart';
import 'package:baocode/chat/chat_session.dart' show ComposerMessage;
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../forge/forge_test.dart' show FakeForgeHttp;
import '../workspace/project_workspace_test.dart' show FakeWorkspaceDirectories;

void main() {
  late StashStore store;
  late StashController controller;
  late ModelProviders models;
  final previous = ModelProviders.current;

  setUp(() {
    store = StashStore(MemoryStashDisk());
    controller = StashController(
      store: store,
      workspace: Workspace.mock(),
      host: StashHost(channel: const MethodChannel('test/stash-view')),
    );
    models = ModelProviders.current = ModelProviders.memory();
  });

  tearDown(() {
    ModelProviders.current = previous;
    controller.dispose();
  });

  group('said clearly in the background', () {
    test('its text replaced in its file once the answer comes, a collected '
        'one a requirement', () async {
      final note = await store.create(body: 'btn hidden\n\n## 需求\n\nold');
      final answer = Completer<String>();
      String? asked;
      controller.clarifier = (controller, id, text, {cancellation}) {
        asked = text;
        return answer.future;
      };
      final clarifying = controller.clarify(note.id);
      expect(controller.clarifying(note.id), isTrue);
      expect(asked, 'btn hidden');
      answer.complete('The button is hidden.');
      await clarifying;
      expect(controller.clarifying(note.id), isFalse);
      expect(controller.clarifyFailure(note.id), isNull);
      final now = store.byId(note.id)!;
      expect(now.body, startsWith('The button is hidden.'));
      expect(now.body, contains('## 需求\n\nold'));
      expect(now.status, StashStatus.requirement);
    });

    test('a failure is kept with its message, until dismissed', () async {
      final note = await store.create(body: 'btn hidden');
      controller.clarifier = (controller, id, text, {cancellation}) async =>
          throw const StashAiException('Not signed in');
      await controller.clarify(note.id);
      expect(controller.clarifyFailure(note.id), (
        changed: false,
        message: 'Not signed in',
      ));
      expect(store.byId(note.id)!.body, 'btn hidden');
      controller.dismissClarifyFailure(note.id);
      expect(controller.clarifyFailure(note.id), isNull);
    });

    test('a text changed meanwhile is not replaced', () async {
      final note = await store.create(body: 'btn hidden');
      controller.clarifier = (controller, id, text, {cancellation}) async {
        await store.update(id, (note) => note.body = 'btn hidden, and more');
        return 'The button is hidden.';
      };
      await controller.clarify(note.id);
      expect(controller.clarifyFailure(note.id)?.changed, isTrue);
      expect(store.byId(note.id)!.body, 'btn hidden, and more');
    });

    test(
      'cancelling stops the request without replacing text or failing',
      () async {
        final note = await store.create(body: 'btn hidden');
        final answer = Completer<String>();
        StashClarifyCancellation? signal;
        controller.clarifier = (controller, id, text, {cancellation}) {
          signal = cancellation;
          return answer.future;
        };
        final pending = controller.clarify(note.id);
        expect(controller.clarifying(note.id), isTrue);
        controller.cancelClarify(note.id);
        expect(signal?.cancelled, isTrue);
        expect(controller.clarifying(note.id), isFalse);
        expect(controller.clarifyFailure(note.id), isNull);
        answer.complete('The button is hidden.');
        await pending;
        expect(store.byId(note.id)!.body, 'btn hidden');
        expect(store.byId(note.id)!.status, StashStatus.collected);
        expect(controller.clarifyFailure(note.id), isNull);
      },
    );

    test('an old answer cannot overwrite an immediate retry', () async {
      final note = await store.create(body: 'btn hidden');
      final old = Completer<String>();
      final latest = Completer<String>();
      var asks = 0;
      controller.clarifier = (controller, id, text, {cancellation}) =>
          ++asks == 1 ? old.future : latest.future;
      final first = controller.clarify(note.id);
      controller.cancelClarify(note.id);
      final second = controller.clarify(note.id);
      expect(asks, 2);
      old.complete('Old reply');
      await first;
      expect(controller.clarifying(note.id), isTrue);
      expect(controller.clarifyFailure(note.id), isNull);
      expect(store.byId(note.id)!.body, 'btn hidden');
      latest.complete('Latest reply');
      await second;
      expect(store.byId(note.id)!.body, 'Latest reply');
      expect(store.byId(note.id)!.status, StashStatus.requirement);
    });

    test('an old error cannot mark a retry as failed', () async {
      final note = await store.create(body: 'btn hidden');
      final old = Completer<String>();
      final latest = Completer<String>();
      var asks = 0;
      controller.clarifier = (controller, id, text, {cancellation}) =>
          ++asks == 1 ? old.future : latest.future;
      final first = controller.clarify(note.id);
      controller.cancelClarify(note.id);
      final second = controller.clarify(note.id);
      old.completeError(const StashAiException('Old error'));
      await first;
      expect(controller.clarifying(note.id), isTrue);
      expect(controller.clarifyFailure(note.id), isNull);
      latest.complete('Latest reply');
      await second;
      expect(controller.clarifyFailure(note.id), isNull);
      expect(store.byId(note.id)!.body, 'Latest reply');
    });
  });

  Future<void> pumpView(
    WidgetTester tester, {
    int? open,
    ValueChanged<AgentThread>? onOpenAgent,
  }) async {
    tester.view.physicalSize = const Size(1400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Material(
          child: StashView(
            controller: controller,
            onClose: () {},
            onOpenAgent: onOpenAgent ?? (_) {},
            initial: open,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }

  testWidgets('"Clarify" asks for a model first, then goes on in the '
      'background: the card says so, the editor gets the answer, Undo takes '
      'it back; there is no Split', (tester) async {
    final note = await tester.runAsync(() => store.create(body: 'btn hidden'));
    final answer = Completer<String>();
    controller.clarifier = (controller, id, text, {cancellation}) =>
        answer.future;
    await pumpView(tester, open: note!.id);
    expect(find.text('Split'), findsNothing);

    await tester.tap(find.text('Clarify'));
    await tester.pumpAndSettle();
    // None picked yet: the menu that picks one, saying so.
    expect(find.text(englishLocalizations.aiModelFirst), findsOneWidget);
    expect(controller.clarifying(note.id), isFalse);
    await tester.tap(find.text(englishLocalizations.aiModelAuxiliary));
    // Spinning while it goes on: never settled.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(models.actionsModel, ModelProviders.followAuxiliary);
    expect(controller.clarifying(note.id), isTrue);
    expect(find.text(englishLocalizations.stashCancelClarify), findsOneWidget);

    answer.complete('The button is hidden.');
    await tester.pumpAndSettle();
    expect(controller.clarifying(note.id), isFalse);
    final editor = StashNoteEditorState.showing(note.id)!;
    expect(editor.markdown, startsWith('The button is hidden.'));
    editor.editor!.widget.controller.undo();
    expect(editor.markdown, startsWith('btn hidden'));

    // Picked: the next one asks no more, and the arrow beside it changes
    // the model.
    controller.clarifier = (controller, id, text, {cancellation}) async =>
        throw const StashAiException('Not signed in');
    await tester.tap(find.text('Clarify'));
    await tester.pumpAndSettle();
    expect(find.text(englishLocalizations.aiModelFirst), findsNothing);
    expect(
      find.text(englishLocalizations.stashExpandFailed('Not signed in')),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(controller.clarifyFailure(note.id), isNotNull);
    await tester.tap(find.text('Dismiss').last);
    await tester.pumpAndSettle();
    expect(
      find.text(englishLocalizations.stashExpandFailed('Not signed in')),
      findsNothing,
    );
    await unmount(tester);
  });

  testWidgets('the detail can stop a clarification in progress', (
    tester,
  ) async {
    final note = await tester.runAsync(() => store.create(body: 'btn hidden'));
    await models.setActionsModel(ModelProviders.followAuxiliary);
    final answer = Completer<String>();
    controller.clarifier = (controller, id, text, {cancellation}) =>
        answer.future;
    await pumpView(tester, open: note!.id);
    await tester.tap(find.text(englishLocalizations.stashExpand));
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.clarifying(note.id), isTrue);
    expect(find.text(englishLocalizations.stashCancelClarify), findsOneWidget);

    await tester.tap(find.text(englishLocalizations.stashCancelClarify));
    await tester.pumpAndSettle();
    expect(controller.clarifying(note.id), isFalse);
    expect(find.text(englishLocalizations.stashExpand), findsOneWidget);
    answer.complete('Old reply');
    await tester.pumpAndSettle();
    expect(StashNoteEditorState.showing(note.id)!.markdown, 'btn hidden');
    expect(controller.clarifyFailure(note.id), isNull);
    await unmount(tester);
  });

  testWidgets('New writes a stash here, its text with the keyboard; a '
      'draft left blank gone on with (#147)', (tester) async {
    final newButton = find.text(englishLocalizations.stashNewButton);
    Future<void> tapNew() async {
      await tester.tap(newButton);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    await pumpView(tester);
    await tapNew();
    final draft = store.notes.single;
    expect(draft.isDraft, isTrue);
    expect(tester.widget<StashDetail>(find.byType(StashDetail)).id, draft.id);
    // Typed in at once: the keyboard in its text.
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(
      find.descendant(
        of: find.byType(StashNoteEditor),
        matching: find.byElementPredicate((element) => element == focused),
      ),
      findsOneWidget,
    );
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await unmount(tester);

    // Left blank, the next New goes on with it, made no other.
    final blank = (await tester.runAsync(() => store.create()))!;
    await pumpView(tester);
    await tapNew();
    expect(store.notes, hasLength(2));
    expect(tester.widget<StashDetail>(find.byType(StashDetail)).id, blank.id);
    await unmount(tester);

    // Of the project the page shows alone, still a draft.
    final id = (await tester.runAsync(
      () => controller.draft(project: '/p/app'),
    ))!;
    expect(id, blank.id);
    expect(store.byId(id)!.project, '/p/app');
    expect(store.byId(id)!.isDraft, isTrue);
  });

  testWidgets('Stash centers grouped SettingsCard rows without a split sash '
      'and returns from detail on Back or Esc', (tester) async {
    final note = await tester.runAsync(() => store.create(body: 'something'));
    final prevWidth = ChatWidth.current.value;
    ChatWidth.current.value = ChatWidth.fallback;
    addTearDown(() => ChatWidth.current.value = prevWidth);
    await pumpView(tester);
    tester.view.physicalSize = const Size(2000, 800);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('stash-sash')), findsNothing);
    expect(find.byType(WorkspaceSearchHeader), findsNothing);
    expect(find.byType(StashDetail), findsNothing);
    final cardRect = tester.getRect(find.byType(SettingsCard).first);
    expect(cardRect.width, ChatWidth.fallback);
    expect(cardRect.left, (2000 - ChatWidth.fallback) / 2);

    ChatWidth.current.value = double.infinity;
    await tester.pump();
    final fullRect = tester.getRect(find.byType(SettingsCard).first);
    expect(fullRect.left, 24);
    expect(fullRect.width, 2000 - 48);
    ChatWidth.current.value = ChatWidth.fallback;
    await tester.pump();

    await tester.tap(find.text('something'));
    await tester.pumpAndSettle();
    expect(find.byType(StashDetail), findsOneWidget);
    expect(find.byType(PluginDetailFrame), findsOneWidget);
    expect(tester.widget<StashDetail>(find.byType(StashDetail)).id, note!.id);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(StashDetail), findsNothing);
    expect(find.text('something'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('cards by their number, the newest first; those done hidden '
      'at first; statuses and projects picked several at once', (tester) async {
    final ids = (await tester.runAsync(() async {
      final ids = <int>[];
      for (final (title, project) in [
        ('Alpha', null),
        ('Beta', '~/code/baocode'),
        ('Gamma', '~/code/cursor-docs'),
      ]) {
        final note = await store.create(body: '$title\n\nmore');
        // Not collected: none to be merged, which would ask the AI.
        await store.update(note.id, (note) {
          note.status = title == 'Alpha'
              ? StashStatus.done
              : StashStatus.requirement;
          note.project = project;
        });
        ids.add(note.id);
      }
      // Beta written last: still after Gamma, by its number.
      await store.update(ids[1], (note) => note.body = 'Beta\n\nagain');
      return ids;
    }))!;
    await pumpView(tester);
    Finder card(String title) => find.descendant(
      of: find.byWidgetPredicate((widget) => widget is Draggable),
      matching: find.text(title),
    );
    expect(card('Alpha'), findsNothing);
    final gamma = tester.getTopLeft(card('Gamma'));
    final beta = tester.getTopLeft(card('Beta'));
    expect(
      gamma.dy < beta.dy || (gamma.dy == beta.dy && gamma.dx < beta.dx),
      isTrue,
    );

    // Done checked via the status dropdown, the menu left open.
    await tester.tap(find.text('Any status'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Done').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(card('Alpha'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Any status'), findsOneWidget);

    await tester.tap(find.text('Any project'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('baocode').last);
    await tester.pump();
    await tester.tap(find.text('cursor-docs').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('2 projects'), findsOneWidget);
    expect(card('Alpha'), findsNothing);
    expect(card('Beta'), findsOneWidget);

    // Kept for the next time the page shows.
    await unmount(tester);
    await pumpView(tester);
    expect(find.text('2 projects'), findsOneWidget);
    expect(find.text('Any status'), findsOneWidget);
    expect(card('Alpha'), findsNothing);
    expect(card('Beta'), findsOneWidget);

    // Shown from elsewhere: opens detail and widens filters, keeping saved ones.
    tester.state<StashViewState>(find.byType(StashView)).show(ids[0]);
    await tester.pumpAndSettle();
    expect(tester.widget<StashDetail>(find.byType(StashDetail)).id, ids[0]);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(card('Alpha'), findsOneWidget);
    expect(find.text('Any project'), findsOneWidget);
    expect(controller.filters?['projects'], hasLength(2));
    await unmount(tester);
  });

  testWidgets('⌘-click selects rows for the floating batch bar and filtering '
      'prunes hidden selections', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final ids = await tester.runAsync(
      () async => [
        for (final title in ['First', 'Second', 'Third'])
          (await store.create(body: '$title\n\nmore')).id,
      ],
    );
    await tester.runAsync(() async {
      for (final id in ids!) {
        await store.update(id, (note) => note.status = StashStatus.requirement);
      }
    });
    await pumpView(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.text('First'));
    await tester.pump();
    await tester.tap(find.text('Second'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(find.text(englishLocalizations.stashPicked(2)), findsOneWidget);
    expect(find.text(englishLocalizations.stashMerge), findsOneWidget);

    // Filtering out selected rows clears them so batch actions stay safe.
    await tester.enterText(find.byType(TextField).first, 'Third');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(englishLocalizations.stashPicked(2)), findsNothing);
    expect(find.text(englishLocalizations.stashMerge), findsNothing);
    await unmount(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the row shows the conversation it was last worked on in, '
      'what its agent said on hover; the detail lists them all, a click away', (
    tester,
  ) async {
    // Its agents' kernels started in the test's time.
    controller.dispose();
    controller = StashController(
      store: store,
      workspace: Workspace.mock(),
      host: StashHost(channel: const MethodChannel('test/stash-view')),
    );
    final thread = controller.workspace.threads.first;
    thread.session.send(const ComposerMessage(text: 'Retry the uploads'));
    for (var i = 0; i < 50 && thread.id == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final session = thread.id!;
    thread.session.stop();
    await tester.pump(const Duration(seconds: 1));
    final note = (await tester.runAsync(
      () => store.create(body: 'Uploads fail\nThey should retry on 503'),
    ))!;
    await tester.runAsync(
      () => store.update(note.id, (note) {
        note.status = StashStatus.implementing;
        note.threads.addAll([
          const StashThreadLink(
            session: 'gone',
            project: '/elsewhere/app',
            title: 'An old one',
            said: 'Looked into it.',
          ),
          StashThreadLink(
            session: session,
            project: thread.project.path,
            said: 'Uploads retry three times now.',
            at: DateTime(2026, 10, 15, 9),
          ),
        ]);
      }, touch: false),
    );
    AgentThread? opened;
    await pumpView(tester, onOpenAgent: (thread) => opened = thread);

    expect(find.byIcon(Codicons.comment), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    // What its agent said, on hover.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is IdeHover &&
            '${widget.message}'.contains('Uploads retry three times now.'),
      ),
      findsOneWidget,
    );
    expect(find.text('Uploads fail'), findsOneWidget);
    expect(find.byKey(const ValueKey('stash-sash')), findsNothing);
    // Tapping the row opens the stash detail, not the conversation directly.
    await tester.tap(find.text('Uploads fail'));
    expect(opened, isNull);
    await tester.pumpAndSettle();
    final list = find.byType(StashThreadList);
    Finder inList(String text) =>
        find.descendant(of: list, matching: find.text(text));
    expect(inList('Conversations'), findsOneWidget);
    expect(inList('An old one'), findsOneWidget);
    expect(inList('Looked into it.'), findsOneWidget);
    // Not listed any more: nothing to open.
    await tester.tap(inList('An old one'));
    expect(opened, isNull);
    await tester.tap(inList('Uploads retry three times now.'));
    expect(opened, thread);
    await unmount(tester);
  });

  test('a workspace\'s stashes are its folders\' too', () async {
    final workspace = Workspace(
      projects: const [Project('api', '/code/api')],
      workspaceDirectories: FakeWorkspaceDirectories(),
    );
    final made = workspace.createWorkspace('web', ['/code/site', '/code/api'])!;
    final about = StashController(
      store: store,
      workspace: workspace,
      host: StashHost(channel: const MethodChannel('test/stash-about')),
    );
    addTearDown(about.dispose);
    final api = await store.create(body: 'a', project: '/code/api');
    final elsewhere = await store.create(body: 'b', project: '/code/other');
    expect(about.isAbout(api, made.path), isTrue);
    expect(about.isAbout(api, '/code/api'), isTrue);
    expect(about.isAbout(elsewhere, made.path), isFalse);
  });

  testWidgets('a row hovered offers what is done with it: done, and back', (
    tester,
  ) async {
    final note = (await tester.runAsync(
      () => store.create(body: 'Retry uploads'),
    ))!;
    await pumpView(tester);
    final row = find.text('Retry uploads').first;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(row));
    await tester.pump();
    final rowContainer = tester.widget<AnimatedContainer>(
      find.ancestor(of: row, matching: find.byType(AnimatedContainer)).first,
    );
    expect(
      (rowContainer.decoration! as BoxDecoration).color,
      SettingsColors.hover,
    );
    Finder action(String tooltip) => find.byWidgetPredicate(
      (widget) => widget is IdeHover && widget.message == tooltip,
    );
    expect(action('Implement in BaoCode'), findsOneWidget);
    expect(action('More'), findsWidgets);
    await tester.tap(action('Mark Done'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(store.byId(note.id)!.status, StashStatus.done);
    await unmount(tester);
  });

  testWidgets('what is new about a stash\'s issue is told on its row and '
      'over the list till it is shown', (tester) async {
    controller.dispose();
    controller = StashController(
      store: store,
      workspace: Workspace.mock(),
      host: StashHost(channel: const MethodChannel('test/stash-view')),
      accounts: ForgeAccounts(
        http: FakeForgeHttp(),
        secrets: MemorySecretStore(),
      ),
    );
    final ids = (await tester.runAsync(() async {
      final quiet = await store.create(body: 'Quiet one');
      await store.update(quiet.id, (note) {
        note.issue = 'https://github.com/o/r/issues/4';
        note.issues.add(
          const StashIssueLink(
            url: 'https://github.com/o/r/issues/4',
            state: 'open',
          ),
        );
      });
      final told = await store.create(body: 'Told one');
      await store.update(told.id, (note) {
        // Not two collected: no merge asked of the model.
        note.status = StashStatus.requirement;
        note.issues.add(
          const StashIssueLink(
            url: 'https://github.com/o/r/issues/3',
            state: 'open',
            comments: 2,
          ),
        );
        note.issue = 'https://github.com/o/r/issues/3';
        note.tell(StashNews.commented);
      });
      return [quiet.id, told.id];
    }))!;
    await pumpView(tester);
    expect(find.text('1 update'), findsOneWidget);
    expect(controller.store.byId(ids.first)!.news, isNull);
    expect(find.text('#3'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is IdeHover && '${widget.message}'.contains('2 comments'),
      ),
      findsOneWidget,
    );

    // Only those with news, then all again.
    await tester.tap(find.text('1 update'));
    await tester.pump();
    expect(find.text('Quiet one'), findsNothing);
    await tester.tap(find.text('1 update'));
    await tester.pump();
    expect(find.text('Quiet one'), findsOneWidget);

    await tester.tap(find.text('Told one').first);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(store.byId(ids.last)!.news, isNull);
    expect(store.byId(ids.first)!.news, isNull);
    // Still said in the stash while it shows.
    expect(find.text('New comments'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('1 update'), findsNothing);
    await unmount(tester);
  });

  testWidgets('news of a stash the filters hide shows when its count is '
      'tapped, and is seen there', (tester) async {
    controller.dispose();
    controller = StashController(
      store: store,
      workspace: Workspace.mock(),
      host: StashHost(channel: const MethodChannel('test/stash-view')),
      accounts: ForgeAccounts(
        http: FakeForgeHttp(),
        secrets: MemorySecretStore(),
      ),
    );
    final id = (await tester.runAsync(() async {
      await store.create(body: 'Open one');
      // Its issue closed: done, and not among those not done, which the
      // list shows at first.
      final closed = await store.create(body: 'Closed one');
      await store.update(closed.id, (note) {
        note.status = StashStatus.done;
        note.issues.add(
          const StashIssueLink(
            url: 'https://github.com/o/r/issues/5',
            state: 'closed',
          ),
        );
        note.issue = 'https://github.com/o/r/issues/5';
        note.tell(StashNews.closed);
      });
      return closed.id;
    }))!;
    await pumpView(tester);
    expect(find.text('1 update'), findsOneWidget);
    expect(find.text('Closed one'), findsNothing);

    await tester.tap(find.text('1 update'));
    await tester.pumpAndSettle();
    expect(find.text('Open one'), findsNothing);
    await tester.tap(find.text('Closed one').first);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(store.byId(id)!.news, isNull);
    expect(find.text('1 update'), findsNothing);
    await unmount(tester);
  });

  testWidgets('a stash\'s file shows as the Stash page shows it', (
    tester,
  ) async {
    final note = await tester.runAsync(
      () => store.create(body: 'see the sidebar'),
    );
    final view = stashFileView(controller);
    final path = '${store.root}/${note!.id}.md';
    expect(view.matches(path), isTrue);
    expect(view.matches('${store.root}/99.md'), isFalse);
    expect(view.matches('${store.root}/${note.id}/a.png'), isFalse);
    expect(view.matches('/elsewhere/${note.id}.md'), isFalse);

    tester.view.physicalSize = const Size(700, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Material(
          child: Builder(builder: (context) => view.build(context, path)),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(StashDetail), findsOneWidget);
    expect(find.text('Clarify'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(StashDetail),
        matching: find.byType(BaoCodeLogo),
      ),
      findsNothing,
    );
    // In a tab: closed with it, no button of its own.
    expect(find.byIcon(Codicons.close), findsNothing);
    expect(StashNoteEditorState.showing(note.id)?.markdown, 'see the sidebar');
    await unmount(tester);
  });

  testWidgets('with the sidebar hidden on macOS, the toggle is clear of the '
      'traffic lights, before the title', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Material(
          child: StashView(
            controller: controller,
            onClose: () {},
            onOpenAgent: (_) {},
            leading: const SidebarIconButton(
              icon: Codicons.layoutSidebarLeftOff,
              tooltip: 'Show sidebar',
              onTap: _noop,
            ),
            titleBarInset: AppMetrics.trafficLightsWidth + 8,
          ),
        ),
      ),
    );
    await tester.pump();
    final toggle = tester.getRect(find.byIcon(Codicons.layoutSidebarLeftOff));
    final title = tester.getRect(
      find.text(englishLocalizations.stashTitle).first,
    );
    expect(toggle.left, greaterThanOrEqualTo(AppMetrics.trafficLightsWidth));
    expect(toggle.right, lessThanOrEqualTo(title.left));
    await unmount(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'stash utility actions live in the overflow menu beside the new button',
    (tester) async {
      var openedHotkey = false;
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Material(
            child: StashView(
              controller: controller,
              onClose: () {},
              onOpenAgent: (_) {},
              onHotkeySettings: () => openedHotkey = true,
            ),
          ),
        ),
      );
      await tester.pump();

      final add = find.byIcon(Codicons.add);
      final more = find.byWidgetPredicate(
        (w) =>
            w is SidebarIconButton &&
            w.icon == Codicons.ellipsis &&
            w.tooltip == englishLocalizations.stashMore,
      );
      expect(add, findsOneWidget);
      expect(more, findsOneWidget);
      expect(find.byIcon(Codicons.folderOpened), findsNothing);
      expect(
        (tester.getCenter(add).dy - tester.getCenter(more).dy).abs(),
        lessThan(2),
      );

      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(
        find.text(englishLocalizations.revealInFileManager),
        findsOneWidget,
      );
      expect(find.text(englishLocalizations.stashHotkeyGlobal), findsOneWidget);

      await tester.tap(find.text(englishLocalizations.stashHotkeyGlobal));
      await tester.pumpAndSettle();
      expect(openedHotkey, isTrue);

      await unmount(tester);
    },
  );

  testWidgets(
    'stash search ignores active IME composing and debounces before filtering',
    (tester) async {
      await tester.runAsync(() async {
        await store.create(body: 'Alpha note');
        final beta = await store.create(body: 'Beta note');
        // Avoid two collected notes triggering background merge suggestion.
        await store.update(beta.id, (n) => n.status = StashStatus.requirement);
      });
      await pumpView(tester);
      expect(find.text('Alpha note'), findsOneWidget);
      final inList = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('Beta note'),
      );
      expect(inList, findsOneWidget);

      final field = tester.widget<TextField>(find.byType(TextField).first);
      final query = field.controller!;

      // Active IME composing (e.g. half-typed pinyin) does not filter or show
      // the AI search button.
      query.value = const TextEditingValue(
        text: 'a',
        selection: TextSelection.collapsed(offset: 1),
        composing: TextRange(start: 0, end: 1),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(inList, findsOneWidget);
      expect(find.text(englishLocalizations.stashAiSearch), findsNothing);

      // Committed text waits for the debounce delay before filtering.
      query.value = const TextEditingValue(
        text: 'Alpha',
        selection: TextSelection.collapsed(offset: 5),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(inList, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(inList, findsNothing);
      expect(find.text(englishLocalizations.stashAiSearch), findsOneWidget);

      // Clearing restores the list immediately without waiting for debounce.
      query.clear();
      await tester.pump();
      expect(inList, findsOneWidget);

      await unmount(tester);
    },
  );

  testWidgets(
    'stash search field keeps constant size across focus and input changes',
    (tester) async {
      final prevWidth = ChatWidth.current.value;
      ChatWidth.current.value = ChatWidth.fallback;
      addTearDown(() => ChatWidth.current.value = prevWidth);
      await pumpView(tester);
      final boxFinder = find.byType(CompactSearchField);
      final searchFinder = find.byType(TextField).first;
      final editableFinder = find.byType(EditableText).first;
      final iconFinder = find.descendant(
        of: boxFinder,
        matching: find.byIcon(Codicons.search),
      );
      final field = tester.widget<TextField>(searchFinder);

      final idleRect = tester.getRect(boxFinder);
      final idleEditable = tester.getRect(editableFinder);
      final idleIcon = tester.getRect(iconFinder);
      expect(idleRect.size, const Size(280, 32));

      // Focus without text: outer rect, icon, and text baseline stay fixed.
      await tester.tap(boxFinder);
      await tester.pump(const Duration(milliseconds: 250));
      expect(field.focusNode!.hasFocus, isTrue);
      expect(tester.getRect(boxFinder), idleRect);
      expect(tester.getRect(iconFinder), idleIcon);
      expect(tester.getRect(editableFinder).left, idleEditable.left);
      expect(tester.getRect(editableFinder).top, idleEditable.top);
      expect(tester.getRect(editableFinder).height, idleEditable.height);

      // Typing shows the inline AI search pill without resizing the field.
      await tester.enterText(searchFinder, 'hello');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(englishLocalizations.stashAiSearch), findsOneWidget);
      expect(tester.getRect(boxFinder), idleRect);
      expect(tester.getRect(iconFinder), idleIcon);
      expect(tester.getRect(editableFinder).top, idleEditable.top);

      // Blurring while filled and clearing both keep the same size.
      field.focusNode!.unfocus();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(boxFinder), idleRect);
      expect(tester.getRect(iconFinder), idleIcon);

      field.controller!.clear();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(boxFinder), idleRect);
      expect(tester.getRect(iconFinder), idleIcon);

      // Stays on a single header row at default desktop ChatWidth.
      final titleCenterY = tester
          .getCenter(find.text(englishLocalizations.stashTitle).last)
          .dy;
      expect(
        (tester.getCenter(boxFinder).dy - titleCenterY).abs(),
        lessThan(12),
      );

      await unmount(tester);
    },
  );

  testWidgets(
    'floating batch bar and drag feedback use OpticalDialogSurface only under optical themes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      final ids = await tester.runAsync(
        () async => [
          for (final title in ['First', 'Second'])
            (await store.create(body: '$title\n\nmore')).id,
        ],
      );
      await tester.runAsync(() async {
        for (final id in ids!) {
          await store.update(
            id,
            (note) => note.status = StashStatus.requirement,
          );
        }
      });

      await pumpView(tester);

      // Drag feedback uses OpticalDialogSurface with elev2Shadows and zero blur.
      final dragStart = tester.getCenter(find.text('First').first);
      final drag = await tester.startGesture(dragStart);
      await drag.moveBy(const Offset(40, 40));
      await tester.pump();
      final dragLabelFinder = find.text('#${ids!.first} First');
      expect(dragLabelFinder, findsOneWidget);
      final dragSurfaceFinder = find.ancestor(
        of: dragLabelFinder,
        matching: find.byType(OpticalDialogSurface),
      );
      expect(dragSurfaceFinder, findsOneWidget);
      final dragSurface = tester.widget<OpticalDialogSurface>(
        dragSurfaceFinder,
      );
      expect(
        dragSurface.shadows,
        ThemeSurfaceStyle.obsidianIndigo.elev2Shadows,
      );
      expect(dragSurface.enableHoverRim, isFalse);
      expect(find.byType(BackdropFilter), findsNothing);
      await drag.up();
      await tester.pump();

      // Floating batch bar uses OpticalDialogSurface with elev2Shadows.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.tap(find.text('First'));
      await tester.pump();
      await tester.tap(find.text('Second'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      final batchSurfaceFinder = find.ancestor(
        of: find.text(englishLocalizations.stashPicked(2)),
        matching: find.byType(OpticalDialogSurface),
      );
      expect(batchSurfaceFinder, findsOneWidget);
      final batchSurface = tester.widget<OpticalDialogSurface>(
        batchSurfaceFinder,
      );
      expect(
        batchSurface.shadows,
        ThemeSurfaceStyle.obsidianIndigo.elev2Shadows,
      );
      expect(find.byType(BackdropFilter), findsNothing);

      // Switching back to Bao Dark short-circuits both to non-optical fallbacks.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pump();
      expect(
        find.ancestor(
          of: find.text(englishLocalizations.stashPicked(2)),
          matching: find.byType(OpticalDialogSurface),
        ),
        findsNothing,
      );
      final fallbackDrag = await tester.startGesture(dragStart);
      await fallbackDrag.moveBy(const Offset(40, 40));
      await tester.pump();
      expect(dragLabelFinder, findsOneWidget);
      expect(
        find.ancestor(
          of: dragLabelFinder,
          matching: find.byType(OpticalDialogSurface),
        ),
        findsNothing,
      );
      await fallbackDrag.up();
      await tester.pump();

      await unmount(tester);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'StashView browse header and StashDetail draw no header bottom border over ScrollEdgeFade',
    (tester) async {
      tester.view.physicalSize = const Size(960, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      bool hasBottomBorder(Finder headerContent) {
        final boxes = tester.widgetList<DecoratedBox>(
          find.ancestor(of: headerContent, matching: find.byType(DecoratedBox)),
        );
        for (final box in boxes) {
          final dec = box.decoration;
          if (dec is BoxDecoration && dec.border is Border) {
            if ((dec.border! as Border).bottom != BorderSide.none) return true;
          }
        }
        return false;
      }

      late StashNote topNote;
      await tester.runAsync(() async {
        for (var i = 0; i < 15; i++) {
          await store.create(body: 'Note $i');
        }
        topNote = await store.create(
          body:
              'Top Note\n\n${List.filled(40, 'Line of stash body').join('\n')}',
        );
      });

      await pumpView(tester);
      tester.view.physicalSize = const Size(960, 420);
      await tester.pumpAndSettle();
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(
        hasBottomBorder(find.text(englishLocalizations.stashTitle)),
        isFalse,
      );

      // Open StashDetail via PluginDetailFrame (onClose != null).
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 240));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Top Note'));
      await tester.pumpAndSettle();
      expect(find.byType(StashDetail), findsOneWidget);
      expect(find.byType(PluginDetailFrame), findsOneWidget);
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      expect(hasBottomBorder(find.bySemanticsLabel('Back')), isFalse);
      final headerDividerBars = tester.widgetList<Container>(
        find.descendant(
          of: find.byType(StashDetail),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.constraints?.minHeight == 1 &&
                w.constraints?.maxHeight == 1 &&
                w.color == SettingsColors.divider,
          ),
        ),
      );
      expect(headerDividerBars, isEmpty);

      await unmount(tester);

      // Also verify standalone StashDetail (onClose == null) draws no header
      // bottom border when scrolled.
      final detailScroll = ScrollController();
      addTearDown(detailScroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: StashDetail(
              controller: controller,
              id: topNote.id,
              scrollController: detailScroll,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (detailScroll.hasClients &&
          detailScroll.position.maxScrollExtent > 0) {
        detailScroll.jumpTo(80);
        await tester.pumpAndSettle();
      }
      expect(
        hasBottomBorder(find.text(englishLocalizations.stashImplementShort)),
        isFalse,
      );
      await unmount(tester);
    },
  );
}

void _noop() {}
