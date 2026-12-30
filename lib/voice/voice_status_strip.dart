import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'tinyasr_catalog.dart';
import 'tinyasr_manifest.dart';
import 'voice_input_controller.dart';

/// Compact, restrained single-line status strip rendered above the chat
/// composer ONLY while downloading voice models or actively recording /
/// finalizing speech. Renders nothing at all while idle.
class VoiceStatusStrip extends StatelessWidget {
  const VoiceStatusStrip({
    super.key,
    required this.controller,
    required this.onCancel,
  });

  final VoiceInputController controller;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final phase = controller.phase;
        final download = controller.downloadProgress;
        if (phase == VoiceInputPhase.idle && download == null) {
          return const SizedBox.shrink();
        }
        final l10n = context.l10n;
        final colors = themeColors;
        final border = colors['editorWidget.border'];

        return Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Container(
            key: const Key('voice-status-strip'),
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppColors.bubbleFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: border.withValues(alpha: 0.7),
                width: 0.75,
              ),
            ),
            child: download != null
                ? _DownloadRow(
                    progress: download,
                    onCancel: onCancel,
                    l10n: l10n,
                  )
                : _ListeningRow(
                    finalizing: phase == VoiceInputPhase.finalizing,
                    rmsLevel: controller.rmsLevel,
                    languageCode: controller.activeLanguage,
                    l10n: l10n,
                  ),
          ),
        );
      },
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    required this.progress,
    required this.onCancel,
    required this.l10n,
  });

  final VoiceDownloadProgress progress;
  final VoidCallback onCancel;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final receivedMb = (progress.receivedBytes / (1024 * 1024)).toStringAsFixed(
      1,
    );
    final totalMb = progress.totalBytes > 0
        ? (progress.totalBytes / (1024 * 1024)).toStringAsFixed(1)
        : null;
    final label = progress.unpacking
        ? l10n.voiceModelUnpacking(progress.displayName)
        : l10n.voiceModelDownloading(progress.displayName);

    return Row(
      children: [
        Icon(Codicons.cloudDownload, size: 13, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: AppColors.textPrimary,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 68,
          height: 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(1.5),
            child: LinearProgressIndicator(
              value: progress.unpacking ? null : progress.fraction,
              backgroundColor: AppColors.textFaint.withValues(alpha: 0.25),
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.accent),
              minHeight: 3,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          totalMb != null ? '$receivedMb / $totalMb MB' : '$receivedMb MB',
          style: TextStyle(
            fontSize: 11,
            color: AppColors.textMuted,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 8),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: const Key('voice-download-cancel'),
            behavior: HitTestBehavior.opaque,
            onTap: onCancel,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(
                l10n.commonCancel,
                style: TextStyle(fontSize: 11, color: AppColors.textMuted),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ListeningRow extends StatelessWidget {
  const _ListeningRow({
    required this.finalizing,
    required this.rmsLevel,
    required this.languageCode,
    required this.l10n,
  });

  final bool finalizing;
  final double rmsLevel;
  final String? languageCode;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final langLabel = languageCode != null
        ? l10n.voiceAutoDetectLanguage(
            TinyAsrCatalog.displayName(languageCode!),
          )
        : l10n.voiceListening;

    return Row(
      children: [
        if (finalizing)
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.accent),
            ),
          )
        else
          _VoiceLevelBars(level: rmsLevel),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            finalizing ? l10n.voiceFinalizing : langLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: AppColors.textPrimary,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          flex: 0,
          child: Text(
            l10n.voiceReleaseSpaceHint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: AppColors.textFaint,
              height: 1.2,
            ),
          ),
        ),
      ],
    );
  }
}

/// Subtle 5-bar live RMS meter (no loud pills or flashing lights).
class _VoiceLevelBars extends StatelessWidget {
  const _VoiceLevelBars({required this.level});

  final double level;

  static const _weights = [0.42, 0.78, 1.0, 0.74, 0.38];

  @override
  Widget build(BuildContext context) {
    final clamped = level.clamp(0.0, 1.0);
    return SizedBox(
      width: 17,
      height: 12,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final weight in _weights)
            AnimatedContainer(
              duration: const Duration(milliseconds: 55),
              width: 2.2,
              height: 2.5 + math.min(9.5, clamped * weight * 9.5),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(
                  alpha: 0.45 + 0.55 * clamped,
                ),
                borderRadius: BorderRadius.circular(1.1),
              ),
            ),
        ],
      ),
    );
  }
}
