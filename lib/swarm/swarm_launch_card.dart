import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ide/ide_button.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import 'swarm_board.dart';
import 'swarm_runtime.dart';

/// Interactive pre-launch confirmation card for a [SwarmDraft]: lets the user
/// review, toggle, rename, add/remove workers, pick a model per worker (from
/// the current session), switch shared dir vs. git worktree,
/// edit each brief, send back revisions to the coordinator, or confirm launch.
class SwarmLaunchCard extends StatefulWidget {
  const SwarmLaunchCard({
    super.key,
    required this.runtime,
    required this.swarm,
    this.compact = false,
    this.dismissible = false,
  });

  final SwarmRuntime runtime;
  final Swarm swarm;

  /// Tighter vertical padding and scrolling body when docked over the composer.
  final bool compact;

  /// Shows a dismiss button once the roster has launched (for the chat dock).
  final bool dismissible;

  @override
  State<SwarmLaunchCard> createState() => _SwarmLaunchCardState();
}

class _SwarmLaunchCardState extends State<SwarmLaunchCard> {
  final Set<String> _editingBriefs = {};
  final Map<String, TextEditingController> _nameControllers = {};
  final Map<String, TextEditingController> _briefControllers = {};
  final TextEditingController _feedbackController = TextEditingController();
  bool _sendingBack = false;
  int _addedCounter = 1;
  List<KernelOption> get _models =>
      widget.runtime.workerModelOptions(widget.swarm);

