import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart';

import '../../base/give_way_row.dart';
import '../../chat/panels/panel_card.dart' show DockBar, DockRadius;
import '../../chat/widgets/agent_message_block.dart' show extractMessagePreview;
import '../../chat/widgets/flip_switcher.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/kernel_switch_block.dart' show KernelSwitchEndpoint;
import '../../chat/widgets/shimmer_text.dart';
import '../../chat/widgets/web_step_icons.dart' show StepWebIcons;
import '../../icons/brand_logos.dart' show BrandLogo, ClaudeColorLogo;
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/svg_icons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../orchestrator_runtime.dart';

/// Resolves the authoritative **agent/kernel** id for an orchestrator worker,
/// strictly ignoring model families or custom provider prefixes (`@provider/*`).
///
/// Examples:
/// - `agent: 'claude-code', model: '@provider/deepseek-v4.1-flash'`
///   -> `'claude-code'` (never DeepSeek's model icon)
/// - `agent: 'claude-code', model: '@plugin:antigravity/claude-opus-4-6'`
///   -> `'antigravity'` (the executing plugin kernel)
/// - `agent: 'codex', model: 'gpt-5.4-codex'` -> `'codex'`
/// - `agent: 'workbuddy', model: 'default'` -> `'workbuddy'`
String resolveOrchestratorAgentKernelId({String? agent, String? model}) {
  final rawModel = model?.trim() ?? '';
  if (rawModel.isNotEmpty) {
    if (parsePluginModelRef(rawModel) case final pluginRef?) {
      final pluginId = pluginRef.pluginId.trim();
      if (pluginId.isNotEmpty) return pluginId;
    }
  }
  final rawAgent = agent?.trim() ?? '';
  if (rawAgent.isEmpty) return 'claude-code';
  final lower = rawAgent.toLowerCase();
  if (lower == 'claude-code' ||
      lower == 'claude code' ||
      lower == 'claude' ||
      lower == 'claude_code' ||
      lower == 'claudecode') {
    return 'claude-code';
  }
  if (lower == 'antigravity-acp' || lower == 'antigravity' || lower == 'agy') {
    return 'antigravity';
  }
  if (lower == 'codex') {
    return 'codex';
  }
  return rawAgent;
}

/// Renders strictly the native **kernel/agent** icon for [kernelId], matching
/// [SessionModelPicker]'s rail icons (`ClaudeColorLogo` for Claude Code,
/// `KernelPluginManager` + [buildPluginIcon] for installed/catalog plugins,
/// and [KernelSwitchEndpoint.resolve] fallback for unknown kernels).
class OrchestratorKernelIcon extends StatelessWidget {
  const OrchestratorKernelIcon({
    super.key,
    required this.kernelId,
    this.size = 13.0,
  });

  final String kernelId;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fg = AppColors.textPrimary;
    final trimmed = kernelId.trim();
    final lower = trimmed.toLowerCase();

    if (lower == 'claude-code') {
      return ClaudeColorLogo(size: size);
    }

    final manager = KernelPluginManager.current;
    if (manager != null) {
      final candidates = <String>[
        trimmed,
        if (lower != trimmed) lower,
        if (lower == 'antigravity-acp') 'antigravity',
        if (lower == 'antigravity') 'antigravity-acp',
      ];
      for (final id in candidates) {
        if (manager.installedById(id) case final plugin?) {
          final builder = buildPluginIcon(
            plugin.manifest.icon,
            packageDir: manager.installDirOf(plugin.id),
          );
          if (builder != null) return builder(size, fg);
        }
        if (manager.endpointOf(id)?.iconBuilder case final builder?) {
          return builder(size, fg);
        }
      }
      for (final record in manager.installed) {
        if (record.id.toLowerCase() == lower ||
            record.manifest.label.toLowerCase() == lower) {
          final builder = buildPluginIcon(
            record.manifest.icon,
            packageDir: manager.installDirOf(record.id),
          );
          if (builder != null) return builder(size, fg);
        }
      }
    }

    if (lower == 'antigravity' || lower == 'antigravity-acp') {
      return Image(
        image: const AssetImage('assets/provider_logos/antigravity.png'),
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      );
    }
    if (lower == 'codex') {
      return BrandLogo('openai', size: size * 0.92, color: fg);
    }

    return KernelSwitchEndpoint.resolve(trimmed)
        .buildIcon(context, size: size * 0.92, color: fg);
  }
}

@immutable
class _RunningWorkerBadge {
  const _RunningWorkerBadge({
    required this.name,
    required this.kernelId,
    required this.isRunning,
  });

  final String name;
  final String kernelId;
  final bool isRunning;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RunningWorkerBadge &&
          other.name == name &&
          other.kernelId == kernelId &&
          other.isRunning == isRunning;

  @override
  int get hashCode => Object.hash(name, kernelId, isRunning);
}

enum _RunningAlertKind { none, quota, auth, stall, errors }

enum _RunningTickerKind { activity, boardMessage, brief, name, title }

@immutable
class _RunningTicker {
  const _RunningTicker({
    required this.kernelId,
    required this.workerName,
    required this.text,
    required this.kind,
    this.boardSeq = 0,
  });

  final String kernelId;
  final String workerName;
  final String text;
  final _RunningTickerKind kind;
  final int boardSeq;

  (String, String, String) get flipKey => (kernelId, workerName, text);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RunningTicker &&
          other.kernelId == kernelId &&
          other.workerName == workerName &&
          other.text == text &&
          other.kind == kind &&
          other.boardSeq == boardSeq;

  @override
  int get hashCode => Object.hash(kernelId, workerName, text, kind, boardSeq);
}

