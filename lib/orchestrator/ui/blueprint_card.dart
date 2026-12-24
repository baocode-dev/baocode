import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/own_selection.dart';
import '../../theme/app_theme.dart';
import '../orchestrator_mode.dart';
import 'orchestrator_card_primitives.dart';

/// Live interactive Blueprint Card rendered inline inside the chat stream
/// during Orchestrator Mode design or editing (zero modal form dialogs).
///
/// Supports:
/// - Inline mode renaming
/// - Horizontal pipeline (`Coordinator -> Build Roles -> Verify Roles`)
/// - Click-to-expand inline tweak bar on ANY node (leader or role) for
///   zero-latency Agent / Model / Count / Permission changes or role removal
/// - Toggleable rule pills (`reviewGate`, `isolateBranch`, `autoFallback`,
///   `maxRejects`)
/// - Footer quick conversational refinement chips + Save / Start CTA
class OrchestratorBlueprintCard extends StatefulWidget {
  const OrchestratorBlueprintCard({
    super.key,
    required this.draft,
    this.commentary,
    this.fallbackAgents = const [],
    this.onUpdateDraft,
    this.onRefineDraft,
    this.onSaveDraft,
    this.onUseSavedMode,
  });

  final OrchestratorDraft draft;
  final String? commentary;

  /// Fallback agent/model catalog if [draft.availableAgents] is empty.
  final List<OrchestratorAgentOption> fallbackAgents;
  final ValueChanged<OrchestratorMode>? onUpdateDraft;
  final ValueChanged<String>? onRefineDraft;
  final VoidCallback? onSaveDraft;
  final ValueChanged<String>? onUseSavedMode;

  static const quickRefinements = <({String label, String prompt})>[
    (label: '+ 加测试角色', prompt: '加个专门补边界单测的测试角色'),
    (label: '审查换 Opus', prompt: '把审查换成 Opus'),
    (label: '换省钱模型', prompt: '执行角色全部换成省钱模型'),
  ];

  @override
  State<OrchestratorBlueprintCard> createState() =>
      _OrchestratorBlueprintCardState();
}

class _OrchestratorBlueprintCardState extends State<OrchestratorBlueprintCard> {
  late final TextEditingController _nameController;
  final FocusNode _nameFocusNode = FocusNode();
  String? _editingNodeId;
  String? _inlineNotice;

  OrchestratorMode get _mode => widget.draft.mode;

  List<OrchestratorAgentOption> get _agents {
    if (widget.draft.availableAgents.isNotEmpty) {
      return widget.draft.availableAgents;
    }
    if (widget.fallbackAgents.isNotEmpty) return widget.fallbackAgents;
    return _defaultFallbackAgents;
  }

