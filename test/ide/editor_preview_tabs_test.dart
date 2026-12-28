import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/ide/editor_preview.dart';
import 'package:baocode/ide/ide_explorer.dart';
import 'package:baocode/ide/ide_tab_bar.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/services/editors.dart';
import 'package:baocode/ide/workbench/services.dart';
import 'package:baocode/settings/pages/general_page.dart';
import 'package:baocode/settings/pages/settings_widgets.dart'
    show SettingsSwitchRow;

import 'workbench/fake_files.dart';

class _DelayedReadFiles extends TreeFiles {
  _DelayedReadFiles(super.contents);

  final Map<String, Completer<String>> pending = {};

  @override
  Future<String> read(String path, {bool force = false}) {
    final completer = pending[path];
    if (completer != null) return completer.future;
    return super.read(path, force: force);
  }
}

Finder _file(String name) =>
    find.descendant(of: find.byType(IdeExplorer), matching: find.text(name));

Finder _tab(String name) =>
    find.descendant(of: find.byType(IdeTabBar), matching: find.text(name));

List<String> _tabNames(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(of: find.byType(IdeTabBar), matching: find.byType(Text)),
  ))
    if (text.textSpan != null) text.textSpan!.toPlainText(),
];

FontStyle? _tabStyle(WidgetTester tester, String name) =>
    tester.widget<Text>(_tab(name)).textSpan?.style?.fontStyle;

/// [WidgetTester.tap] stamps every pointer at zero, so two taps on one row
/// are always a double click. Single opens step the stamp past that window.
Duration _clickAt = Duration.zero;

Future<void> _open(WidgetTester tester, String name) async {
  final gesture = await tester.createGesture();
  final location = tester.getCenter(_file(name));
  await gesture.down(location, timeStamp: _clickAt);
  await gesture.up(timeStamp: _clickAt);
  _clickAt += kDoubleTapTimeout + const Duration(milliseconds: 50);
  await tester.pumpAndSettle();
}

Future<void> _doubleTapFile(WidgetTester tester, String name) async {
  await tester.tap(_file(name));
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(_file(name));
  await tester.pumpAndSettle();
}

