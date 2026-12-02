import 'package:flutter/material.dart';

import '../chat/floating/floating_placement.dart';
import '../chat/floating/hover_tooltip.dart';
import '../chat/widgets/hover_builder.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'window_controls.dart';

/// Title bar pin: keeps the window on top of other apps while [pinned].
/// Dimmed where the window cannot be (the web), saying so in its tooltip.
class PinWindowButton extends StatelessWidget {
  const PinWindowButton({
    super.key,
    required this.pinned,
    required this.onChanged,
  });

  final bool pinned;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = WindowControls.canKeepOnTop;
    // Pinned, a checked toggle (`inputOption.active*`); hovered, a toolbar's.
    final colors = themeColors;
    final activeBorder = pinned ? colors.get('inputOption.activeBorder') : null;
    final tooltip = !enabled
        ? context.l10n.workspaceKeepOnTopUnavailable
        : pinned
        ? context.l10n.workspaceUnpinWindow
        : context.l10n.workspacePinWindow;
    return HoverTooltip(
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      content: (_) => Text(tooltip),
      child: Semantics(
        button: true,
        enabled: enabled,
        toggled: pinned,
        label: tooltip,
        excludeSemantics: true,
        child: HoverBuilder(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          builder: (context, hovered) {
            final style = ThemeSurfaceStyle.current;
            final lit = enabled && (pinned || hovered);
            final radius = BorderRadius.circular(5);
            final box = AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: style != null
                    ? (pinned ? colors['inputOption.activeBackground'] : null)
                    : pinned
                    ? colors['inputOption.activeBackground']
                    : hovered && enabled
                    ? colors['toolbar.hoverBackground']
                    : Colors.transparent,
                gradient: style != null && !pinned && hovered && enabled
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          style.iconButtonHoverTop,
                          style.iconButtonHoverBottom,
                        ],
                      )
                    : null,
                border: activeBorder == null
                    ? null
                    : Border.all(color: activeBorder),
                borderRadius: radius,
              ),
              child: Icon(
                pinned ? Icons.push_pin : Icons.push_pin_outlined,
                size: 14,
                color: pinned
                    ? colors['inputOption.activeForeground']
                    : !enabled
                    ? AppColors.textFaint
                    : hovered
                    ? (style != null ? AppColors.textPrimary : AppColors.text)
                    : AppColors.textMuted,
              ),
            );
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? () => onChanged(!pinned) : null,
              child: style != null
                  ? OpticalHoverRim(
                      scale: SpecularScale.micro,
                      borderRadius: radius,
                      selected: pinned,
                      showInnerTopHighlight: lit,
                      innerTopHighlightColor: style.iconButtonInnerHighlight,
                      enabled: enabled,
                      child: box,
                    )
                  : box,
            );
          },
        ),
      ),
    );
  }
}