final RegExp _tickerWhitespacePattern = RegExp(r'\s+');
final RegExp _tickerLeadingPostNoisePattern = RegExp(
  r'^(?:(?:@[\p{L}\p{N}_-]+|\[(?:done|brief|close|更正)\])[\s,:：，。!！-]*)+',
  unicode: true,
  caseSensitive: false,
);

String _normalizeSingleLine(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (!trimmed.contains('\n') &&
      !trimmed.contains('\r') &&
      !trimmed.contains('\t') &&
      !trimmed.contains('  ')) {
    return trimmed;
  }
  return trimmed.replaceAll(_tickerWhitespacePattern, ' ');
}

String _cleanBoardPostSummary(String raw) {
  final preview = extractMessagePreview(raw);
  if (preview.isEmpty) return '';
  return preview.replaceFirst(_tickerLeadingPostNoisePattern, '').trim();
}

String _extractBriefFirstLine(String raw) {
  if (raw.trim().isEmpty) return '';
  for (final line in raw.split('\n')) {
    final cleaned = _cleanBoardPostSummary(line);
    if (cleaned.isNotEmpty) return cleaned;
  }
  return '';
}

/// Tracks the latest live activity / board message across currently-working
/// workers so [OrchestratorRunningBar] only flips its left 3D ticker when new
/// content actually arrives, keeping pure `stepsCount` or heartbeat ticks at
/// zero extra rebuilds.
class _RunningTickerTracker {
  final Map<String, String> _lastActivities = {};
  int _lastSeenBoardSeq = 0;
  bool _initialized = false;
  _RunningTicker? _current;
  int _resetGeneration = 0;

  int get resetGeneration => _resetGeneration;

  void reset() {
    _lastActivities.clear();
    _lastSeenBoardSeq = 0;
    _initialized = false;
    _current = null;
  }

