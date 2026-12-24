import 'package:flutter/material.dart';

import '../../chat/side_panel/file_open.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/inline_code.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// Theme-aware palette for Orchestrator workspace panels and in-chat cards.
///
/// Derives every color from BaoCode's active [AppColors] and [themeColors] so
/// warm, cool, high-contrast, and light workbench themes stay visually cohesive
/// with zero hardcoded purple or clashing accents.
@immutable
class OrchestratorPalette {
  const OrchestratorPalette({
    required this.isDark,
    required this.cardBg,
    required this.nestedBg,
    required this.recessedBg,
    required this.hoverBg,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.accentSoft,
    required this.accentBorder,
    required this.accentText,
    required this.buttonBg,
    required this.buttonFg,
    required this.codeFg,
    required this.violet,
    required this.violetSoft,
    required this.violetBorder,
    required this.violetText,
    required this.pass,
    required this.passSoft,
    required this.passBorder,
    required this.reject,
    required this.rejectSoft,
    required this.rejectBorder,
    required this.warn,
    required this.warnSoft,
    required this.warnBorder,
    required this.warnText,
  });

  factory OrchestratorPalette.of(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = themeColors;
    Color pick(Color primary, Color darkFallback, Color lightFallback) =>
        primary.a > 0 ? primary : (isDark ? darkFallback : lightFallback);

    final accent = pick(
      AppColors.accent,
      const Color(0xFF7AA2F7),
      const Color(0xFF2563EB),
    );
    final rawButtonBg = colors['button.background'];
    final buttonBg = rawButtonBg.a > 0 ? rawButtonBg : accent;
    final rawButtonFg = colors['button.foreground'];
    final buttonFg = rawButtonFg.a > 0
        ? rawButtonFg
        : (buttonBg.computeLuminance() > 0.45
              ? const Color(0xFF141414)
              : Colors.white);
    final codeFg = AppColors.inlineCode.a > 0 ? AppColors.inlineCode : accent;
    final accentText =
        Color.lerp(AppColors.textPrimary, accent, isDark ? 0.55 : 0.78) ??
        accent;

    final pass = pick(
      AppColors.added,
      const Color(0xFF58C98A),
      const Color(0xFF1F8A4C),
    );
    final reject = pick(
      AppColors.removed,
      const Color(0xFFE56B73),
      const Color(0xFFC93B46),
    );
    final warn = pick(
      AppColors.caution,
      const Color(0xFFE2A856),
      const Color(0xFFB4690E),
    );

    final cardBg = AppColors.surface;
    final nestedBg = Color.alphaBlend(
      (isDark ? Colors.white : Colors.black).withValues(
        alpha: isDark ? 0.032 : 0.028,
      ),
      cardBg,
    );
    final recessedBg = AppColors.code;
    final hoverBg = Color.alphaBlend(
      (isDark ? Colors.white : Colors.black).withValues(
        alpha: isDark ? 0.06 : 0.045,
      ),
      nestedBg,
    );

    final accentSoft = accent.withValues(alpha: isDark ? 0.13 : 0.10);
    final accentBorder = accent.withValues(alpha: isDark ? 0.34 : 0.30);

    return OrchestratorPalette(
      isDark: isDark,
      cardBg: cardBg,
      nestedBg: nestedBg,
      recessedBg: recessedBg,
      hoverBg: hoverBg,
      border: AppColors.partBorder,
      borderStrong: AppColors.borderStrong.a > 0
          ? AppColors.borderStrong
          : AppColors.text.withValues(alpha: isDark ? 0.16 : 0.18),
      textPrimary: AppColors.textPrimary,
      text: AppColors.text,
      textMuted: AppColors.textMuted,
      textFaint: AppColors.textFaint,
      accent: accent,
      accentSoft: accentSoft,
      accentBorder: accentBorder,
      accentText: accentText,
      buttonBg: buttonBg,
      buttonFg: buttonFg,
      codeFg: codeFg,
      // Legacy aliases mapped directly to the active theme's accent tokens.
      violet: accent,
      violetSoft: accentSoft,
      violetBorder: accentBorder,
      violetText: accentText,
      pass: pass,
      passSoft: pass.withValues(alpha: isDark ? 0.11 : 0.09),
      passBorder: pass.withValues(alpha: isDark ? 0.34 : 0.32),
      reject: reject,
      rejectSoft: reject.withValues(alpha: isDark ? 0.12 : 0.09),
      rejectBorder: reject.withValues(alpha: isDark ? 0.36 : 0.34),
      warn: warn,
      warnSoft: warn.withValues(alpha: isDark ? 0.10 : 0.09),
      warnBorder: warn.withValues(alpha: isDark ? 0.28 : 0.30),
      warnText:
          Color.lerp(AppColors.textPrimary, warn, isDark ? 0.62 : 0.85) ?? warn,
    );
  }

