import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../chat_models.dart';
import '../compaction_text.dart';
import 'markdown_view.dart';

/// A line from the runtime rather than the agent: a compaction divider, a
/// retry or error, a hint, or the output of a command run in the session.
class NoticeRow extends StatelessWidget {
  const NoticeRow({super.key, required this.item});

  final NoticeItem item;

  static const _responseTimedOut =
      'Timed out waiting for a response. Session was reset — please retry.';
  static final _kernelStoppedAnswering = RegExp(
    r'^(.+?)\s+stopped answering,?\s+and was restarted\.$',
  );

  static String _localizeNotice(String text, AppLocalizations l10n) {
    if (text == _responseTimedOut) return l10n.noticeResponseTimedOut;
    if (_kernelStoppedAnswering.firstMatch(text) case final m?) {
      return l10n.noticeKernelTimedOut(m.group(1)!);
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final text = switch (item.compaction) {
      final note? => note.describe(context.l10n),
      null => _localizeNotice(item.text, context.l10n),
    };
    switch (item.kind) {
      case NoticeKind.compaction:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Keep the label non-flex so both Expanded dividers split all
              // remaining width evenly instead of sharing flex with a loose
              // Flexible (which leaves unused space on the right).
              const fixedWidth = 10 + 13 + 6 + 10;
              final minDivider = constraints.maxWidth >= 160 ? 24.0 : 8.0;
              final maxLabelWidth = constraints.maxWidth.isFinite
                  ? math.max(
                      0.0,
                      constraints.maxWidth - fixedWidth - minDivider * 2,
                    )
                  : double.infinity;
              return Row(
                children: [
                  Expanded(child: Divider(color: AppColors.partBorder)),
                  const SizedBox(width: 10),
                  Icon(
                    Icons.compress_rounded,
                    size: 13,
                    color: AppColors.textFaint,
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxLabelWidth),
                    child: Text(
                      text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Divider(color: AppColors.partBorder)),
                ],
              );
            },
          ),
        );
      case NoticeKind.command:
        return Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.partBorder),
          ),
          child: MarkdownView(
            text,
            style: MarkdownView.baseStyle.copyWith(fontSize: 13),
          ),
        );
      case NoticeKind.retry ||
          NoticeKind.error ||
          NoticeKind.info ||
          NoticeKind.warning:
        final error = themeColors['errorForeground'];
        final (icon, color) = switch (item.kind) {
          NoticeKind.error => (Icons.error_outline_rounded, error),
          NoticeKind.warning || NoticeKind.retry => (
            Icons.warning_amber_rounded,
            themeColors['notificationsWarningIcon.foreground'],
          ),
          _ => (Icons.info_outline_rounded, AppColors.textMuted),
        };
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, size: 14, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    color: item.kind == NoticeKind.error
                        ? error
                        : AppColors.textMuted,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        );
    }
  }
}
