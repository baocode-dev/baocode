import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../keybindings/keybinding_service.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'ide_hover.dart';

/// Static Go Back / Go Forward navigation buttons, reused by both the centred
/// [IdeCommandCenter] and compact headers so navigation remains reachable in
/// wide and narrow layouts alike.
class IdeNavigationButtons extends StatelessWidget {
  const IdeNavigationButtons({
    super.key,
    required this.navigation,
    required this.onNavigate,
    this.targets,
    this.keyContext,
  });

  final ValueListenable<({bool back, bool forward})> navigation;
  final ValueChanged<bool> onNavigate;

  /// Optional target labels (e.g. conversation titles) shown in the button
  /// tooltips when navigation is available.
  final ValueListenable<({String? back, String? forward})>? targets;

  /// Optional context keys used when formatting the shortcut in tooltips.
  final Map<String, Object>? keyContext;

  static const backButtonKey = Key('navigation-back-button');
  static const forwardButtonKey = Key('navigation-forward-button');

  @override
  Widget build(BuildContext context) {
    final keys = KeybindingService.instance;
    final l10n = context.l10n;
    final ctx = keyContext;
    final listenable = targets == null
        ? navigation
        : Listenable.merge([navigation, targets!]);
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final can = navigation.value;
        final labels = targets?.value;
        final backBase = can.back && labels?.back != null
            ? l10n.sidebarNavigateBackTo(labels!.back!)
            : l10n.cmdGoBack;
        final forwardBase = can.forward && labels?.forward != null
            ? l10n.sidebarNavigateForwardTo(labels!.forward!)
            : l10n.cmdGoForward;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IdeActionButton(
              key: backButtonKey,
              icon: Codicons.arrowLeft,
              tooltip: keys.titleWithKeybinding(
                backBase,
                IdeCommandCenter.backCommand,
                context: ctx == null ? null : (key) => ctx[key],
              ),
              onPressed: can.back ? () => onNavigate(true) : null,
            ),
            const SizedBox(width: 2),
            IdeActionButton(
              key: forwardButtonKey,
              icon: Codicons.arrowRight,
              tooltip: keys.titleWithKeybinding(
                forwardBase,
                IdeCommandCenter.forwardCommand,
                context: ctx == null ? null : (key) => ctx[key],
              ),
              onPressed: can.forward ? () => onNavigate(false) : null,
            ),
          ],
        );
      },
    );
  }
}

/// VS Code's command center, in the middle of the title bar: Go Back and
/// Go Forward (#539), then the search box that opens Quick Open. The IDE's
/// own title bar has it, and Windows' header over the IDE.
class IdeCommandCenter extends StatelessWidget {
  const IdeCommandCenter({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onSearch,
    this.navigation,
    this.navigationTargets,
    this.navigationKeyContext,
    this.onNavigate,
    this.shortcutKeys,
  });

  /// What the search box reads: the project's name or search prompt.
  final String label;

  /// `Search baocode (⌘P)`: upstream's `CommandCenterCenterViewItem
  /// .getTooltip` (commandCenterControl.ts), but the window title after it.
  final String tooltip;
  final VoidCallback onSearch;

  /// When set (e.g. `['⌘', 'K']` or `['Ctrl', 'K']`), renders the Solid Glass
  /// layout: left-aligned label with no search icon and trailing keycap badges.
  final List<String>? shortcutKeys;

  /// Whether Go Back and Go Forward have somewhere to go; omitted when null.
  final ValueListenable<({bool back, bool forward})>? navigation;

  /// Optional target titles shown in the Go Back / Go Forward tooltips.
  final ValueListenable<({String? back, String? forward})>? navigationTargets;

  /// Optional context keys used when formatting Go Back / Go Forward shortcuts.
  final Map<String, Object>? navigationKeyContext;

  /// Goes back, or (false) forward; omitted when null.
  final ValueChanged<bool>? onNavigate;

  static const backCommand = 'workbench.action.navigateBack';
  static const forwardCommand = 'workbench.action.navigateForward';

