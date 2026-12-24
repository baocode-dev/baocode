import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import 'hover_builder.dart';

/// Lucide's icons copy actions show.
const _copyIcon = 'assets/icons/lucide-copy.svg';
const _imageIcon = 'assets/icons/lucide-image.svg';
const _checkIcon = 'assets/icons/lucide-check.svg';

/// A faint icon that copies [text], a check for a moment after: a reply's,
/// say, or a picture's prompt. [tooltip] says what it copies.
class CopyButton extends StatefulWidget {
  const CopyButton({super.key, required this.text, required this.tooltip});

  final String text;
  final String tooltip;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;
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

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CopyIconButton(
    icon: _copied ? _checkIcon : _copyIcon,
    tooltip: _copied ? context.l10n.turnCopied : widget.tooltip,
    active: _copied,
    onTap: _copy,
  );
}

/// A faint icon beside [CopyButton] that copies a rendered reply as an image,
/// showing a check for a moment after it succeeds.
class CopyImageButton extends StatefulWidget {
  const CopyImageButton({
    super.key,
    required this.tooltip,
    required this.onCopy,
  });

  final String tooltip;

  /// Copies this item as a rendered image; returns whether the copy succeeded.
  final Future<bool> Function(BuildContext context) onCopy;

  @override
  State<CopyImageButton> createState() => _CopyImageButtonState();
}

class _CopyImageButtonState extends State<CopyImageButton> {
  bool _copied = false;
  bool _copying = false;
  Timer? _copiedTimer;

  void _markCopied() {
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _copy() async {
    if (_copying || !mounted) return;
    _copying = true;
    try {
      final copied = await widget.onCopy(context);
      if (copied && mounted) _markCopied();
    } finally {
      _copying = false;
    }
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CopyIconButton(
    icon: _copied ? _checkIcon : _imageIcon,
    tooltip: _copied ? context.l10n.turnCopied : widget.tooltip,
    active: _copied,
    onTap: () => unawaited(_copy()),
  );
}

class _CopyIconButton extends StatelessWidget {
  const _CopyIconButton({
    required this.icon,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final String icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        onTap: onTap,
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
            icon,
            width: 13,
            height: 13,
            colorFilter: ColorFilter.mode(
              hovered || active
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
}