  @override
  void didUpdateWidget(covariant SwarmLaunchCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.swarm.id != widget.swarm.id) {
      _editingBriefs.clear();
      _sendingBack = false;
    }
  }

  @override
  void dispose() {
    for (final c in _nameControllers.values) {
      c.dispose();
    }
    for (final c in _briefControllers.values) {
      c.dispose();
    }
    _feedbackController.dispose();
    super.dispose();
  }

  TextEditingController _nameControllerFor(SwarmDraftWorker worker) {
    final existing = _nameControllers[worker.id];
    if (existing != null) return existing;
    return _nameControllers[worker.id] = TextEditingController(
      text: worker.name,
    );
  }

  TextEditingController _briefControllerFor(SwarmDraftWorker worker) {
    final existing = _briefControllers[worker.id];
    if (existing != null) return existing;
    return _briefControllers[worker.id] = TextEditingController(
      text: worker.brief,
    );
  }

  void _pruneControllers(List<SwarmDraftWorker> workers) {
    final ids = {for (final w in workers) w.id};
    for (final id in _nameControllers.keys.toList()) {
      if (!ids.contains(id)) _nameControllers.remove(id)?.dispose();
    }
    for (final id in _briefControllers.keys.toList()) {
      if (!ids.contains(id)) _briefControllers.remove(id)?.dispose();
    }
  }

  void _addCustomWorker() {
    final fallback = _models.firstOrNull;
    widget.runtime.updateDraft(widget.swarm, (draft) {
      final used = {for (final w in draft.workers) w.name};
      var name = 'checker';
      while (used.contains(name) ||
          widget.swarm.board.members.containsKey(name)) {
        name = 'worker-${_addedCounter++}';
      }
      final id =
          'custom-${DateTime.now().microsecondsSinceEpoch}-${_addedCounter++}';
      final first = draft.workers.firstOrNull;
      draft.workers.add(
        SwarmDraftWorker(
          id: id,
          name: name,
          role: context.l10n.swarmDraftCustomRole,
          brief: '',
          modelId: first?.modelId ?? fallback?.id ?? '',
          modelLabel: first?.modelLabel ?? fallback?.label ?? 'Default',
        ),
      );
      _editingBriefs.add(id);
    });
  }

  void _submitSendBack() {
    final text = _feedbackController.text.trim();
    if (text.isEmpty) return;
    widget.runtime.sendBackDraft(widget.swarm, text);
    _feedbackController.clear();
    setState(() => _sendingBack = false);
  }

  @override
  Widget build(BuildContext context) {
    final draft = widget.swarm.draft;
    if (draft == null) return const SizedBox.shrink();
    _pruneControllers(draft.workers);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final prev in draft.sentBack) _sentBackStrip(context, prev),
        if (draft.launched)
          _launchedCard(context, draft)
        else
          _pendingCard(context, draft),
      ],
    );
  }

  Widget _sentBackStrip(BuildContext context, SwarmDraftRound prev) =>
      Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Icon(Codicons.discard, size: 12, color: AppColors.textFaint),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                context.l10n.swarmDraftSentBackLine(
                  prev.round,
                  prev.workerCount,
                  prev.feedback,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textMuted, fontSize: 11.5),
              ),
            ),
          ],
        ),
      );

  Widget _launchedCard(BuildContext context, SwarmDraft draft) {
    final l10n = context.l10n;
    final title = widget.swarm.board.title.isEmpty
        ? l10n.swarmUntitled
        : widget.swarm.board.title;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.added.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.added.withValues(alpha: 0.36)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _Pill(
                label: l10n.swarmDraftLaunched,
                color: AppColors.added,
                icon: Codicons.passFilled,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.dismissible)
                IconButton(
                  onPressed: () => widget.runtime.dismissDraft(widget.swarm),
                  icon: Icon(
                    Codicons.close,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  tooltip: l10n.swarmDraftCancel,
                ),
            ],
          ),
          if (draft.launchedSummary.isNotEmpty) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                for (final item in draft.launchedSummary)
                  _Pill(
                    label: [
                      '@${item.name}',
                      item.modelLabel.split(' · ').first,
                      if (item.copies) l10n.swarmDraftWorktree,
                    ].join(' · '),
                    color: AppColors.accent,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _pendingCard(BuildContext context, SwarmDraft draft) {
    final l10n = context.l10n;
    final board = widget.swarm.board;
    final title = board.title.isEmpty ? l10n.swarmUntitled : board.title;
    final active = draft.activeWorkers;
    final extras = [
      for (final role in SwarmSupport.values)
        if (widget.runtime.canEnable(widget.swarm, role) &&
            !draft.workers.any((w) => SwarmSupport.named(w.name) == role))
          role,
    ];
    final workerRows = draft.workers.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
            child: Text(
              l10n.swarmDraftWaitingRevision,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, worker) in draft.workers.indexed) ...[
                if (i > 0)
                  Divider(height: 1, thickness: 1, color: AppColors.border),
                _workerRow(context, draft, worker),
              ],
            ],
          );

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.borderStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 10, 12, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 7,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _Pill(
                            label: draft.round > 1
                                ? '${l10n.swarmDraftPending} · ${l10n.swarmDraftRound(draft.round)}'
                                : l10n.swarmDraftPending,
                            color: AppColors.caution,
                          ),
                          Text(
                            title,
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        l10n.swarmDraftSubtitle,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IdeButton(
                  label: l10n.swarmDraftAddWorker,
                  icon: Codicons.add,
                  secondary: true,
                  onPressed: !draft.launching ? _addCustomWorker : null,
                ),
              ],
            ),
          ),

          // Batch control strip
          if (draft.workers.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.background,
                border: Border.symmetric(
                  horizontal: BorderSide(color: AppColors.border),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l10n.swarmDraftBatchLabel,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11.5,
                        ),
                      ),
                      _ModelMenuButton(
                        label: l10n.swarmDraftBatchModel,
                        models: _models,
                        enabled: active.isNotEmpty && !draft.launching,
                        onSelected: (option) =>
                            widget.runtime.updateDraft(widget.swarm, (d) {
                              for (final w in d.workers) {
                                if (!w.enabled) continue;
                                w
                                  ..modelId = option.id
                                  ..modelLabel = option.label;
                              }
                            }),
                      ),
                      _TextLinkButton(
                        label: l10n.swarmDraftAllShared,
                        onTap: active.isEmpty || draft.launching
                            ? null
                            : () =>
                                  widget.runtime.updateDraft(widget.swarm, (d) {
                                    for (final w in d.workers) {
                                      if (w.enabled) w.copies = false;
                                    }
                                  }),
                      ),
                      _TextLinkButton(
                        label: l10n.swarmDraftAllBranch,
                        onTap: active.isEmpty || draft.launching
                            ? null
                            : () =>
                                  widget.runtime.updateDraft(widget.swarm, (d) {
                                    for (final w in d.workers) {
                                      if (w.enabled &&
                                          SwarmSupport.named(w.name) == null) {
                                        w.copies = true;
                                      }
                                    }
                                  }),
                      ),
                    ],
                  ),
                  if (extras.isNotEmpty)
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      children: [
                        for (final role in extras)
                          _TextLinkButton(
                            label: role == SwarmSupport.monitor
                                ? l10n.swarmAddMonitor
                                : l10n.swarmAddNarrator,
                            onTap: draft.launching
                                ? null
                                : () => widget.runtime.selectSupport(
                                    widget.swarm,
                                    role,
                                    true,
                                  ),
                          ),
                      ],
                    ),
                  Text(
                    l10n.swarmDraftSelectedCount(active.length),
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      fontFamily: AppFonts.mono,
                    ),
                  ),
                ],
              ),
            )
          else
            Divider(height: 1, thickness: 1, color: AppColors.border),

          // Scrollable worker rows (bounded when docked above composer)
          if (widget.compact)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 250),
              child: SingleChildScrollView(child: workerRows),
            )
          else
            workerRows,

          // Validation / launch error banner
          if (draft.error case final error?)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.removed.withValues(alpha: 0.12),
                border: Border(
                  top: BorderSide(
                    color: AppColors.removed.withValues(alpha: 0.35),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Icon(Codicons.warning, size: 13, color: AppColors.removed),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      error,
                      style: TextStyle(
                        color: AppColors.removed,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Send-back inline feedback box
          if (_sendingBack)
            Container(
              padding: const EdgeInsets.fromLTRB(13, 8, 12, 8),
              decoration: BoxDecoration(
                color: AppColors.background,
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _feedbackController,
                      autofocus: true,
                      onSubmitted: (_) => _submitSendBack(),
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 12,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: l10n.swarmDraftSendBackHint,
                        hintStyle: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 12,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 7,
                        ),
                        filled: true,
                        fillColor: AppColors.surface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide(color: AppColors.borderStrong),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide(color: AppColors.borderStrong),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide(color: AppColors.accent),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IdeButton(
                    label: l10n.swarmDraftSendBackSubmit,
                    onPressed: _submitSendBack,
                  ),
                  const SizedBox(width: 4),
                  IdeButton(
                    label: l10n.swarmDraftCancel,
                    secondary: true,
                    onPressed: () => setState(() => _sendingBack = false),
                  ),
                ],
              ),
            ),

          // Footer: auto-launch preference, model mix, send-back, launch
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
            decoration: BoxDecoration(
              color: AppColors.background,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    GestureDetector(
                      onTap: () => widget.runtime.setAutoLaunch(
                        !widget.runtime.autoLaunch,
                      ),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: Checkbox(
                                value: widget.runtime.autoLaunch,
                                onChanged: (v) =>
                                    widget.runtime.setAutoLaunch(v ?? false),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              l10n.swarmDraftAutoLaunch,
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (active.isNotEmpty)
                      Text(
                        _modelMix(active),
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IdeButton(
                      label: l10n.swarmDraftSendBack,
                      secondary: true,
                      onPressed: draft.launching || draft.workers.isEmpty
                          ? null
                          : () => setState(() => _sendingBack = !_sendingBack),
                    ),
                    IdeButton(
                      key: const ValueKey('swarm-draft-launch'),
                      label: draft.launching
                          ? l10n.swarmDraftLaunching
                          : l10n.swarmDraftLaunch(active.length),
                      icon: draft.launching ? null : Codicons.play,
                      spinning: draft.launching,
                      onPressed: active.isEmpty || draft.launching
                          ? null
                          : () => widget.runtime.launchDraft(widget.swarm),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _workerRow(
    BuildContext context,
    SwarmDraft draft,
    SwarmDraftWorker worker,
  ) {
    final l10n = context.l10n;
    final support = SwarmSupport.named(worker.name);
    final fixedRole = support != null && worker.role == support.skill;
    final editing = _editingBriefs.contains(worker.id);
    final color = _draftColor(worker.name);
    final shortModel = worker.modelLabel.split(' · ').first;
    final preview = worker.brief.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Opacity(
      opacity: worker.enabled ? 1 : 0.48,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 8, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: Checkbox(
                    key: ValueKey('swarm-draft-check-${worker.id}'),
                    value: worker.enabled,
                    onChanged: draft.launching
                        ? null
                        : (v) => widget.runtime.updateDraft(widget.swarm, (_) {
                            worker.enabled = v ?? false;
                          }),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: color.withValues(alpha: 0.34)),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _draftInitials(worker.name),
                    style: TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(
                  width: 84,
                  child: TextField(
                    controller: _nameControllerFor(worker),
                    enabled: !draft.launching && !fixedRole,
                    onChanged: (value) =>
                        widget.runtime.updateDraft(widget.swarm, (_) {
                          worker.name = value;
                        }),
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 12,
                      fontFamily: AppFonts.mono,
                      fontWeight: FontWeight.w600,
                      decoration: worker.enabled
                          ? null
                          : TextDecoration.lineThrough,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3,
                      ),
                    ),
                  ),
                ),
                if (worker.role.isNotEmpty)
                  _Pill(label: worker.role, color: AppColors.textMuted),
                _ModelMenuButton(
                  key: ValueKey('swarm-draft-model-${worker.id}'),
                  label: shortModel.isEmpty ? 'Model' : shortModel,
                  models: _models,
                  enabled: worker.enabled && !draft.launching,
                  onSelected: (option) =>
                      widget.runtime.updateDraft(widget.swarm, (_) {
                        worker
                          ..modelId = option.id
                          ..modelLabel = option.label;
                      }),
                ),
                if (!fixedRole)
                  _WorkspaceToggle(
                    key: ValueKey('swarm-draft-ws-${worker.id}'),
                    copies: worker.copies,
                    enabled: worker.enabled && !draft.launching,
                    sharedLabel: l10n.swarmDraftSharedDir,
                    branchLabel: l10n.swarmDraftWorktree,
                    onTap: () => widget.runtime.updateDraft(widget.swarm, (_) {
                      worker.copies = !worker.copies;
                    }),
                  ),
                if (!fixedRole)
                  _TextLinkButton(
                    label: editing
                        ? l10n.swarmDraftHideBrief
                        : l10n.swarmDraftEditBrief,
                    accent: true,
                    onTap: () => setState(() {
                      if (!_editingBriefs.remove(worker.id)) {
                        _editingBriefs.add(worker.id);
                      }
                    }),
                  ),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: draft.launching
                        ? null
                        : () {
                            if (fixedRole) {
                              widget.runtime.selectSupport(
                                widget.swarm,
                                support,
                                false,
                              );
                            } else {
                              widget.runtime.updateDraft(widget.swarm, (d) {
                                d.workers.removeWhere((w) => w.id == worker.id);
                              });
                            }
                          },
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Codicons.close,
                        size: 13,
                        color: AppColors.textFaint,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (editing)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 6),
                child: TextField(
                  controller: _briefControllerFor(worker),
                  enabled: !draft.launching,
                  minLines: 2,
                  maxLines: 5,
                  onChanged: (value) =>
                      widget.runtime.updateDraft(widget.swarm, (_) {
                        worker.brief = value;
                      }),
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    height: 1.5,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: l10n.swarmDraftBriefHint,
                    hintStyle: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11.5,
                    ),
                    filled: true,
                    fillColor: AppColors.background,
                    contentPadding: const EdgeInsets.all(8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                      borderSide: BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
              )
            else if (preview.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 3),
                child: Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textMuted, fontSize: 11.5),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _modelMix(List<SwarmDraftWorker> workers) {
    final counts = <String, int>{};
    for (final w in workers) {
      final label = w.modelLabel.split(' · ').first;
      counts[label] = (counts[label] ?? 0) + 1;
    }
    return [for (final e in counts.entries) '${e.value}×${e.key}'].join(' · ');
  }
}

class _ModelMenuButton extends StatelessWidget {
  const _ModelMenuButton({
    super.key,
    required this.label,
    required this.models,
    required this.enabled,
    required this.onSelected,
  });

  final String label;
  final List<KernelOption> models;
  final bool enabled;
  final ValueChanged<KernelOption> onSelected;

  @override
  Widget build(BuildContext context) {
    final button = Container(
      constraints: const BoxConstraints(maxWidth: 165),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.borderStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.textPrimary, fontSize: 11.5),
            ),
          ),
          const SizedBox(width: 3),
          Icon(Codicons.chevronDown, size: 11, color: AppColors.textMuted),
        ],
      ),
    );
    if (!enabled || models.isEmpty) return button;
    return PopupMenuButton<KernelOption>(
      tooltip: '',
      padding: EdgeInsets.zero,
      color: AppColors.surfaceRaised,
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final model in models)
          PopupMenuItem<KernelOption>(
            value: model,
            height: 32,
            child: Text(
              model.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.textPrimary, fontSize: 12),
            ),
          ),
      ],
      child: MouseRegion(cursor: SystemMouseCursors.click, child: button),
    );
  }
}

