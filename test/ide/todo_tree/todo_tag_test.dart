import 'package:bao_editor/monaco/flutter/editor_document_model.dart';
import 'package:baocode/ide/search/text_search.dart';
import 'package:baocode/ide/todo_tree/todo_editor_highlights.dart';
import 'package:baocode/ide/todo_tree/todo_tag.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeTodoTags & parseTodoTagInput', () {
    test('normalizes, deduplicates, and preserves order', () {
      expect(parseTodoTagInput(' todo, fixme , PERF; todo  review_1 '), [
        'TODO',
        'FIXME',
        'PERF',
        'REVIEW_1',
      ]);
    });

    test('drops invalid tokens and falls back to defaults when empty', () {
      expect(parseTodoTagInput('123, !!!,   '), defaultTodoTags);
      expect(parseTodoTagInput('123, custom-tag, bad!tag'), ['CUSTOM-TAG']);
    });
  });

  group('TodoCommentMatcher', () {
    final matcher = TodoCommentMatcher(defaultTodoTags);

    test('matches common single-line and inline comment formats', () {
      final cases = <(String line, String tag, String text)>[
        ('// TODO: fix memory leak', 'TODO', 'fix memory leak'),
        (
          '/// TODO(alice): document parameter',
          'TODO',
          '(alice) document parameter',
        ),
        ('  // FIXME handle null pointer', 'FIXME', 'handle null pointer'),
        (
          'code(); // HACK: temporary workaround',
          'HACK',
          'temporary workaround',
        ),
        ('# FIXME(bob): handle timeout', 'FIXME', '(bob) handle timeout'),
        ('/* NOTE: see RFC 123 */', 'NOTE', 'see RFC 123'),
        (
          ' * BUG: race condition on startup',
          'BUG',
          'race condition on startup',
        ),
        ('-- TODO: add composite index', 'TODO', 'add composite index'),
        (
          '<!-- XXX: remove temporary wrapper -->',
          'XXX',
          'remove temporary wrapper',
        ),
        ('; TODO: migrate config key', 'TODO', 'migrate config key'),
        ('% NOTE: cite original paper', 'NOTE', 'cite original paper'),
        ('// todo: lowercase with colon', 'TODO', 'lowercase with colon'),
        ('// Note: capitalized with colon', 'NOTE', 'capitalized with colon'),
      ];

      for (final (line, expectedTag, expectedText) in cases) {
        final matches = matcher.matchLine(line, 0);
        expect(matches, hasLength(1), reason: 'line: $line');
        expect(matches.first.tag, expectedTag, reason: 'line: $line');
        expect(matches.first.text, expectedText, reason: 'line: $line');
        final slice = line.substring(
          matches.first.tagStart,
          matches.first.tagEnd,
        );
        expect(slice.toUpperCase(), expectedTag, reason: 'line: $line');
      }
    });

    test('avoids false positives in code, strings, URLs, and prose', () {
      const nonMatches = [
        'final todoCount = 1;',
        'const TODO_LIMIT = 42;',
        'class FixmeHandler {}',
        'final message = "// TODO: not a real comment";',
        "final single = '# FIXME: inside string';",
        'final url = "https://todo.example.com/fixme";',
        'final link = http://todo.local;',
        '// Note that this function returns null.',
        '// fix bug in the parser later',
        '// this is a hack around layout',
        'foo(); TODO: not a lisp comment',
        'final rem = count % TODO;',
        'int* todo = nullptr;',
        '--todo;',
      ];

      for (final line in nonMatches) {
        expect(matcher.matchLine(line, 0), isEmpty, reason: 'line: $line');
      }
    });

    test('handles Rust lifetimes before trailing comments', () {
      const line =
          "fn parse<'a>(input: &'a str) -> &'a str { // TODO: zero-copy";
      final matches = matcher.matchLine(line, 3);
      expect(matches, hasLength(1));
      expect(matches.first.tag, 'TODO');
      expect(matches.first.line, 3);
      expect(matches.first.text, 'zero-copy');
    });

    test('tracks multiline block comments and docstrings in matchText', () {
      const doc = '''
/*
  TODO: handle multiline block comment
  normal prose line
*/
final todo = 1;
"""
FIXME: update python docstring
"""
''';
      final matches = matcher.matchText(doc);
      expect(matches, hasLength(2));
      expect(matches[0].tag, 'TODO');
      expect(matches[0].line, 1);
      expect(matches[0].text, 'handle multiline block comment');
      expect(matches[1].tag, 'FIXME');
      expect(matches[1].line, 6);
      expect(matches[1].text, 'update python docstring');
    });

    test('supports custom tags', () {
      final custom = TodoCommentMatcher(['PERF', 'REVIEW']);
      expect(custom.matchLine('// TODO: ignored now', 0), isEmpty);
      final matches = custom.matchLine('// PERF: avoid allocation', 0);
      expect(matches, hasLength(1));
      expect(matches.first.tag, 'PERF');
      expect(matches.first.text, 'avoid allocation');
    });

    test('searchPattern stays single-line for IdeTextQuery', () {
      expect(
        IdeTextQuery(
          matcher.searchPattern,
          isRegExp: true,
          isCaseSensitive: true,
        ).isMultiline,
        isFalse,
      );
    });

    test('tag-first searchPattern matches all comment prefixes including /** and <!---', () {
      final re = IdeTextQuery(
        matcher.searchPattern,
        isRegExp: true,
        isCaseSensitive: true,
      ).toRegExp();
      const positives = [
        '// TODO: line',
        '/// FIXME(alice): doc',
        '/** BUG: javadoc */',
        '/*NOTE: compact*/',
        ' * HACK: starred',
        '  *** XXX: multi-star',
        '<!-- TODO: html -->',
        '<!--- FIXME: extra dash -->',
        '# TODO: shell',
        '### note: multi-hash',
        '-- TODO: sql',
        '; todo: ini',
        '% NOTE: tex',
        '"""FIXME: docstring"""',
        "'''TODO: single docstring'''",
        '  TODO: bare block line',
        '  todo(bob): bare lowercase',
      ];
      for (final line in positives) {
        expect(re.hasMatch(line), isTrue, reason: 'should match: $line');
      }
      const negatives = [
        'final TODO_COUNT = 1;',
        'final FOO_TODO = 2;',
        '// Note that prose is ignored',
        '//\u00A0TODO: non-breaking space matches neither searchPattern nor matchText',
        'const x = "hello";',
      ];
      for (final line in negatives) {
        expect(re.hasMatch(line), isFalse, reason: 'should reject: $line');
      }
      // Verify NBSP parity between searchPattern and matchText.
      expect(matcher.matchText('//\u00A0TODO: nbsp'), isEmpty);
    });

    test('mayNeedBlockCommentContext flags bare lines and leading-star lines (including *TODO:)', () {
      expect(matcher.mayNeedBlockCommentContext('// TODO: explicit'), isFalse);
      expect(matcher.mayNeedBlockCommentContext('# BUG: hash'), isFalse);
      expect(
        matcher.mayNeedBlockCommentContext('code(); // TODO: trailing'),
        isFalse,
      );
      expect(matcher.mayNeedBlockCommentContext(' */ TODO: close'), isFalse);
      expect(matcher.mayNeedBlockCommentContext('  final todo = 1;'), isFalse);
      expect(matcher.mayNeedBlockCommentContext('  TODO: bare block'), isTrue);
      expect(
        matcher.mayNeedBlockCommentContext('  todo(a): bare lower'),
        isTrue,
      );
      expect(
        matcher.mayNeedBlockCommentContext(' *TODO: no-space star'),
        isTrue,
      );
      expect(
        matcher.mayNeedBlockCommentContext('**FIXME: multi-star no-space'),
        isTrue,
      );
      expect(matcher.mayNeedBlockCommentContext(' * FIXME: starred'), isTrue);
      expect(matcher.mayNeedBlockCommentContext('  FIXME: closed */'), isTrue);
      expect(matcher.mayNeedBlockCommentContext('  NOTE: closed -->'), isTrue);
    });

    test('skips ultra-long minified lines without stalling in matchLine, matchText, and matchSnapshot', () {
      final minified =
          '${List.filled(2000, 'var a="hello;world";function f(x){return x%2;--x;};').join()}// TODO: inside minified';
      expect(minified.length, greaterThan(100000));
      final doc = '// TODO: before\n$minified\n// FIXME: after\n';

      final sw = Stopwatch()..start();
      expect(matcher.matchLine(minified, 0), isEmpty);
      final textMatches = matcher.matchText(doc);
      final snapMatches = matcher.matchSnapshot(
        EditorDocumentModel(doc).snapshot,
      );
      sw.stop();

      expect(textMatches.map((m) => (m.tag, m.line, m.text)).toList(), [
        ('TODO', 0, 'before'),
        ('FIXME', 2, 'after'),
      ]);
      expect(snapMatches.map((m) => (m.match.tag, m.match.line)).toList(), [
        ('TODO', 0),
        ('FIXME', 2),
      ]);
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test(
      'fast path without block delimiters matches large files identically',
      () {
        final lines = List<String>.generate(
          4000,
          (i) => i == 12
              ? '  // TODO: early item'
              : i == 3995
              ? '  # FIXME(dev): late item'
              : '  final value_$i = compute($i); // regular comment',
        );
        final doc = lines.join('\n');
        expect(TodoCommentMatcher.hasBlockCommentDelimiter(doc), isFalse);

        final textMatches = matcher.matchText(doc);
        final snapMatches = matcher.matchSnapshot(
          EditorDocumentModel(doc).snapshot,
        );
        expect(textMatches.map((m) => (m.tag, m.line, m.text)).toList(), [
          ('TODO', 12, 'early item'),
          ('FIXME', 3995, '(dev) late item'),
        ]);
        expect(
          snapMatches
              .map((m) => (m.match.tag, m.match.line, m.match.text))
              .toList(),
          [('TODO', 12, 'early item'), ('FIXME', 3995, '(dev) late item')],
        );
      },
    );
  });

  group('TodoEditorHighlightCache & todoDecorationsForSnapshot', () {
    test('computes exact UTF-16 offset ranges and adapts to light/dark themes', () {
      const source =
          'void main() {\n  // TODO: alpha\n  final todo = 1;\n  # FIXME: beta\n}\n';
      final snapshot = EditorDocumentModel(source).snapshot;

      final dark = todoDecorationsForSnapshot(
        snapshot,
        tags: defaultTodoTags,
        isDark: true,
      );
      final light = todoDecorationsForSnapshot(
        snapshot,
        tags: defaultTodoTags,
        isDark: false,
      );

      expect(dark, hasLength(2));
      expect(source.substring(dark[0].start, dark[0].end), 'TODO');
      expect(source.substring(dark[1].start, dark[1].end), 'FIXME');
      expect(dark[0].backgroundColor, isNotNull);
      expect(dark[0].textStyle?.color, isNotNull);
      expect(dark[0].overviewRulerColor, isNotNull);
      expect(dark[0].textStyle?.color, isNot(light[0].textStyle?.color));
    });

    test('caches decorations by snapshot identity, tags, and brightness', () {
      final cache = TodoEditorHighlightCache();
      final snap1 = EditorDocumentModel('// TODO: first\n// PERF: second\n')
          .snapshot;
      final snap2 = EditorDocumentModel('// TODO: first\n// PERF: second\n')
          .snapshot;

      final first = cache.decorationsFor(
        snap1,
        tags: defaultTodoTags,
        isDark: true,
      );
      final second = cache.decorationsFor(
        snap1,
        tags: defaultTodoTags,
        isDark: true,
      );
      expect(identical(first, second), isTrue);
      expect(first, hasLength(1));

      // Brightness change invalidates cache.
      final light = cache.decorationsFor(
        snap1,
        tags: defaultTodoTags,
        isDark: false,
      );
      expect(identical(first, light), isFalse);

      // Custom tag list invalidates cache.
      final custom = cache.decorationsFor(
        snap1,
        tags: const ['TODO', 'PERF'],
        isDark: false,
      );
      expect(custom, hasLength(2));

      // New snapshot invalidates cache.
      final nextSnap = cache.decorationsFor(
        snap2,
        tags: const ['TODO', 'PERF'],
        isDark: false,
      );
      expect(identical(custom, nextSnap), isFalse);
      expect(nextSnap, hasLength(2));
    });
  });
}
