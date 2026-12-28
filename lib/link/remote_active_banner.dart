import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../remote/remote_host_broker.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;

/// Compact Bao-styled notice banner shown when one or more remote peers are
/// actively writing or running an agent inside the currently viewed session
/// (`#520`).
///
/// Built strictly with `package:flutter/widgets.dart` and Bao components
/// ([IdeHover], [IdeButton], [Codicons]) - no stock Material or Cupertino
/// controls.
class RemoteActiveSessionBanner extends StatefulWidget {
  const RemoteActiveSessionBanner({
    super.key,
    required this.tracker,
    required this.sessionId,
    this.excludingPeerId,
    this.onRevokePeer,
  });

  final RemoteActiveSessionTracker tracker;
  final String sessionId;

  /// Optional local peer ID excluded from the banner.
  final String? excludingPeerId;

  /// Optional callback invoked when the user clicks the revoke/stop button for
  /// a single active remote peer.
  final ValueChanged<String>? onRevokePeer;

  @override
  State<RemoteActiveSessionBanner> createState() =>
      _RemoteActiveSessionBannerState();
}

class _RemoteActiveSessionBannerState extends State<RemoteActiveSessionBanner> {
  StreamSubscription<List<RemoteActiveSessionEntry>>? _sub;
  late List<RemoteActiveSessionEntry> _activeWriters;

  @override
  void initState() {
    super.initState();
    _activeWriters = _filterActive(
      widget.tracker.entriesForSession(widget.sessionId),
    );
    _subscribe();
  }

  @override
  void didUpdateWidget(RemoteActiveSessionBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tracker, widget.tracker) ||
        oldWidget.sessionId != widget.sessionId ||
        oldWidget.excludingPeerId != widget.excludingPeerId) {
      unawaited(_sub?.cancel());
      _activeWriters = _filterActive(
        widget.tracker.entriesForSession(widget.sessionId),
      );
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = widget.tracker.changes.listen((entries) {
      if (!mounted) return;
      final filtered = _filterActive(
        entries.where((e) => e.sessionId == widget.sessionId),
      );
      setState(() {
        _activeWriters = filtered;
      });
    });
  }

  List<RemoteActiveSessionEntry> _filterActive(
    Iterable<RemoteActiveSessionEntry> entries,
  ) {
    final excluded = widget.excludingPeerId?.toLowerCase();
    return [
      for (final entry in entries)
        if ((excluded == null || entry.peerId != excluded) &&
            (entry.kind == RemoteActivityKind.writing ||
                entry.kind == RemoteActivityKind.runningAgent))
          entry,
    ];
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _sub = null;
    super.dispose();
  }

  static String _labelFor(List<RemoteActiveSessionEntry> writers) {
    if (writers.length == 1) {
      final entry = writers.first;
      final name = entry.peerName.isNotEmpty ? entry.peerName : entry.peerId;
      return switch (entry.kind) {
        RemoteActivityKind.runningAgent =>
          '$name is running an agent in this session',
        RemoteActivityKind.writing => '$name is writing in this session',
        RemoteActivityKind.spectating => '$name is viewing this session',
      };
    }
    final hasAgent = writers.any(
      (e) => e.kind == RemoteActivityKind.runningAgent,
    );
    final names = [
      for (final entry in writers)
        entry.peerName.isNotEmpty ? entry.peerName : entry.peerId,
    ].join(', ');
    return hasAgent
        ? '$names are active (agent running) in this session'
        : '$names are writing in this session';
  }

  @override
  Widget build(BuildContext context) {
    final writers = _activeWriters;
    if (writers.isEmpty) {
      return const SizedBox.shrink();
    }
    final hasRunningAgent = writers.any(
      (e) => e.kind == RemoteActivityKind.runningAgent,
    );
    final background =
        themeColors.get('inputValidation.warningBackground') ??
        const Color(0xFF352C1B);
    final border =
        themeColors.get('inputValidation.warningBorder') ??
        const Color(0xFF9E7B2F);
    final foreground =
        themeColors.get('editor.foreground') ?? const Color(0xFFE6E1D6);
    final accent =
        themeColors.get('editorWarning.foreground') ?? const Color(0xFFE0B14A);
    final message = _labelFor(writers);
    final revoke = widget.onRevokePeer;
    final singlePeerId = writers.length == 1 ? writers.first.peerId : null;

    return Semantics(
      liveRegion: true,
      label: message,
      child: Container(
        key: const ValueKey('remote-active-session-banner'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
            IdeHover(
              message: hasRunningAgent
                  ? 'Remote peer agent active'
                  : 'Remote peer write active',
              child: Icon(
                hasRunningAgent ? Codicons.pulse : Codicons.edit,
                size: 14,
                color: accent,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: foreground,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (revoke != null && singlePeerId != null) ...[
              const SizedBox(width: 8),
              IdeHover(
                message: 'Revoke peer access and close active streams',
                child: IdeButton(
                  key: const ValueKey('remote-active-session-revoke'),
                  label: 'Revoke',
                  icon: Codicons.circleSlash,
                  secondary: true,
                  onPressed: () => revoke(singlePeerId),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