class _WorkspaceToggle extends StatelessWidget {
  const _WorkspaceToggle({
    super.key,
    required this.copies,
    required this.enabled,
    required this.sharedLabel,
    required this.branchLabel,
    required this.onTap,
  });

  final bool copies, enabled;
  final String sharedLabel, branchLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: copies
            ? AppColors.accent.withValues(alpha: 0.14)
            : AppColors.background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: copies
              ? AppColors.accent.withValues(alpha: 0.36)
              : AppColors.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            copies ? Codicons.gitBranch : Codicons.folder,
            size: 11,
            color: copies ? AppColors.accent : AppColors.textMuted,
          ),
          const SizedBox(width: 4),
          Text(
            copies ? branchLabel : sharedLabel,
            style: TextStyle(
              color: copies ? AppColors.accent : AppColors.textMuted,
              fontSize: 11,
              fontWeight: copies ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
    if (!enabled) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: child),
    );
  }
}

class _TextLinkButton extends StatelessWidget {
  const _TextLinkButton({required this.label, this.accent = false, this.onTap});

  final String label;
  final bool accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    child: GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          label,
          style: TextStyle(
            color: onTap == null
                ? AppColors.textFaint
                : accent
                ? AppColors.accent
                : AppColors.textMuted,
            fontSize: 11.5,
            fontWeight: accent ? FontWeight.w500 : FontWeight.w400,
          ),
        ),
      ),
    ),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon case final icon?) ...[
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 3),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}

Color _draftColor(String name) {
  if (name == SwarmBoard.coordinator) return AppColors.syntaxString;
  final palette = [
    AppColors.accent,
    AppColors.syntaxOption,
    AppColors.claude,
    AppColors.added,
    AppColors.syntaxCommand,
    AppColors.syntaxString,
  ];
  var hash = 0;
  for (final code in name.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

String _draftInitials(String name) {
  final clean = name.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff]'), '');
  if (clean.isEmpty) return '?';
  return clean.substring(0, math.min(2, clean.length)).toUpperCase();
}
