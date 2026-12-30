import 'dart:convert';
import 'dart:io';

import 'package:baocode/icons/editor_icons.dart';
import 'package:baocode/kernel/plugins/plugin_icon_io.dart'
    show isMonochromeSvg;
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/editor_launcher.dart';
import 'package:baocode/workspace/open_in_editor_button.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

const _maxIconBytes = 64 * 1024;

void main() {
  group('EditorIcons SVG assets', () {
    test('every bundled editor SVG is valid, colorful, and compiles without warnings', () {
      final dir = Directory('assets/editor_icons');
      expect(dir.existsSync(), isTrue);

      final diskPaths = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.svg'))
          .map((f) => f.path.replaceAll('\\', '/'))
          .toSet();
      expect(diskPaths, equals(EditorIcons.allAssets.toSet()));

      for (final assetPath in EditorIcons.allAssets) {
        final file = File(assetPath);
        expect(file.existsSync(), isTrue, reason: 'Missing $assetPath');
        final bytes = file.readAsBytesSync();
        expect(
          bytes.length,
          inInclusiveRange(1, _maxIconBytes),
          reason: '$assetPath exceeds 64 KB (${bytes.length} B)',
        );

        final xml = utf8.decode(bytes);
        expect(
          RegExp(r'\bviewBox="[^"]+"').hasMatch(xml),
          isTrue,
          reason: '$assetPath must declare an explicit viewBox',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<foreignObject\b', caseSensitive: false))),
          reason: '$assetPath must not contain <foreignObject>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<script\b', caseSensitive: false))),
          reason: '$assetPath must not contain <script>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<style\b', caseSensitive: false))),
          reason: '$assetPath should inline styles instead of <style>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<filter\b', caseSensitive: false))),
          reason: '$assetPath must not contain <filter>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'data:image/', caseSensitive: false))),
          reason: '$assetPath must not embed raster data URLs',
        );
        expect(
          isMonochromeSvg(xml),
          isFalse,
          reason: '$assetPath must use explicit colors',
        );

        final instructions = vgc.parseWithoutOptimizers(
          xml,
          key: assetPath,
          warningsAsErrors: true,
        );
        expect(
          instructions.width > 0 && instructions.height > 0,
          isTrue,
          reason: '$assetPath compiled with non-positive dimensions',
        );
        expect(
          instructions.paths.length + instructions.vertices.length,
          greaterThan(0),
          reason: '$assetPath compiled with empty vector output',
        );
        expect(
          instructions.images,
          isEmpty,
          reason: '$assetPath must not compile raster images',
        );

        final encoded = vgc.encodeSvg(
          xml: xml,
          debugName: assetPath,
          enableClippingOptimizer: false,
          enableMaskingOptimizer: false,
          enableOverdrawOptimizer: false,
          warningsAsErrors: true,
        );
        expect(encoded, isNotEmpty, reason: '$assetPath encoded empty bytes');
      }
    });

    test('resolves assets for every external Editor across brightness and platform', () {
      final all = EditorIcons.allAssets.toSet();
      final used = <String>{EditorIcons.copyPathAsset};
      for (final editor in Editor.values) {
        for (final brightness in Brightness.values) {
          for (final isWindows in [false, true]) {
            final asset = EditorIcons.assetFor(
              editor,
              brightness: brightness,
              isWindows: isWindows,
            );
            if (editor == Editor.fastIde) {
              expect(asset, isNull);
            } else {
              expect(asset, isNotNull);
              expect(all, contains(asset));
              used.add(asset!);
            }
          }
        }
      }
      expect(used, equals(all));

      expect(
        EditorIcons.assetFor(
          Editor.folder,
          brightness: Brightness.dark,
          isWindows: false,
        ),
        'assets/editor_icons/finder.svg',
      );
      expect(
        EditorIcons.assetFor(
          Editor.folder,
          brightness: Brightness.dark,
          isWindows: true,
        ),
        'assets/editor_icons/file-explorer.svg',
      );
      expect(
        EditorIcons.assetFor(
          Editor.terminal,
          brightness: Brightness.dark,
          isWindows: false,
        ),
        'assets/editor_icons/terminal.svg',
      );
      expect(
        EditorIcons.assetFor(
          Editor.terminal,
          brightness: Brightness.dark,
          isWindows: true,
        ),
        'assets/editor_icons/windows-terminal.svg',
      );
      expect(
        EditorIcons.assetFor(
          Editor.cursor,
          brightness: Brightness.light,
          isWindows: false,
        ),
        'assets/editor_icons/cursor.svg',
      );
      expect(
        EditorIcons.assetFor(
          Editor.cursor,
          brightness: Brightness.dark,
          isWindows: false,
        ),
        'assets/editor_icons/cursor-dark.svg',
      );
    });
  });

  group('OpenInEditorButton', () {
    Future<Workspace> pumpButton(
      WidgetTester tester, {
      required Brightness brightness,
    }) async {
      final workspace = Workspace();
      const project = Project('demo', '/tmp/demo-project');
      addTearDown(workspace.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme().copyWith(brightness: brightness),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ListenableBuilder(
                  listenable: workspace,
                  builder: (context, _) => OpenInEditorButton(
                    workspace: workspace,
                    project: project,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return workspace;
    }

    testWidgets(
      'keeps codicon for Fast Ide and renders colorful SVGs for other editors on macOS (dark & light)',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final svgEditorCount = Editor.availableEditors
            .where((e) => e != Editor.fastIde)
            .length;
        for (final brightness in Brightness.values) {
          final workspace = await pumpButton(tester, brightness: brightness);

          // Split button keeps the original Codicons.window icon for Fast Ide.
          expect(find.byIcon(Codicons.window), findsOneWidget);
          expect(find.byType(EditorIcon), findsNothing);

          // Open dropdown menu.
          await tester.tap(
            find.bySemanticsLabel(
              lookupAppLocalizations(const Locale('zh')).workspaceChooseEditor,
            ),
          );
          await tester.pumpAndSettle();

          // Fast Ide uses Codicons.window in both split button and menu; all
          // other macOS editors + Copy path render full-color SVGs.
          expect(find.byIcon(Codicons.window), findsNWidgets(2));
          expect(find.byType(EditorIcon), findsNWidgets(svgEditorCount));
          expect(find.byType(CopyPathIcon), findsOneWidget);
          expect(find.byType(SvgPicture), findsNWidgets(svgEditorCount + 1));
          expect(tester.takeException(), isNull);

          // Selecting Cursor updates the split button icon to Editor.cursor.
          await tester.tap(find.text('Cursor'));
          await tester.pumpAndSettle();
          expect(workspace.preferredEditor, Editor.cursor);
          final updated = tester.widget<EditorIcon>(find.byType(EditorIcon));
          expect(updated.editor, Editor.cursor);
        }
      },
    );

    testWidgets(
      'uses Windows File Explorer and Windows Terminal icons on Windows',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        await pumpButton(tester, brightness: Brightness.dark);

        await tester.tap(
          find.bySemanticsLabel(
            lookupAppLocalizations(const Locale('zh')).workspaceChooseEditor,
          ),
        );
        await tester.pumpAndSettle();

        final svgEditorCount = Editor.availableEditors
            .where((e) => e != Editor.fastIde)
            .length;
        expect(Editor.availableEditors, isNot(contains(Editor.xcode)));
        expect(find.byIcon(Codicons.window), findsNWidgets(2));
        expect(find.byType(EditorIcon), findsNWidgets(svgEditorCount));
        expect(find.byType(CopyPathIcon), findsOneWidget);

        // Verify resolved Windows SVG asset paths in rendered SvgPicture widgets.
        final assets = tester
            .widgetList<SvgPicture>(find.byType(SvgPicture))
            .map((w) => (w.bytesLoader as SvgAssetLoader).assetName)
            .toList();
        expect(assets, contains('assets/editor_icons/file-explorer.svg'));
        expect(assets, contains('assets/editor_icons/windows-terminal.svg'));
        expect(assets, isNot(contains('assets/editor_icons/finder.svg')));
        expect(assets, isNot(contains('assets/editor_icons/terminal.svg')));
        expect(assets, contains('assets/editor_icons/copy-path.svg'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Copy path menu item copies project path to clipboard',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await pumpButton(tester, brightness: Brightness.light);

        final l10n = lookupAppLocalizations(const Locale('zh'));
        await tester.tap(find.bySemanticsLabel(l10n.workspaceChooseEditor));
        await tester.pumpAndSettle();

        await tester.tap(find.text(l10n.workspaceCopyPath));
        await tester.pumpAndSettle();

        expect(copied, '/tmp/demo-project');
      },
    );
  });
}
