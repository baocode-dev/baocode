import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../platform/app_platform.dart';
import '../workspace/editor_launcher.dart';

/// Full-color SVG assets for the "Open in ..." editor split button and menu,
/// kept in `assets/editor_icons/`.
///
/// Icons whose light artwork loses contrast on dark surfaces provide a
/// `-dark.svg` variant chosen automatically from [Theme.of].
abstract final class EditorIcons {
  static const _dir = 'assets/editor_icons';

  static const copyPathAsset = '$_dir/copy-path.svg';

  /// Every bundled SVG asset under `assets/editor_icons/`.
  static const allAssets = <String>[
    '$_dir/vscode.svg',
    '$_dir/cursor.svg',
    '$_dir/cursor-dark.svg',
    '$_dir/zed.svg',
    '$_dir/zed-dark.svg',
    '$_dir/winc.svg',
    '$_dir/winc-dark.svg',
    '$_dir/xcode.svg',
    '$_dir/finder.svg',
    '$_dir/file-explorer.svg',
    '$_dir/terminal.svg',
    '$_dir/windows-terminal.svg',
    copyPathAsset,
  ];

  /// Asset path for [editor] under [brightness] and platform [isWindows], or
  /// `null` for editors that keep their monochrome codicon ([Editor.fastIde]).
  static String? assetFor(
    Editor editor, {
    required Brightness brightness,
    bool? isWindows,
  }) {
    final dark = brightness == Brightness.dark;
    final windows = isWindows ?? AppPlatform.isWindows;
    return switch (editor) {
      Editor.fastIde => null,
      Editor.vscode => '$_dir/vscode.svg',
      Editor.cursor => dark ? '$_dir/cursor-dark.svg' : '$_dir/cursor.svg',
      Editor.zed => dark ? '$_dir/zed-dark.svg' : '$_dir/zed.svg',
      Editor.winc => dark ? '$_dir/winc-dark.svg' : '$_dir/winc.svg',
      Editor.xcode => '$_dir/xcode.svg',
      Editor.folder => windows ? '$_dir/file-explorer.svg' : '$_dir/finder.svg',
      Editor.terminal =>
        windows ? '$_dir/windows-terminal.svg' : '$_dir/terminal.svg',
    };
  }
}

/// Icon for an [Editor]: full-color SVG for external editors/tools (switching
/// automatically between light/dark variants and macOS/Windows system icons),
/// and [Editor.icon] for [Editor.fastIde].
class EditorIcon extends StatelessWidget {
  const EditorIcon(
    this.editor, {
    super.key,
    this.size = 16,
    this.color,
    this.isWindows,
  });

  final Editor editor;
  final double size;

  /// Foreground color used when [editor] renders a codicon ([Editor.fastIde]).
  final Color? color;

  /// Overrides [AppPlatform.isWindows] when non-null (useful in previews/tests).
  final bool? isWindows;

  @override
  Widget build(BuildContext context) {
    final asset = EditorIcons.assetFor(
      editor,
      brightness: Theme.of(context).brightness,
      isWindows: isWindows,
    );
    if (asset == null) {
      return Icon(editor.icon, size: size, color: color);
    }
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: SvgPicture.asset(
          asset,
          width: size,
          height: size,
          fit: BoxFit.contain,
        ),
      ),
    );
  }
}

/// Full-color clipboard SVG icon paired with the "Copy path" menu action.
class CopyPathIcon extends StatelessWidget {
  const CopyPathIcon({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Center(
      child: SvgPicture.asset(
        EditorIcons.copyPathAsset,
        width: size,
        height: size,
        fit: BoxFit.contain,
      ),
    ),
  );
}
