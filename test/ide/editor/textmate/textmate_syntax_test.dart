// The editor's TextMate highlighting through its worker: documents tokenized
// in the background and kept up to date through edits must end up with the
// tokens of tokenizing their text from the start, and the service must pick
// VS Code's language for a file unless a language pack claims it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:bao_editor/monaco/vs/editor/common/tokens/contiguous_tokens_store.dart';
import 'package:bao_editor/monaco/vs/editor/common/tokens/line_tokens.dart';
import 'package:bao_editor/textmate/textmate_syntax.dart';
import 'package:bao_editor/textmate/textmate_worker.dart';
import 'package:baocode/extensions/adapters/theme_extension_adapter.dart';
import 'package:baocode/theme/workbench_theme.dart';

import '../../../flutter_test_config.dart' show testColorTheme;
import 'textmate_fixture.dart';

class _Codec implements ILanguageIdCodec {
  _Codec(this.id);

  final int id;

  @override
  int encodeLanguageId(String languageId) => id;

  @override
  String decodeLanguageId(int languageId) => 'language';
}

List<String> _lines(DocumentSnapshot snapshot) => [
  for (var i = 0; i < snapshot.lineCount; i++)
    snapshot.text.substring(snapshot.lineStarts[i], snapshot.contentEnds[i]),
];

