import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'blueprint_card.dart';
import 'orchestrator_card_primitives.dart';

/// Unified top-pinned Orchestrator Workspace Panel shared across Design,
/// Standby, Running, Awaiting-Decision, and Completed states.
///
/// Design and execution render the exact same horizontal stage topology
/// (`指挥官 -> 执行角色 -> 审查角色`) so users never switch mental models:
/// - In Design Mode: clicking any node expands inline configuration.
/// - In Running / Standby / Completed Mode: clicking any spawned role card
///   drills into that member's independent live conversation drawer.
class OrchestratorWorkspacePanel extends StatelessWidget {
  const OrchestratorWorkspacePanel({
    super.key,
    required this.runtime,
    this.collapsed = false,
    this.onToggleCollapsed,
    this.onUpdateDraft,
    this.onSaveDraft,
    this.onUseSavedMode,
    this.onExitDesign,
    this.onEditMode,
    this.onDeleteMode,
    this.onOpenMember,
    this.onMentionMember,
    this.onFocusCoordinator,
    this.onStopMember,
    this.onFallbackMember,
  });

  final OrchestratorRuntime runtime;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;
  final ValueChanged<OrchestratorMode>? onUpdateDraft;
  final VoidCallback? onSaveDraft;
  final ValueChanged<String>? onUseSavedMode;
  final VoidCallback? onExitDesign;
  final ValueChanged<String>? onEditMode;
  final ValueChanged<String>? onDeleteMode;
  final ValueChanged<String>? onOpenMember;
  final ValueChanged<String>? onMentionMember;
  final VoidCallback? onFocusCoordinator;
  final ValueChanged<String>? onStopMember;
  final ValueChanged<String>? onFallbackMember;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final designing = runtime.isDesigning;
    final draft = runtime.draft;

    // 1. Design mode before first draft exists: lightweight factual bar only.
    if (designing && draft == null) {
      return _buildDesignWaitingBar(context, p);
    }

    // 2. Collapsed single-line bar with clickable member chips.
    if (collapsed) {
      return _buildCollapsedBar(context, p);
    }

    // 3. Design mode with an active draft: inline Blueprint topology.
    if (designing && draft != null) {
      return OrchestratorBlueprintCard(
        key: const ValueKey('orchestrator-workspace-panel'),
        draft: draft,
        fallbackAgents: runtime.availableAgents,
        onUpdateDraft: onUpdateDraft,
        onSaveDraft: onSaveDraft,
        onUseSavedMode: onUseSavedMode,
        onExitDesign: onExitDesign,
        onDeleteMode:
            draft.isEditingExisting &&
                !draft.mode.builtIn &&
                onDeleteMode != null
            ? () => onDeleteMode!(draft.mode.id)
            : null,
        onCollapse: onToggleCollapsed,
      );
    }