  _RunningTicker? resolve(OrchestratorSnapshot? snapshot) {
    if (snapshot == null) {
      reset();
      return null;
    }

    final messages = snapshot.messages;
    // Scan all messages for the true max seq rather than assuming ascending
    // order (OrchestratorEventFolder._messagesSortedBySeq can be false).
    var maxSeq = 0;
    for (final msg in messages) {
      if (msg.seq > maxSeq) maxSeq = msg.seq;
    }

    if (maxSeq < _lastSeenBoardSeq) {
      // Board was cleared, reloaded, or replaced with an earlier sequence:
      // discard all prior activities and pinned ticker before any early exit
      // so stale state never leaks across boards or swallows new low-seq posts.
      _lastActivities.clear();
      _current = null;
      _initialized = false;
      _lastSeenBoardSeq = maxSeq;
      _resetGeneration++;
    }

    if (snapshot.runningCount <= 0) {
      _lastActivities.clear();
      _current = null;
      if (maxSeq > _lastSeenBoardSeq) {
        _lastSeenBoardSeq = maxSeq;
      }
      _initialized = false;
      return null;
    }

    final workingMembers = <OrchestratorMemberView>[];
    final workingByLower = <String, OrchestratorMemberView>{};
    for (final m in snapshot.members) {
      if (m.status == OrchestratorLiveStatus.working) {
        workingMembers.add(m);
        workingByLower[m.name.toLowerCase()] = m;
      }
    }

    // 1. Scan all messages above _lastSeenBoardSeq without assuming sorted
    //    order, picking the highest-seq non-brief post from a working worker.
    _RunningTicker? freshBoardTicker;
    if (maxSeq > _lastSeenBoardSeq) {
      var bestFreshSeq = _lastSeenBoardSeq;
      for (final msg in messages) {
        if (msg.seq <= _lastSeenBoardSeq || msg.seq < bestFreshSeq) continue;
        if (msg.isBrief) continue;
        final member = workingByLower[msg.from.toLowerCase()];
        if (member == null) continue;
        final summary = _cleanBoardPostSummary(msg.text);
        if (summary.isEmpty) continue;
        bestFreshSeq = msg.seq;
        freshBoardTicker = _RunningTicker(
          kernelId: resolveOrchestratorAgentKernelId(
            agent: member.agent,
            model: member.model,
          ),
          workerName: member.name,
          text: summary,
          kind: _RunningTickerKind.boardMessage,
          boardSeq: msg.seq,
        );
      }
      _lastSeenBoardSeq = maxSeq;
    }

    // 2. Detect newly changed non-empty currentActivity on any working worker.
    _RunningTicker? freshActivityTicker;
    final nextActivities = <String, String>{};
    for (final m in workingMembers) {
      final activity = _normalizeSingleLine(m.currentActivity);
      nextActivities[m.name] = activity;
      if (_initialized &&
          activity.isNotEmpty &&
          activity != _lastActivities[m.name]) {
        freshActivityTicker = _RunningTicker(
          kernelId: resolveOrchestratorAgentKernelId(
            agent: m.agent,
            model: m.model,
          ),
          workerName: m.name,
          text: activity,
          kind: _RunningTickerKind.activity,
        );
      }
    }
    _lastActivities
      ..clear()
      ..addAll(nextActivities);

    final wasInitialized = _initialized;
    _initialized = true;

    // 3. Apply fresh events immediately when incremental updates arrive.
    if (wasInitialized) {
      if (freshBoardTicker != null) {
        return _current = freshBoardTicker;
      }
      if (freshActivityTicker != null) {
        return _current = freshActivityTicker;
      }
    }

    // 4. Keep current ticker pinned if its owner is still working and valid
    //    (guarding zero rebuilds on pure stepsCount / heartbeat ticks).
    final existing = _current;
    if (wasInitialized && existing != null) {
      switch (existing.kind) {
        case _RunningTickerKind.activity:
          final owner = workingByLower[existing.workerName.toLowerCase()];
          if (owner != null) {
            final liveActivity = nextActivities[owner.name] ?? '';
            if (liveActivity == existing.text && liveActivity.isNotEmpty) {
              return _current = _RunningTicker(
                kernelId: resolveOrchestratorAgentKernelId(
                  agent: owner.agent,
                  model: owner.model,
                ),
                workerName: owner.name,
                text: liveActivity,
                kind: _RunningTickerKind.activity,
              );
            }
          }
        case _RunningTickerKind.boardMessage:
          final owner = workingByLower[existing.workerName.toLowerCase()];
          if (owner != null) {
            return _current = _RunningTicker(
              kernelId: resolveOrchestratorAgentKernelId(
                agent: owner.agent,
                model: owner.model,
              ),
              workerName: owner.name,
              text: existing.text,
              kind: _RunningTickerKind.boardMessage,
              boardSeq: existing.boardSeq,
            );
          }
        case _RunningTickerKind.brief:
          final owner = workingByLower[existing.workerName.toLowerCase()];
          if (owner != null &&
              _extractBriefFirstLine(owner.brief) == existing.text) {
            return _current = _RunningTicker(
              kernelId: resolveOrchestratorAgentKernelId(
                agent: owner.agent,
                model: owner.model,
              ),
              workerName: owner.name,
              text: existing.text,
              kind: _RunningTickerKind.brief,
            );
          }
        case _RunningTickerKind.name:
          final owner = workingByLower[existing.text.toLowerCase()];
          if (owner != null) {
            return _current = _RunningTicker(
              kernelId: resolveOrchestratorAgentKernelId(
                agent: owner.agent,
                model: owner.model,
              ),
              workerName: '',
              text: owner.name,
              kind: _RunningTickerKind.name,
            );
          }
        case _RunningTickerKind.title:
          break;
      }
    }

    // 5. Deterministic fallback chain:
    //    working currentActivity -> latest working board post ->
    //    working brief first line -> working name -> snapshot.title.
    for (final m in workingMembers) {
      final activity = nextActivities[m.name] ?? '';
      if (activity.isNotEmpty) {
        return _current = _RunningTicker(
          kernelId: resolveOrchestratorAgentKernelId(
            agent: m.agent,
            model: m.model,
          ),
          workerName: m.name,
          text: activity,
          kind: _RunningTickerKind.activity,
        );
      }
    }

    _RunningTicker? latestBoardFallback;
    var bestFallbackSeq = -1;
    for (final msg in messages) {
      if (msg.isBrief || msg.seq < bestFallbackSeq) continue;
      final member = workingByLower[msg.from.toLowerCase()];
      if (member == null) continue;
      final summary = _cleanBoardPostSummary(msg.text);
      if (summary.isEmpty) continue;
      bestFallbackSeq = msg.seq;
      latestBoardFallback = _RunningTicker(
        kernelId: resolveOrchestratorAgentKernelId(
          agent: member.agent,
          model: member.model,
        ),
        workerName: member.name,
        text: summary,
        kind: _RunningTickerKind.boardMessage,
        boardSeq: msg.seq,
      );
    }
    if (latestBoardFallback != null) {
      return _current = latestBoardFallback;
    }

    for (final m in workingMembers) {
      final briefLine = _extractBriefFirstLine(m.brief);
      if (briefLine.isNotEmpty) {
        return _current = _RunningTicker(
          kernelId: resolveOrchestratorAgentKernelId(
            agent: m.agent,
            model: m.model,
          ),
          workerName: m.name,
          text: briefLine,
          kind: _RunningTickerKind.brief,
        );
      }
    }

    if (workingMembers.isNotEmpty) {
      final first = workingMembers.first;
      return _current = _RunningTicker(
        kernelId: resolveOrchestratorAgentKernelId(
          agent: first.agent,
          model: first.model,
        ),
        workerName: '',
        text: first.name,
        kind: _RunningTickerKind.name,
      );
    }

    final title = _normalizeSingleLine(snapshot.title);
    if (title.isEmpty) {
      return _current = null;
    }
    final fallbackKernelId = snapshot.members.isNotEmpty
        ? resolveOrchestratorAgentKernelId(
            agent: snapshot.members.first.agent,
            model: snapshot.members.first.model,
          )
        : '';
    return _current = _RunningTicker(
      kernelId: fallbackKernelId,
      workerName: '',
      text: title,
      kind: _RunningTickerKind.title,
    );
  }
}

@immutable
class _RunningBarSummary {
  const _RunningBarSummary({
    required this.visible,
    required this.visibleWorkers,
    required this.totalMemberCount,
    required this.runningCount,
    required this.ticker,
    required this.title,
    required this.alertKind,
    required this.failedActiveCount,
  });

  static const hidden = _RunningBarSummary(
    visible: false,
    visibleWorkers: [],
    totalMemberCount: 0,
    runningCount: 0,
    ticker: null,
    title: '',
    alertKind: _RunningAlertKind.none,
    failedActiveCount: 0,
  );

  final bool visible;
  final List<_RunningWorkerBadge> visibleWorkers;
  final int totalMemberCount;
  final int runningCount;
  final _RunningTicker? ticker;
  final String title;
  final _RunningAlertKind alertKind;
  final int failedActiveCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RunningBarSummary &&
          other.visible == visible &&
          other.totalMemberCount == totalMemberCount &&
          other.runningCount == runningCount &&
          other.ticker == ticker &&
          other.title == title &&
          other.alertKind == alertKind &&
          other.failedActiveCount == failedActiveCount &&
          listEquals(other.visibleWorkers, visibleWorkers);

