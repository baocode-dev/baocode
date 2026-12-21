import 'dart:async';

import 'package:baocode/ide/git/repository_scan.dart';
import 'package:baocode/ide/ide_menu.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../workbench/fake_files.dart';
import 'fake_git.dart';

void main() {
  late FakeGit root;
  late List<String> discovered;
  late int scans;
  Future<void>? gate;
  Object? failure;

  setUp(() {
    root = FakeGit(testRoot);
    discovered = [];
    scans = 0;
    gate = null;
    failure = null;
  });

  Future<IdeWorkspace> show(WidgetTester tester) async {
    final workspace = await pumpWorkbench(
      tester,
      const {'a.txt': 'a'},
      git: root.repository(),
      repositoryDetection: IdeRepositoryDetection(
        find: (_) async {
          scans++;
          await gate;
          if (failure case final error?) throw error;
          return discovered.toList();
        },
        open: (path) => FakeGit(path).repository(),
      ),
    );
    await tester.pumpAndSettle();
    await chord(tester, LogicalKeyboardKey.keyG, control: true, shift: true);
    await tester.pumpAndSettle();
    return workspace;
  }

  Future<void> more(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More Actions...').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('refresh reads the current repository; rescan updates the list '
      'without replacing the selected repository', (tester) async {
    final workspace = await show(tester);
    final selected = workspace.git;
    final initialScans = scans;
    discovered = [inRoot('new-repo')];
    final statusReads = root.callsTo('status').length;
    await more(tester);
    expect(find.text('Refresh Current Repository Status'), findsOneWidget);
    expect(find.text('Rescan Project Repositories'), findsOneWidget);
    await tester.tap(find.text('Refresh Current Repository Status'));
    await tester.pumpAndSettle();
    expect(root.callsTo('status').length, greaterThan(statusReads));
    expect(scans, initialScans);
    expect(workspace.repositories, isEmpty);

    await more(tester);
    await tester.tap(find.text('Rescan Project Repositories'));
    await tester.pumpAndSettle();
    expect(scans, initialScans + 1);
    expect(workspace.repositories, hasLength(2));
    expect(identical(workspace.git, selected), isTrue);
    expect(find.text('Found 1 new repository.'), findsWidgets);
    expect(find.byTooltip('Repository'), findsOneWidget);
  });

  testWidgets('in-flight scan keeps the list and disables a second scan', (
    tester,
  ) async {
    final workspace = await show(tester);
    final held = Completer<void>();
    gate = held.future;
    discovered = [inRoot('new-repo')];
    final before = workspace.repositories.toList();
    final initialScans = scans;
    await more(tester);
    await tester.tap(find.text('Rescan Project Repositories'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(workspace.repositories, before);
    await more(tester);
    expect(find.text('Scanning project repositories…'), findsWidgets);
    final menu = tester.widget<IdeMenuButton>(find.byType(IdeMenuButton).first);
    final entries = await menu.entries();
    final action = entries.whereType<IdeMenuAction>().firstWhere(
      (entry) => entry.label == 'Scanning project repositories…',
    );
    expect(action.enabled, isFalse);
    expect(scans, initialScans + 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    held.complete();
    await tester.pumpAndSettle();
    expect(workspace.repositories, hasLength(2));
  });

  testWidgets('failed scan reports an error and retains existing choices', (
    tester,
  ) async {
    final workspace = await show(tester);
    final before = workspace.repositories.toList();
    final selected = workspace.git;
    failure = StateError('test directory unavailable');
    await more(tester);
    await tester.tap(find.text('Rescan Project Repositories'));
    await tester.pumpAndSettle();
    expect(workspace.repositories, before);
    expect(identical(workspace.git, selected), isTrue);
    expect(
      find.textContaining('Could not rescan project repositories:'),
      findsWidgets,
    );
    expect(find.text('No Git repositories found.'), findsNothing);
  });

  testWidgets(
    'empty project has a rescan entry and can discover its first repo',
    (tester) async {
      root.isRepository = false;
      final workspace = await show(tester);
      expect(find.text('Rescan Project Repositories'), findsOneWidget);
      discovered = [inRoot('first-repo')];
      await tester.tap(find.text('Rescan Project Repositories'));
      await tester.pumpAndSettle();
      expect(
        workspace.repositories.any((entry) => entry.$1 == inRoot('first-repo')),
        isTrue,
      );
      expect(workspace.git?.state, isNotNull);
      expect(find.text('Found 1 new repository.'), findsWidgets);
    },
  );

  testWidgets(
    'empty-state rescan button waits for initial repository status load',
    (tester) async {
      final status = Completer<void>();
      root
        ..isRepository = false
        ..hold = (arguments) =>
            FakeGit.subcommand(arguments) == 'rev-parse' ? status.future : null;
      await pumpWorkbench(
        tester,
        const {'a.txt': 'a'},
        git: root.repository(),
        repositoryDetection: IdeRepositoryDetection(
          find: (_) async => const [],
          open: (path) => FakeGit(path).repository(),
        ),
      );
      await tester.pump();
      await chord(tester, LogicalKeyboardKey.keyG, control: true, shift: true);
      await tester.pump();
      expect(find.text('Rescan Project Repositories'), findsNothing);
      status.complete();
      await tester.pumpAndSettle();
      expect(find.text('Rescan Project Repositories'), findsOneWidget);
    },
  );
}
