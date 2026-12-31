import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_models.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/pixel_loader.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../chat/widgets/undo_toast.dart';
import '../icons/project_icon_view.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../models/model_provider.dart' show parseModelRef;
import '../models/model_providers.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/thread_tag.dart';
import '../workspace/workspace.dart';
import 'sidebar.dart' show SidebarIconButton, StatusIndicator, relativeTime;
import 'sidebar_attention.dart' show AttentionProjectGroup;
import 'thread_tag_view.dart';

/// Widget keys for deterministic testing.
const sidebarCardsToggleButtonKey = Key('sidebar-cards-toggle-button');
const sidebarCardsOverlayKey = Key('sidebar-cards-overlay');
const sidebarCardsCloseButtonKey = Key('sidebar-cards-close-button');
const sidebarCardsSearchFieldKey = Key('sidebar-cards-search-field');
const sidebarCardsSortButtonKey = Key('sidebar-cards-sort-button');
const sidebarCardsPinnedToggleKey = Key('sidebar-cards-pinned-toggle');
const sidebarCardsArchivedToggleKey = Key('sidebar-cards-archived-toggle');

Key sidebarCardsStatusFilterKey(SessionCardStatusFilter filter) =>
    Key('sidebar-cards-status-${filter.name}');

Key sidebarCardsProjectFilterKey(String? path) =>
    Key('sidebar-cards-project-${path ?? 'all'}');

Key sidebarCardsTagFilterKey(String tagId) => Key('sidebar-cards-tag-$tagId');

/// Top-level status filter buckets in the expanded session card wall.
enum SessionCardStatusFilter { all, needsInput, running, unread, idle }

/// Ordering options for the expanded session card wall.
enum SessionCardSort { smart, recent }

/// Immutable snapshot of sessions and filter metadata for [SessionCardsView].
@immutable
class SessionCardsSnapshot {
  const SessionCardsSnapshot({
    required this.threads,
    required this.total,
    required this.counts,
    required this.pinnedCount,
    required this.archivedCount,
    required this.unreadCount,
    required this.projects,
  });

  final List<AgentThread> threads;
  final int total;
  final Map<SessionCardStatusFilter, int> counts;
  final int pinnedCount;
  final int archivedCount;
  final int unreadCount;
  final List<AttentionProjectGroup> projects;

  bool get isEmpty => threads.isEmpty;
}

/// Returns the status bucket a thread belongs to for filtering and badges.
SessionCardStatusFilter sessionCardStatusOf(AgentThread thread) {
  return switch (thread.shownStatus) {
    ThreadStatus.needsInput => SessionCardStatusFilter.needsInput,
    ThreadStatus.running => SessionCardStatusFilter.running,
    ThreadStatus.unread => SessionCardStatusFilter.unread,
    ThreadStatus.idle => SessionCardStatusFilter.idle,
  };
}

/// Returns the activity timestamp used for sorting and card time labels.
DateTime sessionCardActivityAt(AgentThread thread) {
  return switch (thread.shownStatus) {
    ThreadStatus.needsInput => thread.needsInputSince ?? thread.updatedAt,
    ThreadStatus.running => thread.runningSince ?? thread.updatedAt,
    ThreadStatus.unread => thread.lastCompletedAt ?? thread.updatedAt,
    ThreadStatus.idle => thread.lastCompletedAt ?? thread.updatedAt,
  };
}

int _smartPriority(AgentThread thread) {
  final base = switch (thread.shownStatus) {
    ThreadStatus.needsInput => 400,
    ThreadStatus.running => 300,
    ThreadStatus.unread => 200,
    ThreadStatus.idle => 100,
  };
  return base + (thread.pinned ? 40 : 0);
}

/// Short, readable model label for [thread] without opening closed sessions.
String? sessionCardModelLabel(Workspace workspace, AgentThread thread) {
  if (thread.isOpen) {
    if (thread.session.models?.selected case final model?) {
      return model.label;
    }
  }
  final kept = workspace.keptChoice(thread, KernelChoiceKind.model);
  if (parseModelRef(kept) case (:final provider, :final model)) {
    final upstream = ModelProviders.current.provider(provider);
    final name = upstream?.models
        .where((option) => option.id == model)
        .firstOrNull
        ?.displayName;
    return name ?? model;
  }
  return kept;
}

/// Collects, filters, and sorts sessions for the bento card wall.
SessionCardsSnapshot collectSessionCards(
  Workspace workspace, {
  SessionCardStatusFilter status = SessionCardStatusFilter.all,
  SessionCardSort sort = SessionCardSort.smart,
  bool pinnedOnly = false,
  bool showArchived = false,
  String? projectPath,
  String? tagId,
  String query = '',
  AppLocalizations? l10n,
}) {
  final inScope = <AgentThread>[];
  var archivedCount = 0;

  for (final thread in workspace.threads) {
    if (workspace.isHidden(thread.project)) continue;
    if (!workspace.listsInSidebar(thread)) continue;
    if (thread.untouched) continue;
    if (thread.archived) {
      archivedCount++;
      if (!showArchived) continue;
    } else if (showArchived) {
      continue;
    }
    inScope.add(thread);
  }

  final counts = <SessionCardStatusFilter, int>{
    for (final bucket in SessionCardStatusFilter.values) bucket: 0,
  };
  var pinnedCount = 0;
  var unreadCount = 0;

  final projectOrder = <String, Project>{};
  final projectActivity = <String, ThreadIndicator>{};
  final projectBadge = <String, ThreadStatus>{};
  final projectScore = <String, int>{};

  for (final thread in inScope) {
    final bucket = sessionCardStatusOf(thread);
    counts[SessionCardStatusFilter.all] =
        counts[SessionCardStatusFilter.all]! + 1;
    counts[bucket] = counts[bucket]! + 1;
    if (thread.pinned) pinnedCount++;
    if (thread.status == ThreadStatus.unread) unreadCount++;

    final project = thread.project;
    final path = project.path;
    projectOrder.putIfAbsent(path, () => project);
    final priority = _smartPriority(thread);
    final prevScore = projectScore[path] ?? -1;
    if (priority > prevScore) projectScore[path] = priority;

    switch (thread.indicator) {
      case ThreadIndicator.needsInput:
        projectBadge[path] = ThreadStatus.needsInput;
      case ThreadIndicator.unread:
        projectBadge.putIfAbsent(path, () => ThreadStatus.unread);
      case ThreadIndicator.running:
        projectActivity[path] = ThreadIndicator.running;
      case ThreadIndicator.command:
        projectActivity.putIfAbsent(path, () => ThreadIndicator.command);
      case ThreadIndicator.idle:
        break;
    }
  }

  final projectPaths = projectOrder.keys.toList()
    ..sort((a, b) {
      final byScore = (projectScore[b] ?? 0).compareTo(projectScore[a] ?? 0);
      if (byScore != 0) return byScore;
      return projectOrder[a]!.name.toLowerCase().compareTo(
        projectOrder[b]!.name.toLowerCase(),
      );
    });

  final projectGroups = [
    for (final path in projectPaths)
      AttentionProjectGroup(
        project: projectOrder[path]!,
        activity: projectActivity[path],
        badge: projectBadge[path],
      ),
  ];

  final tokens = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList(growable: false);

  bool matches(AgentThread thread) {
    if (status != SessionCardStatusFilter.all &&
        sessionCardStatusOf(thread) != status) {
      return false;
    }
    if (pinnedOnly && !thread.pinned) return false;
    if (projectPath != null && thread.project.path != projectPath) {
      return false;
    }
    if (tagId != null && !workspace.hasThreadTag(thread, tagId)) {
      return false;
    }
    if (tokens.isEmpty) return true;
    final title = (l10n != null ? thread.localizedTitle(l10n) : thread.title)
        .toLowerCase();
    final preview = thread.lastUserMessage?.toLowerCase() ?? '';
    final projectName = thread.project.name.toLowerCase();
    final host = thread.project.host;
    final hostLabel = host == null
        ? ''
        : workspace.hostLabel(host).toLowerCase();
    final model = sessionCardModelLabel(workspace, thread)?.toLowerCase() ?? '';
    final tagsText = workspace
        .tagsOf(thread)
        .map(
          (t) => (l10n != null ? threadTagDisplayLabel(t, l10n) : t.label)
              .toLowerCase(),
        )
        .join(' ');
    return tokens.every(
      (token) =>
          title.contains(token) ||
          preview.contains(token) ||
          projectName.contains(token) ||
          hostLabel.contains(token) ||
          model.contains(token) ||
          tagsText.contains(token),
    );
  }

  final filtered = [
    for (final thread in inScope)
      if (matches(thread)) thread,
  ];

  filtered.sort((a, b) {
    if (sort == SessionCardSort.smart) {
      final byPriority = _smartPriority(b).compareTo(_smartPriority(a));
      if (byPriority != 0) return byPriority;
    }
    return sessionCardActivityAt(b).compareTo(sessionCardActivityAt(a));
  });

  return SessionCardsSnapshot(
    threads: filtered,
    total: inScope.length,
    counts: counts,
    pinnedCount: pinnedCount,
    archivedCount: archivedCount,
    unreadCount: unreadCount,
    projects: projectGroups,
  );
}

