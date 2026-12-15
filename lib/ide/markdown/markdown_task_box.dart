import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// A task's box (`- [ ]`), as the app draws checkboxes (not Material's).
class MarkdownTaskBox extends StatelessWidget {
  const MarkdownTaskBox({
    super.key,
    required this.checked,
    required this.onChanged,
  });

  static const size = 14.0;

  final bool checked;

  /// Null where it may not be ticked.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final onChanged = this.onChanged;
    final style = ThemeSurfaceStyle.current;
    return Semantics(
      checked: checked,
      child: HoverBuilder(
        cursor: onChanged == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        builder: (context, hovered) {
          final radius = BorderRadius.circular(style != null ? 4 : 3.5);
          final activeHover = hovered && onChanged != null;
          final box = Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: checked ? AppColors.accent : colors['checkbox.background'],
              border: Border.all(
                color: checked
                    ? AppColors.accent
                    : activeHover && style != null
                    ? style.rimTopColor
                    : colors['checkbox.border'],
              ),
              borderRadius: radius,
            ),
            child: checked
                ? Icon(
                    Codicons.check,
                    size: 12,
                    color: colors['button.foreground'],
                  )
                : null,
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onChanged == null ? null : () => onChanged(!checked),
            child: style != null
                ? OpticalHoverRim(
                    scale: SpecularScale.micro,
                    borderRadius: radius,
                    enabled: onChanged != null && !colors.highContrast,
                    semanticTint: checked ? AppColors.accent : null,
                    child: box,
                  )
                : box,
          );
        },
      ),
    );
  }
}