  @override
  int get hashCode => Object.hash(
    visible,
    totalMemberCount,
    runningCount,
    ticker,
    title,
    alertKind,
    failedActiveCount,
    Object.hashAll(visibleWorkers),
  );
}

_RunningBarSummary _computeRunningBarSummary(
  OrchestratorSnapshot? snapshot, {
  required bool enabled,
  required _RunningTickerTracker tickerTracker,
}) {
  if (snapshot == null) {
    tickerTracker.reset();
    return _RunningBarSummary.hidden;
  }

  final runningCount = snapshot.runningCount;
  final hasImmediateAlert =
      enabled &&
      (snapshot.coordinatorBlock != null || snapshot.stallAlert != null);
  if (runningCount <= 0 && !hasImmediateAlert) {
    tickerTracker.resolve(snapshot);
    return _RunningBarSummary.hidden;
  }

  final ticker = tickerTracker.resolve(snapshot);

  final visibleWorkers = <_RunningWorkerBadge>[];
  if (runningCount > 0) {
    for (final m in snapshot.members) {
      if (m.status == OrchestratorLiveStatus.working) {
        visibleWorkers.add(
          _RunningWorkerBadge(
            name: m.name,
            kernelId: resolveOrchestratorAgentKernelId(
              agent: m.agent,
              model: m.model,
            ),
            isRunning: true,
          ),
        );
        if (visibleWorkers.length >= OrchestratorRunningBar.maxVisibleIcons) {
          break;
        }
      }
    }
    // Fill remaining badge slots with inactive (non-killed) teammates rendered
    // dimmed behind the active workers: waiting first, then stopped, newest first.
    if (visibleWorkers.length < OrchestratorRunningBar.maxVisibleIcons) {
      for (final targetStatus in const [
        OrchestratorLiveStatus.waiting,
        OrchestratorLiveStatus.stopped,
      ]) {
        for (var i = snapshot.members.length - 1; i >= 0; i--) {
          final m = snapshot.members[i];
          if (m.status != targetStatus) continue;
          visibleWorkers.add(
            _RunningWorkerBadge(
              name: m.name,
              kernelId: resolveOrchestratorAgentKernelId(
                agent: m.agent,
                model: m.model,
              ),
              isRunning: false,
            ),
          );
          if (visibleWorkers.length >= OrchestratorRunningBar.maxVisibleIcons) {
            break;
          }
        }
        if (visibleWorkers.length >= OrchestratorRunningBar.maxVisibleIcons) {
          break;
        }
      }
    }
  }

  final _RunningAlertKind alertKind;
  if (snapshot.coordinatorBlock case final block?) {
    alertKind = block.isQuota
        ? _RunningAlertKind.quota
        : _RunningAlertKind.auth;
  } else if (snapshot.stallAlert != null) {
    alertKind = _RunningAlertKind.stall;
  } else if (snapshot.failedActiveCount > 0) {
    alertKind = snapshot.hasQuotaFailure
        ? _RunningAlertKind.quota
        : _RunningAlertKind.errors;
  } else {
    alertKind = _RunningAlertKind.none;
  }

  return _RunningBarSummary(
    visible: true,
    visibleWorkers: List.unmodifiable(visibleWorkers),
    totalMemberCount: runningCount > 0 ? snapshot.activeMemberCount : 0,
    runningCount: runningCount,
    ticker: ticker,
    title: snapshot.title.trim(),
    alertKind: alertKind,
    failedActiveCount: snapshot.failedActiveCount,
  );
}

/// Computes how many overlapping kernel badges fit comfortably inside the
/// right cluster of the running bar of inner width [availableWidth].
///
/// The cap stays within `[0, OrchestratorRunningBar.maxVisibleIcons]` when
/// [candidateCount] > 0 (or `0` when [candidateCount] <= 0), balancing:
/// - generous reading room for the left 3D-flipping live activity ticker,
/// - [textScale]-scaled text reserves (including multi-digit count and `+N`
///   widths),
/// - a restrained visual share (~28% of inner width, matching
///   [StepWebIcons.defaultMax] = 5 icons at normal chat widths), and
/// - never squeezing the fixed right-side running count or the left ticker on
///   narrow widths (shrinking and ultimately hiding the badge stack to `0`
///   when horizontal space is tight).
@visibleForTesting
int computeOrchestratorVisibleIconCap({
  required double availableWidth,
  required int candidateCount,
  required int totalMemberCount,
  int? runningCount,
  required bool hasTitle,
  required bool hasWarning,
  required bool interactive,
  double textScale = 1.0,
}) {
  if (candidateCount <= 0) return 0;
  final maxCap = math.min(
    candidateCount,
    OrchestratorRunningBar.maxVisibleIcons,
  );
  if (!availableWidth.isFinite) return maxCap;
  if (availableWidth <= 0) return 0;

  final scale = textScale.isFinite && textScale > 1.0 ? textScale : 1.0;
  const badgeSize = _KernelBadgeStack.badgeSize;
  const step = _KernelBadgeStack.step;
  final countDigits = math.max(
    1,
    math.max(0, runningCount ?? totalMemberCount).toString().length,
  );
  final countLabelReserve = (70.0 + math.max(0, countDigits - 1) * 7.5) * scale;
  final minTickerReserve = 76.0 * scale;
  final maxTickerReserve = 148.0 * scale;
  final warningReserve = 15.0 + 67.0 * scale;
  const chevronReserve = 22.0;
  const clusterGapReserve = 14.0;
  const maxStackWidthRatio = 0.28;

  double overflowWidth(int k) {
    final hidden = totalMemberCount - k;
    if (hidden <= 0) return 0.0;
    final digits = hidden.toString().length;
    return 5.0 + (11.0 + digits * 7.5) * scale;
  }

  double occupiedWidth(int k) {
    final stackWidth = badgeSize + (k - 1) * step;
    return stackWidth + overflowWidth(k);
  }

  // Never shrink to a smaller cap whose "+N" overflow tag makes the
  // icon+overflow cluster wider than simply rendering all candidate badges
  // (e.g., 1 badge + "+1" vs. 2 or 3 badges without "+N").
  var narrowestCap = 1;
  var narrowestWidth = occupiedWidth(1);
  for (var k = 2; k <= maxCap; k++) {
    final width = occupiedWidth(k);
    if (width <= narrowestWidth) {
      narrowestWidth = width;
      narrowestCap = k;
    }
  }

  // Reserve room for the left 3D-flipping ticker (indicated by [hasTitle])
  // without starving either the ticker or the fixed right-side running count.
  final effectiveTickerReserve = hasTitle
      ? math.min(
          maxTickerReserve,
          math.max(minTickerReserve, availableWidth * 0.36),
        )
      : 0.0;
  final fixedReserve =
      countLabelReserve +
      effectiveTickerReserve +
      clusterGapReserve +
      (hasWarning ? warningReserve : 0.0) +
      (interactive ? chevronReserve : 0.0);
  final ratioLimit = availableWidth * maxStackWidthRatio;

  for (var k = maxCap; k >= narrowestCap; k--) {
    final stackWidth = badgeSize + (k - 1) * step;
    if (stackWidth > ratioLimit) continue;
    final totalNeeded = fixedReserve + occupiedWidth(k);
    if (totalNeeded <= availableWidth) {
      return k;
    }
  }
  return 0;
}