/// Live preview details extracted safely from an [AgentThread] without ever
/// opening a closed [ChatSession].
@immutable
class _CardLiveDetail {
  const _CardLiveDetail({
    this.kicker,
    this.snippet,
    this.ctaLabel,
    this.runningTool,
    this.taskCount = 0,
    this.fileCount = 0,
    this.diff,
  });

  final String? kicker;
  final String? snippet;
  final String? ctaLabel;
  final String? runningTool;
  final int taskCount;
  final int fileCount;
  final ({int added, int removed})? diff;
}

_CardLiveDetail _extractLiveDetail(AgentThread thread, AppLocalizations l10n) {
  final diff = thread.diff;
  final fileCount = thread.isOpen ? thread.session.fileChanges.length : 0;
  final taskCount = thread.isOpen ? (thread.session.tasks?.length ?? 0) : 0;
  final status = thread.shownStatus;

  if (status == ThreadStatus.needsInput) {
    final interaction = thread.pendingInteraction;
    if (interaction is ApprovalRequest) {
      final preview = switch (interaction.preview) {
        CommandPreview(:final command, :final description) =>
          description?.trim().isNotEmpty == true
              ? description!.trim()
              : command,
        DiffPreview(:final path) => path,
        TextPreview(:final text) => plainUserMessagePreview(
          text,
          maxChars: 140,
        ),
        null => interaction.reason ?? interaction.title,
      };
      return _CardLiveDetail(
        kicker: l10n.sidebarAttentionApproval,
        snippet: preview ?? interaction.toolName,
        ctaLabel: l10n.sidebarCardsActionRespond,
        taskCount: taskCount,
        fileCount: fileCount,
        diff: diff,
      );
    }
    if (interaction is QuestionRequest) {
      final prompt = interaction.questions.firstOrNull?.prompt.trim();
      return _CardLiveDetail(
        kicker: l10n.sidebarAttentionQuestion,
        snippet: (prompt != null && prompt.isNotEmpty)
            ? prompt
            : interaction.title,
        ctaLabel: l10n.sidebarCardsActionRespond,
        taskCount: taskCount,
        fileCount: fileCount,
        diff: diff,
      );
    }
    if (thread.canStartPlan) {
      return _CardLiveDetail(
        kicker: l10n.sidebarAttentionPlan,
        snippet: _latestSessionSnippet(thread) ?? thread.lastUserMessage,
        ctaLabel: l10n.sidebarCardsActionReviewPlan,
        taskCount: taskCount,
        fileCount: fileCount,
        diff: diff,
      );
    }
  }

  if (status == ThreadStatus.running) {
    final activeTool = _activeToolSummary(thread);
    final liveText = _latestSessionSnippet(thread);
    return _CardLiveDetail(
      kicker: thread.indicator.label(l10n) ?? l10n.sidebarRunning,
      runningTool: activeTool,
      snippet: activeTool ?? liveText ?? thread.lastUserMessage,
      taskCount: taskCount,
      fileCount: fileCount,
      diff: diff,
    );
  }

  if (status == ThreadStatus.unread) {
    return _CardLiveDetail(
      kicker: l10n.sidebarAttentionNewReply,
      snippet: _latestSessionSnippet(thread) ?? thread.lastUserMessage,
      taskCount: taskCount,
      fileCount: fileCount,
      diff: diff,
    );
  }

  return _CardLiveDetail(
    snippet: _latestSessionSnippet(thread) ?? thread.lastUserMessage,
    taskCount: taskCount,
    fileCount: fileCount,
    diff: diff,
  );
}

String? _activeToolSummary(AgentThread thread) {
  if (!thread.isOpen) return null;
  final session = thread.session;
  final count = session.itemCount;
  final floor = math.max(0, count - 10);
  for (var i = count - 1; i >= floor; i--) {
    final item = session.itemAt(i);
    if (item is ToolCallItem && item.status == ToolStatus.running) {
      final name = item.label ?? item.tool ?? item.kind.name;
      final target = item.target.trim();
      if (target.isEmpty) return name;
      return '$name · $target';
    }
  }
  final tasks = session.tasks;
  if (tasks != null && tasks.isNotEmpty) {
    final first = tasks.first;
    final desc = first.description.trim();
    if (desc.isNotEmpty) return desc;
  }
  return null;
}

String? _latestSessionSnippet(AgentThread thread) {
  if (!thread.isOpen) return null;
  final session = thread.session;
  final count = session.itemCount;
  final floor = math.max(0, count - 12);
  for (var i = count - 1; i >= floor; i--) {
    final item = session.itemAt(i);
    if (item is AssistantTextItem) {
      final preview = plainUserMessagePreview(item.raw, maxChars: 160);
      if (preview != null && preview.isNotEmpty) return preview;
    }
  }
  return null;
}

/// Smoothly expands the sidebar into a full-width bento card wall without
/// squeezing or reflowing the conversation panes underneath.
class SessionCardsExpandOverlay extends StatefulWidget {
  const SessionCardsExpandOverlay({
    super.key,
    required this.open,
    required this.collapsedWidth,
    required this.atRight,
    required this.workspace,
    required this.onClose,
    required this.onSelect,
    this.current,
    this.onOpenBeside,
    this.onNewAgent,
    this.now,
  });

  final bool open;
  final double collapsedWidth;
  final bool atRight;
  final Workspace workspace;
  final AgentThread? current;
  final VoidCallback onClose;
  final ValueChanged<AgentThread> onSelect;
  final ValueChanged<AgentThread>? onOpenBeside;
  final ValueChanged<Project?>? onNewAgent;
  final DateTime Function()? now;

  @override
  State<SessionCardsExpandOverlay> createState() =>
      _SessionCardsExpandOverlayState();
}

