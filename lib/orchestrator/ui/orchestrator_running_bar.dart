import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart';

import '../../base/give_way_row.dart';
import '../../chat/panels/panel_card.dart' show DockBar, DockRadius;
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/kernel_switch_block.dart' show KernelSwitchEndpoint;
import '../../chat/widgets/shimmer_text.dart';
import '../../icons/brand_logos.dart' show BrandLogo, ClaudeColorLogo;
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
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

@immutable
class _RunningBarSummary {
  const _RunningBarSummary({
    required this.visible,
    required this.visibleWorkers,
    required this.runningCount,
    required this.title,
    required this.alertKind,
    required this.failedActiveCount,
  });

  static const hidden = _RunningBarSummary(
    visible: false,
    visibleWorkers: [],
    runningCount: 0,
    title: '',
    alertKind: _RunningAlertKind.none,
    failedActiveCount: 0,
  );

  final bool visible;
  final List<_RunningWorkerBadge> visibleWorkers;
  final int runningCount;
  final String title;
  final _RunningAlertKind alertKind;
  final int failedActiveCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RunningBarSummary &&
          other.visible == visible &&
          other.runningCount == runningCount &&
          other.title == title &&
          other.alertKind == alertKind &&
          other.failedActiveCount == failedActiveCount &&
          listEquals(other.visibleWorkers, visibleWorkers);

  @override
  int get hashCode => Object.hash(
    visible,
    runningCount,
    title,
    alertKind,
    failedActiveCount,
    Object.hashAll(visibleWorkers),
  );
}

_RunningBarSummary _computeRunningBarSummary(
  OrchestratorSnapshot? snapshot, {
  required bool enabled,
}) {
  if (snapshot == null) return _RunningBarSummary.hidden;

  final runningCount = snapshot.runningCount;
  final hasImmediateAlert =
      enabled &&
      (snapshot.coordinatorBlock != null || snapshot.stallAlert != null);
  if (runningCount <= 0 && !hasImmediateAlert) {
    return _RunningBarSummary.hidden;
  }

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
    runningCount: runningCount,
    title: snapshot.title.trim(),
    alertKind: alertKind,
    failedActiveCount: snapshot.failedActiveCount,
  );
}

/// Computes how many overlapping kernel badges fit comfortably inside the
/// running bar's inner row of width [availableWidth].
///
/// The cap stays within `[1, OrchestratorRunningBar.maxVisibleIcons]` when
/// [candidateCount] > 0 (or `0` when [candidateCount] <= 0), balancing:
/// - a restrained visual share (~31% of inner width, reaching all 10 icons at
///   standard wide chat viewports >= ~550px), and
/// - horizontal breathing room for the running-count label, optional title,
///   warning banner, trailing chevron, and the `+N · ` overflow indicator
///   whenever `cap < runningCount`.
@visibleForTesting
int computeOrchestratorVisibleIconCap({
  required double availableWidth,
  required int candidateCount,
  required int runningCount,
  required bool hasTitle,
  required bool hasWarning,
  required bool interactive,
}) {
  if (candidateCount <= 0) return 0;
  final maxCap = math.min(
    candidateCount,
    OrchestratorRunningBar.maxVisibleIcons,
  );
  if (!availableWidth.isFinite) return maxCap;

  const badgeSize = _KernelBadgeStack.badgeSize;
  const step = _KernelBadgeStack.step;
  const countLabelReserve = 92.0;
  const overflowReserve = 40.0;
  const titleReserve = 110.0;
  const warningReserve = 82.0;
  const chevronReserve = 22.0;
  const maxStackWidthRatio = 0.31;

  double occupiedWidth(int k) {
    final stackWidth = badgeSize + (k - 1) * step;
    return stackWidth + (k < runningCount ? overflowReserve : 0.0);
  }

  // Never shrink to a smaller cap whose "+N · " overflow tag makes the
  // icon+overflow cluster wider than simply rendering all running badges
  // (e.g., 1 badge + "+1 · " = 62px vs. 2 badges = 37px, or 3 badges = 52px).
  var narrowestCap = 1;
  var narrowestWidth = occupiedWidth(1);
  for (var k = 2; k <= maxCap; k++) {
    final width = occupiedWidth(k);
    if (width < narrowestWidth) {
      narrowestWidth = width;
      narrowestCap = k;
    }
  }
  if (availableWidth <= 0) return narrowestCap;

  // On wide bars (>= 330px inner width) reserve the full 110px for the title;
  // on narrow bars let the title yield smoothly (matching titleSlot's <42px
  // auto-hide) instead of starving icons into an unnecessary "+N" overflow.
  final effectiveTitleReserve = hasTitle
      ? math.min(titleReserve, math.max(0.0, availableWidth - 220.0))
      : 0.0;
  final fixedReserve =
      countLabelReserve +
      effectiveTitleReserve +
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
  return narrowestCap;
}