/// Minimalist running-state pill bar docked above the composer.
///
/// Displays a live 3D-flipping activity ticker on the left (an active worker's
/// native kernel icon + latest activity/board message via [FlipSwitcher]) and a
/// stable right-hand status cluster (overlapping [StepWebIcons]-style circular
/// kernel badges up to [maxVisibleIcons] = 5 with `+N` overflow + shimmering
/// running count + optional warning/chevron). Hides to 0 px whenever no worker
/// is actively running and no immediate coordinator/stall alert needs
/// attention. Tapping the bar opens and focuses `SidePanelSection.orchestrator`.
class OrchestratorRunningBar extends StatefulWidget {
  const OrchestratorRunningBar({super.key, required this.runtime, this.onTap});

  final OrchestratorRuntime? runtime;
  final VoidCallback? onTap;

  /// Maximum overlapping circular kernel icons rendered before overflowing,
  /// matching [StepWebIcons.defaultMax].
  static const int maxVisibleIcons = StepWebIcons.defaultMax;

  /// Incremented on every [_OrchestratorRunningBarState.build] call; exposed
  /// for rebuild-gating regression tests.
  @visibleForTesting
  static int debugBuildCount = 0;

  @override
  State<OrchestratorRunningBar> createState() => _OrchestratorRunningBarState();
}

class _OrchestratorRunningBarState extends State<OrchestratorRunningBar> {
  final _RunningTickerTracker _tickerTracker = _RunningTickerTracker();
  _RunningBarSummary _summary = _RunningBarSummary.hidden;
  OrchestratorSnapshot? _lastSnapshot;
  String? _lastBoardKey;
  bool _lastEnabled = false;
  int _boardGeneration = 0;

  @override
  void initState() {
    super.initState();
    _attachRuntime(widget.runtime);
  }

  void _syncSummaryFrom(OrchestratorRuntime? runtime) {
    if (runtime == null) {
      _tickerTracker.reset();
      _lastSnapshot = null;
      _lastBoardKey = null;
      _lastEnabled = false;
      _summary = _RunningBarSummary.hidden;
      return;
    }
    final boardKey = runtime.boardKey;
    final boardChanged = _lastBoardKey != null && boardKey != _lastBoardKey;
    if (boardChanged) {
      _tickerTracker.reset();
      _boardGeneration++;
    }
    _lastBoardKey = boardKey;
    final snapshot = runtime.snapshot;
    final enabled = runtime.isEnabled;
    if (!boardChanged &&
        identical(snapshot, _lastSnapshot) &&
        enabled == _lastEnabled) {
      return;
    }
    _lastSnapshot = snapshot;
    _lastEnabled = enabled;
    final prevResetGen = _tickerTracker.resetGeneration;
    _summary = _computeRunningBarSummary(
      snapshot,
      enabled: enabled,
      tickerTracker: _tickerTracker,
    );
    if (!boardChanged && _tickerTracker.resetGeneration != prevResetGen) {
      _boardGeneration++;
    }
  }

  void _attachRuntime(
    OrchestratorRuntime? runtime, {
    bool bumpGeneration = false,
  }) {
    if (bumpGeneration) {
      _boardGeneration++;
    }
    _tickerTracker.reset();
    runtime?.addListener(_onRuntimeChanged);
    _lastSnapshot = null;
    _lastBoardKey = runtime?.boardKey;
    _syncSummaryFrom(runtime);
  }

