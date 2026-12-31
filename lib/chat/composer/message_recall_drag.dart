import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';

/// Payload carried when dragging a sent or queued user message back into the
/// composer to recall and edit it.
class MessageRecallDragData {
  const MessageRecallDragData({
    required this.session,
    required this.preview,
    required this.onRecall,
    this.imageCount = 0,
  });

  /// Owning session object; drops onto another pane's composer are ignored.
  final Object session;

  /// Short single-line or compact text preview for the floating drag bubble.
  final String preview;

  /// Number of images attached to the dragged message.
  final int imageCount;

  /// Executes the recall and restores the message into the composer.
  final VoidCallback onRecall;
}

/// Compact floating bubble shown under the pointer while dragging a message
/// back toward the composer.
class MessageRecallDragFeedback extends StatelessWidget {
  const MessageRecallDragFeedback({super.key, required this.data});

  final MessageRecallDragData data;

  static const _undoIcon = 'assets/icons/lucide-undo-2.svg';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final clean = data.preview.trim().replaceAll(RegExp(r'\s+'), ' ');
    final label = clean.isNotEmpty
        ? clean
        : data.imageCount > 0
        ? l10n.queuedImages(data.imageCount)
        : l10n.chatRewindToMessage;
    return FractionalTranslation(
      translation: const Offset(-0.5, -0.5),
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 280),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surfaceRaised.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppColors.accent.withValues(alpha: 0.55),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.24),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SvgPicture.asset(
                _undoIcon,
                width: 14,
                height: 14,
                colorFilter: ColorFilter.mode(
                  AppColors.accent,
                  BlendMode.srcIn,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 13,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
              if (data.imageCount > 0 && clean.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  l10n.queuedImages(data.imageCount),
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11.5,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Overlay painted over the composer box while a dragged message hovers over
/// it, indicating that releasing will recall the message into the editor.
class MessageRecallDropOverlay extends StatelessWidget {
  const MessageRecallDropOverlay({super.key, this.borderRadius = 12});

  final double borderRadius;

  static const _undoIcon = 'assets/icons/lucide-undo-2.svg';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
            color: AppColors.accent.withValues(alpha: 0.8),
            width: 1.5,
          ),
        ),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.surfaceRaised.withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppColors.accent.withValues(alpha: 0.45),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SvgPicture.asset(
                  _undoIcon,
                  width: 14,
                  height: 14,
                  colorFilter: ColorFilter.mode(
                    AppColors.accent,
                    BlendMode.srcIn,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  l10n.composerDropToRecall,
                  style: TextStyle(
                    color: AppColors.accent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