  @override
  Widget build(BuildContext context) {
    final navigation = this.navigation;
    final onNavigate = this.onNavigate;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (navigation != null && onNavigate != null) ...[
          IdeNavigationButtons(
            navigation: navigation,
            targets: navigationTargets,
            keyContext: navigationKeyContext,
            onNavigate: onNavigate,
          ),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: _SearchBox(
            label: label,
            tooltip: tooltip,
            onTap: onSearch,
            shortcutKeys: shortcutKeys,
          ),
        ),
      ],
    );
  }
}

/// VS Code's title bar search box: opens Quick Open.
class _SearchBox extends StatefulWidget {
  const _SearchBox({
    required this.label,
    required this.tooltip,
    required this.onTap,
    this.shortcutKeys,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;
  final List<String>? shortcutKeys;

  @override
  State<_SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<_SearchBox> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = themeColors;
    final foreground =
        colors[_hover
            ? 'commandCenter.activeForeground'
            : 'commandCenter.foreground'];
    final baseBg = AppColors.background;
    final rawBg =
        colors[_hover
            ? 'commandCenter.activeBackground'
            : 'commandCenter.background'];
    var surface = Color.alphaBlend(rawBg, baseBg);
    // Keep the face subtly lifted from the title bar when the theme leaves
    // commandCenter.background transparent or identical to the rail.
    if (surface == baseBg) {
      surface = Color.alphaBlend(
        isDark
            ? Colors.white.withValues(alpha: _hover ? 0.10 : 0.06)
            : Colors.black.withValues(alpha: _hover ? 0.06 : 0.035),
        baseBg,
      );
    }
    return IdeHover(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: _box(surface, isDark, foreground),
        ),
      ),
    );
  }

  /// The box, in the color theme's command center colors, or on an optical
  /// theme's glass ([ThemeSurfaceStyle.current]).
  Widget _box(Color surface, bool isDark, Color foreground) {
    final radius = widget.shortcutKeys != null ? 7.0 : 6.0;
    final height = widget.shortcutKeys != null ? 24.0 : 22.0;
    final padding = widget.shortcutKeys != null
        ? const EdgeInsets.only(left: 10, right: 4)
        : const EdgeInsets.symmetric(horizontal: 8);
    final content = switch (widget.shortcutKeys) {
      final keys? when keys.isNotEmpty => LayoutBuilder(
        builder: (context, constraints) {
          final showKeys = constraints.maxWidth >= 110;
          return Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: foreground),
                ),
              ),
              if (showKeys) ...[
                const SizedBox(width: 8),
                for (var i = 0; i < keys.length; i++) ...[
                  if (i > 0) const SizedBox(width: 3),
                  _Keycap(
                    label: keys[i],
                    isDark: isDark,
                    foreground: foreground,
                  ),
                ],
              ],
            ],
          );
        },
      ),
      _ => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Codicons.search, size: 14, color: foreground),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: foreground),
            ),
          ),
        ],
      ),
    };
    if (ThemeSurfaceStyle.current != null) {
      return OpticalControlSurface(
        tier: OpticalControlTier.glass,
        hovered: _hover,
        constraints: const BoxConstraints(maxWidth: 380, minWidth: 160),
        height: height,
        padding: padding,
        borderRadius: BorderRadius.circular(radius),
        child: content,
      );
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: double.infinity,
      constraints: const BoxConstraints(maxWidth: 380),
      height: height,
      padding: padding,
      // `.command-center-center` (titlebarpart.css), with our 4-stop
      // vertical gradient thickness border.
      decoration: ThicknessBorderDecoration.fromSurface(
        color: surface,
        borderRadius: radius,
        isDark: isDark,
        emphasized: _hover,
      ),
      child: content,
    );
  }
}

class _Keycap extends StatelessWidget {
  const _Keycap({
    required this.label,
    required this.isDark,
    required this.foreground,
  });

  final String label;
  final bool isDark;
  final Color foreground;

  @override
  Widget build(BuildContext context) => Container(
    height: 17,
    constraints: const BoxConstraints(minWidth: 18),
    padding: const EdgeInsets.symmetric(horizontal: 5),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: isDark
          ? Colors.white.withValues(alpha: 0.07)
          : Colors.black.withValues(alpha: 0.055),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(
        color: isDark
            ? Colors.white.withValues(alpha: 0.09)
            : Colors.black.withValues(alpha: 0.10),
      ),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 10.5,
        height: 1.0,
        fontWeight: FontWeight.w500,
        color: foreground,
      ),
    ),
  );
}