    // 4. Standby / Running / Awaiting-Decision / Completed unified live board.
    return _buildLiveTopologyPanel(context, p);
  }

  Widget _buildDesignWaitingBar(BuildContext context, OrchestratorPalette p) {
    final agents = runtime.availableAgents;
    final readyLabel = agents.isEmpty
        ? '直接在下方描述你想要的协作分工，AI 会生成编排拓扑'
        : '已就绪：${agents.map((a) => a.label).join(' · ')} · 直接在下方描述分工，AI 会生成编排拓扑';
    return OrchestratorCardFrame(
      key: const ValueKey('orchestrator-design-banner'),
      borderRadius: 10,
      borderColor: p.border,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(Codicons.typeHierarchySub, size: 14, color: p.accent),
          const SizedBox(width: 7),
          Text(
            '设计编排模式',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              readyLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textMuted, fontSize: 11.5),
            ),
          ),
          if (onExitDesign != null) ...[
            const SizedBox(width: 8),
            OrchestratorCompactButton(
              key: const ValueKey('orchestrator-exit-design-btn'),
              label: '退出设计',
              tone: OrchestratorButtonTone.ghost,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              fontSize: 11.5,
              onTap: onExitDesign,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCollapsedBar(BuildContext context, OrchestratorPalette p) {
    final mode = runtime.isDesigning
        ? runtime.draft?.mode
        : (runtime.activeMode ?? runtime.draft?.mode);
    final title = mode?.name ?? runtime.contract?.modeName ?? '编排面板';
    final visibleMembers = [
      for (final m in runtime.members)
        if (m.status != OrchestratorMemberStatus.killed) m,
    ];
    final phaseBadge = _phaseBadge(p);

    return OrchestratorCardFrame(
      key: const ValueKey('orchestrator-panel-collapsed'),
      borderRadius: 10,
      borderColor: p.border,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Icon(Codicons.typeHierarchySub, size: 14, color: p.accent),
          const SizedBox(width: 7),
          Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 7),
          OrchestratorTag(
            label: phaseBadge.label,
            backgroundColor: phaseBadge.bg,
            borderColor: phaseBadge.border,
            foregroundColor: phaseBadge.fg,
          ),
          if (visibleMembers.isNotEmpty) ...[
            const SizedBox(width: 10),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final m in visibleMembers) ...[
                      _CollapsedMemberChip(
                        member: m,
                        onTap: onOpenMember == null
                            ? null
                            : () => onOpenMember!(m.id),
                      ),
                      const SizedBox(width: 5),
                    ],
                  ],
                ),
              ),
            ),
          ] else
            const Spacer(),
          const SizedBox(width: 6),
          OrchestratorCompactButton(
            key: const ValueKey('orchestrator-panel-expand-btn'),
            label: '展开画布',
            tone: OrchestratorButtonTone.ghost,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            fontSize: 11,
            onTap: onToggleCollapsed,
          ),
        ],
      ),
    );
  }

  Widget _buildLiveTopologyPanel(BuildContext context, OrchestratorPalette p) {
    final mode = runtime.activeMode ?? runtime.draft?.mode;
    final title = mode?.name ?? runtime.contract?.modeName ?? '编排模式';
    final phaseBadge = _phaseBadge(p);
    final liveMembers = runtime.members;
    final hasAnyRun =
        liveMembers.isNotEmpty ||
        runtime.contract != null ||
        runtime.delivery != null;

    // Pair template roles with live spawned members, plus any dynamically
    // spawned members not listed in the template.
    final matchedMemberIds = <String>{};
    OrchestratorMemberState? matchForRole(OrchestratorRole role) {
      for (final m in liveMembers) {
        if (matchedMemberIds.contains(m.id)) continue;
        if (m.id == role.id ||
            m.name == role.name ||
            m.role == role.name) {
          matchedMemberIds.add(m.id);
          return m;
        }
      }
      return null;
    }

    final buildNodes = <_TopologyNodeData>[];
    final verifyNodes = <_TopologyNodeData>[];

    if (mode != null) {
      for (final role in mode.buildRoles) {
        buildNodes.add(
          _TopologyNodeData(role: role, member: matchForRole(role)),
        );
      }
      for (final role in mode.verifyRoles) {
        verifyNodes.add(
          _TopologyNodeData(role: role, member: matchForRole(role)),
        );
      }
    }

    for (final m in liveMembers) {
      if (matchedMemberIds.contains(m.id)) continue;
      final node = _TopologyNodeData(member: m);
      if (m.stage == OrchestratorRoleStage.verify) {
        verifyNodes.add(node);
      } else {
        buildNodes.add(node);
      }
    }

    final leader = mode?.leader ?? const OrchestratorLeader();
    final leaderSub = leader.strategy == OrchestratorLeaderStrategy.inherit
        ? '沿用当前会话'
        : leader.model.isEmpty
        ? leader.agentLabel
        : '${leader.agentLabel} · ${leader.model}';
    final leaderDuty = switch (runtime.phase) {
      OrchestratorPhase.running => '调度执行中 · 下方输入框直达',
      OrchestratorPhase.awaitingDecision => '等待你拍板后继续调度',
      OrchestratorPhase.completed => '本轮任务已合并交付',
      _ => hasAnyRun ? '拆活、调度与合并' : '在下方输入需求即可开工',
    };

    return OrchestratorCardFrame(
      key: const ValueKey('orchestrator-workspace-panel'),
      borderRadius: 11,
      borderColor: p.border,
      padding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Codicons.typeHierarchySub, size: 15, color: p.accent),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OrchestratorTag(
                label: phaseBadge.label,
                backgroundColor: phaseBadge.bg,
                borderColor: phaseBadge.border,
                foregroundColor: phaseBadge.fg,
                fontSize: 11,
              ),
              const Spacer(),
              if (mode != null && onEditMode != null)
                OrchestratorCompactButton(
                  key: const ValueKey('panel-edit-mode-btn'),
                  label: '编辑模式',
                  tone: OrchestratorButtonTone.ghost,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  fontSize: 11,
                  onTap: () => onEditMode!(mode.id),
                ),
              if (mode != null && !mode.builtIn && onDeleteMode != null) ...[
                const SizedBox(width: 2),
                OrchestratorCompactButton(
                  key: const ValueKey('panel-delete-mode-btn'),
                  label: '删除',
                  tone: OrchestratorButtonTone.dangerGhost,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  fontSize: 11,
                  onTap: () => onDeleteMode!(mode.id),
                ),
              ],
              if (onToggleCollapsed != null) ...[
                const SizedBox(width: 2),
                OrchestratorCompactButton(
                  key: const ValueKey('orchestrator-panel-collapse-btn'),
                  label: '收起',
                  tone: OrchestratorButtonTone.ghost,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  fontSize: 11,
                  onTap: onToggleCollapsed,
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final colCount =
                  1 +
                  (buildNodes.isNotEmpty ? 1 : 0) +
                  (verifyNodes.isNotEmpty ? 1 : 0);
              final arrowsWidth = (colCount - 1) * 24.0;
              final minNeeded = colCount * 168.0 + arrowsWidth;
              final useExpanded =
                  constraints.maxWidth.isFinite &&
                  constraints.maxWidth >= minNeeded;

              Widget wrapCol(Widget child, {double? width}) {
                if (useExpanded) return Expanded(child: child);
                return SizedBox(width: width ?? 190, child: child);
              }

              final row = Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  wrapCol(
                    _LiveLeaderTile(
                      agentLine: leaderSub,
                      duty: leaderDuty,
                      active: runtime.isRunning,
                      onTap: onFocusCoordinator,
                    ),
                    width: 176,
                  ),
                  if (buildNodes.isNotEmpty) ...[
                    _StageArrow(color: p.textFaint),
                    wrapCol(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < buildNodes.length; i++) ...[
                            if (i > 0) const SizedBox(height: 6),
                            _buildNodeTile(
                              context,
                              p,
                              buildNodes[i],
                              hasAnyRun: hasAnyRun,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (verifyNodes.isNotEmpty) ...[
                    _StageArrow(color: p.textFaint),
                    wrapCol(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < verifyNodes.length; i++) ...[
                            if (i > 0) const SizedBox(height: 6),
                            _buildNodeTile(
                              context,
                              p,
                              verifyNodes[i],
                              hasAnyRun: hasAnyRun,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              );

              if (useExpanded) return row;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: row,
              );
            },
          ),
          const SizedBox(height: 9),
          Divider(height: 1, thickness: 1, color: p.border),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _footerSummary(mode, hasAnyRun),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textFaint, fontSize: 11),
                ),
              ),
              if (liveMembers.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  '点角色卡进入独立对话 · 主输入框发给指挥官',
                  style: TextStyle(color: p.textFaint, fontSize: 11),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNodeTile(
    BuildContext context,
    OrchestratorPalette p,
    _TopologyNodeData node, {
    required bool hasAnyRun,
  }) {
    final member = node.member;
    if (member != null) {
      return _LiveMemberTile(
        key: ValueKey('panel-member-node-${member.id}'),
        member: member,
        onOpen: onOpenMember == null ? null : () => onOpenMember!(member.id),
        onStop:
            !member.status.isTerminal && onStopMember != null
            ? () => onStopMember!(member.id)
            : null,
        onFallback:
            !member.status.isTerminal &&
                member.fallback != null &&
                onFallbackMember != null
            ? () => onFallbackMember!(member.id)
            : null,
      );
    }

    final role = node.role!;
    return _StandbyRoleTile(
      key: ValueKey('panel-role-node-${role.id}'),
      role: role,
      dimmed: hasAnyRun,
      onTap: onMentionMember != null
          ? () => onMentionMember!(role.name)
          : onFocusCoordinator,
    );
  }

  ({String label, Color bg, Color? border, Color fg}) _phaseBadge(
    OrchestratorPalette p,
  ) {
    if (runtime.isDesigning) {
      final saved = runtime.draft?.isSaved ?? false;
      return saved
          ? (
              label: '已保存',
              bg: p.passSoft,
              border: p.passBorder,
              fg: p.pass,
            )
          : (
              label: '设计草稿',
              bg: p.accentSoft,
              border: p.accentBorder,
              fg: p.accentText,
            );
    }
    final activeMembers = [
      for (final m in runtime.members)
        if (m.status != OrchestratorMemberStatus.killed) m,
    ];
    final doneCount = activeMembers
        .where((m) => m.status == OrchestratorMemberStatus.done)
        .length;
    return switch (runtime.phase) {
      OrchestratorPhase.running => (
        label: activeMembers.isEmpty
            ? '运行中'
            : '运行中 · $doneCount/${activeMembers.length}',
        bg: p.accentSoft,
        border: p.accentBorder,
        fg: p.accentText,
      ),
      OrchestratorPhase.awaitingDecision => (
        label: '待拍板',
        bg: p.warnSoft,
        border: p.warnBorder,
        fg: p.warnText,
      ),
      OrchestratorPhase.completed => (
        label: '已交付',
        bg: p.passSoft,
        border: p.passBorder,
        fg: p.pass,
      ),
      _ => (
        label: activeMembers.isEmpty ? '待命' : '已暂停 · $doneCount/${activeMembers.length}',
        bg: p.nestedBg,
        border: p.border,
        fg: p.textMuted,
      ),
    };
  }

  String _footerSummary(OrchestratorMode? mode, bool hasAnyRun) {
    if (mode == null) {
      return hasAnyRun ? '多角色协作运行中' : '就绪';
    }
    final r = mode.rules;
    final parts = <String>[
      if (r.reviewGate) '审查通过再合并',
      if (r.isolateBranch) '隔分支',
      if (r.autoFallback) '限流自动替补',
      '最多打回 ${r.maxRejects} 轮',
    ];
    return parts.join(' · ');
  }
}

class _TopologyNodeData {
  const _TopologyNodeData({this.role, this.member});

  final OrchestratorRole? role;
  final OrchestratorMemberState? member;
}

class _StageArrow extends StatelessWidget {
  const _StageArrow({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    child: Text('→', style: TextStyle(color: color, fontSize: 12)),
  );
}

class _LiveLeaderTile extends StatelessWidget {
  const _LiveLeaderTile({
    required this.agentLine,
    required this.duty,
    required this.active,
    this.onTap,
  });

  final String agentLine;
  final String duty;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return HoverBuilder(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        key: const ValueKey('panel-node-leader'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: hovered ? p.hoverBg : p.nestedBg,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: active
                  ? p.accentBorder
                  : hovered
                  ? p.borderStrong
                  : p.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '指挥官',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '主对话',
                    style: AppFonts.uiCodeStyle(10).copyWith(color: p.textFaint),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                agentLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.uiCodeStyle(11).copyWith(color: p.codeFg),
              ),
              const SizedBox(height: 2),
              Text(
                duty,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.textMuted, fontSize: 11, height: 1.35),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveMemberTile extends StatelessWidget {
  const _LiveMemberTile({
    super.key,
    required this.member,
    this.onOpen,
    this.onStop,
    this.onFallback,
  });

  final OrchestratorMemberState member;
  final VoidCallback? onOpen;
  final VoidCallback? onStop;
  final VoidCallback? onFallback;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final (statusLabel, statusFg, borderBase) = switch (member.status) {
      OrchestratorMemberStatus.working => ('执行中', p.accentText, p.accentBorder),
      OrchestratorMemberStatus.waiting => ('等待中', p.textMuted, p.border),
      OrchestratorMemberStatus.blocked => ('受阻', p.warnText, p.warnBorder),
      OrchestratorMemberStatus.rateLimited => ('限流', p.reject, p.rejectBorder),
      OrchestratorMemberStatus.done => ('已完成', p.pass, p.passBorder),
      OrchestratorMemberStatus.failed => ('失败', p.reject, p.rejectBorder),
      OrchestratorMemberStatus.killed => ('已停', p.textFaint, p.border),
      OrchestratorMemberStatus.idle => ('待命', p.textMuted, p.border),
    };

    final modelLine = member.failedOverFrom != null
        ? '${member.agentLabel} · ${member.model} (替补)'
        : member.model.isEmpty
        ? member.agentLabel
        : '${member.agentLabel} · ${member.model}';

    final metaParts = <String>[
      if (member.elapsed > Duration.zero)
        formatOrchestratorDuration(member.elapsed),
      if (member.editedFilesCount > 0) '${member.editedFilesCount} 文件',
      if (member.rejectCount > 0) '打回 ${member.rejectCount}',
    ];

    return HoverBuilder(
      cursor: onOpen != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: hovered ? p.hoverBg : p.nestedBg,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: hovered ? p.borderStrong : borderBase,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      member.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    statusLabel,
                    style: TextStyle(
                      color: statusFg,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                modelLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.uiCodeStyle(11).copyWith(
                  color: member.failedOverFrom != null ? p.warnText : p.codeFg,
                ),
              ),
              if (member.currentActivity.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  member.currentActivity.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textMuted, fontSize: 11),
                ),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      metaParts.isNotEmpty
                          ? metaParts.join(' · ')
                          : (hovered ? '点击进入独立对话 →' : '点击进入对话'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hovered ? p.accentText : p.textFaint,
                        fontSize: 10.5,
                      ),
                    ),
                  ),
                  if (onFallback != null)
                    OrchestratorCompactButton(
                      key: ValueKey('panel-fallback-${member.id}'),
                      label: '切替补',
                      tone: OrchestratorButtonTone.ghost,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      fontSize: 10.5,
                      onTap: onFallback,
                    ),
                  if (onStop != null)
                    OrchestratorCompactButton(
                      key: ValueKey('panel-stop-${member.id}'),
                      label: '停止',
                      tone: OrchestratorButtonTone.dangerGhost,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      fontSize: 10.5,
                      onTap: onStop,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StandbyRoleTile extends StatelessWidget {
  const _StandbyRoleTile({
    super.key,
    required this.role,
    required this.dimmed,
    this.onTap,
  });

  final OrchestratorRole role;
  final bool dimmed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final agentLine = role.model.isEmpty
        ? role.agentLabel
        : '${role.agentLabel} · ${role.model}';
    final tag = '${role.countPolicy.compactLabel} · ${role.permission.defaultLabel}';

    return Opacity(
      opacity: dimmed ? 0.62 : 1.0,
      child: HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: hovered ? p.hoverBg : p.nestedBg,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: hovered ? p.borderStrong : p.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        role.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: AppFonts.uiCodeStyle(
                          10,
                        ).copyWith(color: p.textFaint),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  agentLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.uiCodeStyle(11).copyWith(color: p.codeFg),
                ),
                if (role.duty.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    role.duty,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textMuted,
                      fontSize: 11,
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CollapsedMemberChip extends StatelessWidget {
  const _CollapsedMemberChip({required this.member, this.onTap});

  final OrchestratorMemberState member;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final meta = member.failedOverFrom != null
        ? '替补'
        : switch (member.status) {
            OrchestratorMemberStatus.done => '完成',
            OrchestratorMemberStatus.blocked => '受阻',
            OrchestratorMemberStatus.rateLimited => '限流',
            _ => member.model,
          };

    return HoverBuilder(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        key: ValueKey('collapsed-member-${member.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: hovered ? p.hoverBg : p.nestedBg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: hovered ? p.borderStrong : p.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                member.name,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(width: 5),
                Text(
                  meta,
                  style: AppFonts.uiCodeStyle(10).copyWith(
                    color: member.status == OrchestratorMemberStatus.done
                        ? p.pass
                        : member.failedOverFrom != null
                        ? p.warnText
                        : p.textFaint,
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