  final bool isDark;
  final Color cardBg;
  final Color nestedBg;
  final Color recessedBg;
  final Color hoverBg;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color text;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  final Color accentSoft;
  final Color accentBorder;
  final Color accentText;
  final Color buttonBg;
  final Color buttonFg;
  final Color codeFg;
  final Color violet;
  final Color violetSoft;
  final Color violetBorder;
  final Color violetText;
  final Color pass;
  final Color passSoft;
  final Color passBorder;
  final Color reject;
  final Color rejectSoft;
  final Color rejectBorder;
  final Color warn;
  final Color warnSoft;
  final Color warnBorder;
  final Color warnText;
}

/// Shared card shell matching BaoCode's native [OpticalHoverRim] cards.
class OrchestratorCardFrame extends StatelessWidget {
  const OrchestratorCardFrame({
    super.key,
    required this.child,
    this.backgroundColor,
    this.borderColor,
    this.borderRadius = 10,
    this.padding = const EdgeInsets.fromLTRB(12, 10, 12, 10),
  });

  final Widget child;
  final Color? backgroundColor;
  final Color? borderColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return OpticalHoverRim.card(
      width: double.infinity,
      scale: SpecularScale.compact,
      enabled: false,
      borderRadius: BorderRadius.circular(borderRadius),
      padding: padding,
      fallbackDecoration: BoxDecoration(
        color: backgroundColor ?? p.cardBg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: borderColor ?? p.border),
      ),
      child: child,
    );
  }
}

/// Renders compact inline prose supporting `` `code` `` chips (via BaoCode's
/// [InlineCodeText]) and `**bold**` spans.
class OrchestratorInlineText extends StatelessWidget {
  const OrchestratorInlineText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;

  static final _tokenPattern = RegExp(r'`([^`]+)`|\*\*([^*]+)\*\*');

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final base =
        style ??
        TextStyle(color: p.text, fontSize: 12.5, height: 1.55);
    final codeStyle = AppFonts.uiCodeStyle(
      (base.fontSize ?? 12.5) - 1.0,
    ).copyWith(color: AppColors.inlineCode);
    final boldStyle = base.copyWith(
      color: p.textPrimary,
      fontWeight: FontWeight.w600,
    );

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _tokenPattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      if (match.group(1) case final code?) {
        spans.add(
          InlineCodeSpan(
            children: [
              inlineCodePad,
              TextSpan(text: code, style: codeStyle),
              inlineCodePad,
            ],
          ),
        );
      } else if (match.group(2) case final bold?) {
        spans.add(TextSpan(text: bold, style: boldStyle));
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return InlineCodeText(
      TextSpan(style: base, children: spans),
      maxLines: maxLines,
    );
  }
}

/// Clickable monospace file-path pill (`path (+add -del)`) that opens the
/// existing right-pane diff viewer via [onOpenFileDiff] or [FileOpenScope].
class OrchestratorFilePill extends StatelessWidget {
  const OrchestratorFilePill({
    super.key,
    required this.path,
    this.displayLabel,
    this.added,
    this.removed,
    this.onOpenFileDiff,
  });

  final String path;
  final String? displayLabel;
  final int? added;
  final int? removed;
  final ValueChanged<String>? onOpenFileDiff;