  static const _defaultFallbackAgents = <OrchestratorAgentOption>[
    OrchestratorAgentOption(
      id: 'claude-code',
      label: 'Claude Code',
      models: [
        OrchestratorModelOption(id: 'claude-opus-4-6', label: 'claude-opus-4-6'),
        OrchestratorModelOption(
          id: 'claude-sonnet-4-6',
          label: 'claude-sonnet-4-6',
        ),
      ],
    ),
    OrchestratorAgentOption(
      id: 'codex',
      label: 'Codex',
      models: [
        OrchestratorModelOption(id: 'gpt-5.4-codex', label: 'gpt-5.4-codex'),
        OrchestratorModelOption(id: 'gpt-5.4-mini', label: 'gpt-5.4-mini'),
      ],
    ),
    OrchestratorAgentOption(
      id: 'antigravity',
      label: 'Antigravity',
      models: [
        OrchestratorModelOption(
          id: 'gemini-4-neon-high',
          label: 'gemini-4-neon-high',
        ),
        OrchestratorModelOption(
          id: 'gemini-4-carbon',
          label: 'gemini-4-carbon',
        ),
        OrchestratorModelOption(
          id: 'gemini-4-hydrogen',
          label: 'gemini-4-hydrogen',
        ),
      ],
    ),
  ];

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: _mode.name);
    _editingNodeId = widget.draft.editingNodeId;
  }

  @override
  void didUpdateWidget(covariant OrchestratorBlueprintCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.draft.mode.name != _nameController.text &&
        !_nameFocusNode.hasFocus) {
      _nameController.text = widget.draft.mode.name;
    }
    if (widget.draft.isSaved && !oldWidget.draft.isSaved) {
      _editingNodeId = null;
      _inlineNotice = null;
    } else if (_editingNodeId != null &&
        _editingNodeId != 'leader' &&
        !widget.draft.mode.roles.any((r) => r.id == _editingNodeId)) {
      _editingNodeId = null;
    }
    if (widget.draft.editingNodeId != oldWidget.draft.editingNodeId &&
        widget.draft.editingNodeId != null) {
      _editingNodeId = widget.draft.editingNodeId;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _nameFocusNode.dispose();
    super.dispose();
  }

  void _emitMode(OrchestratorMode updated) {
    final withDesc = updated.copyWith(description: updated.autoDescription);
    widget.onUpdateDraft?.call(withDesc);
  }

  void _toggleNode(String nodeId) {
    setState(() {
      _inlineNotice = null;
      _editingNodeId = _editingNodeId == nodeId ? null : nodeId;
    });
  }

  OrchestratorAgentOption? _agentById(String id) {
    final canonical = canonicalOrchestratorAgentId(id);
    for (final agent in _agents) {
      if (agent.id == canonical || agent.id == id) return agent;
    }
    return null;
  }

  List<OrchestratorAgentOption> _agentChoicesFor(
    String currentAgentId,
    String currentAgentLabel,
    String currentModel,
  ) {
    final seen = <String>{};
    final choices = <OrchestratorAgentOption>[];
    for (final agent in _agents) {
      if (agent.id.isEmpty || !seen.add(agent.id)) continue;
      choices.add(agent);
    }
    final canonical = canonicalOrchestratorAgentId(currentAgentId);
    if (!choices.any((a) => a.id == canonical || a.id == currentAgentId)) {
      choices.add(
        OrchestratorAgentOption(
          id: canonical,
          label: currentAgentLabel.isEmpty
              ? defaultOrchestratorAgentLabel(canonical)
              : currentAgentLabel,
          models: [
            if (currentModel.isNotEmpty)
              OrchestratorModelOption(id: currentModel, label: currentModel),
          ],
        ),
      );
    }
    return choices;
  }

  List<OrchestratorModelOption> _modelChoicesFor(
    String agentId,
    String currentModel,
  ) {
    final agent = _agentById(agentId);
    final seen = <String>{};
    final models = <OrchestratorModelOption>[];
    for (final model in agent?.models ?? const <OrchestratorModelOption>[]) {
      if (model.id.isEmpty || !seen.add(model.id)) continue;
      models.add(model);
    }
    if (currentModel.isNotEmpty && seen.add(currentModel)) {
      models.add(OrchestratorModelOption(id: currentModel, label: currentModel));
    }
    return models;
  }

  void _updateLeader({
    OrchestratorLeaderStrategy? strategy,
    String? agentId,
    String? model,
  }) {
    final current = _mode.leader;
    final nextAgentId = agentId ?? current.agentId;
    final agentOpt = _agentById(nextAgentId);
    final nextAgentLabel = agentId != null
        ? (agentOpt?.label ?? defaultOrchestratorAgentLabel(nextAgentId))
        : current.agentLabel;
    final nextModel = model ??
        (agentId != null && agentId != current.agentId
            ? (agentOpt?.models.firstOrNull?.id ?? '')
            : current.model);
    _emitMode(
      _mode.copyWith(
        leader: current.copyWith(
          strategy: strategy,
          agentId: nextAgentId,
          agentLabel: nextAgentLabel,
          model: nextModel,
        ),
      ),
    );
  }

  void _updateRole(
    String roleId, {
    String? agentId,
    String? model,
    OrchestratorCountPolicy? countPolicy,
    OrchestratorRolePermission? permission,
  }) {
    final roles = List<OrchestratorRole>.of(_mode.roles);
    final index = roles.indexWhere((r) => r.id == roleId);
    if (index < 0) return;
    final existing = roles[index];
    final nextAgentId = agentId ?? existing.agentId;
    final agentOpt = _agentById(nextAgentId);
    final nextAgentLabel = agentId != null
        ? (agentOpt?.label ?? defaultOrchestratorAgentLabel(nextAgentId))
        : existing.agentLabel;
    final nextModel = model ??
        (agentId != null && agentId != existing.agentId
            ? (agentOpt?.models.firstOrNull?.id ?? '')
            : existing.model);
    roles[index] = existing.copyWith(
      agentId: nextAgentId,
      agentLabel: nextAgentLabel,
      model: nextModel,
      countPolicy: countPolicy,
      permission: permission,
    );
    _emitMode(_mode.copyWith(roles: roles));
  }

  void _removeRole(String roleId) {
    if (_mode.roles.length <= 1) {
      setState(() => _inlineNotice = '至少保留一个队员角色');
      return;
    }
    final nextRoles = [
      for (final r in _mode.roles)
        if (r.id != roleId) r,
    ];
    setState(() {
      _editingNodeId = null;
      _inlineNotice = null;
    });
    _emitMode(_mode.copyWith(roles: nextRoles));
  }

  void _toggleRule({
    bool? reviewGate,
    bool? isolateBranch,
    bool? autoFallback,
    int? maxRejects,
  }) {
    _emitMode(
      _mode.copyWith(
        rules: _mode.rules.copyWith(
          reviewGate: reviewGate,
          isolateBranch: isolateBranch,
          autoFallback: autoFallback,
          maxRejects: maxRejects,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final draft = widget.draft;
    final mode = draft.mode;
    final commentary = widget.commentary?.trim();

    final card = OrchestratorCardFrame(
      borderRadius: 12,
      borderColor: draft.isSaved ? p.passBorder : p.violetBorder,
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildHeader(context, p, draft),
          const SizedBox(height: 10),
          _buildPipeline(context, p, mode, draft.highlightedNodeId),
          if (_editingNodeId != null) ...[
            const SizedBox(height: 9),
            OwnSelection(child: _buildInlineTweakBar(context, p)),
          ],
          const SizedBox(height: 10),
          _buildRulePills(context, p, mode.rules),
          if (draft.validationWarnings.isNotEmpty) ...[
            const SizedBox(height: 7),
            for (final warning in draft.validationWarnings)
              Text(
                warning,
                style: TextStyle(color: p.warnText, fontSize: 11),
              ),
          ],
          const SizedBox(height: 10),
          Divider(height: 1, thickness: 1, color: p.border),
          const SizedBox(height: 8),
          _buildFooter(context, p, draft),
        ],
      ),
    );

    if (commentary == null || commentary.isEmpty) return card;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              '编排助手',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (_agents.isNotEmpty) ...[
              const SizedBox(width: 7),
              Text(
                '已识别本机 ${_agents.length} 个 Agent',
                style: TextStyle(color: p.textFaint, fontSize: 11.5),
              ),
            ],
          ],
        ),
        const SizedBox(height: 5),
        OrchestratorInlineText(
          commentary,
          style: TextStyle(color: p.text, fontSize: 13, height: 1.55),
        ),
        const SizedBox(height: 9),
        card,
      ],
    );
  }

  Widget _buildHeader(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorDraft draft,
  ) {
    return Row(
      children: [
        Text(
          '❖',
          style: TextStyle(color: p.violet, fontSize: 14, height: 1),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 156,
          child: OwnSelection(
            child: TextField(
              key: const ValueKey('blueprint-name-field'),
              controller: _nameController,
              focusNode: _nameFocusNode,
              onChanged: (value) {
                _emitMode(_mode.copyWith(name: value));
              },
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 3,
                ),
                hintText: '编排模式名称',
                hintStyle: TextStyle(color: p.textFaint, fontSize: 13),
                filled: false,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: const BorderSide(color: Colors.transparent),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: p.violet),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '点节点直接改模型，或在下方发话让 AI 重排',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textFaint, fontSize: 11.5),
          ),
        ),
        const SizedBox(width: 8),
        OrchestratorTag(
          label: draft.isSaved ? '已保存进菜单' : '草稿',
          backgroundColor: draft.isSaved ? p.passSoft : p.violetSoft,
          borderColor: draft.isSaved ? p.passBorder : p.violetBorder,
          foregroundColor: draft.isSaved ? p.pass : p.violetText,
          fontSize: 11,
        ),
      ],
    );
  }

  Widget _buildPipeline(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMode mode,
    String? highlightedNodeId,
  ) {
    final buildRoles = mode.buildRoles;
    final verifyRoles = mode.verifyRoles;
    final leaderSub = mode.leader.strategy == OrchestratorLeaderStrategy.inherit
        ? '沿用当前会话'
        : mode.leader.model.isEmpty
        ? mode.leader.agentLabel
        : '${mode.leader.agentLabel} · ${mode.leader.model}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final colCount = 1 + (buildRoles.isNotEmpty ? 1 : 0) + (verifyRoles.isNotEmpty ? 1 : 0);
        final arrowsWidth = (colCount - 1) * 24.0;
        final minNeeded = colCount * 164.0 + arrowsWidth;
        final useExpanded =
            constraints.maxWidth.isFinite && constraints.maxWidth >= minNeeded;

        Widget wrapColumn(Widget child, {double? maxWidth}) {
          if (useExpanded) {
            return Expanded(child: child);
          }
          return SizedBox(width: maxWidth ?? 176, child: child);
        }

        final row = Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            wrapColumn(
              _RoleNodeTile(
                key: const ValueKey('blueprint-node-leader'),
                name: '指挥官',
                tag: '主对话',
                agentLine: leaderSub,
                duty: '拆活、调度与合并',
                editing: _editingNodeId == 'leader',
                highlighted: highlightedNodeId == 'leader',
                onTap: () => _toggleNode('leader'),
              ),
              maxWidth: 168,
            ),
            if (buildRoles.isNotEmpty) ...[
              _PipelineArrow(color: p.textFaint),
              wrapColumn(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < buildRoles.length; i++) ...[
                      if (i > 0) const SizedBox(height: 6),
                      _RoleNodeTile(
                        key: ValueKey('blueprint-node-${buildRoles[i].id}'),
                        name: buildRoles[i].name,
                        tag:
                            '${buildRoles[i].countPolicy.defaultLabel} · ${buildRoles[i].permission.defaultLabel}',
                        agentLine: buildRoles[i].model.isEmpty
                            ? buildRoles[i].agentLabel
                            : '${buildRoles[i].agentLabel} · ${buildRoles[i].model}',
                        duty: buildRoles[i].duty,
                        editing: _editingNodeId == buildRoles[i].id,
                        highlighted: highlightedNodeId == buildRoles[i].id,
                        onTap: () => _toggleNode(buildRoles[i].id),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (verifyRoles.isNotEmpty) ...[
              _PipelineArrow(color: p.textFaint),
              wrapColumn(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < verifyRoles.length; i++) ...[
                      if (i > 0) const SizedBox(height: 6),
                      _RoleNodeTile(
                        key: ValueKey('blueprint-node-${verifyRoles[i].id}'),
                        name: verifyRoles[i].name,
                        tag:
                            '${verifyRoles[i].countPolicy.defaultLabel} · ${verifyRoles[i].permission.defaultLabel}',
                        agentLine: verifyRoles[i].model.isEmpty
                            ? verifyRoles[i].agentLabel
                            : '${verifyRoles[i].agentLabel} · ${verifyRoles[i].model}',
                        duty: verifyRoles[i].duty,
                        editing: _editingNodeId == verifyRoles[i].id,
                        highlighted: highlightedNodeId == verifyRoles[i].id,
                        onTap: () => _toggleNode(verifyRoles[i].id),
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
    );
  }

  Widget _buildInlineTweakBar(BuildContext context, OrchestratorPalette p) {
    if (_editingNodeId == 'leader') {
      final leader = _mode.leader;
      final inherit = leader.strategy == OrchestratorLeaderStrategy.inherit;
      final agentChoices = _agentChoicesFor(
        leader.agentId,
        leader.agentLabel,
        leader.model,
      );
      final selectedAgentId = agentChoices
          .firstWhere(
            (a) =>
                a.id == leader.agentId ||
                a.id == canonicalOrchestratorAgentId(leader.agentId),
            orElse: () => agentChoices.first,
          )
          .id;
      final modelChoices = _modelChoicesFor(selectedAgentId, leader.model);
      final selectedModel = modelChoices.any((m) => m.id == leader.model)
          ? leader.model
          : modelChoices.firstOrNull?.id;

      return Container(
        key: const ValueKey('blueprint-tweak-leader'),
        padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
        decoration: BoxDecoration(
          color: p.recessedBg,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: p.violetBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '微调「指挥官」',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                OrchestratorCompactButton(
                  label: '收起',
                  tone: OrchestratorButtonTone.ghost,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  fontSize: 11,
                  onTap: () => setState(() => _editingNodeId = null),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _InlineField<OrchestratorLeaderStrategy>(
                  fieldKey: const ValueKey('tweak-leader-strategy'),
                  label: '策略',
                  width: 170,
                  value: leader.strategy,
                  items: const [
                    DropdownMenuItem(
                      value: OrchestratorLeaderStrategy.inherit,
                      child: Text('沿用当前会话'),
                    ),
                    DropdownMenuItem(
                      value: OrchestratorLeaderStrategy.fixed,
                      child: Text('固定 Agent 与模型'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) _updateLeader(strategy: value);
                  },
                ),
                _InlineField<String>(
                  fieldKey: const ValueKey('tweak-leader-agent'),
                  label: 'Agent',
                  width: 148,
                  enabled: !inherit,
                  value: selectedAgentId,
                  items: [
                    for (final a in agentChoices)
                      DropdownMenuItem(value: a.id, child: Text(a.label)),
                  ],
                  onChanged: inherit
                      ? null
                      : (value) {
                          if (value != null) _updateLeader(agentId: value);
                        },
                ),
                _InlineField<String>(
                  fieldKey: const ValueKey('tweak-leader-model'),
                  label: '模型',
                  width: 186,
                  enabled: !inherit,
                  value: selectedModel,
                  emptyHint: '默认模型',
                  items: [
                    for (final m in modelChoices)
                      DropdownMenuItem(value: m.id, child: Text(m.label)),
                  ],
                  onChanged: inherit
                      ? null
                      : (value) {
                          if (value != null) _updateLeader(model: value);
                        },
                ),
              ],
            ),
          ],
        ),
      );
    }

    final role = _mode.roles
        .where((r) => r.id == _editingNodeId)
        .firstOrNull;
    if (role == null) return const SizedBox.shrink();

    final agentChoices = _agentChoicesFor(
      role.agentId,
      role.agentLabel,
      role.model,
    );
    final selectedAgentId = agentChoices
        .firstWhere(
          (a) =>
              a.id == role.agentId ||
              a.id == canonicalOrchestratorAgentId(role.agentId),
          orElse: () => agentChoices.first,
        )
        .id;
    final modelChoices = _modelChoicesFor(selectedAgentId, role.model);
    final selectedModel = modelChoices.any((m) => m.id == role.model)
        ? role.model
        : modelChoices.firstOrNull?.id;

    return Container(
      key: ValueKey('blueprint-tweak-${role.id}'),
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
      decoration: BoxDecoration(
        color: p.recessedBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: p.violetBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '原地微调「${role.name}」',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              OrchestratorCompactButton(
                key: ValueKey('tweak-remove-${role.id}'),
                label: '移除',
                tone: OrchestratorButtonTone.dangerGhost,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                fontSize: 11,
                onTap: () => _removeRole(role.id),
              ),
              const SizedBox(width: 4),
              OrchestratorCompactButton(
                label: '完成',
                tone: OrchestratorButtonTone.ghost,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                fontSize: 11,
                onTap: () => setState(() {
                  _editingNodeId = null;
                  _inlineNotice = null;
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _InlineField<String>(
                fieldKey: ValueKey('tweak-role-agent-${role.id}'),
                label: 'Agent',
                width: 136,
                value: selectedAgentId,
                items: [
                  for (final a in agentChoices)
                    DropdownMenuItem(value: a.id, child: Text(a.label)),
                ],
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, agentId: value);
                },
              ),
              _InlineField<String>(
                fieldKey: ValueKey('tweak-role-model-${role.id}'),
                label: '模型',
                width: 168,
                value: selectedModel,
                emptyHint: '默认模型',
                items: [
                  for (final m in modelChoices)
                    DropdownMenuItem(value: m.id, child: Text(m.label)),
                ],
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, model: value);
                },
              ),
              _InlineField<OrchestratorCountPolicy>(
                fieldKey: ValueKey('tweak-role-count-${role.id}'),
                label: '人数',
                width: 128,
                value: role.countPolicy,
                items: [
                  for (final policy in OrchestratorCountPolicy.values)
                    DropdownMenuItem(
                      value: policy,
                      child: Text(policy.defaultLabel),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, countPolicy: value);
                },
              ),
              _InlineField<OrchestratorRolePermission>(
                fieldKey: ValueKey('tweak-role-perm-${role.id}'),
                label: '权限',
                width: 112,
                value: role.permission,
                items: [
                  for (final perm in OrchestratorRolePermission.values)
                    DropdownMenuItem(
                      value: perm,
                      child: Text(perm.defaultLabel),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, permission: value);
                },
              ),
            ],
          ),
          if (_inlineNotice case final notice?) ...[
            const SizedBox(height: 6),
            Text(notice, style: TextStyle(color: p.reject, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  Widget _buildRulePills(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorRules rules,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        _RulePill(
          key: const ValueKey('rule-pill-reviewGate'),
          active: rules.reviewGate,
          label: '${rules.reviewGate ? '✓' : '○'} 审查通过再合并',
          onTap: () => _toggleRule(reviewGate: !rules.reviewGate),
        ),
        _RulePill(
          key: const ValueKey('rule-pill-isolateBranch'),
          active: rules.isolateBranch,
          label: '${rules.isolateBranch ? '✓' : '○'} 并行自动隔分支',
          onTap: () => _toggleRule(isolateBranch: !rules.isolateBranch),
        ),
        _RulePill(
          key: const ValueKey('rule-pill-autoFallback'),
          active: rules.autoFallback,
          label: '${rules.autoFallback ? '✓' : '○'} 撞限流自动换替补',
          onTap: () => _toggleRule(autoFallback: !rules.autoFallback),
        ),
        _RulePill(
          key: const ValueKey('rule-pill-maxRejects'),
          active: true,
          label: '最多打回 ${rules.maxRejects} 轮',
          onTap: () {
            final next = rules.maxRejects >= 5 ? 1 : rules.maxRejects + 1;
            _toggleRule(maxRejects: next);
          },
        ),
      ],
    );
  }

  Widget _buildFooter(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorDraft draft,
  ) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            for (final chip in OrchestratorBlueprintCard.quickRefinements)
              _RefineChip(
                label: chip.label,
                onTap: widget.onRefineDraft == null
                    ? null
                    : () => widget.onRefineDraft!(chip.prompt),
              ),
          ],
        ),
        if (draft.isSaved)
          OrchestratorCompactButton(
            key: const ValueKey('blueprint-use-saved-btn'),
            label: '立即用此模式开工 →',
            tone: OrchestratorButtonTone.primary,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            fontSize: 12,
            onTap: widget.onUseSavedMode == null
                ? null
                : () => widget.onUseSavedMode!(draft.mode.id),
          )
        else
          OrchestratorCompactButton(
            key: const ValueKey('blueprint-save-btn'),
            label: '保存为模式',
            tone: OrchestratorButtonTone.violet,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            fontSize: 12,
            onTap: widget.onSaveDraft,
          ),
      ],
    );
  }
}