class _SessionCardsExpandOverlayState extends State<SessionCardsExpandOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
    reverseDuration: const Duration(milliseconds: 240),
    value: widget.open ? 1.0 : 0.0,
  );

  static const _openCurve = Cubic(0.16, 1.0, 0.3, 1.0);

  @override
  void didUpdateWidget(SessionCardsExpandOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final raw = _controller.value;
        if (raw <= 0.001 && !widget.open) return const SizedBox.shrink();
        final expandT = _controller.status == AnimationStatus.reverse
            ? Curves.easeInCubic.transform(raw)
            : _openCurve.transform(raw);
        final contentOpacity = Curves.easeOut.transform(
          ((raw - 0.06) / 0.94).clamp(0.0, 1.0),
        );
        final contentScale = 0.972 + 0.028 * expandT;

        return LayoutBuilder(
          builder: (context, constraints) {
            final fullWidth = constraints.maxWidth;
            final startWidth = widget.collapsedWidth.clamp(0.0, fullWidth);
            final currentWidth =
                startWidth + (fullWidth - startWidth) * expandT;
            final edgeRadius = 20.0 * (1.0 - expandT);
            final dark = Theme.of(context).brightness == Brightness.dark;
            final surface = _cardsBackdropColor(dark);

            return Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  ignoring: !widget.open,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    child: ColoredBox(
                      color: Colors.black.withValues(
                        alpha: (dark ? 0.44 : 0.18) * expandT,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  bottom: 0,
                  left: widget.atRight ? null : 0,
                  right: widget.atRight ? 0 : null,
                  width: currentWidth,
                  child: ClipRRect(
                    borderRadius: BorderRadius.horizontal(
                      left: widget.atRight
                          ? Radius.circular(edgeRadius)
                          : Radius.zero,
                      right: widget.atRight
                          ? Radius.zero
                          : Radius.circular(edgeRadius),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: surface,
                        boxShadow: expandT < 0.99
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: (dark ? 0.48 : 0.18) * expandT,
                                  ),
                                  blurRadius: 30,
                                  offset: Offset(widget.atRight ? -6 : 6, 0),
                                ),
                              ]
                            : null,
                      ),
                      child: OverflowBox(
                        alignment: widget.atRight
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        minWidth: fullWidth,
                        maxWidth: fullWidth,
                        child: Opacity(
                          opacity: contentOpacity,
                          child: Transform.scale(
                            scale: contentScale,
                            alignment: widget.atRight
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
      child: SessionCardsView(
        key: sidebarCardsOverlayKey,
        workspace: widget.workspace,
        current: widget.current,
        onClose: widget.onClose,
        onSelect: widget.onSelect,
        onOpenBeside: widget.onOpenBeside,
        onNewAgent: widget.onNewAgent,
        now: widget.now,
        revealAnimation: _controller,
      ),
    );
  }
}

Color _cardsBackdropColor(bool dark) {
  final base = AppColors.sidebarSurface;
  if (dark) {
    return Color.alphaBlend(
      Colors.white.withValues(alpha: 0.025),
      Color.lerp(base, Colors.black, 0.12)!,
    );
  }
  return Color.lerp(base, Colors.black, 0.035)!;
}

/// Full-width bento session card wall with top status switchers, project/tag
/// filters, search, sorting, and tactile state-driven live cards.
class SessionCardsView extends StatefulWidget {
  const SessionCardsView({
    super.key,
    required this.workspace,
    required this.onClose,
    required this.onSelect,
    this.current,
    this.onOpenBeside,
    this.onNewAgent,
    this.now,
    this.revealAnimation,
  });

  final Workspace workspace;
  final AgentThread? current;
  final VoidCallback onClose;
  final ValueChanged<AgentThread> onSelect;
  final ValueChanged<AgentThread>? onOpenBeside;
  final ValueChanged<Project?>? onNewAgent;
  final DateTime Function()? now;

  /// Optional parent reveal progress (0..1) used to cascade header and cards in
  /// smoothly as the sidebar unfolds.
  final Animation<double>? revealAnimation;

  @override
  State<SessionCardsView> createState() => _SessionCardsViewState();
}

class _SessionCardsViewState extends State<SessionCardsView>
    with SingleTickerProviderStateMixin {
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'session cards search');
  final _rootFocus = FocusNode(debugLabel: 'session cards root');

  late final AnimationController _waveController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
    value: 1.0,
  );

  SessionCardStatusFilter _status = SessionCardStatusFilter.all;
  SessionCardSort _sort = SessionCardSort.smart;
  bool _pinnedOnly = false;
  bool _showArchived = false;
  String? _selectedProject;
  String? _selectedTagId;
  int _switchDirection = 0;
  int _lensRevision = 0;
  Timer? _clockTimer;

  static const _switchCurve = Cubic(0.22, 1.0, 0.36, 1.0);

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    if (widget.now == null) {
      _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) setState(() {});
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_searchFocus.hasFocus) {
        _rootFocus.requestFocus();
      }
      _playCardWave();
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _waveController.dispose();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _searchFocus.dispose();
    _rootFocus.dispose();
    super.dispose();
  }

  void _playCardWave() {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _waveController.value = 1.0;
      return;
    }
    _waveController.forward(from: 0.0);
  }

  void _switchLens(VoidCallback update, {int direction = 0}) {
    setState(() {
      _switchDirection = direction;
      _lensRevision++;
      update();
    });
    _playCardWave();
  }

  void _selectStatus(SessionCardStatusFilter next) {
    final target = _status == next ? SessionCardStatusFilter.all : next;
    if (target == _status) return;
    final dir = target.index.compareTo(_status.index);
    _switchLens(() => _status = target, direction: dir);
  }

  void _onSearchChanged() => setState(() {});

  bool get _hasActiveFilters =>
      _status != SessionCardStatusFilter.all ||
      _pinnedOnly ||
      _showArchived ||
      _selectedProject != null ||
      _selectedTagId != null ||
      _searchController.text.trim().isNotEmpty;

  void _resetFilters() {
    _switchLens(() {
      _status = SessionCardStatusFilter.all;
      _pinnedOnly = false;
      _showArchived = false;
      _selectedProject = null;
      _selectedTagId = null;
      _searchController.clear();
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchFocus.hasFocus && _searchController.text.isNotEmpty) {
        _searchController.clear();
        return KeyEventResult.handled;
      }
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.slash &&
        !_searchFocus.hasFocus &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isControlPressed) {
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _deleteThread(AgentThread thread) {
    final l10n = context.l10n;
    showUndoToast(
      context,
      l10n.sidebarAgentDeleted(thread.localizedTitle(l10n)),
      onUndo: widget.workspace.deleteLater([thread]),
      shown: Workspace.deleteDelay,
    );
  }

  void _createAgent() {
    final project = _selectedProject == null
        ? null
        : widget.workspace.projectAt(_selectedProject!);
    if (widget.onNewAgent case final onNew?) {
      onNew(project);
    } else {
      widget.workspace.create(project: project);
    }
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Focus(
      focusNode: _rootFocus,
      onKeyEvent: _handleKeyEvent,
      child: Material(
        type: MaterialType.transparency,
        child: ListenableBuilder(
          listenable: widget.workspace,
          builder: (context, _) {
            final now = widget.now?.call() ?? DateTime.now();
            final tags = widget.workspace.threadTags;
            final activeTag =
                _selectedTagId != null &&
                    tags.any((tag) => tag.id == _selectedTagId)
                ? _selectedTagId
                : null;

            final probe = collectSessionCards(
              widget.workspace,
              showArchived: _showArchived,
              l10n: l10n,
            );
            final activeProject =
                _selectedProject != null &&
                    probe.projects.any(
                      (g) => g.project.path == _selectedProject,
                    )
                ? _selectedProject
                : null;

            final snapshot = collectSessionCards(
              widget.workspace,
              status: _status,
              sort: _sort,
              pinnedOnly: _pinnedOnly,
              showArchived: _showArchived,
              projectPath: activeProject,
              tagId: activeTag,
              query: _searchController.text,
              l10n: l10n,
            );

            final showSecondaryStrip =
                snapshot.projects.length > 1 || tags.isNotEmpty;
            final disableAnimations = MediaQuery.disableAnimationsOf(context);
            final lensKey = ValueKey(
              'lens-$_lensRevision-${snapshot.isEmpty ? 'empty' : 'grid'}',
            );

            Widget header = _buildTopHeader(
              context,
              snapshot: snapshot,
              dark: dark,
            );
            if (widget.revealAnimation case final reveal?
                when !disableAnimations) {
              header = AnimatedBuilder(
                animation: reveal,
                builder: (context, child) {
                  final t = _switchCurve.transform(
                    ((reveal.value - 0.08) / 0.92).clamp(0.0, 1.0),
                  );
                  return Transform.translate(
                    offset: Offset(0, -10.0 * (1.0 - t)),
                    child: Opacity(opacity: t, child: child),
                  );
                },
                child: header,
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                if (showSecondaryStrip)
                  _buildSecondaryFilterStrip(
                    context,
                    projects: snapshot.projects,
                    tags: tags,
                    activeProject: activeProject,
                    activeTag: activeTag,
                  ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 230),
                    reverseDuration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    switchInCurve: _switchCurve,
                    switchOutCurve: Curves.easeInCubic,
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      fit: StackFit.expand,
                      children: [...previousChildren, ?currentChild],
                    ),
                    transitionBuilder: (child, animation) {
                      if (disableAnimations) return child;
                      final isIncoming = child.key == lensKey;
                      final dx = _switchDirection == 0
                          ? 0.0
                          : (isIncoming ? 1.0 : -1.0) * _switchDirection * 18.0;
                      final dy = _switchDirection == 0 ? 8.0 : 0.0;
                      return AnimatedBuilder(
                        animation: animation,
                        builder: (context, inner) {
                          final t = animation.value;
                          final scale = isIncoming
                              ? 0.978 + 0.022 * t
                              : 0.985 + 0.015 * t;
                          return Opacity(
                            opacity: t.clamp(0.0, 1.0),
                            child: Transform.translate(
                              offset: Offset(dx * (1.0 - t), dy * (1.0 - t)),
                              child: Transform.scale(
                                scale: scale,
                                child: inner,
                              ),
                            ),
                          );
                        },
                        child: child,
                      );
                    },
                    child: KeyedSubtree(
                      key: lensKey,
                      child: snapshot.isEmpty
                          ? _buildEmptyState(
                              context,
                              hasAny: snapshot.total > 0,
                            )
                          : _buildGrid(
                              context,
                              threads: snapshot.threads,
                              now: now,
                              dark: dark,
                            ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopHeader(
    BuildContext context, {
    required SessionCardsSnapshot snapshot,
    required bool dark,
  }) {
    final l10n = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 760;
        final searchField = SizedBox(
          width: compact ? 156 : 210,
          child: _CardsSearchField(
            controller: _searchController,
            focusNode: _searchFocus,
            placeholder: l10n.sidebarAttentionSearchPlaceholder,
          ),
        );

        final statusRow = SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SlidingStatusBar(
                selected: _status,
                dark: dark,
                items: [
                  _SlidingStatusItem(
                    filter: SessionCardStatusFilter.all,
                    key: sidebarCardsStatusFilterKey(
                      SessionCardStatusFilter.all,
                    ),
                    label: l10n.sidebarAttentionFilterAll,
                    count: snapshot.counts[SessionCardStatusFilter.all] ?? 0,
                    onTap: () => _selectStatus(SessionCardStatusFilter.all),
                  ),
                  _SlidingStatusItem(
                    filter: SessionCardStatusFilter.needsInput,
                    key: sidebarCardsStatusFilterKey(
                      SessionCardStatusFilter.needsInput,
                    ),
                    label: l10n.sidebarNeedsInput,
                    count:
                        snapshot.counts[SessionCardStatusFilter.needsInput] ??
                        0,
                    accentColor: StatusIndicator.needsInputColor,
                    leading: _StatusDot(
                      color: StatusIndicator.needsInputColor,
                      glow:
                          (snapshot.counts[SessionCardStatusFilter
                                  .needsInput] ??
                              0) >
                          0,
                    ),
                    onTap: () =>
                        _selectStatus(SessionCardStatusFilter.needsInput),
                  ),
                  _SlidingStatusItem(
                    filter: SessionCardStatusFilter.running,
                    key: sidebarCardsStatusFilterKey(
                      SessionCardStatusFilter.running,
                    ),
                    label: l10n.sidebarRunning,
                    count:
                        snapshot.counts[SessionCardStatusFilter.running] ?? 0,
                    accentColor: AppColors.accent,
                    leading:
                        (snapshot.counts[SessionCardStatusFilter.running] ??
                                0) >
                            0
                        ? const PixelLoader.agent(size: 10)
                        : _StatusDot(color: AppColors.textFaint),
                    onTap: () => _selectStatus(SessionCardStatusFilter.running),
                  ),
                  _SlidingStatusItem(
                    filter: SessionCardStatusFilter.unread,
                    key: sidebarCardsStatusFilterKey(
                      SessionCardStatusFilter.unread,
                    ),
                    label: l10n.sidebarUnread,
                    count: snapshot.counts[SessionCardStatusFilter.unread] ?? 0,
                    accentColor: AppColors.accent,
                    leading: _StatusDot(
                      color: AppColors.accent,
                      glow:
                          (snapshot.counts[SessionCardStatusFilter.unread] ??
                              0) >
                          0,
                    ),
                    onTap: () => _selectStatus(SessionCardStatusFilter.unread),
                  ),
                  _SlidingStatusItem(
                    filter: SessionCardStatusFilter.idle,
                    key: sidebarCardsStatusFilterKey(
                      SessionCardStatusFilter.idle,
                    ),
                    label: l10n.sidebarCardsIdle,
                    count: snapshot.counts[SessionCardStatusFilter.idle] ?? 0,
                    onTap: () => _selectStatus(SessionCardStatusFilter.idle),
                  ),
                ],
              ),
              if (snapshot.pinnedCount > 0 || _pinnedOnly) ...[
                _HeaderDivider(dark: dark),
                _TogglePill(
                  key: sidebarCardsPinnedToggleKey,
                  icon: _pinnedOnly ? Icons.push_pin : Icons.push_pin_outlined,
                  label: l10n.sidebarPinned,
                  count: snapshot.pinnedCount,
                  selected: _pinnedOnly,
                  onTap: () => _switchLens(() => _pinnedOnly = !_pinnedOnly),
                ),
              ],
              if (snapshot.archivedCount > 0 || _showArchived) ...[
                const SizedBox(width: 6),
                _TogglePill(
                  key: sidebarCardsArchivedToggleKey,
                  icon: Icons.inventory_2_outlined,
                  label: l10n.sidebarArchived,
                  count: snapshot.archivedCount,
                  selected: _showArchived,
                  onTap: () =>
                      _switchLens(() => _showArchived = !_showArchived),
                ),
              ],
            ],
          ),
        );

        final trailingActions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact) ...[searchField, const SizedBox(width: 8)],
            _ActionPill(
              key: sidebarCardsSortButtonKey,
              icon: _sort == SessionCardSort.smart
                  ? Icons.auto_awesome_rounded
                  : Icons.schedule_rounded,
              label: _sort == SessionCardSort.smart
                  ? l10n.sidebarCardsSortSmart
                  : l10n.sidebarCardsSortRecent,
              animateContent: true,
              onTap: () => _switchLens(
                () => _sort = _sort == SessionCardSort.smart
                    ? SessionCardSort.recent
                    : SessionCardSort.smart,
              ),
            ),
            if (snapshot.unreadCount > 0 && !_showArchived) ...[
              const SizedBox(width: 6),
              _ActionPill(
                icon: Icons.done_all_rounded,
                label: l10n.sidebarAttentionMarkAllRead,
                onTap: widget.workspace.markAllUnreadSeen,
              ),
            ],
            const SizedBox(width: 6),
            _ActionPill(
              icon: Codicons.add,
              label: compact ? '' : l10n.sidebarNewAgent,
              emphasized: true,
              tooltip: l10n.sidebarNewAgent,
              onTap: _createAgent,
            ),
          ],
        );

        return Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, compact ? 6 : 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  SidebarIconButton(
                    key: sidebarCardsCloseButtonKey,
                    icon: Icons.view_sidebar_outlined,
                    tooltip: l10n.sidebarCardsCollapse,
                    size: 28,
                    iconSize: 16,
                    borderRadius: BorderRadius.circular(8),
                    onTap: widget.onClose,
                  ),
                  const SizedBox(width: 10),
                  if (!compact) ...[
                    Expanded(child: statusRow),
                    const SizedBox(width: 12),
                    trailingActions,
                  ] else ...[
                    Expanded(child: searchField),
                    const SizedBox(width: 8),
                    trailingActions,
                  ],
                ],
              ),
              if (compact) ...[const SizedBox(height: 8), statusRow],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSecondaryFilterStrip(
    BuildContext context, {
    required List<AttentionProjectGroup> projects,
    required List<ThreadTag> tags,
    required String? activeProject,
    required String? activeTag,
  }) {
    final l10n = context.l10n;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (projects.length > 1) ...[
              _ProjectChip(
                key: sidebarCardsProjectFilterKey(null),
                selected: activeProject == null,
                label: l10n.sidebarAttentionFilterAll,
                leading: Icon(
                  Codicons.layers,
                  size: 13,
                  color: activeProject == null
                      ? AppColors.text
                      : AppColors.textFaint,
                ),
                onTap: () => _switchLens(() => _selectedProject = null),
              ),
              for (final group in projects) ...[
                const SizedBox(width: 6),
                _ProjectChip(
                  key: sidebarCardsProjectFilterKey(group.project.path),
                  selected: activeProject == group.project.path,
                  label: group.project.name,
                  leading: ProjectIconView(
                    icon: widget.workspace.iconOf(group.project),
                    library: widget.workspace.icons,
                    size: 14,
                    color: activeProject == group.project.path
                        ? AppColors.text
                        : AppColors.textMuted,
                    fallback:
                        widget.workspace.workspaceOf(group.project) != null
                        ? Codicons.folderLibrary
                        : Icons.folder_outlined,
                  ),
                  activity: group.activity,
                  badge: group.badge,
                  onTap: () => _switchLens(
                    () => _selectedProject = activeProject == group.project.path
                        ? null
                        : group.project.path,
                  ),
                ),
              ],
            ],
            if (projects.length > 1 && tags.isNotEmpty)
              _HeaderDivider(dark: dark),
            for (final tag in tags) ...[
              _TagChip(
                key: sidebarCardsTagFilterKey(tag.id),
                tag: tag,
                selected: activeTag == tag.id,
                onTap: () => _switchLens(
                  () => _selectedTagId = activeTag == tag.id ? null : tag.id,
                ),
              ),
              const SizedBox(width: 6),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, {required bool hasAny}) {
    final l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasAny ? Codicons.filter : Codicons.commentDiscussion,
              size: 28,
              color: AppColors.textFaint,
            ),
            const SizedBox(height: 12),
            Text(
              hasAny ? l10n.sidebarAttentionNoMatch : l10n.sidebarCardsEmpty,
              style: TextStyle(
                color: AppColors.textMuted,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (_hasActiveFilters) ...[
              const SizedBox(height: 12),
              _ActionPill(
                icon: Icons.refresh_rounded,
                label: l10n.sidebarCardsResetFilters,
                onTap: _resetFilters,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGrid(
    BuildContext context, {
    required List<AgentThread> threads,
    required DateTime now,
    required bool dark,
  }) {
    return _SessionCardsGridPane(
      workspace: widget.workspace,
      threads: threads,
      current: widget.current,
      now: now,
      dark: dark,
      waveAnimation: _waveController,
      onSelect: widget.onSelect,
      onOpenBeside: widget.onOpenBeside,
      onDelete: _deleteThread,
    );
  }
}

/// Owns its own [ScrollController] so [AnimatedSwitcher] lens transitions can
/// cross-fade outgoing and incoming grids without sharing a controller.
class _SessionCardsGridPane extends StatefulWidget {
  const _SessionCardsGridPane({
    required this.workspace,
    required this.threads,
    required this.current,
    required this.now,
    required this.dark,
    required this.waveAnimation,
    required this.onSelect,
    required this.onOpenBeside,
    required this.onDelete,
  });

  final Workspace workspace;
  final List<AgentThread> threads;
  final AgentThread? current;
  final DateTime now;
  final bool dark;
  final Animation<double> waveAnimation;
  final ValueChanged<AgentThread> onSelect;
  final ValueChanged<AgentThread>? onOpenBeside;
  final ValueChanged<AgentThread> onDelete;

  @override
  State<_SessionCardsGridPane> createState() => _SessionCardsGridPaneState();
}

class _SessionCardsGridPaneState extends State<_SessionCardsGridPane> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 10.0;
        const padding = 16.0;
        final innerWidth = math.max(0.0, constraints.maxWidth - padding * 2);
        final columns = ((innerWidth + gap) / 248).floor().clamp(1, 6);
        final cardHeight = columns <= 2 ? 202.0 : 216.0;

        return ScrollEdgeFade(
          fadeLength: 24,
          repaint: _scrollController,
          child: GridView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(padding, 4, padding, 24),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              mainAxisExtent: cardHeight,
            ),
            itemCount: widget.threads.length,
            itemBuilder: (context, index) {
              final thread = widget.threads[index];
              final isCurrent = identical(thread, widget.current);
              final row = index ~/ columns;
              final col = index % columns;
              final card = _SessionBentoCard(
                key: ObjectKey(thread),
                workspace: widget.workspace,
                thread: thread,
                isCurrent: isCurrent,
                now: widget.now,
                dark: widget.dark,
                onTap: () => widget.onSelect(thread),
                onOpenBeside: widget.onOpenBeside == null
                    ? null
                    : () => widget.onOpenBeside!(thread),
                onTogglePin: () =>
                    widget.workspace.setPinned(thread, !thread.pinned),
                onToggleArchive: () =>
                    widget.workspace.setArchived(thread, !thread.archived),
                onDelete: () => widget.onDelete(thread),
              );
              return _StaggeredCardReveal(
                animation: widget.waveAnimation,
                staggerRank: row + col,
                child: card,
              );
            },
          ),
        );
      },
    );
  }
}

/// A single bento-style live session card inspired by tactile glanceable widget
/// grids: bold headline, live state-driven micro-visualization, and quick actions.
class _SessionBentoCard extends StatefulWidget {
  const _SessionBentoCard({
    super.key,
    required this.workspace,
    required this.thread,
    required this.isCurrent,
    required this.now,
    required this.dark,
    required this.onTap,
    required this.onTogglePin,
    required this.onToggleArchive,
    required this.onDelete,
    this.onOpenBeside,
  });

  final Workspace workspace;
  final AgentThread thread;
  final bool isCurrent;
  final DateTime now;
  final bool dark;
  final VoidCallback onTap;
  final VoidCallback? onOpenBeside;
  final VoidCallback onTogglePin;
  final VoidCallback onToggleArchive;
  final VoidCallback onDelete;

  @override
  State<_SessionBentoCard> createState() => _SessionBentoCardState();
}

class _SessionBentoCardState extends State<_SessionBentoCard> {
  bool _hovered = false;
  bool _pressed = false;

  static const _radius = 20.0;

  void _showContextMenu(BuildContext context, Offset position) {
    final l10n = context.l10n;
    final thread = widget.thread;
    final canPin =
        !thread.archived && widget.workspace.parentOf(thread) == null;
    final canStop = thread.isOpen && thread.session.isStreaming;
    unawaited(
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            IdeMenuAction(l10n.chatOpenLink, onSelected: widget.onTap),
            if (widget.onOpenBeside case final openBeside?)
              IdeMenuAction(
                l10n.sidebarCardsOpenBeside,
                onSelected: openBeside,
              ),
            if (canStop)
              IdeMenuAction(
                l10n.chatStop,
                onSelected: () => thread.session.stop(),
              ),
          ],
          [
            if (canPin)
              IdeMenuAction(
                thread.pinned ? l10n.sidebarUnpin : l10n.sidebarPin,
                onSelected: widget.onTogglePin,
              ),
            IdeMenuAction(
              thread.archived ? l10n.sidebarUnarchive : l10n.sidebarArchive,
              onSelected: widget.onToggleArchive,
            ),
          ],
          [IdeMenuAction(l10n.commonDelete, onSelected: widget.onDelete)],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final thread = widget.thread;
    final status = thread.shownStatus;
    final detail = _extractLiveDetail(thread, l10n);
    final tags = widget.workspace.tagsOf(thread);
    final model = sessionCardModelLabel(widget.workspace, thread);
    final activityAt = sessionCardActivityAt(thread);
    final dark = widget.dark;

    final stateAccent = switch (status) {
      ThreadStatus.needsInput => StatusIndicator.needsInputColor,
      ThreadStatus.running => AppColors.accent,
      ThreadStatus.unread => AppColors.accent,
      ThreadStatus.idle => widget.isCurrent ? AppColors.accent : null,
    };

    final baseCard = dark
        ? Color.lerp(AppColors.code, Colors.black, 0.24)!
        : Color.lerp(AppColors.code, Colors.white, 0.72)!;
    final cardSurface = _hovered
        ? Color.alphaBlend(
            (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? 0.045 : 0.025,
            ),
            baseCard,
          )
        : baseCard;

    final borderColor = switch (status) {
      ThreadStatus.needsInput => StatusIndicator.needsInputColor.withValues(
        alpha: _hovered ? 0.72 : 0.45,
      ),
      ThreadStatus.running => AppColors.accent.withValues(
        alpha: _hovered ? 0.56 : 0.30,
      ),
      ThreadStatus.unread => AppColors.accent.withValues(
        alpha: _hovered ? 0.52 : 0.28,
      ),
      ThreadStatus.idle when widget.isCurrent => AppColors.accent.withValues(
        alpha: _hovered ? 0.65 : 0.42,
      ),
      ThreadStatus.idle => (dark ? Colors.white : Colors.black).withValues(
        alpha: _hovered ? (dark ? 0.16 : 0.14) : (dark ? 0.075 : 0.07),
      ),
    };

    final canPin =
        !thread.archived && widget.workspace.parentOf(thread) == null;
    final canStop = thread.isOpen && thread.session.isStreaming;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        onSecondaryTapUp: (details) =>
            _showContextMenu(context, details.globalPosition),
        child: AnimatedScale(
          scale: _pressed ? 0.978 : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: cardSurface,
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(
                color: borderColor,
                width: widget.isCurrent || status == ThreadStatus.needsInput
                    ? 1.25
                    : 1.0,
              ),
              boxShadow: [
                if (!dark)
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: _hovered ? 0.08 : 0.04,
                    ),
                    blurRadius: _hovered ? 16 : 10,
                    offset: const Offset(0, 3),
                  )
                else if (_hovered)
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.32),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_radius - 1),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (stateAccent != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: status == ThreadStatus.needsInput
                                  ? const Alignment(0.85, -0.85)
                                  : const Alignment(0.9, 0.9),
                              radius: 1.15,
                              colors: [
                                stateAccent.withValues(
                                  alpha: dark
                                      ? (status == ThreadStatus.needsInput
                                            ? 0.16
                                            : 0.11)
                                      : 0.09,
                                ),
                                stateAccent.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(15, 13, 15, 13),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildTopRow(
                          context,
                          status: status,
                          detail: detail,
                          activityAt: activityAt,
                          canPin: canPin,
                          canStop: canStop,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          thread.localizedTitle(l10n),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            height: 1.22,
                            letterSpacing: -0.25,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Expanded(
                          child: _buildMiddleArea(
                            context,
                            status: status,
                            detail: detail,
                            dark: dark,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _buildFooter(
                          context,
                          tags: tags,
                          model: model,
                          dark: dark,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopRow(
    BuildContext context, {
    required ThreadStatus status,
    required _CardLiveDetail detail,
    required DateTime activityAt,
    required bool canPin,
    required bool canStop,
  }) {
    final l10n = context.l10n;
    final thread = widget.thread;
    final kickerColor = switch (status) {
      ThreadStatus.needsInput => StatusIndicator.needsInputColor,
      ThreadStatus.running => AppColors.accent,
      ThreadStatus.unread => AppColors.accent,
      ThreadStatus.idle => AppColors.textFaint,
    };

    final leading = switch (status) {
      ThreadStatus.needsInput => _StatusDot(
        color: StatusIndicator.needsInputColor,
        glow: true,
      ),
      ThreadStatus.running =>
        thread.indicator == ThreadIndicator.command
            ? Icon(Codicons.terminal, size: 12, color: AppColors.accent)
            : const PixelLoader.agent(size: 11),
      ThreadStatus.unread => _StatusDot(color: AppColors.accent, glow: true),
      ThreadStatus.idle => ProjectIconView(
        icon: widget.workspace.iconOf(thread.project),
        library: widget.workspace.icons,
        size: 13,
        color: AppColors.textMuted,
        fallback: widget.workspace.workspaceOf(thread.project) != null
            ? Codicons.folderLibrary
            : Icons.folder_outlined,
      ),
    };

    final eyebrowText = detail.kicker ?? thread.project.name;

    return SizedBox(
      height: 20,
      child: Row(
        children: [
          leading,
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              eyebrowText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: kickerColor,
                fontSize: 11.5,
                fontWeight: status == ThreadStatus.idle
                    ? FontWeight.w500
                    : FontWeight.w600,
                letterSpacing: -0.1,
              ),
            ),
          ),
          if (widget.isCurrent && !_hovered) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                l10n.sidebarCardsCurrent,
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                ),
              ),
            ),
          ],
          if (thread.pinned && !_hovered) ...[
            const SizedBox(width: 5),
            Icon(Icons.push_pin, size: 11, color: AppColors.textFaint),
          ],
          const SizedBox(width: 6),
          if (_hovered)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canStop)
                  SidebarIconButton(
                    icon: Icons.stop_rounded,
                    tooltip: l10n.chatStop,
                    size: 20,
                    iconSize: 13,
                    onTap: () => thread.session.stop(),
                  ),
                if (canPin)
                  SidebarIconButton(
                    icon: thread.pinned
                        ? Icons.push_pin
                        : Icons.push_pin_outlined,
                    tooltip: thread.pinned
                        ? l10n.sidebarUnpin
                        : l10n.sidebarPin,
                    size: 20,
                    iconSize: 12,
                    onTap: widget.onTogglePin,
                  ),
                SidebarIconButton(
                  icon: thread.archived
                      ? Icons.unarchive_outlined
                      : Icons.inventory_2_outlined,
                  tooltip: thread.archived
                      ? l10n.sidebarUnarchive
                      : l10n.sidebarArchive,
                  size: 20,
                  iconSize: 12,
                  onTap: widget.onToggleArchive,
                ),
                SidebarIconButton(
                  icon: Icons.delete_outline_rounded,
                  tooltip: l10n.commonDelete,
                  size: 20,
                  iconSize: 13,
                  onTap: widget.onDelete,
                ),
              ],
            )
          else
            Text(
              relativeTime(activityAt, widget.now, l10n),
              maxLines: 1,
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMiddleArea(
    BuildContext context, {
    required ThreadStatus status,
    required _CardLiveDetail detail,
    required bool dark,
  }) {
    final snippet = detail.snippet;

    if (status == ThreadStatus.needsInput) {
      final accent = StatusIndicator.needsInputColor;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snippet != null && snippet.isNotEmpty)
            Expanded(
              child: Text(
                snippet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            )
          else
            const Spacer(),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  detail.ctaLabel ?? context.l10n.sidebarCardsActionRespond,
                  style: TextStyle(
                    color: accent.computeLuminance() > 0.45
                        ? Colors.black
                        : Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.0,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.arrow_forward_rounded,
                  size: 13,
                  color: accent.computeLuminance() > 0.45
                      ? Colors.black
                      : Colors.white,
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (status == ThreadStatus.running) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snippet != null && snippet.isNotEmpty)
            Expanded(
              child: Text(
                snippet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: detail.runningTool != null
                      ? AppColors.text
                      : AppColors.textMuted,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            )
          else
            const Spacer(),
          const SizedBox(height: 8),
          _LiveActivityTicks(
            accent: AppColors.accent,
            trackColor: (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? 0.12 : 0.09,
            ),
          ),
        ],
      );
    }

    if (detail.diff case final diff?) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snippet != null && snippet.isNotEmpty)
            Expanded(
              child: Text(
                snippet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            )
          else
            const Spacer(),
          const SizedBox(height: 8),
          _DiffTickBar(
            added: diff.added,
            removed: diff.removed,
            fileCount: detail.fileCount,
            dark: dark,
          ),
        ],
      );
    }

    if (snippet != null && snippet.isNotEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: Text(
          snippet,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: status == ThreadStatus.unread
                ? AppColors.text
                : AppColors.textMuted,
            fontSize: 12,
            height: 1.38,
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildFooter(
    BuildContext context, {
    required List<ThreadTag> tags,
    required String? model,
    required bool dark,
  }) {
    final thread = widget.thread;
    final project = thread.project;
    final status = thread.shownStatus;
    final pillFill = (dark ? Colors.white : Colors.black).withValues(
      alpha: dark ? 0.065 : 0.05,
    );

    return Row(
      children: [
        if (status != ThreadStatus.idle)
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
              decoration: BoxDecoration(
                color: pillFill,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ProjectIconView(
                    icon: widget.workspace.iconOf(project),
                    library: widget.workspace.icons,
                    size: 12,
                    color: AppColors.textMuted,
                    fallback: widget.workspace.workspaceOf(project) != null
                        ? Codicons.folderLibrary
                        : Icons.folder_outlined,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        height: 1.0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (tags.isNotEmpty)
          ThreadTagStrip(tags: tags)
        else
          const SizedBox.shrink(),
        if (status != ThreadStatus.idle && tags.isNotEmpty) ...[
          const SizedBox(width: 5),
          ThreadTagStrip(tags: tags),
        ],
        const Spacer(),
        if (model != null && model.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 112),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
              decoration: BoxDecoration(
                color: pillFill,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                model,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 10.5,
                  height: 1.0,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Animated vertical tick-bar meter inspired by the live micro-visualizations
/// in bento dashboard cards (used on actively running session cards).
class _LiveActivityTicks extends StatefulWidget {
  const _LiveActivityTicks({required this.accent, required this.trackColor});

  final Color accent;
  final Color trackColor;

  @override
  State<_LiveActivityTicks> createState() => _LiveActivityTicksState();
}

class _LiveActivityTicksState extends State<_LiveActivityTicks>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  static const _barCount = 18;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disabled = MediaQuery.disableAnimationsOf(context);
    if (disabled) {
      if (_controller.isAnimating) _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      return _buildBars(0.35);
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => _buildBars(_controller.value),
    );
  }

  Widget _buildBars(double t) {
    final phase = t * math.pi * 2;
    return SizedBox(
      height: 16,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < _barCount; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: Builder(
                builder: (context) {
                  final wave =
                      0.5 + 0.5 * math.sin(phase - i * 0.42 + (i % 3) * 0.35);
                  final active = wave > 0.46;
                  final h = 5.0 + 11.0 * wave;
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      height: h,
                      decoration: BoxDecoration(
                        color: active
                            ? widget.accent.withValues(
                                alpha: 0.48 + 0.52 * wave,
                              )
                            : widget.trackColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Compact tactile diff proportion bar + tabular line counts.
class _DiffTickBar extends StatelessWidget {
  const _DiffTickBar({
    required this.added,
    required this.removed,
    required this.fileCount,
    required this.dark,
  });

  final int added;
  final int removed;
  final int fileCount;
  final bool dark;

  static const _segments = 14;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final addedColor = colors['chat.linesAddedForeground'];
    final removedColor = colors['chat.linesRemovedForeground'];
    final total = added + removed;
    final addedCount = total == 0
        ? 0
        : ((added / total) * _segments).round().clamp(
            added > 0 ? 1 : 0,
            removed > 0 ? _segments - 1 : _segments,
          );
    final removedCount = total == 0 ? 0 : _segments - addedCount;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '+$added',
                    style: TextStyle(color: addedColor),
                  ),
                  TextSpan(
                    text: ' −$removed',
                    style: TextStyle(color: removedColor),
                  ),
                ],
              ),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (fileCount > 0) ...[
              const Spacer(),
              Text(
                '$fileCount files',
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 10.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 5),
        SizedBox(
          height: 5,
          child: Row(
            children: [
              for (var i = 0; i < _segments; i++) ...[
                if (i > 0) const SizedBox(width: 2),
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: i < addedCount
                          ? addedColor.withValues(alpha: dark ? 0.82 : 0.78)
                          : i < addedCount + removedCount
                          ? removedColor.withValues(alpha: dark ? 0.82 : 0.78)
                          : AppColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.color, this.glow = false});

  final Color color;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: glow
            ? [BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 6)]
            : null,
      ),
    );
  }
}

/// Diagonal wave entrance for individual bento cards on open and filter switch.
class _StaggeredCardReveal extends StatelessWidget {
  const _StaggeredCardReveal({
    required this.animation,
    required this.staggerRank,
    required this.child,
  });

  final Animation<double> animation;
  final int staggerRank;
  final Widget child;

  static const _curve = Cubic(0.22, 1.0, 0.36, 1.0);

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final start = (staggerRank * 0.055).clamp(0.0, 0.38);
    final span = 1.0 - start;
    return AnimatedBuilder(
      animation: animation,
      builder: (context, inner) {
        final raw = ((animation.value - start) / span).clamp(0.0, 1.0);
        if (raw >= 0.999) return inner!;
        final t = _curve.transform(raw);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 14.0 * (1.0 - t)),
            child: Transform.scale(scale: 0.945 + 0.055 * t, child: inner),
          ),
        );
      },
      child: child,
    );
  }
}

class _SlidingStatusItem {
  const _SlidingStatusItem({
    required this.filter,
    required this.key,
    required this.label,
    required this.count,
    required this.onTap,
    this.leading,
    this.accentColor,
  });

  final SessionCardStatusFilter filter;
  final Key key;
  final String label;
  final int count;
  final VoidCallback onTap;
  final Widget? leading;
  final Color? accentColor;
}

/// Segmented status filter bar with a smoothly gliding active capsule pill.
class _SlidingStatusBar extends StatefulWidget {
  const _SlidingStatusBar({
    required this.selected,
    required this.dark,
    required this.items,
  });

  final SessionCardStatusFilter selected;
  final bool dark;
  final List<_SlidingStatusItem> items;

  @override
  State<_SlidingStatusBar> createState() => _SlidingStatusBarState();
}

class _SlidingStatusBarState extends State<_SlidingStatusBar> {
  final _trackKey = GlobalKey();
  final Map<SessionCardStatusFilter, GlobalKey> _itemKeys = {
    for (final filter in SessionCardStatusFilter.values) filter: GlobalKey(),
  };

  double? _pillLeft;
  double? _pillWidth;
  bool _hasMeasured = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureSelected());
  }

  @override
  void didUpdateWidget(_SlidingStatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureSelected());
  }

  void _measureSelected() {
    if (!mounted) return;
    final trackBox = _trackKey.currentContext?.findRenderObject();
    final itemBox = _itemKeys[widget.selected]?.currentContext
        ?.findRenderObject();
    if (trackBox is! RenderBox ||
        !trackBox.attached ||
        itemBox is! RenderBox ||
        !itemBox.attached) {
      return;
    }
    final offset = itemBox.localToGlobal(Offset.zero, ancestor: trackBox);
    final left = offset.dx;
    final width = itemBox.size.width;
    if (_pillLeft != left || _pillWidth != width || !_hasMeasured) {
      setState(() {
        _pillLeft = left;
        _pillWidth = width;
        _hasMeasured = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final activeItem = widget.items.firstWhere(
      (item) => item.filter == widget.selected,
      orElse: () => widget.items.first,
    );
    final accent = activeItem.accentColor ?? AppColors.accent;

    return Container(
      key: _trackKey,
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.text.withValues(alpha: dark ? 0.045 : 0.04),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: AppColors.text.withValues(alpha: dark ? 0.07 : 0.07),
        ),
      ),
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_pillLeft != null && _pillWidth != null)
            AnimatedPositioned(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              curve: const Cubic(0.22, 1.0, 0.36, 1.0),
              left: _pillLeft! - 2,
              top: 0,
              bottom: 0,
              width: _pillWidth!,
              child: AnimatedContainer(
                duration: disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                decoration: BoxDecoration(
                  color: dark
                      ? accent.withValues(alpha: 0.22)
                      : accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: accent.withValues(alpha: dark ? 0.55 : 0.42),
                  ),
                ),
              ),
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.items.length; i++) ...[
                if (i > 0) const SizedBox(width: 2),
                KeyedSubtree(
                  key: _itemKeys[widget.items[i].filter],
                  child: _StatusFilterChip(
                    key: widget.items[i].key,
                    label: widget.items[i].label,
                    count: widget.items[i].count,
                    selected: widget.items[i].filter == widget.selected,
                    leading: widget.items[i].leading,
                    accentColor: widget.items[i].accentColor,
                    hasSlidingPill: _hasMeasured,
                    onTap: widget.items[i].onTap,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusFilterChip extends StatefulWidget {
  const _StatusFilterChip({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.leading,
    this.accentColor,
    this.hasSlidingPill = false,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;
  final Color? accentColor;
  final bool hasSlidingPill;

  @override
  State<_StatusFilterChip> createState() => _StatusFilterChipState();
}

class _StatusFilterChipState extends State<_StatusFilterChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = widget.accentColor ?? AppColors.accent;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${widget.label} (${widget.count})',
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final showOwnPill = widget.selected && !widget.hasSlidingPill;
          final bg = showOwnPill
              ? (dark
                    ? accent.withValues(alpha: 0.22)
                    : accent.withValues(alpha: 0.14))
              : hovered && !widget.selected
              ? AppColors.text.withValues(alpha: dark ? 0.06 : 0.05)
              : Colors.transparent;
          final fg = widget.selected
              ? (dark ? AppColors.textPrimary : accent)
              : hovered
              ? AppColors.text
              : AppColors.textMuted;

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: widget.onTap,
            child: AnimatedScale(
              scale: _pressed ? 0.95 : 1.0,
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 130),
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  border: showOwnPill
                      ? Border.all(
                          color: accent.withValues(alpha: dark ? 0.55 : 0.42),
                        )
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.leading case final icon?) ...[
                      icon,
                      const SizedBox(width: 6),
                    ],
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 140),
                      style: TextStyle(
                        color: fg,
                        fontSize: 12,
                        fontWeight: widget.selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        height: 1.0,
                      ),
                      child: Text(widget.label),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${widget.count}',
                      style: TextStyle(
                        color: widget.selected
                            ? fg.withValues(alpha: 0.85)
                            : AppColors.textFaint,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.0,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TogglePill extends StatelessWidget {
  const _TogglePill({
    super.key,
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final bg = selected
              ? AppColors.accent.withValues(alpha: dark ? 0.20 : 0.13)
              : hovered
              ? AppColors.text.withValues(alpha: 0.07)
              : Colors.transparent;
          final fg = selected
              ? (dark ? AppColors.textPrimary : AppColors.accent)
              : hovered
              ? AppColors.text
              : AppColors.textMuted;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 130),
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: selected
                      ? AppColors.accent.withValues(alpha: 0.45)
                      : AppColors.text.withValues(alpha: 0.08),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      height: 1.0,
                    ),
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: 4),
                    Text(
                      '$count',
                      style: TextStyle(
                        color: selected
                            ? fg.withValues(alpha: 0.85)
                            : AppColors.textFaint,
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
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

class _ActionPill extends StatefulWidget {
  const _ActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.emphasized = false,
    this.animateContent = false,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool emphasized;
  final bool animateContent;
  final String? tooltip;

  @override
  State<_ActionPill> createState() => _ActionPillState();
}

class _ActionPillState extends State<_ActionPill> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final button = Semantics(
      button: true,
      label: widget.tooltip ?? widget.label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final bg = widget.emphasized
              ? AppColors.accent.withValues(alpha: hovered ? 0.92 : 0.82)
              : hovered
              ? AppColors.text.withValues(alpha: dark ? 0.10 : 0.08)
              : AppColors.text.withValues(alpha: dark ? 0.05 : 0.04);
          final fg = widget.emphasized
              ? (AppColors.accent.computeLuminance() > 0.5
                    ? Colors.black
                    : Colors.white)
              : hovered
              ? AppColors.text
              : AppColors.textMuted;
          final inner = Row(
            key: ValueKey('${widget.icon.codePoint}-${widget.label}'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 13.5, color: fg),
              if (widget.label.isNotEmpty) ...[
                const SizedBox(width: 5),
                Text(
                  widget.label,
                  style: TextStyle(
                    color: fg,
                    fontSize: 12,
                    fontWeight: widget.emphasized
                        ? FontWeight.w600
                        : FontWeight.w500,
                    height: 1.0,
                  ),
                ),
              ],
            ],
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: widget.onTap,
            child: AnimatedScale(
              scale: _pressed ? 0.95 : 1.0,
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                height: 28,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.label.isEmpty ? 8 : 10,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  border: widget.emphasized
                      ? null
                      : Border.all(
                          color: AppColors.text.withValues(alpha: 0.08),
                        ),
                ),
                child: widget.animateContent && !disableAnimations
                    ? AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, anim) => FadeTransition(
                          opacity: anim,
                          child: ScaleTransition(
                            scale: Tween(begin: 0.92, end: 1.0).animate(anim),
                            child: child,
                          ),
                        ),
                        child: inner,
                      )
                    : inner,
              ),
            ),
          );
        },
      ),
    );
    return widget.tooltip == null
        ? button
        : IdeHover(
            message: widget.tooltip!,
            excludeFromSemantics: true,
            child: button,
          );
  }
}