/// Minimalist running-state pill bar docked above the composer.
///
/// Mirrors [StepWebIcons]' circular overlapping favicon stack on the left
/// (strictly using worker kernel/agent icons, up to [maxVisibleIcons] = 10 and
/// adaptively trimmed when horizontal space tightens, with `+N` overflow +
/// total running count) and hides to 0 px whenever no worker is actively
/// running and no immediate coordinator/stall alert needs attention. Tapping
/// the bar opens and focuses `SidePanelSection.orchestrator`.
class OrchestratorRunningBar extends StatefulWidget {
  const OrchestratorRunningBar({super.key, required this.runtime, this.onTap});

  final OrchestratorRuntime? runtime;
  final VoidCallback? onTap;

  /// Maximum overlapping circular kernel icons rendered before overflowing.
  static const int maxVisibleIcons = 10;

  /// Incremented on every [_OrchestratorRunningBarState.build] call; exposed
  /// for rebuild-gating regression tests.
  @visibleForTesting
  static int debugBuildCount = 0;

  @override
  State<OrchestratorRunningBar> createState() => _OrchestratorRunningBarState();
}

class _OrchestratorRunningBarState extends State<OrchestratorRunningBar> {
  _RunningBarSummary _summary = _RunningBarSummary.hidden;
  OrchestratorSnapshot? _lastSnapshot;
  bool _lastEnabled = false;

  @override
  void initState() {
    super.initState();
    _attachRuntime(widget.runtime);
  }

  void _syncSummaryFrom(OrchestratorRuntime? runtime) {
    if (runtime == null) {
      _lastSnapshot = null;
      _lastEnabled = false;
      _summary = _RunningBarSummary.hidden;
      return;
    }
    final snapshot = runtime.snapshot;
    final enabled = runtime.isEnabled;
    if (identical(snapshot, _lastSnapshot) && enabled == _lastEnabled) {
      return;
    }
    _lastSnapshot = snapshot;
    _lastEnabled = enabled;
    _summary = _computeRunningBarSummary(snapshot, enabled: enabled);
  }

  void _attachRuntime(OrchestratorRuntime? runtime) {
    runtime?.addListener(_onRuntimeChanged);
    _lastSnapshot = null;
    _syncSummaryFrom(runtime);
  }

  void _onRuntimeChanged() {
    if (!mounted) return;
    final runtime = widget.runtime;
    if (runtime == null) return;
    final snapshot = runtime.snapshot;
    final enabled = runtime.isEnabled;
    if (identical(snapshot, _lastSnapshot) && enabled == _lastEnabled) {
      return;
    }
    _lastSnapshot = snapshot;
    _lastEnabled = enabled;
    final next = _computeRunningBarSummary(snapshot, enabled: enabled);
    if (next == _summary) return;
    setState(() => _summary = next);
  }

  @override
  void didUpdateWidget(covariant OrchestratorRunningBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime?.removeListener(_onRuntimeChanged);
      _attachRuntime(widget.runtime);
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
            padding: EdgeInsets.only(
              left: summary.runningCount > 0 ? 7 : 11,
              right: 10,
            ),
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
    final visibleCap = hasRunning
        ? computeOrchestratorVisibleIconCap(
            availableWidth: availableWidth,
            candidateCount: summary.visibleWorkers.length,
            runningCount: summary.runningCount,
            hasTitle: summary.title.isNotEmpty,
            hasWarning: warningText != null,
            interactive: interactive,
          )
        : 0;
    final displayedWorkers = visibleCap >= summary.visibleWorkers.length
        ? summary.visibleWorkers
        : summary.visibleWorkers.sublist(0, visibleCap);
    var displayedRunningCount = 0;
    for (final worker in displayedWorkers) {
      if (worker.isRunning) displayedRunningCount++;
    }
    final overflow = hasRunning
        ? math.max(0, summary.runningCount - displayedRunningCount)
        : 0;

    final Widget titleSlot = summary.title.isEmpty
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

    return GiveWayRow(
      children: [
        if (hasRunning) ...[
          GiveWay(
            _KernelBadgeStack(
              workers: displayedWorkers,
              cutoutColor: cutoutColor,
            ),
          ),
          if (overflow > 0)
            GiveWay(
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '+$overflow',
                      key: const ValueKey('orchestrator-running-overflow'),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '·',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          GiveWay(
            Padding(
              padding: EdgeInsetsDirectional.only(start: overflow > 0 ? 0 : 7),
              child: ShimmerText(
                l10n.orchestratorRunningCount(summary.runningCount),
                key: const ValueKey('orchestrator-running-label'),
                ellipsis: false,
                padding: EdgeInsets.zero,
                style: const TextStyle(
                  fontSize: DockBar.fontSize,
                  fontWeight: FontWeight.w500,
                  fontFeatures: [FontFeature.tabularFigures()],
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
        ],
        GiveWay.fill(titleSlot),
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

/// Overlapping circular kernel-icon stack modelled directly on [StepWebIcons].
class _KernelBadgeStack extends StatelessWidget {
  const _KernelBadgeStack({required this.workers, required this.cutoutColor});

  final List<_RunningWorkerBadge> workers;
  final Color cutoutColor;

  static const badgeSize = 22.0;
  static const ringWidth = 1.0;
  static const innerSize = badgeSize - ringWidth * 2;
  static const iconSize = 13.0;
  static const step = 15.0;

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