  void _onRuntimeChanged() {
    if (!mounted) return;
    final runtime = widget.runtime;
    if (runtime == null) return;
    final boardKey = runtime.boardKey;
    final boardChanged = _lastBoardKey != null && boardKey != _lastBoardKey;
    if (boardChanged) {
      _tickerTracker.reset();
      _boardGeneration++;
    }
    _lastBoardKey = boardKey;
    final snapshot = runtime.snapshot;
    final enabled = runtime.isEnabled;
    if (!boardChanged &&
        identical(snapshot, _lastSnapshot) &&
        enabled == _lastEnabled) {
      return;
    }
    _lastSnapshot = snapshot;
    _lastEnabled = enabled;
    final prevResetGen = _tickerTracker.resetGeneration;
    final next = _computeRunningBarSummary(
      snapshot,
      enabled: enabled,
      tickerTracker: _tickerTracker,
    );
    final trackerReset = _tickerTracker.resetGeneration != prevResetGen;
    if (trackerReset && !boardChanged) {
      _boardGeneration++;
    }
    if (!boardChanged && !trackerReset && next == _summary) return;
    setState(() => _summary = next);
  }

  @override
  void didUpdateWidget(covariant OrchestratorRunningBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime?.removeListener(_onRuntimeChanged);
      _attachRuntime(widget.runtime, bumpGeneration: true);
    } else {
      _syncSummaryFrom(widget.runtime);
    }
  }

  @override
  void dispose() {
    widget.runtime?.removeListener(_onRuntimeChanged);
    super.dispose();
  }

  Color _cutoutRingColor({required bool hovered}) {
    final style = ThemeSurfaceStyle.current;
    if (style != null) {
      final base = Color.lerp(
        style.bubbleSurfaceTop,
        style.bubbleSurfaceBottom,
        0.5,
      )!;
      final surface = hovered
          ? Color.alphaBlend(style.rowHoverTop, base)
          : base;
      return Color.alphaBlend(surface, AppColors.conversationSurface);
    }
    return hovered
        ? Color.alphaBlend(AppColors.bubbleHover, AppColors.bubbleFill)
        : AppColors.bubbleFill;
  }

  String? _alertText(AppLocalizations l10n, _RunningBarSummary summary) =>
      switch (summary.alertKind) {
        _RunningAlertKind.none => null,
        _RunningAlertKind.quota => l10n.orchestratorStatusQuotaBlocked,
        _RunningAlertKind.auth => l10n.orchestratorStatusAuthBlocked,
        _RunningAlertKind.stall => l10n.orchestratorStatusStalled,
        _RunningAlertKind.errors => l10n.orchestratorStatusErrors(
          summary.failedActiveCount,
        ),
      };

  @override
  Widget build(BuildContext context) {
    OrchestratorRunningBar.debugBuildCount++;

    if (!_summary.visible) {
      return const SizedBox(
        width: double.infinity,
        key: ValueKey('orchestrator-running-bar-none'),
      );
    }

    final summary = _summary;
    final l10n = context.l10n;
    final radius = BorderRadius.circular(DockRadius.pill);
    final warningText = _alertText(l10n, summary);
    final interactive = widget.onTap != null;

    Widget buildBar({required bool hovered}) {
      final effectiveHover = interactive && hovered;
      final cutoutColor = _cutoutRingColor(hovered: effectiveHover);
      final pill = OpticalHoverRim.card(
        borderRadius: radius,
        margin: const EdgeInsets.symmetric(horizontal: 10),
        showInnerTopHighlight: true,
        enabled: interactive,
        hovered: effectiveHover,
        clipBehavior: Clip.antiAlias,
        fallbackDecoration: BoxDecoration(
          color: effectiveHover ? AppColors.bubbleHover : AppColors.bubbleFill,
          borderRadius: radius,
          border: Border.all(color: AppColors.bubbleBorder()),
        ),
        child: SizedBox(
          height: DockBar.innerHeight,
          child: Padding(
            padding: const EdgeInsets.only(left: 11, right: 10),
            child: LayoutBuilder(
              builder: (context, constraints) => _buildRow(
                context,
                availableWidth: constraints.maxWidth,
                l10n: l10n,
                summary: summary,
                warningText: warningText,
                cutoutColor: cutoutColor,
                hovered: effectiveHover,
                interactive: interactive,
              ),
            ),
          ),
        ),
      );

      if (!interactive) {
        return KeyedSubtree(
          key: const ValueKey('orchestrator-running-bar'),
          child: pill,
        );
      }
      return Tooltip(
        message: l10n.orchestratorOpenSidePanel,
        waitDuration: const Duration(milliseconds: 500),
        child: Semantics(
          button: true,
          label: l10n.orchestratorOpenSidePanel,
          child: GestureDetector(
            key: const ValueKey('orchestrator-running-bar'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: pill,
          ),
        ),
      );
    }

    return Padding(
      key: const ValueKey('orchestrator-running-bar-slot'),
      padding: const EdgeInsets.only(bottom: 8),
      child: interactive
          ? HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => buildBar(hovered: hovered),
            )
          : buildBar(hovered: false),
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required double availableWidth,
    required AppLocalizations l10n,
    required _RunningBarSummary summary,
    required String? warningText,
    required Color cutoutColor,
    required bool hovered,
    required bool interactive,
  }) {
    final hasRunning = summary.runningCount > 0;
    final ticker = summary.ticker;
    final textScale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(DockBar.fontSize) /
          DockBar.fontSize,
    );
    final visibleCap = hasRunning
        ? computeOrchestratorVisibleIconCap(
            availableWidth: availableWidth,
            candidateCount: summary.visibleWorkers.length,
            totalMemberCount: summary.totalMemberCount,
            runningCount: summary.runningCount,
            hasTitle: ticker != null,
            hasWarning: warningText != null,
            interactive: interactive,
            textScale: textScale,
          )
        : 0;
    final displayedWorkers = visibleCap <= 0
        ? const <_RunningWorkerBadge>[]
        : visibleCap >= summary.visibleWorkers.length
        ? summary.visibleWorkers
        : summary.visibleWorkers.sublist(0, visibleCap);
    final showBadgeStack = hasRunning && displayedWorkers.isNotEmpty;
    final overflow = showBadgeStack
        ? math.max(0, summary.totalMemberCount - displayedWorkers.length)
        : 0;

    final double tickerMinWidth = ticker != null ? 24.0 : 0.0;
    final double stackClusterWidth = showBadgeStack
        ? 10.0 +
              _KernelBadgeStack.badgeSize +
              (displayedWorkers.length - 1) * _KernelBadgeStack.step +
              (overflow > 0
                  ? 5.0 + (11.0 + overflow.toString().length * 7.5) * textScale
                  : 0.0)
        : 0.0;
    final double labelStartPad = overflow > 0
        ? 8.0
        : (showBadgeStack ? 7.0 : 0.0);
    final double compactWarningReserve = hasRunning && warningText != null
        ? 18.0
        : 0.0;
    final double maxLabelWidth = availableWidth.isFinite
        ? math.max(
            48.0,
            availableWidth -
                tickerMinWidth -
                stackClusterWidth -
                labelStartPad -
                compactWarningReserve,
          )
        : double.infinity;

    final Widget tickerSlot = ticker == null
        ? const SizedBox.shrink()
        : LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 24) return const SizedBox.shrink();
              final trailingGap = !showBadgeStack && constraints.maxWidth >= 44
                  ? 8.0
                  : 0.0;
              final showText = constraints.maxWidth - trailingGap >= 36;
              return Padding(
                padding: EdgeInsetsDirectional.only(end: trailingGap),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: KeyedSubtree(
                    key: ValueKey(_boardGeneration),
                    child: FlipSwitcher(
                      key: const ValueKey('orchestrator-running-ticker'),
                      child: _RunningTickerLine(
                        key: ValueKey(ticker.flipKey),
                        ticker: ticker,
                        showText: showText,
                      ),
                    ),
                  ),
                ),
              );
            },
          );

    final Widget alertTitleSlot = summary.title.isEmpty
        ? const SizedBox.shrink()
        : LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 42) return const SizedBox.shrink();
              return Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 10),
                  child: Text(
                    summary.title,
                    key: const ValueKey('orchestrator-running-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: DockBar.fontSize,
                    ),
                  ),
                ),
              );
            },
          );

    final Widget countLabel = ShimmerText(
      l10n.orchestratorRunningCount(summary.runningCount),
      key: const ValueKey('orchestrator-running-label'),
      ellipsis: false,
      padding: EdgeInsets.zero,
      style: const TextStyle(
        fontSize: DockBar.fontSize,
        fontWeight: FontWeight.w500,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );

    return GiveWayRow(
      children: [
        if (hasRunning) ...[
          GiveWay.fill(tickerSlot, minWidth: tickerMinWidth),
          if (showBadgeStack)
            GiveWay(
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 10),
                child: _KernelBadgeStack(
                  workers: displayedWorkers,
                  cutoutColor: cutoutColor,
                ),
              ),
            ),
          if (overflow > 0)
            GiveWay(
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 5),
                child: Text(
                  '+$overflow',
                  key: const ValueKey('orchestrator-running-overflow'),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: DockBar.fontSize,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          GiveWay(
            Padding(
              padding: EdgeInsetsDirectional.only(start: labelStartPad),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxLabelWidth),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: countLabel,
                ),
              ),
            ),
          ),
        ] else ...[
          GiveWay(Icon(Codicons.warning, size: 13.5, color: AppColors.caution)),
          GiveWay(
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: Text(
                warningText ?? l10n.orchestratorStatusStalled,
                key: const ValueKey('orchestrator-running-alert-label'),
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: AppColors.caution,
                  fontSize: DockBar.fontSize,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          GiveWay.fill(alertTitleSlot),
        ],
        if (hasRunning && warningText != null)
          GiveWay(
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                key: const ValueKey('orchestrator-running-warning'),
                children: [
                  Icon(Codicons.warning, size: 12, color: AppColors.caution),
                  const SizedBox(width: 3),
                  Text(
                    warningText,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: AppColors.caution,
                      fontSize: DockBar.fontSize,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            priority: 1,
            compact: Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: Icon(
                Codicons.warning,
                key: const ValueKey('orchestrator-running-warning'),
                size: 12,
                color: AppColors.caution,
              ),
            ),
          ),
        if (interactive)
          GiveWay(
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: Icon(
                Codicons.chevronRight,
                size: 13.5,
                color: hovered ? AppColors.text : AppColors.textMuted,
              ),
            ),
            priority: 0,
          ),
      ],
    );
  }
}