class _PipelineArrow extends StatelessWidget {
  const _PipelineArrow({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Text('→', style: TextStyle(color: color, fontSize: 12)),
    );
  }
}

class _RoleNodeTile extends StatelessWidget {
  const _RoleNodeTile({
    super.key,
    required this.name,
    required this.tag,
    required this.agentLine,
    required this.duty,
    required this.editing,
    required this.highlighted,
    required this.onTap,
  });

  final String name;
  final String tag;
  final String agentLine;
  final String duty;
  final bool editing;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Semantics(
      button: true,
      selected: editing,
      label: '$name, $agentLine',
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final bg = editing
              ? p.violetSoft
              : hovered
              ? p.hoverBg
              : p.nestedBg;
          final borderColor = editing
              ? p.violet
              : highlighted
              ? p.accent
              : hovered
              ? p.borderStrong
              : p.border;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          name,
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
                    style: AppFonts.uiCodeStyle(11).copyWith(
                      color: p.isDark
                          ? const Color(0xFFC9D5F4)
                          : p.accent,
                    ),
                  ),
                  if (duty.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      duty,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textMuted, fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _InlineField<T> extends StatelessWidget {
  const _InlineField({
    this.fieldKey,
    required this.label,
    required this.width,
    required this.value,
    required this.items,
    required this.onChanged,
    this.enabled = true,
    this.emptyHint,
  });

  final Key? fieldKey;
  final String label;
  final double width;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final bool enabled;
  final String? emptyHint;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final effectiveEnabled = enabled && items.isNotEmpty;
    final safeValue = items.any((item) => item.value == value) ? value : null;
    final placeholder = emptyHint == null
        ? null
        : Text(
            emptyHint!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textFaint, fontSize: 11.5),
          );
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(color: p.textFaint, fontSize: 10.5)),
          const SizedBox(height: 3),
          Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: p.cardBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<T>(
                key: fieldKey,
                value: safeValue,
                hint: placeholder,
                disabledHint: placeholder,
                items: items,
                onChanged: effectiveEnabled ? onChanged : null,
                isDense: true,
                isExpanded: true,
                dropdownColor: AppColors.surfaceRaised,
                iconSize: 15,
                iconEnabledColor: p.textMuted,
                iconDisabledColor: p.textFaint,
                style: TextStyle(
                  color: effectiveEnabled ? p.text : p.textFaint,
                  fontSize: 11.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RulePill extends StatelessWidget {
  const _RulePill({
    super.key,
    required this.active,
    required this.label,
    required this.onTap,
  });

  final bool active;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Semantics(
      button: true,
      toggled: active,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3.5),
            decoration: BoxDecoration(
              color: active ? p.accentSoft : p.nestedBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active
                    ? p.accentBorder
                    : hovered
                    ? p.borderStrong
                    : p.border,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: active
                    ? (p.isDark ? const Color(0xFFCFE0FF) : p.accent)
                    : (hovered ? p.text : p.textFaint),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RefineChip extends StatelessWidget {
  const _RefineChip({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: hovered ? p.violetSoft : p.nestedBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: hovered ? p.violetBorder : p.border),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: hovered ? p.violetText : p.textMuted,
                fontSize: 11,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
