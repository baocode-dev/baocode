import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// Shared corner radii for panels docked above the composer: status bars morph
/// from a full capsule to a generous card, while interactive / action cards use
/// a tighter radius matching the composer.
abstract final class DockRadius {
  /// Full-pill radius for single-line / collapsed status dock bars.
  static const double pill = 18;

  /// Generous card radius for expanded / multi-row status dock panels.
  static const double card = 14;

  /// Converged card radius for interactive / action panels ([PanelCard],
  /// [HealthBanner], setup banners), matching the composer.
  static const double interactive = 12;

  /// Smooth morph duration between [pill] and [card].
  static const Duration morphDuration = Duration(milliseconds: 200);
}

/// Shared geometry and typography for single-line / collapsed status dock bars
/// above the composer, keeping Todo, ActivityStrip, Goal, and LimitReset bars
/// at identical compact proportions.
abstract final class DockBar {
  /// Inner height (excluding the 1px top and bottom border) of a single-line
  /// status dock bar.
  static const double innerHeight = 30;

  /// Total outer height (including the 1px top and bottom border).
  static const double height = innerHeight + 2;

  /// Shared text size for single-line status dock bar labels and readouts.
  static const double fontSize = 12;
}

/// Shared geometry and typography for interactive / action dock cards
/// ([PanelCard], [HealthBanner]), taller than passive status bars ([DockBar])
/// to frame prompts and action buttons consistently.
abstract final class DockAction {
  /// Minimum header row height inside 9px vertical padding (matching
  /// [PanelButton]'s 24px height).
  static const double headerRowMinHeight = 24;

  /// Total outer height of a single-line / collapsed interactive card
  /// (9px top + 24px row + 9px bottom + 2px border).
  static const double height = 44;

  /// Shared header text size for interactive cards.
  static const double fontSize = 12.5;
}

/// Shared chrome for the interactive panels stacked above the composer.
class PanelCard extends StatelessWidget {
  const PanelCard({
    super.key,
    required this.header,
    required this.child,
    this.highlighted = false,
    this.maxBodyHeight = 280,
    this.collapsed = false,
  });

  final Widget header;
  final Widget child;
  final bool highlighted;
  final double maxBodyHeight;

  /// The header alone, so the chat above it has the room.
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(DockRadius.interactive);
    final style = ThemeSurfaceStyle.current;
    return OpticalDialogSurface.wrap(
      borderRadius: borderRadius,
      topColor: style?.composerFrostedTop,
      bottomColor: style?.composerFrostedBottom,
      showTopHighlight: false,
      showTopAura: false,
      allowBackdropBlur: false,
      highlighted: highlighted,
      shadows: style?.elev2Shadows,
      fallback: (content) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: AppColors.bubbleFill,
          borderRadius: borderRadius,
          border: Border.all(
            color: highlighted
                ? themeColors['focusBorder']
                : AppColors.bubbleBorder(),
          ),
        ),
        child: content,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14, 9, 12, collapsed ? 9 : 6),
              child: collapsed
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DockAction.headerRowMinHeight,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: header,
                      ),
                    )
                  : header,
            ),
            if (!collapsed)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxBodyHeight),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(10, 0, 12, 10),
                  child: child,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