/// Single-line live activity entry rendered inside [FlipSwitcher] on the left
/// side of [OrchestratorRunningBar].
class _RunningTickerLine extends StatelessWidget {
  const _RunningTickerLine({
    super.key,
    required this.ticker,
    required this.showText,
  });

  final _RunningTicker ticker;
  final bool showText;

  static const double _iconSize = 14.0;
  static const StrutStyle _lineStrut = StrutStyle(
    fontSize: DockBar.fontSize,
    height: 1.35,
    forceStrutHeight: true,
  );

  @override
  Widget build(BuildContext context) {
    final Widget icon = ticker.kernelId.isNotEmpty
        ? ListenableBuilder(
            listenable: Listenable.merge([
              KernelPluginManager.currentChanges,
              ?KernelPluginManager.current,
            ]),
            builder: (context, _) => SizedBox.square(
              dimension: _iconSize,
              child: Center(
                child: OrchestratorKernelIcon(
                  kernelId: ticker.kernelId,
                  size: _iconSize,
                ),
              ),
            ),
          )
        : AppIcon(SvgIcons.swarm, size: _iconSize, color: AppColors.textMuted);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        icon,
        if (showText) ...[
          const SizedBox(width: 7),
          Expanded(
            child: ticker.workerName.isNotEmpty
                ? Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: ticker.workerName,
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: DockBar.fontSize,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        TextSpan(
                          text: ' · ',
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: DockBar.fontSize,
                          ),
                        ),
                        TextSpan(
                          text: ticker.text,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: DockBar.fontSize,
                          ),
                        ),
                      ],
                    ),
                    key: const ValueKey('orchestrator-running-ticker-text'),
                    strutStyle: _lineStrut,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  )
                : Text(
                    ticker.text,
                    key: const ValueKey('orchestrator-running-ticker-text'),
                    strutStyle: _lineStrut,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: DockBar.fontSize,
                    ),
                  ),
          ),
        ],
      ],
    );
  }
}

