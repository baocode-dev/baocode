import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../ide/ide_hover.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../selection/chat_selection.dart' show ChatSelectionItemScope;
import '../side_panel/file_link_menu.dart';
import 'hover_builder.dart';

/// Lucide's icons it shows.
const _copyIcon = 'assets/icons/lucide-copy.svg';
const _checkIcon = 'assets/icons/lucide-check.svg';

/// A faint icon that copies [text], a check for a moment after: a reply's,
/// say, or a picture's prompt. [tooltip] says what it copies.
///
/// When [onCopyAsImage] is provided, a right click opens a context menu to
/// copy the rendered reply as an image.
class CopyButton extends StatefulWidget {
  const CopyButton({
    super.key,
    required this.text,
    required this.tooltip,
    this.onCopyAsImage,
  });

  final String text;
  final String tooltip;

  /// Copies this item as a rendered image; returns whether the copy succeeded.
  final Future<bool> Function(BuildContext context)? onCopyAsImage;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;
  bool _copyingImage = false;
  Timer? _copiedTimer;

  void _markCopied() {
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.text)));
    _markCopied();
  }

  Future<void> _copyAsImage() async {
    final copyAsImage = widget.onCopyAsImage;
    if (copyAsImage == null || _copyingImage || !mounted) return;
    _copyingImage = true;
    try {
      final copied = await copyAsImage(context);
      if (copied && mounted) _markCopied();
    } finally {
      _copyingImage = false;
    }
  }

  Future<void> _showMenu(BuildContext menuContext, Offset position) =>
      showIdeMenu(
        menuContext,
        position: position,
        entries: [
          IdeMenuAction(
            menuContext.l10n.turnCopyAsImage,
            enabled: !_copyingImage,
            onSelected: () => unawaited(_copyAsImage()),
          ),
        ],
      );

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasImageMenu = widget.onCopyAsImage != null;
    final inHistory = ChatSelectionItemScope.maybeOf(context) != null;
    Widget button = IdeHover(
      message: _copied ? context.l10n.turnCopied : widget.tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: _copy,
          onSecondaryTapDown: hasImageMenu && !inHistory
              ? (details) =>
                    unawaited(_showMenu(context, details.globalPosition))
              : null,
          behavior: HitTestBehavior.opaque,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered,
            padding: const EdgeInsets.all(3),
            borderRadius: BorderRadius.circular(4),
            fallbackDecoration: BoxDecoration(
              color: hovered ? AppColors.hover : null,
              borderRadius: BorderRadius.circular(4),
            ),
            child: SvgPicture.asset(
              _copied ? _checkIcon : _copyIcon,
              width: 13,
              height: 13,
              colorFilter: ColorFilter.mode(
                hovered || _copied
                    ? (ThemeSurfaceStyle.current != null
                          ? AppColors.textPrimary
                          : AppColors.text)
                    : AppColors.textFaint,
                BlendMode.srcIn,
              ),
            ),
          ),
        ),
      ),
    );
    if (hasImageMenu && inHistory) {
      button = FileLinkMenuRegion(
        menu: _CopyButtonMenu(_showMenu),
        child: button,
      );
    }
    return button;
  }
}

class _CopyButtonMenu implements ChatItemMenu {
  const _CopyButtonMenu(this._show);

  final Future<void> Function(BuildContext context, Offset position) _show;

  @override
  Future<void> show(BuildContext context, Offset position) =>
      _show(context, position);
}
