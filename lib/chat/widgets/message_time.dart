import 'package:flutter/material.dart';

import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../message_times.dart';
import '../selection/chat_selection.dart';
import 'hover_builder.dart';

/// A faint timestamp shown near a user message or assistant reply.
///
/// Displays a compact local time scaled by recency (e.g. `10:24`, `10-28 10:24`,
/// `2025-12-31 10:24`). Hovering shows the full local date and time in an
/// [IdeHover] tooltip; clicking toggles between compact and full formats.
/// Excluded from conversation text selection via [ChatUnselectable].
class MessageTimeLabel extends StatefulWidget {
  const MessageTimeLabel({
    super.key,
    required this.at,
    this.fontSize = 11.5,
    this.now,
  });

  final DateTime at;
  final double fontSize;

  /// Optional reference clock for formatting (defaults to [DateTime.now]).
  final DateTime? now;

  @override
  State<MessageTimeLabel> createState() => _MessageTimeLabelState();
}

class _MessageTimeLabelState extends State<MessageTimeLabel> {
  bool _showFull = false;

  @override
  Widget build(BuildContext context) {
    final full = MessageTimes.formatFull(widget.at);
    final label = _showFull
        ? full
        : MessageTimes.formatShort(widget.at, now: widget.now);
    return ChatUnselectable(
      child: IdeHover(
        message: full,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            onTap: () => setState(() => _showFull = !_showFull),
            behavior: HitTestBehavior.opaque,
            child: Text(
              label,
              style: TextStyle(
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
                fontSize: widget.fontSize,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A subtle date separator inserted between messages from different calendar
/// days in multi-day conversations.
class DateDivider extends StatelessWidget {
  const DateDivider({super.key, required this.date, this.now});

  /// Fixed height so [ChatHistoryView] can account for its offset in sticky
  /// header and inline edit calculations without extra measurement passes.
  static const height = 34.0;

  final DateTime date;

  /// Optional reference clock for formatting (defaults to [DateTime.now]).
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final label = MessageTimes.formatDateDivider(
      date,
      now: now,
      l10n: context.l10n,
    );
    final fullDate = MessageTimes.formatFullDate(date);
    return ChatUnselectable(
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Expanded(child: Divider(color: AppColors.partBorder)),
              const SizedBox(width: 10),
              IdeHover(
                message: fullDate,
                child: Text(
                  label,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Divider(color: AppColors.partBorder)),
            ],
          ),
        ),
      ),
    );
  }
}