/// Overlapping circular kernel-icon stack modelled directly on [StepWebIcons].
class _KernelBadgeStack extends StatelessWidget {
  const _KernelBadgeStack({required this.workers, required this.cutoutColor});

  final List<_RunningWorkerBadge> workers;
  final Color cutoutColor;

  static const badgeSize = StepWebIcons.badgeSize;
  static const innerSize = StepWebIcons.innerSize;
  static const iconSize = 13.0;
  static const step = StepWebIcons.step;

  @override
  Widget build(BuildContext context) {
    if (workers.isEmpty) {
      return const SizedBox(height: badgeSize);
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        KernelPluginManager.currentChanges,
        ?KernelPluginManager.current,
      ]),
      builder: (context, _) {
        final animate =
            !MediaQuery.disableAnimationsOf(context) &&
            TickerMode.valuesOf(context).enabled;
        final stackWidth = badgeSize + (workers.length - 1) * step;
        // Paint from right to left so index 0 (the leftmost active running
        // worker) renders last and stays on top of dimmed trailing teammates.
        final stack = Stack(
          key: const ValueKey('orchestrator-running-icon-stack'),
          clipBehavior: Clip.none,
          children: [
            for (var i = workers.length - 1; i >= 0; i--)
              if (animate)
                AnimatedPositioned(
                  key: ValueKey(
                    'orchestrator-running-badge-${workers[i].name}',
                  ),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  left: i * step,
                  top: 0,
                  child: _AnimatedKernelBadge(
                    index: i,
                    kernelId: workers[i].kernelId,
                    isRunning: workers[i].isRunning,
                    cutoutColor: cutoutColor,
                  ),
                )
              else
                Positioned(
                  key: ValueKey(
                    'orchestrator-running-badge-${workers[i].name}',
                  ),
                  left: i * step,
                  top: 0,
                  child: _AnimatedKernelBadge(
                    index: i,
                    kernelId: workers[i].kernelId,
                    isRunning: workers[i].isRunning,
                    cutoutColor: cutoutColor,
                  ),
                ),
          ],
        );

        return animate
            ? AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                width: stackWidth,
                height: badgeSize,
                child: stack,
              )
            : SizedBox(width: stackWidth, height: badgeSize, child: stack);
      },
    );
  }
}

class _AnimatedKernelBadge extends StatefulWidget {
  const _AnimatedKernelBadge({
    required this.index,
    required this.kernelId,
    required this.isRunning,
    required this.cutoutColor,
  });

  final int index;
  final String kernelId;
  final bool isRunning;
  final Color cutoutColor;

  /// Opacity applied to non-running teammate icons so active running badges
  /// stay visually prominent while the stack stays richly populated.
  static const double inactiveIconOpacity = 0.42;

  @override
  State<_AnimatedKernelBadge> createState() => _AnimatedKernelBadgeState();
}

class _AnimatedKernelBadgeState extends State<_AnimatedKernelBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _progress;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _scaleAnimation;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final delayMs = math.min(widget.index, 6) * 24;
    const enterMs = 200;
    final totalMs = delayMs + enterMs;
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: totalMs),
    );
    _progress = CurvedAnimation(
      parent: _controller,
      curve: Interval(delayMs / totalMs, 1.0, curve: Curves.easeOutCubic),
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(-0.22, 0),
      end: Offset.zero,
    ).animate(_progress);
    _scaleAnimation = Tween<double>(begin: 0.65, end: 1.0).animate(_progress);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    if (!_started) {
      _started = true;
      if (still) {
        _controller.value = 1.0;
      } else {
        _controller.forward();
      }
    } else if (still && !_controller.isCompleted) {
      _controller.value = 1.0;
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.isRunning;
    final fill = Color.alphaBlend(
      AppColors.text.withValues(alpha: active ? 0.08 : 0.04),
      widget.cutoutColor,
    );
    final outline = AppColors.text.withValues(alpha: active ? 0.14 : 0.08);
    final iconOpacity = active ? 1.0 : _AnimatedKernelBadge.inactiveIconOpacity;

    return FadeTransition(
      opacity: _progress,
      child: SlideTransition(
        position: _slideAnimation,
        child: ScaleTransition(
          scale: _scaleAnimation,
          child: Container(
            width: _KernelBadgeStack.badgeSize,
            height: _KernelBadgeStack.badgeSize,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.cutoutColor,
            ),
            child: Container(
              width: _KernelBadgeStack.innerSize,
              height: _KernelBadgeStack.innerSize,
              decoration: BoxDecoration(shape: BoxShape.circle, color: fill),
              foregroundDecoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: outline, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              alignment: Alignment.center,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: iconOpacity,
                child: OrchestratorKernelIcon(
                  kernelId: widget.kernelId,
                  size: _KernelBadgeStack.iconSize,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
