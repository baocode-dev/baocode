import 'package:flutter/material.dart';

import '../chat/widgets/hover_builder.dart';
import '../ide/ide_button.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import 'editor_launcher.dart';

/// The title bar's way from the IDE layout back to the chat, filled in the
/// IDE's button color to stand out there, and 22px high as the header's
/// other buttons: in the IDE's own title bar (macOS), and in the header
/// Windows draws.
class BackToChatButton extends StatelessWidget {
  const BackToChatButton({super.key, required this.onPressed, this.label});

  final VoidCallback onPressed;

  /// Back to Chat, by default.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final text = label ?? context.l10n.workspaceBackToChat;
    if (style != null) {
      final radius = BorderRadius.circular(6);
      return ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: titleBarSwitchWidth(context),
          minHeight: 22,
          maxHeight: 22,
        ),
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) {
            final fg = hovered ? AppColors.textPrimary : AppColors.textMuted;
            final box = AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: hovered
                      ? [
                          style.glassButtonHoverTop,
                          style.glassButtonHoverBottom,
                        ]
                      : [style.glassButtonTop, style.glassButtonBottom],
                ),
                borderRadius: radius,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Codicons.commentDiscussion, size: 15, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    text,
                    style: TextStyle(color: fg, fontSize: 12, height: 16 / 12),
                  ),
                ],
              ),
            );
            return Semantics(
              button: true,
              label: text,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onPressed,
                child: OpticalHoverRim(
                  scale: SpecularScale.compact,
                  borderRadius: radius,
                  showStaticRim: true,
                  staticRimTopColor: const Color(0x1CFFFFFF),
                  staticRimBottomColor: const Color(0x0AFFFFFF),
                  showInnerTopHighlight: true,
                  outsetShadows: style.elev1Shadows,
                  child: box,
                ),
              ),
            );
          },
        ),
      );
    }
    return ConstrainedBox(
      // Centered in its width, it would take the bar's height too.
      constraints: BoxConstraints(
        minWidth: titleBarSwitchWidth(context),
        minHeight: 22,
        maxHeight: 22,
      ),
      child: IdeButton(
        icon: Codicons.commentDiscussion,
        label: text,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        expand: true,
        onPressed: onPressed,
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
