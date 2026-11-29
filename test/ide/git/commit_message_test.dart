import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/ide/git/ide_git_commit_panel.dart';
import 'package:baocode/ide/git/commit_message.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_list.dart';

import '../workbench/fake_files.dart';
import 'fake_git.dart';

String fileDiff(String path, {int lines = 3, String mode = ''}) => [
  'diff --git a/$path b/$path',
  ?(mode.isEmpty ? null : mode),
  'index 1111111..2222222 100644',
  '--- a/$path',
  '+++ b/$path',
  '@@ -1,$lines +1,$lines @@',
  for (var i = 0; i < lines; i++) ...['-old $i', '+new $i'],
  '',
].join('\n');

void main() {
  group('the prompt', () {
    test('files, their status and counts', () {
      final files = ideSplitDiff(
        [
          fileDiff('lib/a.dart', lines: 2),
          fileDiff('lib/new.dart', mode: 'new file mode 100644'),
          'diff --git a/old.txt b/new.txt\n'
              'similarity index 90%\n'
              'rename from old.txt\n'
              'rename to new.txt\n',
          'diff --git a/logo.png b/logo.png\n'
              'Binary files a/logo.png and b/logo.png differ\n',
        ].join(),
      );
      expect(
        [for (final file in files) file.summary],
        [
          'M lib/a.dart (+2 -2)',
          'A lib/new.dart (+3 -3)',
          'R old.txt → new.txt',
          'M logo.png (binary)',
        ],
      );
    });

    test('small diffs whole, large ones cut to share the budget', () {
      final small = fileDiff('small.dart', lines: 2);
      final large = [
        fileDiff('large1.dart', lines: 400),
        fileDiff('large2.dart', lines: 400),
      ];
      final trimmed = ideTrimDiff(ideSplitDiff(small + large.join()), 4000);
      expect(trimmed.length, lessThanOrEqualTo(4000));
      expect(trimmed, startsWith(small));
      expect(trimmed, contains('diff --git a/large1.dart'));
      expect(trimmed, contains('diff --git a/large2.dart'));
      expect(
        RegExp(r'\[\d+ more lines not shown\]').allMatches(trimmed),
        hasLength(2),
      );
      // What fits is left alone.
      final whole = small + fileDiff('b.dart');
      expect(ideTrimDiff(ideSplitDiff(whole), 40000), whole);
    });

    test('a lock file by its header alone', () {
      final lock = fileDiff('pubspec.lock', lines: 50);
      final trimmed = ideTrimDiff(ideSplitDiff(lock), 40000);
      expect(trimmed, contains('diff --git a/pubspec.lock'));
      expect(trimmed, isNot(contains('+new 1')));
      expect(trimmed, contains('100 changed lines of a lock or generated'));
    });

    test('with the branch and the recent subjects, within 40k', () {
      final diff = List.generate(
        30,
        (i) => fileDiff('lib/f$i.dart', lines: 200),
      ).join();
      expect(diff.length, greaterThan(ideCommitDiffBudget));
      final prompt = ideCommitMessagePrompt(
        diff,
        recentMessages: ['feat: add a thing\n\nBody', '', 'fix(ui): align'],
        branch: 'main',
      );
      expect(prompt.system, contains('imperative mood'));
      expect(prompt.system, isNot(contains('\n')));
      expect(prompt.user, startsWith('Branch: main\n'));
      expect(prompt.user, contains('- feat: add a thing\n- fix(ui): align\n'));
      expect(prompt.user, isNot(contains('Body')));
      expect(prompt.user, contains('M lib/f29.dart (+200 -200)'));
      expect(
        prompt.user,
        endsWith('Write the commit message for the changes above.'),
      );
      final diffStart = prompt.user.indexOf('Diff:\n');
      final diffEnd = prompt.user.indexOf('\n\nWrite the commit message');
      final diffPart = prompt.user.substring(diffStart, diffEnd);
      expect(diffPart.length, lessThan(ideCommitDiffBudget + 10));
    });

    test('custom commit message rules override defaults safely on stdin', () {
      expect(CommitMessagePromptSetting.parse(null), '');
      expect(CommitMessagePromptSetting.parse(123), '');
      expect(CommitMessagePromptSetting.parse('  rule  '), '  rule  ');
      expect(CommitMessagePromptSetting.setting('   \n  '), isNull);
      expect(
        CommitMessagePromptSetting.setting('Use Chinese\n- emoji prefix'),
        'Use Chinese\n- emoji prefix',
      );

      final custom = '1. 使用中文\n2. 格式：✨ feat(模块): 简述\n3. 不超过 300 字';
      final prompt = ideCommitMessagePrompt(
        fileDiff('lib/a.dart'),
        recentMessages: ['feat: old english commit'],
        branch: 'main',
        customRules: custom,
      );
      // System prompt stays a single shell-safe line while delegating to custom rules.
      expect(prompt.system, isNot(contains('\n')));
      expect(prompt.system, contains('Follow the user custom rules strictly'));
      expect(prompt.system, isNot(contains('imperative mood')));
      expect(
        prompt.user,
        startsWith(
          'Custom commit message rules (follow these strictly):\n$custom\n\n',
        ),
      );
      expect(
        prompt.user,
        endsWith(
          'Write the commit message for the changes above following the custom rules.',
        ),
      );

      // Whitespace-only custom rules fall back to the built-in prompt.
      final fallback = ideCommitMessagePrompt(
        fileDiff('lib/a.dart'),
        customRules: '  \n\t  ',
      );
      expect(fallback.system, contains('imperative mood'));
      expect(fallback.user, isNot(contains('Custom commit message rules')));
    });

    test(
      'reads CommitMessagePromptSetting.current when customRules is omitted',
      () {
        addTearDown(() => CommitMessagePromptSetting.current = () => '');
        CommitMessagePromptSetting.current = () => 'Always write in Japanese.';
        final prompt = ideCommitMessagePrompt(fileDiff('lib/a.dart'));
        expect(
          prompt.system,
          contains('Follow the user custom rules strictly'),
        );
        expect(prompt.user, contains('Always write in Japanese.'));
      },
    );

    test('a reply without fences, quotes, or stray attribution trailers', () {
      expect(ideCleanCommitMessage('```\nFix it\n```'), 'Fix it');
      expect(ideCleanCommitMessage('"Fix it"\n'), 'Fix it');
      expect(ideCleanCommitMessage('Fix it\n\n- more'), 'Fix it\n\n- more');
      expect(
        ideCleanCommitMessage(
          'Fix it\n\n- more\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n'
          '🤖 Generated with [BaoCode](https://baocode.dev)',
        ),
        'Fix it\n\n- more',
      );
      expect(
        ideCleanCommitMessage(
          'Fix it\n\nCo-Authored-By: BaoCode <noreply@baocode.dev>',
        ),
        'Fix it',
      );
    });
  });

  group('Generate Commit Message', () {
    late FakeGit git;
    late List<IdeCommitMessagePrompt> prompts;
    Completer<String>? reply;

    setUp(() {
      git = FakeGit(testRoot)
        ..status = '## main\x00 M lib/a.dart\x00?? notes.md\x00'
        ..diff = fileDiff('lib/a.dart')
        ..log = gitLogRecord('c1', [], 'feat: first');
      git.refs['HEAD'] = 'c1';
      git.newFileDiffs['notes.md'] = fileDiff(
        'notes.md',
        mode: 'new file mode 100644',
      );
      prompts = [];
      reply = null;
    });

    Future<String> model(
      IdeCommitMessagePrompt prompt, {
      Future<void>? cancel,
    }) async {
      prompts.add(prompt);
      final pending = reply;
      if (pending == null) return 'Update a and add notes';
      unawaited(
        cancel?.then((_) {
          if (!pending.isCompleted) {
            pending.completeError(const IdeCommitMessageCancelled());
          }
        }),
      );
      return pending.future;
    }

    Future<void> pumpScm(WidgetTester tester) async {
      await pumpWorkbench(
        tester,
        const {'lib/a.dart': 'a', 'notes.md': 'n'},
        git: git.repository(),
        commitMessage: model,
      );
      await tester.pumpAndSettle();
      await chord(tester, LogicalKeyboardKey.keyG, control: true, shift: true);
      await tester.pumpAndSettle();
    }

    String input(WidgetTester tester) => tester
        .widget<IdeInputBox>(
          find
              .descendant(
                of: find.byType(IdeGitCommitPanel),
                matching: find.byType(IdeInputBox),
              )
              .first,
        )
        .controller
        .text;

    testWidgets('fills the input from the files checked, against HEAD', (
      tester,
    ) async {
      await pumpScm(tester);
      await tester.tap(find.byTooltip('Generate Commit Message'));
      await tester.pumpAndSettle();
      expect(input(tester), 'Update a and add notes');
      // The unversioned file, unchecked, left out.
      expect(
        git.callsTo('diff').single,
        containsAllInOrder(['HEAD', '--', 'lib/a.dart']),
      );
      final prompt = prompts.single.user;
      expect(prompt, contains('M lib/a.dart (+3 -3)'));
      expect(prompt, isNot(contains('notes.md')));
      expect(prompt, contains('- feat: first'));
    });

    testWidgets('a staged file and an unversioned one checked both count', (
      tester,
    ) async {
      git.status = '## main\x00M  lib/a.dart\x00?? notes.md\x00';
      await pumpScm(tester);
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('notes.md'),
            matching: find.byType(IdeListRow),
          ),
          matching: find.byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == '_Check',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Generate Commit Message'));
      await tester.pumpAndSettle();
      final diffs = git.callsTo('diff');
      expect(diffs.first, isNot(contains('--cached')));
      expect(diffs.first, containsAllInOrder(['HEAD', '--', 'lib/a.dart']));
      expect(diffs.last, contains('notes.md'));
      final prompt = prompts.single.user;
      expect(prompt, contains('M lib/a.dart (+3 -3)'));
      expect(prompt, contains('A notes.md (+3 -3)'));
    });

    testWidgets('clicking again cancels, keeping the input', (tester) async {
      reply = Completer<String>();
      await pumpScm(tester);
      await tester.enterText(
        find
            .descendant(
              of: find.byType(IdeGitCommitPanel),
              matching: find.byType(EditableText),
            )
            .first,
        'draft',
      );
      await tester.tap(find.byTooltip('Generate Commit Message'));
      await tester.pump();
      await tester.tap(find.byTooltip('Cancel Generating Commit Message'));
      await tester.pumpAndSettle();
      expect(input(tester), 'draft');
      expect(find.byTooltip('Generate Commit Message'), findsOneWidget);
    });

    testWidgets('says when there is nothing to describe, and reports errors', (
      tester,
    ) async {
      git.diff = '';
      git.newFileDiffs.clear();
      await pumpScm(tester);
      await tester.tap(find.byTooltip('Generate Commit Message'));
      await tester.pumpAndSettle();
      expect(prompts, isEmpty);
      expect(
        find.text('There are no changes to generate a commit message for.'),
        findsOneWidget,
      );

      git.diff = fileDiff('lib/a.dart');
      reply = Completer<String>()
        ..future.ignore()
        ..completeError(
          const IdeCommitMessageException('Claude Code is not installed'),
        );
      await tester.tap(find.byTooltip('Generate Commit Message'));
      await tester.pumpAndSettle();
      expect(find.text('Claude Code is not installed'), findsOneWidget);
    });
  });
}
