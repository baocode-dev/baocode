import 'package:flutter/material.dart';

import '../chat/widgets/hover_builder.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import 'editor_launcher.dart';

/// The title bar's way from the IDE layout back to the chat: shares the lifted
/// surface and 4-stop vertical thickness border of the sidebar's New Chat
/// button (and [OpenInEditorButton]), 22px high as the header's other buttons.
class BackToChatButton extends StatefulWidget {
  const BackToChatButton({super.key, required this.onPressed, this.label});

  final VoidCallback onPressed;

  /// Back to Chat, by default.
  final String? label;

  @override
  State<BackToChatButton> createState() => _BackToChatButtonState();
}

class _BackToChatButtonState extends State<BackToChatButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final optical = ThemeSurfaceStyle.current != null;
    final labelText = widget.label ?? context.l10n.workspaceBackToChat;
    // Centered in its width, it would take the bar's height too.
    final constraints = BoxConstraints(
      minWidth: titleBarSwitchWidth(context),
      minHeight: 22,
      maxHeight: 22,
    );
    return Semantics(
      button: true,
      label: labelText,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final row = Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Codicons.commentDiscussion,
                size: optical ? 15 : 16,
                color: optical
                    ? (hovered ? AppColors.textPrimary : AppColors.textMuted)
                    : AppColors.text,
              ),
              SizedBox(width: optical ? 5 : 4),
              Text(
                labelText,
                style: TextStyle(
                  color: optical
                      ? (hovered ? AppColors.textPrimary : AppColors.textMuted)
                      : AppColors.text,
                  fontSize: 12,
                  height: 16 / 12,
                ),
              ),
            ],
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            child: optical
                ? AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    transform: Matrix4.translationValues(
                      0,
                      _pressed ? 0.5 : 0,
                      0,
                    ),
                    child: OpticalControlSurface(
                      tier: OpticalControlTier.glass,
                      hovered: hovered,
                      pressed: _pressed,
                      constraints: constraints,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: row,
                    ),
                  )
                : AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    transform: Matrix4.translationValues(
                      0,
                      _pressed ? 0.5 : 0,
                      0,
                    ),
                    constraints: constraints,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: ThicknessBorderDecoration.fromSurface(
                      color: ThicknessBorderDecoration.controlSurface(
                        background: AppColors.background,
                        isDark: isDark,
                        hovered: hovered,
                      ),
                      borderRadius: 6,
                      isDark: isDark,
                      emphasized: hovered,
                    ),
                    child: row,
                  ),
          );
        },
      ),
    );
  }
}

/// The chat's Open in Fast Ide button's chevron, with the line before it:
/// the room it takes beside the label.
const openInEditorChevronWidth = 1.0 + 3 + 14 + 4;

/// The least width of Back to Chat and of the chat's Open in Fast Ide, the
/// one in the other's place as the layout switches: room for either, so
/// neither moves.
double titleBarSwitchWidth(BuildContext context) {
  final l10n = context.l10n;
  final style = DefaultTextStyle.of(context).style
      .merge(const TextStyle(fontSize: 12, height: 16 / 12));
  double text(String label) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  // A border each side, then the padding, a 16px icon and 4px after it.
  const frame = 2 + 8 + 16 + 4;
  final back = frame + text(l10n.workspaceBackToChat) + 8;
  final open =
      frame +
      text(Editor.fastIde.localizedPlatformLabel(l10n)) +
      6 +
      openInEditorChevronWidth;
  return (back > open ? back : open).ceilToDouble();
}
