// The IDE editor highlights with VS Code's TextMate grammars in the
// default color theme where it can, and with Monarch where it cannot: when
// no worker starts (the web, no native Oniguruma).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/monaco/flutter/editor_surface.dart';
import 'package:bao_editor/textmate/textmate_syntax.dart';
import 'package:bao_editor/textmate/textmate_worker.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_editor.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/lsp/lsp_protocol.dart';

import '../../lsp_ui/fake_language_features.dart';

import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:path/path.dart' as p;

import '../../workbench/fake_files.dart';

class _MemoryFiles with ReadWriteOnlyFiles implements IdeFileService {
  _MemoryFiles(this.contents);

  final Map<String, String> contents;

  @override
  Future<List<IdeFile>> list(String directory) async => [];

  @override
  Future<String> read(String path, {bool force = false}) async =>
      contents[path]!;

  @override
  Future<void> write(String path, String text, {String? expectedText}) async =>
      contents[path] = text;
}

final _root = p.absolute(p.join(p.separator, 'textmate-project'));

/// Opens [name] holding [text] in the native editor.
Future<IdeWorkspace> _open(
  WidgetTester tester,
  String name,
  String text,
) async {
  final path = p.join(_root, name);
  final workspace = IdeWorkspace(_root, files: _MemoryFiles({path: text}));
  addTearDown(workspace.dispose);
  await workspace.open(path);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: IdeEditor(
          workspace: workspace,
          active: workspace.active!,
          nativeEditorEnabled: true,
          onError: (error) => fail('Unexpected editor error: $error'),
          onLspStatus: (_) {},
          onPositionChanged: (_) {},
        ),
      ),
    ),
  );
  return workspace;
}

EditorSurface _surface(WidgetTester tester) =>
    tester.widget<EditorSurface>(find.byType(EditorSurface));