Future<void> _doubleTapTab(WidgetTester tester, String name) async {
  final position = tester.getCenter(_tab(name));
  await tester.tapAt(position, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tapAt(position, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
}

void main() {
  const files = {'a.dart': 'a', 'b.dart': 'b', 'c.dart': 'c', 'd.dart': 'd'};

  setUp(() {
    EditorPreview.on.value = true;
    _clickAt = Duration.zero;
  });
  tearDown(() => EditorPreview.on.value = true);

  testWidgets('clicking A then B then C leaves only C as a preview', (
    tester,
  ) async {
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();

    await _open(tester, 'a.dart');
    await _open(tester, 'a.dart');
    expect(_tabNames(tester), ['a.dart']);
    expect(workspace.documents.single.preview, isTrue);

    await _open(tester, 'b.dart');
    await _open(tester, 'c.dart');
    expect(_tabNames(tester), ['c.dart']);
    expect(workspace.documents.single.preview, isTrue);
    expect(workspace.active!.path, inRoot('c.dart'));
    expect(_tabStyle(tester, 'c.dart'), FontStyle.italic);
  });

  testWidgets('double-clicking a file name pins its preview', (tester) async {
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();

    await _doubleTapFile(tester, 'a.dart');
    expect(workspace.documents.single.preview, isFalse);
    expect(workspace.active!.path, inRoot('a.dart'));
    expect(_tabStyle(tester, 'a.dart'), isNull);

    await _open(tester, 'b.dart');
    expect(_tabNames(tester), ['a.dart', 'b.dart']);
    expect(workspace.documents.map((doc) => doc.preview), [false, true]);
  });

  testWidgets('pinning a preview keeps it when the next file opens', (
    tester,
  ) async {
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();

    await _open(tester, 'c.dart');
    await _doubleTapTab(tester, 'c.dart');
    expect(workspace.active!.preview, isFalse);
    expect(_tabStyle(tester, 'c.dart'), isNull);

    await _open(tester, 'd.dart');
    expect(_tabNames(tester), ['c.dart', 'd.dart']);
    expect(workspace.documents.map((doc) => doc.preview), [false, true]);
    expect(workspace.active!.path, inRoot('d.dart'));
    expect(_tabStyle(tester, 'c.dart'), isNull);
    expect(_tabStyle(tester, 'd.dart'), FontStyle.italic);
  });

  testWidgets('an already-open tab is selected and not demoted', (
    tester,
  ) async {
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();
    final editors = WorkbenchScope.of(tester.element(find.byType(IdeExplorer)))
        .get<EditorService>();

    await editors.open(inRoot('a.dart'));
    await tester.pumpAndSettle();
    expect(workspace.active!.preview, isFalse);

    await _open(tester, 'a.dart');
    expect(workspace.documents.single.preview, isFalse);
    expect(workspace.active!.path, inRoot('a.dart'));
    expect(_tabStyle(tester, 'a.dart'), isNull);

    await _open(tester, 'b.dart');
    await _open(tester, 'b.dart');
    expect(_tabNames(tester), ['a.dart', 'b.dart']);
    expect(workspace.documents.map((doc) => doc.preview), [false, true]);
    expect(workspace.active!.path, inRoot('b.dart'));

    // Opening an existing preview without the preview flag pins it.
    await editors.open(inRoot('b.dart'));
    await tester.pumpAndSettle();
    expect(workspace.documents[1].preview, isFalse);
    await _open(tester, 'c.dart');
    expect(_tabNames(tester), ['a.dart', 'b.dart', 'c.dart']);
    expect(workspace.documents.map((doc) => doc.preview), [false, false, true]);
  });

  testWidgets('preview off leaves explorer opens as normal tabs', (
    tester,
  ) async {
    EditorPreview.on.value = false;
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();

    await _open(tester, 'a.dart');
    await _open(tester, 'b.dart');
    expect(_tabNames(tester), ['a.dart', 'b.dart']);
    expect(workspace.documents.every((doc) => !doc.preview), isTrue);
    expect(_tabStyle(tester, 'a.dart'), isNull);
    expect(_tabStyle(tester, 'b.dart'), isNull);
  });

  testWidgets('a dirty preview is not replaced', (tester) async {
    final workspace = await pumpWorkbench(tester, files);
    await tester.pumpAndSettle();

    await _open(tester, 'a.dart');
    final preview = workspace.active!;
    preview.savedText = 'unsaved';
    expect(preview.preview, isTrue);
    expect(preview.dirty, isTrue);

    await _open(tester, 'b.dart');
    expect(_tabNames(tester), ['a.dart', 'b.dart']);
    expect(workspace.documents.first.preview, isTrue);
    expect(workspace.documents.first.dirty, isTrue);
    expect(workspace.documents.last.preview, isTrue);

    // An edit pins the dirty preview, and the next file keeps it.
    workspace.edit(preview.path, 'changed');
    await tester.pump();
    expect(preview.preview, isFalse);
    expect(preview.dirty, isTrue);
    await _open(tester, 'c.dart');
    expect(_tabNames(tester), ['a.dart', 'c.dart']);
    expect(workspace.documents.map((doc) => doc.preview), [false, true]);
    expect(workspace.documents.first.path, preview.path);
  });

  testWidgets('double-clicking a slow file pins that file, not the prior tab', (
    tester,
  ) async {
    final delayed = _DelayedReadFiles({
      for (final MapEntry(:key, :value) in files.entries) inRoot(key): value,
    });
    final slowB = Completer<String>();
    delayed.pending[inRoot('b.dart')] = slowB;
    final workspace = await pumpWorkbench(tester, files, fileService: delayed);
    await tester.pumpAndSettle();

    await _open(tester, 'a.dart');
    expect(workspace.documents.single.path, inRoot('a.dart'));
    expect(workspace.documents.single.preview, isTrue);

    await tester.tap(_file('b.dart'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(_file('b.dart'));
    await tester.pump();
    // While b.dart's read is still in flight, a.dart must remain a preview.
    expect(workspace.documents.single.path, inRoot('a.dart'));
    expect(workspace.documents.single.preview, isTrue);

    slowB.complete('b');
    await tester.pumpAndSettle();
    expect(workspace.documents.map((doc) => doc.path), [
      inRoot('a.dart'),
      inRoot('b.dart'),
    ]);
    expect(workspace.documents[0].preview, isTrue);
    expect(workspace.documents[1].preview, isFalse);
    expect(workspace.active!.path, inRoot('b.dart'));
  });

  test('a superseded async preview open does not leak a second tab', () async {
    final delayed = _DelayedReadFiles({
      for (final MapEntry(:key, :value) in files.entries) inRoot(key): value,
    });
    final slowA = Completer<String>();
    delayed.pending[inRoot('a.dart')] = slowA;
    final workspace = IdeWorkspace(testRoot, files: delayed);
    addTearDown(workspace.dispose);

    final openA = workspace.open(inRoot('a.dart'), preview: true);
    final openB = workspace.open(inRoot('b.dart'), preview: true);
    await openB;
    expect(workspace.documents.map((doc) => doc.path), [inRoot('b.dart')]);
    expect(workspace.documents.single.preview, isTrue);

    slowA.complete('a');
    await openA;
    expect(workspace.documents.map((doc) => doc.path), [inRoot('b.dart')]);
    expect(workspace.documents.single.preview, isTrue);
    expect(workspace.active!.path, inRoot('b.dart'));
  });

  testWidgets('GeneralSettingsPage rebuilds when EditorPreview.on changes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    EditorPreview.on.value = true;
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: GeneralSettingsPage())),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Preview editors'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    bool switchValue() => tester
        .widget<SettingsSwitchRow>(
          find.byWidgetPredicate(
            (w) => w is SettingsSwitchRow && w.label == 'Preview editors',
          ),
        )
        .value;

    expect(switchValue(), isTrue);
    EditorPreview.on.value = false;
    await tester.pumpAndSettle();
    expect(switchValue(), isFalse);
    EditorPreview.on.value = true;
    await tester.pumpAndSettle();
    expect(switchValue(), isTrue);
  });
}