/// Waits until [document] has had no new tokens for a while.
Future<void> _settle(TextMateDocument document) async {
  var changed = true;
  void listener() => changed = true;
  document.addListener(listener);
  try {
    while (changed) {
      changed = false;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  } finally {
    document.removeListener(listener);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TextMateSyntax syntax;

  setUp(() {
    syntax = TextMateSyntax(
      themes: WorkbenchThemeService.instance,
      launch: () async => TextMateInProcessWorker.create(),
    );
  });

  tearDown(() => syntax.dispose());

  /// Every line of [document] has the tokens of its text tokenized from the
  /// start, as the text model stores them.
  Future<void> expectTokenizedFromStart(TextMateDocument document) async {
    final lines = _lines(document.snapshot);
    final expected = (await syntax.tokenizeFromStart(
      document.languageId,
      lines,
    ))!;
    final mismatches = <int>[];
    for (final (i, line) in lines.indexed) {
      final store = ContiguousTokensStore(_Codec(expected[i][1] & 0xff))
        ..setTokens('language', 0, line.length, expected[i], false);
      final want = store.getTokens('language', 0, line);
      final got = document.lineTokens(i + 1);
      if (got == null || !listEquals(got, want)) mismatches.add(i + 1);
    }
    expect(mismatches, isEmpty, reason: 'lines with other tokens');
  }

  test('numbers languages as VS Code does', () async {
    final fixture = jsonDecode(
      utf8.decode(
        gzip.decode(
          File('packages/bao_editor/test/fixtures/textmate/tokens.json.gz')
              .readAsBytesSync(),
        ),
      ),
    ) as Map<String, Object?>;
    final codec = (await syntax.languageIdCodec)!;
    final ids = (fixture['languageIds']! as Map).cast<String, int>();
    expect(ids, hasLength(greaterThan(70)));
    for (final MapEntry(key: language, value: id) in ids.entries) {
      expect(codec.encodeLanguageId(language), id, reason: language);
    }
  });

  // textmate_parity_test.dart checks the grammars; this checks the worker's
  // line loop (TokenizationSupportWithLineLimit around
  // TextMateTokenizationSupport) and what it sends back.
  test('the worker tokenizes every sample as VS Code', () async {
    // testColorTheme ('Dark 2026') is not in tokens.json.gz; switch to a
    // fixture theme for this parity check without altering test defaults.
    const fixtureTheme = 'Dark Modern';
    await WorkbenchThemeService.instance.setColorTheme(fixtureTheme);
    final fixture = loadTextMateFixture();
    // vscode-textmate makes one grammar per scope name, for the first
    // language to ask (ini and properties share source.ini).
    for (final language in (fixture['grammarOrder']! as List).cast<String>()) {
      await syntax.tokenizeFromStart(language, const ['']);
    }
    final samples = (fixture['samples']! as List).cast<Map<String, Object?>>();
    final mismatches = <String>[];
    var checked = 0;
    for (final sample in samples) {
      final cases = sample['cases']! as Map<String, Object?>;
      var expected = cases[fixtureTheme];
      if (expected is Map) expected = cases[expected['sameAs']];
      expected as List;
      final lines = File('$textMateFixtures/${sample['path']}')
          .readAsStringSync()
          .split(RegExp(r'\r\n|\r|\n'));
      final actual = (await syntax.tokenizeFromStart(
        sample['language']! as String,
        lines,
      ))!;
      expect(actual, hasLength(expected.length), reason: '${sample['name']}');
      for (final (i, tokens) in actual.indexed) {
        // Back from end offsets (LineTokens.convertToEndOffset).
        final starts = [
          for (var t = 0; t < tokens.length; t += 2) ...[
            t == 0 ? 0 : tokens[t - 2],
            tokens[t + 1],
          ],
        ];
        if (tokens[tokens.length - 2] != lines[i].length ||
            !listEquals(starts, (expected[i] as List).cast<int>())) {
          mismatches.add('${sample['name']} line ${i + 1}');
        }
      }
      checked++;
    }
    expect(checked, samples.length);
    expect(mismatches, isEmpty);
  });

  test('picks VS Code languages with grammars', () async {
    expect(await syntax.languageIdForPath('/w/a.ts'), 'typescript');
    expect(await syntax.languageIdForPath('/w/a.tsx'), 'typescriptreact');
    expect(await syntax.languageIdForPath('/w/run.sh'), 'shellscript');
    expect(await syntax.languageIdForPath('/w/Dockerfile'), 'dockerfile');
    expect(await syntax.languageIdForPath('/w/tsconfig.json'), 'jsonc');
    // An installed extension's grammar (Vue - Official).
    expect(await syntax.languageIdForPath('/w/App.vue'), 'vue');
    expect(
      await syntax.languageIdForPath('/w/run', firstLine: '#!/bin/bash'),
      'shellscript',
    );
    expect(
      await syntax.languageIdForPath(
        '/w/run',
        firstLine: '#!/usr/bin/env python3',
      ),
      'python',
    );
    // No VS Code grammar: Monarch highlights these.
    expect(await syntax.languageIdForPath('/w/a.kt'), isNull);
    expect(await syntax.languageIdForPath('/w/notes'), isNull);
    expect(await syntax.theme, isNotNull);
    expect((await syntax.theme)!.data.settingsId, testColorTheme);
  });

  test('tokenizes a document in the background', () async {
    const source = '''
class A {
  // a comment
  private b = "string";
  method(): number { return 42; }
}
''';
    final document = syntax.open(
      (await syntax.languageIdForPath('/w/a.ts'))!,
      DocumentSnapshot(source),
    )!;
    addTearDown(document.dispose);
    await _settle(document);
    await expectTokenizedFromStart(document);

    final theme = document.theme;
    final keyword = document.styledLines[1]!.first;
    expect(keyword.text, 'class');
    expect(keyword.style!.color, isNot(theme.foreground));
    final comment = document.styledLines[2]!.firstWhere(
      (span) => span.text == '// a comment' || span.text == '//',
    );
    expect(comment.style!.color, isNot(keyword.style!.color));
    // Spans cover each line exactly.
    for (final (i, line) in _lines(document.snapshot).indexed) {
      final spans = document.styledLines[i + 1] ?? const <TextSpan>[];
      expect(spans.map((span) => span.text).join(), line);
    }
  });

  test('edits keep tokens in place and converge', () async {
    await syntax.theme;
    var snapshot = DocumentSnapshot('let a = 1;\nconst b = `x\${a}`;\n');
    final document = syntax.open('typescript', snapshot)!;
    addTearDown(document.dispose);
    await _settle(document);

    // Typing inside a token moves the tokens after it at once.
    final before = document.lineTokens(1)!;
    snapshot = DocumentSnapshot('let abc = 1;\nconst b = `x\${a}`;\n');
    document.update(snapshot);
    final after = document.lineTokens(1)!;
    expect(after.length, before.length);
    expect(after[after.length - 2], 12);
    await _settle(document);
    await expectTokenizedFromStart(document);

    // Opening a block comment changes every line after it.
    snapshot = DocumentSnapshot('/*let abc = 1;\nconst b = `x\${a}`;\n');
    document.update(snapshot);
    await _settle(document);
    await expectTokenizedFromStart(document);
    expect(
      document.styledLines[2]!.single.style!.color,
      document.styledLines[1]!.single.style!.color,
    );
  });

  test('a new color theme recolors open documents', () async {
    final themes = WorkbenchThemeService.instance;
    final document = syntax.open(
      (await syntax.languageIdForPath('/w/a.ts'))!,
      DocumentSnapshot('class A {}\n// note\n'),
    )!;
    addTearDown(document.dispose);
    document.setViewport(1, 2);
    await _settle(document);
    final dark = document.styledLines[1]!.first.style!.color;
    final darkComment = document.styledLines[2]!.first.style!.color;
    // The first tokens come from storage: the loaded theme paints the same.
    await themes.loadedColorTheme();
    expect(syntax.editorTheme.value!.data, same(themes.colorTheme));
    final darkBackground = syntax.editorTheme.value!.background;

    await themes.setColorTheme(ThemeSettingDefaults.colorThemeLight);
    expect(themes.colorThemeId, ThemeSettingDefaults.colorThemeLight);
    final light = syntax.editorTheme.value!;
    expect(light.data.settingsId, ThemeSettingDefaults.colorThemeLight);
    expect(document.theme, same(light));
    // Until new tokens arrive the old colors stay rather than none.
    expect(document.styledLines[1]!.first.style!.color, dark);
    await _settle(document);
    await expectTokenizedFromStart(document);
    final keyword = document.styledLines[1]!.first;
    expect(keyword.text, 'class');
    expect(keyword.style!.color, isNot(dark));
    expect(keyword.style!.color, isNot(light.foreground));
    expect(document.styledLines[2]!.first.style!.color, isNot(darkComment));
    expect(light.background, isNot(darkBackground));
  });

  test('live tokenColorCustomizations refresh updates open TextMate documents '
      'without changing base theme id', () async {
    final themes = WorkbenchThemeService.instance;
    await themes.loadedColorTheme();
    addTearDown(() {
      themes.customizationsResolver = null;
      themes.refreshCustomizations();
    });

    final document = syntax.open(
      (await syntax.languageIdForPath('/w/a.ts'))!,
      DocumentSnapshot('class A {}\n// note\n'),
    )!;
    addTearDown(document.dispose);
    document.setViewport(1, 2);
    await _settle(document);

    final baseThemeId = themes.colorTheme.settingsId;
    final originalTheme = syntax.editorTheme.value!;
    final originalCommentColor = document.styledLines[2]!.first.style!.color;
    const customCommentColor = Color(0xFFFF00FF);
    expect(originalCommentColor, isNot(customCommentColor));

    // Apply live editor.tokenColorCustomizations on the same base theme.
    themes.customizationsResolver = (_) => const ThemeCustomizations(
      tokenColors: [
        {
          'scope': ['comment', 'punctuation.definition.comment'],
          'settings': {'foreground': '#ff00ff'},
        },
      ],
    );
    themes.refreshCustomizations();

    expect(themes.colorTheme.settingsId, baseThemeId);
    expect(syntax.editorTheme.value, isNot(same(originalTheme)));
    expect(syntax.editorTheme.value!.data, same(themes.colorTheme));
    await _settle(document);
    await expectTokenizedFromStart(document);
    expect(document.styledLines[2]!.first.style!.color, customCommentColor);

    // Clearing customizations restores the base theme token color.
    themes.customizationsResolver = null;
    themes.refreshCustomizations();
    await _settle(document);
    await expectTokenizedFromStart(document);
    expect(document.styledLines[2]!.first.style!.color, originalCommentColor);
  });

  test('random edits in quick succession converge', () async {
    final random = Random(7);
    var text = List.generate(
      60,
      (i) => switch (i % 6) {
        0 => 'function f$i(a: number) {',
        1 => '  const s = "str$i"; // note',
        2 => '  /* block',
        3 => '     still comment */ return a + $i;',
        4 => '}',
        _ => 'type T$i = { k: `t\${$i}` };',
      },
    ).join('\n');
    await syntax.theme;
    final document = syntax.open('typescript', DocumentSnapshot(text))!;
    addTearDown(document.dispose);
    const pieces = ['/*', '*/', '"', '`', '\n', '\r\n', '{', '}', 'x', ' '];
    for (var round = 0; round < 8; round++) {
      for (var i = 0; i < 12; i++) {
        final start = random.nextInt(text.length + 1);
        final end = min(text.length, start + random.nextInt(8));
        final insert = random.nextBool()
            ? pieces[random.nextInt(pieces.length)]
            : '';
        text = text.replaceRange(start, end, insert);
        document.update(DocumentSnapshot(text));
        // Some edits land before the worker answers the last ones.
        if (random.nextBool()) await Future<void>.delayed(Duration.zero);
      }
      await _settle(document);
      await expectTokenizedFromStart(document);
    }
  });

  test('the viewport is tokenized first in a large document', () async {
    final text = List.generate(
      40000,
      (i) => 'const v$i = { key: "value $i", n: $i }; // $i',
    ).join('\n');
    await syntax.theme;
    final document = syntax.open('typescript', DocumentSnapshot(text))!;
    addTearDown(document.dispose);
    final done = Completer<void>();
    document.addListener(() {
      if (!done.isCompleted && document.lineTokens(30000) != null) {
        done.complete();
      }
    });
    document.setViewport(30000, 30040);
    await done.future.timeout(const Duration(seconds: 5));
    // Long before the background pass would get there.
    expect(document.lineTokens(25000), isNull);
  });

  test('colors code blocks by language name or alias', () async {
    final spans = await syntax.colorize('ts', 'let x = 1;');
    expect(spans, hasLength(1));
    expect(spans!.single.map((s) => s.text).join(), 'let x = 1;');
    expect(spans.single.first.style!.color, isNotNull);
    expect(await syntax.colorize('no-such-language', 'x'), isNull);
  });

  Color? colorOf(List<TextSpan> spans, String text) =>
      spans.firstWhere((span) => span.text == text).style?.color;

  test(
    'falls back to Monarch for languages without a TextMate grammar',
    () async {
      const code = 'class A {\n  /* one\ntwo */\n  val b = 2;\n}\n';
      final spans = (await syntax.colorize('kotlin', code))!;
      expect(spans, hasLength(6));
      // Spans cover each line exactly.
      final lines = code.split('\n');
      for (var i = 0; i < lines.length; i++) {
        expect(
          spans[i].map((span) => span.text).join(),
          lines[i],
          reason: 'line ${i + 1}',
        );
      }
      // Monaco's built-in vs-dark keyword color (pinned in theme_assets_test).
      expect(colorOf(spans[3], 'val'), const Color(0xff569cd6));
      // A block comment keeps its color across lines, and it is not the
      // keyword's.
      final opened = colorOf(spans[1], '/* one');
      final comment = colorOf(spans[2], 'two */');
      expect(opened, isNotNull);
      expect(comment, opened);
      expect(comment, isNot(colorOf(spans[3], 'val')));
      // By its fence aliases (case-insensitive) too.
      for (final alias in const ['kt', 'KT', 'kts']) {
        final aliased = await syntax.colorize(alias, 'fun main() {}');
        expect(aliased, isNotNull, reason: alias);
        expect(colorOf(aliased!.single, 'fun'), const Color(0xff569cd6));
      }

      // A file Monarch highlights, by path: the IDE contract that
      // languageIdForPath answers null for it is kept.
      expect(await syntax.languageIdForPath('/w/Main.kt'), isNull);
      final fromPath = await syntax.colorizeForPath('/w/Main.kt', 'val x = 1;');
      expect(fromPath, hasLength(1));
      expect(colorOf(fromPath!.single, 'val'), const Color(0xff569cd6));

      // TextMate languages keep going through TextMate.
      final ts = await syntax.colorizeForPath('/w/a.ts', 'let x = 1;');
      expect(ts, isNotNull);
      expect(colorOf(ts!.single, 'let'), isNot(const Color(0xff569cd6)));
      // No grammar knows the file: still no highlighting.
      expect(await syntax.colorizeForPath('/w/notes', 'plain'), isNull);

      // Disposed instances answer null on both colorize and colorizeForPath.
      final disposed = TextMateSyntax(
        themes: WorkbenchThemeService.instance,
        launch: () async => null,
      )..dispose();
      expect(await disposed.colorize('kotlin', 'val x = 1;'), isNull);
      expect(
        await disposed.colorizeForPath('/w/Main.kt', 'val x = 1;'),
        isNull,
      );
    },
  );

  test('the Monarch fallback follows the theme type', () async {
    final themes = WorkbenchThemeService.instance;
    final dark = await syntax.colorize('kotlin', 'val x = 1;');
    expect(colorOf(dark!.single, 'val'), const Color(0xff569cd6));
    await themes.setColorTheme(ThemeSettingDefaults.colorThemeLight);
    final light = await syntax.colorize('kotlin', 'val x = 1;');
    expect(colorOf(light!.single, 'val'), const Color(0xff0000ff));
  });

  test('colors PHP code blocks without <?php using source.php without '
      'changing .php documents or file citations', () async {
    const bare =
        'function greet(string \$name): string {\n'
        '    return "Hello, \$name";\n'
        '}';
    final bareSpans = await syntax.colorize('php', bare, snippet: true);
    final aliasSpans = await syntax.colorize('PHP', bare, snippet: true);
    expect(bareSpans, hasLength(3));
    expect(aliasSpans, hasLength(3));
    expect(
      bareSpans!.map((line) => line.map((s) => s.text).join()).join('\n'),
      bare,
    );
    final bareColors = {
      for (final line in bareSpans)
        for (final span in line) span.style?.color,
    };
    expect(bareColors.length, greaterThan(2));
    final aliasColors = {
      for (final line in aliasSpans!)
        for (final span in line) span.style?.color,
    };
    expect(aliasColors, bareColors);

    // Escaped `<\?php` in a regex/string still uses source.php.
    const escaped = r"preg_match('/<\?php/', $s);";
    final escapedSpans = await syntax.colorize('php', escaped, snippet: true);
    expect(escapedSpans, hasLength(1));
    final escapedColors = {
      for (final span in escapedSpans!.single) span.style?.color,
    };
    expect(escapedColors.length, greaterThan(2));

    // A bare PHP snippet with an `<?xml` string literal still uses source.php.
    const xmlLiteral = r'''$s = '<?xml version="1.0"?>';''';
    final xmlSpans = await syntax.colorize('php', xmlLiteral, snippet: true);
    expect(xmlSpans, hasLength(1));
    final xmlColors = {for (final span in xmlSpans!.single) span.style?.color};
    expect(xmlColors.length, greaterThan(2));

    // File-citation calls (default snippet: false) keep text.html.php so HTML
    // excerpts from .php templates stay HTML-highlighted.
    const htmlExcerpt = '<div>hello</div>';
    final citationHtmlSpans = await syntax.colorize('php', htmlExcerpt);
    final snippetHtmlSpans = await syntax.colorize(
      'php',
      htmlExcerpt,
      snippet: true,
    );
    expect(citationHtmlSpans, hasLength(1));
    expect(snippetHtmlSpans, hasLength(1));
    expect(citationHtmlSpans!.single.length, greaterThan(1));
    expect(
      {for (final span in citationHtmlSpans.single) span.style?.color}.length,
      greaterThan(1),
    );
    expect(
      snippetHtmlSpans!.single.map((s) => (s.text, s.style?.color)).toList(),
      citationHtmlSpans.single.map((s) => (s.text, s.style?.color)).toList(),
    );

    // Default (non-snippet) calls leave bare PHP unhighlighted, matching
    // text.html.php for real .php file excerpts.
    final citationBareSpans = await syntax.colorize('php', 'echo 1;');
    expect(citationBareSpans, hasLength(1));
    expect(citationBareSpans!.single, hasLength(1));

    // PHP blocks with an open tag keep text.html.php (including embedded HTML).
    const withTag = '<div><?= \$name ?></div>';
    final withTagSpans = await syntax.colorize('php', withTag, snippet: true);
    final withTagTokens = await syntax.tokenizeFromStart('php', [withTag]);
    expect(withTagSpans, hasLength(1));
    final withTagColors = {
      for (final span in withTagSpans!.single) span.style?.color,
    };
    expect(withTagColors.length, greaterThan(2));

    // Prefix cache must not mix source.php and text.html.php states.
    const prefixed = 'echo 1;\n';
    const switched = 'echo 1;\n<?php\necho 2;';
    await syntax.colorize('php', prefixed, snippet: true);
    final switchedLines = switched.split('\n');
    final gotSwitched = await syntax.tokenizeFromStart('php', switchedLines);
    final cold = TextMateSyntax(
      themes: WorkbenchThemeService.instance,
      launch: () async => TextMateInProcessWorker.create(),
    );
    addTearDown(cold.dispose);
    final wantSwitched = await cold.tokenizeFromStart('php', switchedLines);
    expect(gotSwitched, wantSwitched);

    // Opening a .php document in the editor still uses text.html.php: bare
    // PHP without `<?php` is left as plain text while HTML tags are colored.
    final doc = syntax.open('php', DocumentSnapshot('<div>hello</div>'))!;
    addTearDown(doc.dispose);
    await _settle(doc);
    final htmlTokens = doc.lineTokens(1)!;
    final bareDoc = syntax.open('php', DocumentSnapshot('echo 1;'))!;
    addTearDown(bareDoc.dispose);
    await _settle(bareDoc);
    final plainTokens = bareDoc.lineTokens(1)!;
    expect(htmlTokens.length, greaterThan(2));
    expect(plainTokens.length, 2);
    expect(withTagTokens!.single.length, greaterThan(2));
  });

  test('colors code written on from its first changed line, as from the '
      'start', () async {
    // A comment and a template string over lines: each line's colors
    // depend on the lines before.
    const code =
        'let a = 1; /* one\ntwo */ let b = `x\n\${a} y`;\n'
        'const c = "d"; // e\nfunction f() {\n  return a;\n}\n';
    for (var end = 1; end <= code.length; end += 4) {
      final lines = code.substring(0, end).split('\n');
      final before = TextMateWorker.debugColorizedLines;
      final got = await syntax.tokenizeFromStart('typescript', lines);
      // The lines from the one being written: the first ones colored before.
      if (end > 1) {
        expect(
          TextMateWorker.debugColorizedLines - before,
          lessThanOrEqualTo(2),
          reason: 'at $end',
        );
      }
      // A worker of its own, which has colored nothing.
      final cold = TextMateSyntax(
        themes: WorkbenchThemeService.instance,
        launch: () async => TextMateInProcessWorker.create(),
      );
      final want = await cold.tokenizeFromStart('typescript', lines);
      cold.dispose();
      expect(got, want, reason: 'at $end');
    }
  });

  test('is unavailable without a worker', () async {
    final unavailable = TextMateSyntax(
      themes: WorkbenchThemeService.instance,
      launch: () async => null,
    );
    addTearDown(unavailable.dispose);
    expect(await unavailable.languageIdForPath('/w/a.ts'), isNull);
    expect(await unavailable.theme, isNull);
    expect(unavailable.open('typescript', DocumentSnapshot('')), isNull);
    // colorize and colorizeForPath still answer by Monarch without a worker.
    final monarch = await unavailable.colorize('typescript', 'let x;');
    expect(monarch!.single.map((span) => span.text).join(), 'let x;');
    expect(colorOf(monarch.single, 'let'), const Color(0xff569cd6));
    final byPath = await unavailable.colorizeForPath(
      '/w/Main.kt',
      'val x = 1;',
    );
    expect(colorOf(byPath!.single, 'val'), const Color(0xff569cd6));
    expect(await unavailable.colorize('no-such-language', 'x'), isNull);
  });

  test('syntaxes share one worker until the last is done with it', () async {
    final created = TextMateWorker.debugCreated;
    Future<TextMateWorkerChannel?> launch() async =>
        TextMateInProcessWorker.create();
    TextMateSyntax make() =>
        TextMateSyntax(themes: WorkbenchThemeService.instance, launch: launch);
    final first = make();
    final second = make();
    await Future.wait([first.theme, second.theme]);
    expect(TextMateWorker.debugCreated, created + 1);
    expect(second.editorTheme.value, same(first.editorTheme.value));

    final gone = first.open('typescript', DocumentSnapshot('let a = 1;'))!;
    final kept = second.open('typescript', DocumentSnapshot('let b = 2;'))!;
    addTearDown(kept.dispose);
    await _settle(kept);
    first.dispose();
    gone.dispose();
    // The other's document is still tokenized, through edits.
    kept.update(DocumentSnapshot('/* let b = 2;'));
    await _settle(kept);
    expect(kept.lineTokens(1), isNotNull);
    expect(await second.colorize('ts', 'let x;'), isNotNull);
    expect(TextMateWorker.debugCreated, created + 1);

    // With the last one done, the next starts a worker of its own.
    second.dispose();
    final third = make();
    addTearDown(third.dispose);
    await third.theme;
    expect(TextMateWorker.debugCreated, created + 2);
  });

  test('a background isolate tokenizes, not this one', () async {
    final created = TextMateWorker.debugCreated;
    final isolated = TextMateSyntax(
      themes: WorkbenchThemeService.instance,
      launch: spawnTextMateWorker,
    );
    addTearDown(isolated.dispose);
    final document = isolated.open(
      (await isolated.languageIdForPath('/w/a.ts'))!,
      DocumentSnapshot('let x = 1;'),
    )!;
    addTearDown(document.dispose);
    final tokens = Completer<void>();
    document.addListener(() {
      if (!tokens.isCompleted) tokens.complete();
    });
    await tokens.future.timeout(const Duration(seconds: 10));
    expect(document.lineTokens(1), isNotNull);
    expect(await isolated.colorize('typescript', 'let x;'), isNotNull);
    expect(TextMateWorker.debugCreated, created);
  });

  test('waitUntilTokenized resolves after all lines tokenize, on missing grammar, and on dispose', () async {
    final dartId = (await syntax.languageIdForPath('/w/sample.dart'))!;
    final doc = syntax.open(
      dartId,
      DocumentSnapshot("const x = 1;\n// comment\n\nfinal s = 'hi';"),
    )!;
    addTearDown(doc.dispose);
    expect(doc.isTokenized, isFalse);
    await doc.waitUntilTokenized().timeout(const Duration(seconds: 5));
    expect(doc.isTokenized, isTrue);
    for (var line = 1; line <= 4; line++) {
      expect(doc.lineTokens(line), isNotNull);
    }

    // Empty document (e.g. original side of a newly created file) still settles.
    final emptyDoc = syntax.open(dartId, DocumentSnapshot(''))!;
    addTearDown(emptyDoc.dispose);
    await emptyDoc.waitUntilTokenized().timeout(const Duration(seconds: 5));
    expect(emptyDoc.isTokenized, isTrue);

    // Unknown grammar id resolves via TextMateNoGrammar instead of hanging.
    final missing = syntax.open(
      'no-such-grammar-id',
      DocumentSnapshot('plain text'),
    )!;
    addTearDown(missing.dispose);
    await missing.waitUntilTokenized().timeout(const Duration(seconds: 5));
    expect(missing.isTokenized, isTrue);

    // Path A: update() after TextMateNoGrammar must keep document settled.
    missing.update(DocumentSnapshot('plain text\nedited line'));
    expect(missing.isTokenized, isTrue);
    await missing.waitUntilTokenized().timeout(const Duration(seconds: 1));

    // Path B: update() before TextMateNoGrammar(1) arrives must still settle.
    final raceMissing = syntax.open(
      'no-such-grammar-id',
      DocumentSnapshot('initial line'),
    )!;
    addTearDown(raceMissing.dispose);
    raceMissing.update(DocumentSnapshot('updated before worker replies'));
    await raceMissing.waitUntilTokenized().timeout(const Duration(seconds: 5));
    expect(raceMissing.isTokenized, isTrue);

    // Disposing mid-flight unblocks any waiter immediately.
    final shortLived = syntax.open(dartId, DocumentSnapshot('final y = 2;'))!;
    final waiter = shortLived.waitUntilTokenized();
    shortLived.dispose();
    await waiter.timeout(const Duration(seconds: 1));
    expect(shortLived.isTokenized, isTrue);
  });

  test('waitUntilTokenized ignores heuristic viewport tokens until exact background pass covers every line', () async {
    final opened = Completer<TextMateOpen>();
    final responses = StreamController<TextMateResponse>.broadcast();
    final channel = _FakeTextMateChannel(
      responses,
      onSend: (request) {
        if (request is TextMateOpen && !opened.isCompleted) {
          opened.complete(request);
        }
      },
    );
    final fakeSyntax = TextMateSyntax(
      themes: WorkbenchThemeService.instance,
      launch: () async => channel,
    );
    addTearDown(() {
      fakeSyntax.dispose();
      responses.close();
    });

    await fakeSyntax.theme;
    final doc = fakeSyntax.open(
      'dart',
      DocumentSnapshot('final a = 1;\nfinal b = 2;\nfinal c = 3;'),
    )!;
    addTearDown(doc.dispose);
    final openReq = await opened.future.timeout(const Duration(seconds: 5));

    var resolved = false;
    final waiter = doc.waitUntilTokenized().then((_) => resolved = true);

    // Line 3 gets heuristic viewport tokens first.
    Uint32List dummy(int len) => Uint32List.fromList([len, 0]);
    responses.add(
      TextMateTokens(openReq.documentId, openReq.versionId, [
        (3, dummy(12)),
      ], heuristic: true),
    );
    await Future<void>.delayed(Duration.zero);
    expect(doc.isTokenized, isFalse);
    expect(resolved, isFalse);

    // Background pass finishes lines 1..2; line 3 is still heuristic, so
    // `isTokenized` must stay false and waiter must remain pending.
    responses.add(
      TextMateTokens(openReq.documentId, openReq.versionId, [
        (1, dummy(12)),
        (2, dummy(12)),
      ], heuristic: false),
    );
    await Future<void>.delayed(Duration.zero);
    expect(doc.isTokenized, isFalse);
    expect(resolved, isFalse);

    // Exact background pass reaches line 3 with identical token bytes:
    // heuristic flag clears and waiter resolves immediately.
    responses.add(
      TextMateTokens(openReq.documentId, openReq.versionId, [
        (3, dummy(12)),
      ], heuristic: false),
    );
    await waiter.timeout(const Duration(seconds: 1));
    expect(doc.isTokenized, isTrue);
    expect(resolved, isTrue);
  });
}

class _FakeTextMateChannel implements TextMateWorkerChannel {
  _FakeTextMateChannel(this._responses, {required this.onSend});

  final StreamController<TextMateResponse> _responses;
  final void Function(TextMateRequest request) onSend;

  @override
  void send(TextMateRequest request) => onSend(request);

  @override
  Stream<TextMateResponse> get responses => _responses.stream;

  @override
  void dispose() {}
}