class _ProjectChip extends StatelessWidget {
  const _ProjectChip({
    super.key,
    required this.selected,
    required this.label,
    required this.leading,
    required this.onTap,
    this.activity,
    this.badge,
  });

  final bool selected;
  final String label;
  final Widget leading;
  final VoidCallback onTap;
  final ThreadIndicator? activity;
  final ThreadStatus? badge;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final bg = selected
              ? AppColors.bubbleFill
              : hovered
              ? AppColors.text.withValues(alpha: 0.06)
              : Colors.transparent;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              height: 25,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: selected
                  ? ThicknessBorderDecoration.fromSurface(
                      color: hovered
                          ? Color.alphaBlend(AppColors.bubbleHover, bg)
                          : bg,
                      borderRadius: 12.5,
                      isDark: dark,
                      emphasized: hovered,
                    )
                  : BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(12.5),
                    ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Opacity(
                    opacity: selected || hovered ? 1.0 : 0.65,
                    child: leading,
                  ),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 132),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? AppColors.text
                            : hovered
                            ? AppColors.textMuted
                            : AppColors.textFaint,
                        fontSize: 11.5,
                        fontWeight: selected
                            ? FontWeight.w500
                            : FontWeight.w400,
                        height: 1.0,
                      ),
                    ),
                  ),
                  if (activity case final act?) ...[
                    const SizedBox(width: 5),
                    StatusIndicator.from(act),
                  ],
                  if (badge case final status?) ...[
                    const SizedBox(width: 5),
                    StatusIndicator(status),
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

class _TagChip extends StatelessWidget {
  const _TagChip({
    super.key,
    required this.tag,
    required this.selected,
    required this.onTap,
  });

  final ThreadTag tag;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = threadTagColor(tag.color);
    final label = threadTagDisplayLabel(tag, context.l10n);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: selected
                  ? color.withValues(alpha: dark ? 0.22 : 0.14)
                  : hovered
                  ? AppColors.text.withValues(alpha: 0.06)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? color.withValues(alpha: 0.55)
                    : AppColors.text.withValues(alpha: 0.08),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    color: selected
                        ? AppColors.text
                        : hovered
                        ? AppColors.textMuted
                        : AppColors.textFaint,
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    height: 1.0,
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

class _CardsSearchField extends StatelessWidget {
  const _CardsSearchField({
    required this.controller,
    required this.focusNode,
    required this.placeholder,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String placeholder;

  static const _radius = 999.0;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = AppColors.bubbleFill;
    final emphasizedFill = Color.alphaBlend(AppColors.bubbleHover, fill);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        final hasText = controller.text.isNotEmpty;
        return HoverBuilder(
          cursor: SystemMouseCursors.text,
          builder: (context, hovered) {
            final lit = focused || hovered;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: focusNode.requestFocus,
              child: OpticalControlSurface(
                tier: OpticalControlTier.glass,
                hovered: lit,
                selected: false,
                height: 28,
                borderRadius: BorderRadius.circular(_radius),
                fallbackDecoration: ThicknessBorderDecoration.fromSurface(
                  color: lit ? emphasizedFill : fill,
                  borderRadius: 14,
                  isDark: isDark,
                  emphasized: lit,
                ),
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 10, right: 6),
                      child: Icon(
                        Codicons.search,
                        size: 13,
                        color: focused
                            ? AppColors.textMuted
                            : AppColors.textFaint,
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        key: sidebarCardsSearchFieldKey,
                        controller: controller,
                        focusNode: focusNode,
                        maxLines: 1,
                        style: TextStyle(
                          color: AppColors.text,
                          fontSize: 12,
                          height: 1.2,
                        ),
                        cursorColor: AppColors.text,
                        cursorHeight: 13,
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 6,
                          ),
                          hintText: placeholder,
                          hintStyle: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                    if (hasText)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: HoverBuilder(
                          cursor: SystemMouseCursors.click,
                          builder: (context, closeHovered) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              controller.clear();
                              focusNode.requestFocus();
                            },
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: Center(
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 13,
                                  color: closeHovered
                                      ? AppColors.text
                                      : AppColors.textFaint,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _HeaderDivider extends StatelessWidget {
  const _HeaderDivider({required this.dark});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 14,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      color: (dark ? Colors.white : Colors.black).withValues(alpha: 0.10),
    );
  }
}