/// The painted spans of one-based [line], once every line has some.
Future<List<TextSpan>> _line(WidgetTester tester, int line) async {
  for (var i = 0; i < 40; i++) {
    final spans = _surface(tester).styledLines?[line];
    if (spans != null && spans.isNotEmpty) return spans;
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('Line $line was never highlighted');
}

/// What TextMate makes of [code] outside the editor, in the default theme.
Future<List<List<TextSpan>>> _textMate(
  WidgetTester tester,
  String language,
  String code,
) async {
  final syntax = TextMateSyntax(
    themes: WorkbenchThemeService.instance,
    launch: () async => TextMateInProcessWorker.create(),
  );
  try {
    return (await tester.runAsync(() => syntax.colorize(language, code)))!;
  } finally {
    syntax.dispose();
  }
}

Color? _colorOf(List<TextSpan> spans, String text) =>
    spans.firstWhere((span) => span.text == text).style?.color;

void main() {
  testWidgets(
    'virtual Java source is highlighted without treating its URI as a file',
    (tester) async {
      const source = LspVirtualDocument(
        path: 'baocode-lsp://sources-1/0/BigDecimal.java',
        uri: 'jdt://contents/java.base/java.math/BigDecimal.class',
        name: 'BigDecimal.java',
      );
      const code = 'public class BigDecimal {\n  private int value = 42;\n}\n';
      final languages = FakeVirtualLanguageFeatures({source: code});
      final workspace = IdeWorkspace(
        _root,
        files: _MemoryFiles({}),
        languages: languages,
      );
      addTearDown(() {
        workspace.dispose();
        languages.dispose();
      });
      await workspace.open(source.path);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IdeEditor(
              workspace: workspace,
              active: workspace.active!,
              nativeEditorEnabled: true,
              onError: (error) =>
                  fail('Unexpected virtual source error: $error'),
              onLspStatus: (_) {},
              onPositionChanged: (_) {},
            ),
          ),
        ),
      );
      final expected = await _textMate(tester, 'java', code);
      for (var line = 1; line <= 3; line++) {
        final spans = await _line(tester, line);
        expect(
          [for (final span in spans) (span.text, span.style?.color)],
          [
            for (final span in expected[line - 1])
              (span.text, span.style?.color),
          ],
        );
      }
      expect(_surface(tester).readOnly, isTrue);
    },
  );

  testWidgets('TypeScript is highlighted by TextMate in Dark 2026', (
    tester,
  ) async {
    const code = 'class A {\n  s = "text"; // note\n}\n';
    await _open(tester, 'a.ts', code);
    final expected = await _textMate(tester, 'typescript', code);
    for (var line = 1; line <= 3; line++) {
      final spans = await _line(tester, line);
      expect(
        [for (final span in spans) (span.text, span.style?.color)],
        [for (final span in expected[line - 1]) (span.text, span.style?.color)],
        reason: 'line $line',
      );
    }
    final surface = _surface(tester);
    // Dark 2026's `editor.background` and `editor.foreground`.
    expect(surface.backgroundColor, const Color(0xFF121314));
    expect(surface.style.color, const Color(0xFFBBBEBF));
  });

  // Each file as VS Code colors it, embedded languages included.
  const files = {
    'a.py': ('python', 'def f(x):\n    return "s" + str(x)  # c\n'),
    'README.md': (
      'markdown',
      '# Title\n\n```ts\nconst a: number = 1;\n```\n\n*em* `code`\n',
    ),
    'index.html': (
      'html',
      '<style>\nbody { color: red; }\n</style>\n'
          '<script>\nlet x = 1;\n</script>\n<p class="a">t</p>\n',
    ),
    'package.json': ('json', '{\n  "name": "x",\n  "n": 1\n}\n'),
    'main.rs': ('rust', 'fn main() {\n    let s = "x"; // c\n}\n'),
  };
  for (final MapEntry(key: name, value: (language, code)) in files.entries) {
    testWidgets('$name is highlighted by TextMate as $language', (
      tester,
    ) async {
      await _open(tester, name, code);
      final expected = await _textMate(tester, language, code);
      for (final (index, line) in expected.indexed) {
        if (line.isEmpty) continue;
        final spans = await _line(tester, index + 1);
        expect(
          [for (final span in spans) (span.text, span.style)],
          [for (final span in line) (span.text, span.style)],
          reason: '$name line ${index + 1}',
        );
      }
    });
  }

  testWidgets('code blocks in Markdown take their language\'s colors', (
    tester,
  ) async {
    await _open(tester, 'b.md', '```ts\nconst a = 1;\n```\n');
    final typescript = await _textMate(tester, 'typescript', 'const a = 1;');
    final spans = await _line(tester, 2);
    expect(_colorOf(spans, 'const'), _colorOf(typescript.single, 'const'));
    expect(_colorOf(spans, '1'), _colorOf(typescript.single, '1'));
  });

  testWidgets('edits recolor the lines they affect', (tester) async {
    await _open(tester, 'b.ts', 'let a = 1;\nlet b = 2;\n');
    final keyword = _colorOf(await _line(tester, 2), 'let');
    final controller = tester
        .widget<EditorSurface>(find.byType(EditorSurface))
        .controller;
    // Opening a block comment on line 1 turns line 2 into a comment.
    controller
      ..select(0, 0)
      ..replaceSelection('/*');
    await tester.pump();
    // Until the worker answers, the edited line keeps its tokens, stretched
    // over the insertion (`ContiguousTokensEditing.insert`).
    final edited = _surface(tester).styledLines![1]!;
    expect(edited.first.text, '/*let');
    expect(edited.first.style?.color, keyword);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final line2 = await _line(tester, 2);
    expect(line2.map((span) => span.text).join(), 'let b = 2;');
    expect(line2.first.style?.color, isNot(keyword));
    expect(
      line2.map((span) => span.style?.color).toSet(),
      hasLength(1),
      reason: 'all comment',
    );
  });

  testWidgets('without a worker Monarch highlights in the old colors', (
    tester,
  ) async {
    final launcher = textMateWorkerLauncher;
    textMateWorkerLauncher = () async => null;
    addTearDown(() => textMateWorkerLauncher = launcher);
    await _open(tester, 'c.ts', 'class A {}');
    final spans = await _line(tester, 1);
    // Monaco's vs-dark keyword color.
    expect(_colorOf(spans, 'class'), const Color(0xff569cd6));
    expect(_surface(tester).backgroundColor, AppColors.code);
  });

  testWidgets('Vue SFC comments match template, script, css and scss blocks', (
    tester,
  ) async {
    const vue = '''
<template>
  <p :class="{ active: count > 0 }">{{ count * 2 }}</p>
</template>

<script setup lang="ts">
const count = 1;
const doubled = count * 2;
</script>

<style scoped>
.active {
  color: red;
}
</style>

<style scoped lang="scss">
.active {
  margin: 8px;
}
</style>
''';
    await _open(tester, 'App.vue', vue);
    // Wait for TextMate to tokenize all blocks of the Vue SFC.
    await _line(tester, 19);
    final controller = _surface(tester).controller;

    String lineText(int line) {
      final snap = controller.document.snapshot;
      return snap.text.substring(
        snap.lineStarts[line - 1],
        snap.contentEnds[line - 1],
      );
    }

    int offsetOf(String snippet) {
      final idx = controller.value.text.indexOf(snippet);
      expect(idx, isNonNegative, reason: 'missing $snippet');
      return idx;
    }

    // <template>: cursor inside `{{ count * 2 }}` still toggles HTML `<!-- -->`.
    final interp = offsetOf('count * 2');
    controller.select(interp, interp);
    expect(controller.toggleLineComment(), isTrue);
    expect(
      lineText(2),
      '  <!-- <p :class="{ active: count > 0 }">{{ count * 2 }}</p> -->',
    );
    expect(controller.toggleLineComment(), isTrue);
    expect(
      lineText(2),
      '  <p :class="{ active: count > 0 }">{{ count * 2 }}</p>',
    );

    // <script setup lang="ts">: multi-line toggle uses `//`.
    final scriptStart = offsetOf('const count = 1;');
    final scriptEnd = offsetOf('const doubled = count * 2;') + 5;
    controller.select(scriptStart, scriptEnd);
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(6), '// const count = 1;');
    expect(lineText(7), '// const doubled = count * 2;');
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(6), 'const count = 1;');
    expect(lineText(7), 'const doubled = count * 2;');

    // <script setup lang="ts">: block comment uses `/* */`.
    final countStart = offsetOf('count = 1');
    controller.select(countStart, countStart + 5);
    expect(controller.toggleBlockComment(), isTrue);
    expect(lineText(6), 'const /* count */ = 1;');
    expect(controller.toggleBlockComment(), isTrue);
    expect(lineText(6), 'const count = 1;');

    // <style scoped> (CSS): line comment falls back to `/* */`.
    final cssPos = offsetOf('color: red;');
    controller.select(cssPos, cssPos);
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(12), '  /* color: red; */');
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(12), '  color: red;');

    // <style scoped lang="scss">: line comment uses `//`.
    final scssPos = offsetOf('margin: 8px;');
    controller.select(scssPos, scssPos);
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(18), '  // margin: 8px;');
    expect(controller.toggleLineComment(), isTrue);
    expect(lineText(18), '  margin: 8px;');
  });

  testWidgets('Vue file still comments when TextMate worker is unavailable', (
    tester,
  ) async {
    final launcher = textMateWorkerLauncher;
    textMateWorkerLauncher = () async => null;
    addTearDown(() => textMateWorkerLauncher = launcher);
    await _open(
      tester,
      'Fallback.vue',
      '<template>\n  <div>hi</div>\n</template>\n',
    );
    // Allow _loadLanguageConfiguration async load to finish.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final controller = _surface(tester).controller;
    final div = controller.value.text.indexOf('<div>');
    controller.select(div, div);
    expect(controller.toggleLineComment(), isTrue);
    expect(
      controller.value.text,
      '<template>\n  <!-- <div>hi</div> -->\n</template>\n',
    );
    expect(controller.toggleLineComment(), isTrue);
    expect(controller.value.text, '<template>\n  <div>hi</div>\n</template>\n');
  });

  testWidgets('TOML files comment with #', (tester) async {
    await _open(
      tester,
      'Cargo.toml',
      'title = "demo"\n\n[dependencies]\nserde = "1"\n',
    );
    await _line(tester, 1);
    // Allow _loadLanguageConfiguration async load to finish.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final controller = _surface(tester).controller;
    final serde = controller.value.text.indexOf('serde');
    controller.select(serde, serde);
    expect(
      controller.languageConfiguration?.comments?.lineComment?.comment,
      '#',
    );
    expect(controller.toggleLineComment(), isTrue);
    expect(
      controller.value.text,
      'title = "demo"\n\n[dependencies]\n# serde = "1"\n',
    );
    expect(controller.toggleLineComment(), isTrue);
    expect(
      controller.value.text,
      'title = "demo"\n\n[dependencies]\nserde = "1"\n',
    );

    await tester.tap(find.byType(EditorSurface));
    await tester.pump();
    controller.select(serde, serde);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(
      controller.value.text,
      'title = "demo"\n\n[dependencies]\n# serde = "1"\n',
    );
  });

  testWidgets('TOML files still comment when the TextMate worker is down', (
    tester,
  ) async {
    final launcher = textMateWorkerLauncher;
    textMateWorkerLauncher = () async => null;
    addTearDown(() => textMateWorkerLauncher = launcher);
    await _open(tester, 'Cargo.toml', 'title = "demo"\n');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final controller = _surface(tester).controller;
    controller.select(0, 0);
    expect(controller.toggleLineComment(), isTrue);
    expect(controller.value.text, '# title = "demo"\n');
  });
}