  void _open(BuildContext context) {
    if (onOpenFileDiff case final handler?) {
      handler(path);
      return;
    }
    final files = FileOpenScope.find(context);
    if (files == null) return;
    final resolved = files.resolve(path) ?? path;
    files.onOpen(FileOpenRequest(resolved, diff: true));
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final label = displayLabel ?? path;
    final hasAdded = added != null && added! > 0;
    final hasRemoved = removed != null && removed! > 0;
    final statParts = <String>[
      if (hasAdded) '+$added',
      if (hasRemoved) '-$removed',
    ];
    final stat = statParts.isEmpty ? null : '(${statParts.join(' ')})';

    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: hovered ? p.hoverBg : p.nestedBg,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: hovered ? p.accent : p.border),
          ),
          child: Text.rich(
            TextSpan(
              style: AppFonts.uiCodeStyle(11).copyWith(
                color: hovered ? p.textPrimary : p.textMuted,
              ),
              children: [
                TextSpan(text: label),
                if (stat != null) ...[
                  const TextSpan(text: ' '),
                  TextSpan(
                    text: stat,
                    style: TextStyle(color: p.textFaint),
                  ),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

/// Compact ghost/filled button styled to match BaoCode's high-density cards.
class OrchestratorCompactButton extends StatelessWidget {
  const OrchestratorCompactButton({
    super.key,
    required this.label,
    required this.onTap,
    this.tone = OrchestratorButtonTone.subtle,
    this.padding = const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    this.fontSize = 11.5,
  });

  final String label;
  final VoidCallback? onTap;
  final OrchestratorButtonTone tone;
  final EdgeInsetsGeometry padding;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) {
          final (bg, fg, borderColor) = switch (tone) {
            OrchestratorButtonTone.primary => (
              p.buttonBg.withValues(alpha: hovered ? 0.90 : 1.0),
              p.buttonFg,
              Colors.transparent,
            ),
            OrchestratorButtonTone.violet => (
              p.buttonBg.withValues(alpha: hovered ? 0.90 : 1.0),
              p.buttonFg,
              Colors.transparent,
            ),
            OrchestratorButtonTone.dangerGhost => (
              hovered ? p.rejectSoft : Colors.transparent,
              p.reject,
              Colors.transparent,
            ),
            OrchestratorButtonTone.ghost => (
              hovered ? p.hoverBg : Colors.transparent,
              hovered ? p.textPrimary : p.textMuted,
              Colors.transparent,
            ),
            OrchestratorButtonTone.subtle => (
              hovered ? p.hoverBg : p.nestedBg,
              hovered ? p.textPrimary : p.text,
              hovered ? p.borderStrong : p.border,
            ),
          };

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: borderColor),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: enabled ? fg : fg.withValues(alpha: 0.45),
                  fontSize: fontSize,
                  fontWeight:
                      tone == OrchestratorButtonTone.primary ||
                          tone == OrchestratorButtonTone.violet
                      ? FontWeight.w600
                      : FontWeight.w500,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

enum OrchestratorButtonTone { subtle, ghost, primary, violet, dangerGhost }

/// Compact status/category label pill (static, informative, zero animation).
class OrchestratorTag extends StatelessWidget {
  const OrchestratorTag({
    super.key,
    required this.label,
    this.backgroundColor,
    this.borderColor,
    this.foregroundColor,
    this.fontSize = 10.5,
  });

  final String label;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? foregroundColor;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: backgroundColor ?? p.nestedBg,
        borderRadius: BorderRadius.circular(5),
        border: borderColor == null ? null : Border.all(color: borderColor!),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: foregroundColor ?? p.textMuted,
          fontSize: fontSize,
          fontWeight: FontWeight.w500,
          height: 1.25,
        ),
      ),
    );
  }
}

/// Formats a compact `HH:mm` timestamp for peer messages.
String formatOrchestratorTime(DateTime time) {
  final local = time.toLocal();
  final h = local.hour.toString().padLeft(2, '0');
  final m = local.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

/// Formats a compact duration (`18s`, `1m08s`, `1h05m`).
String formatOrchestratorDuration(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  if (total < 60) return '${total}s';
  if (total < 3600) {
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '${m}m${s}s';
  }
  final h = total ~/ 3600;
  final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
  return '${h}h${m}m';
}
