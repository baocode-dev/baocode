import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;

/// A setting that is on or off: a switch, in the theme's button colors when
/// on. The one switch the app draws, wherever it appears: the settings'
/// rows, a menu's toggles, the MCP servers' panel.
class IdeSwitch extends StatefulWidget {
  const IdeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.enabled = true,
    this.height = defaultHeight,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String semanticLabel;
  final bool enabled;

  /// How tall it stands: the row's label's height, as the settings' rows
  /// take it (see SettingsText.label), a menu's less.
  final double height;

  /// Beside a 13pt label, as the settings' rows have them.
  static const defaultHeight = 16.0;

  /// What a switch off puts its knob in: `SettingsColors.textSecondary`'s
  /// color, which the settings' rows read (this draws it, that names it).
  static Color get _knobOff {
    final foreground = themeColors['editor.foreground'];
    final strength = themeColors.highContrast ? 0.84 : 0.74;
    return foreground.withValues(alpha: foreground.a * strength);
  }

  @override
  State<IdeSwitch> createState() => _IdeSwitchState();
}

class _IdeSwitchState extends State<IdeSwitch> {
  bool _hover = false;

  @override
  void deactivate() {
    _hover = false;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.value;
    final enabled = widget.enabled;
    final height = widget.height;
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final lit = _hover && enabled;
    // On: `button.background` under a `button.foreground` knob. Off: a faint
    // track under a knob in the descriptions' color.
    final track = value
        ? colors['button.background']
        : AppColors.textFaint.withValues(alpha: 0.45);
    final knob = style != null
        ? value
              ? const Color(0xFFF6F8FF)
              : lit
              ? const Color(0xFFD2D6E4)
              : IdeSwitch._knobOff
        : value
        ? colors['button.foreground']
        : IdeSwitch._knobOff;
    final knobSize = height - 4;
    final trackRadius = BorderRadius.circular(height / 2);
    final switchTrack = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      width: (height * 1.75).roundToDouble(),
      height: height,
      padding: const EdgeInsets.all(2),
      alignment: value ? Alignment.centerRight : Alignment.centerLeft,
      decoration: BoxDecoration(
        color: style != null ? null : track,
        gradient: style != null
            ? value
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: lit
                          ? [
                              Color.lerp(
                                style.sendButtonTop,
                                Colors.white,
                                0.08,
                              )!,
                              style.sendButtonTop,
                            ]
                          : [style.sendButtonTop, style.sendButtonBottom],
                    )
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: lit
                          ? [
                              style.glassButtonHoverBottom,
                              style.glassButtonHoverTop,
                            ]
                          : [style.glassButtonBottom, style.glassButtonTop],
                    )
            : null,
        borderRadius: trackRadius,
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        width: knobSize,
        height: knobSize,
        decoration: BoxDecoration(
          color: knob,
          shape: BoxShape.circle,
          boxShadow: [
            const BoxShadow(color: Color(0x47000000), blurRadius: 2),
            if (style != null && value)
              BoxShadow(
                color: style.specularPeakColor.withValues(
                  alpha: lit ? 0.45 : 0.25,
                ),
                blurRadius: lit ? 5 : 3,
              ),
          ],
        ),
      ),
    );
    final Widget styledTrack;
    if (style != null) {
      styledTrack = OpticalHoverRim(
        scale: SpecularScale.micro,
        borderRadius: trackRadius,
        selected: value,
        enabled: enabled && !colors.highContrast,
        showStaticRim: true,
        staticRimTopColor: value
            ? style.sendButtonInnerHighlight
            : lit
            ? const Color(0x2EFFFFFF)
            : const Color(0x1CFFFFFF),
        staticRimBottomColor: value
            ? const Color(0x1A808FFF)
            : const Color(0x0BFFFFFF),
        semanticTint: value ? style.sendButtonTop : null,
        outsetShadows: value
            ? [
                BoxShadow(
                  color: Color(lit ? 0x6E808FFF : 0x52808FFF),
                  blurRadius: lit ? 10 : 8,
                  spreadRadius: -2,
                ),
              ]
            : null,
        child: switchTrack,
      );
    } else {
      styledTrack = switchTrack;
    }
    return Semantics(
      toggled: value,
      enabled: enabled,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: enabled ? () => widget.onChanged(!value) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => widget.onChanged(!value) : null,
          child: Opacity(opacity: enabled ? 1 : 0.5, child: styledTrack),
        ),
      ),
    );
  }
}
