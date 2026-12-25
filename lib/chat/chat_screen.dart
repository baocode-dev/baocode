import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:bao_editor/textmate/textmate_syntax.dart' show TextMateSyntax;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../base/mouse_navigation.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_notifications.dart';
import '../platform/native_path.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/claude_code/claude_code_translator.dart'
    show ClaudeTranslator;
import '../kernel/kernel_types.dart';
import '../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import '../keybindings/chat_keybindings.dart';
import '../l10n/l10n.dart';
import '../models/model_welcome.dart';
import '../orchestrator/orchestrator_events.dart';
import '../orchestrator/orchestrator_mode.dart'
    show OrchestratorAgentOption, OrchestratorModelOption;
import '../orchestrator/orchestrator_runtime.dart' show OrchestratorPhase;
import '../orchestrator/ui/orchestrator_design_overlay.dart';
import '../orchestrator/ui/orchestrator_header_controls.dart';
import '../orchestrator/ui/orchestrator_member_drawer.dart';
import '../orchestrator/ui/orchestrator_top_dock.dart';
import '../orchestrator/ui/orchestrator_transitions.dart';
import '../bash_exe/bao_bash.dart';
import '../bash_exe/bao_bash_view.dart' show BaoBashHint;
import '../remote/remote_location.dart';
import '../remote/remote_plugin_setup_card.dart' show RemotePluginSetupCard;
import '../remote/remote_status.dart' show ClaudeInstallBanner, SshHostBanner;
import '../stash/stash_actions.dart';
import '../stash/stash_store.dart';
import '../swarm/swarm_model.dart' show SwarmMemberRole;
import '../theme/app_theme.dart';
import '../theme/thickness_border.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../workspace/editor_launcher.dart';
import '../workspace/agent_title.dart' show askedTitles;
import '../workspace/islands.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/window_controls.dart';
import 'agent_view.dart';
import 'chat_column.dart';
import 'chat_feed.dart';
import 'chat_history_view.dart';
import 'chat_keys.dart';
import 'chat_models.dart';
import 'chat_session.dart';
import 'session_links.dart';
import 'open_editor.dart';
import 'resume_after_reset.dart';
import 'chat_width.dart';
import 'composer/command_details.dart';
import 'composer/composer.dart';
import 'composer/composer_draft.dart';
import 'composer/composer_embeds.dart';
import 'composer/composer_mock_data.dart';
import 'composer/file_mentions.dart';
import 'panels/activity_strip.dart';
import 'panels/health_banner.dart';
import 'panels/interaction_panel.dart';
import 'panels/limit_reset_panel.dart';
import 'panels/context_usage_panel.dart';
import 'panels/mcp_servers_panel.dart';
import 'panels/goal_panel.dart';
import 'panels/queue_panel.dart';
import 'panels/todo_panel.dart';
import 'panels/reply_suggestion_bar.dart';
import 'panels/reset_credits_hint.dart';
import 'panels/swarm_stall_banner.dart';
import 'side_panel/file_link.dart';
import 'side_panel/file_open.dart';
import 'stop_confirmation.dart';
import 'todo_board.dart';
import 'widgets/agent_step.dart';
import 'widgets/chat_minimap.dart';
import 'widgets/code_citation.dart';
import 'widgets/hover_scroll_text.dart';
import 'widgets/context_meter.dart';
import 'widgets/inline_rename_field.dart';
import 'widgets/pixel_loader.dart';
import 'widgets/plan_start.dart';

/// Layout, top to bottom:
/// - history + live turn: a virtual list that yields height;
/// - feedback / modal / indicator panels: take the height they need;
/// - the composer.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    this.title = 'Optimize virtual list scrolling',
    this.session,
    this.leading,
    this.titleBarCenter,
    this.trailing,
    this.cardLeading,
    this.cardTrailing,
    this.rowOverCard = true,
    this.footOnCard = false,
    this.cardButtonsAtStart = false,
    this.titleBarInset,
    this.titleBarEnd = 8,
    this.onRename,
    this.onSummarizeTitle,
    this.subtitle,
    this.titleTabs,
    this.titleDragBuilder,
    this.onTitleDragStart,
    this.autofocus = false,
    this.embedded = false,
    this.windowTitleBar = true,
    this.titleBar = true,
    this.focused = true,
    this.island,
    this.islandBorder,
    this.onOpenChange,
    this.onOpenCode,
    this.fileLinks,
    this.followPlan,
    this.onOpenTerminalTask,
    this.colorizeCode,
    this.colorizeCodeBlock,
    this.codeSyntax,
    this.start,
    this.startHint,
    this.below,
    this.sessions,
    this.fileMentions,
    this.commandFile,
    this.openEditor,
    this.onSideQuestion,
    this.onFork,
    this.onForkBefore,
    this.asideAt,
    this.back,
  });

  final String title;
  final ChatSession? session;

  /// Before the title, e.g. a button to show the sidebar.
  final Widget? leading;

  /// Centred in the window title bar when the conversation's own title lives
  /// inside its card (e.g. the Go Back/Forward + Search command center).
  final Widget? titleBarCenter;

  /// At the right of the title bar, e.g. a button to open the project.
  final Widget? trailing;

  /// The pane's own buttons before its title (its close button): on its
  /// card ([island]), at the start of the row along its top; else first of
  /// those at the title bar's right.
  final Widget? cardLeading;

  /// The conversation's own buttons (its terminal's, its side panel's): on
  /// its card ([island]), at the right of the row along its top, after the
  /// title; else before [trailing].
  final Widget? cardTrailing;

  /// Whether its card ([island]) has a row over it, on the window's color,
  /// where macOS has its title bar (with [leading] and [trailing]): not a
  /// pane among others, the window having one row over them all.
  final bool rowOverCard;

  /// Whether the row under its card ([below], how full the context is) is
  /// on the card instead, under the composer: a pane among others, which
  /// leave no row under theirs.
  final bool footOnCard;

  /// [cardTrailing] at the start of the row along the card's top, before
  /// [cardLeading]: the side panel at the conversation's left, its rail
  /// under them.
  final bool cardButtonsAtStart;

  /// The row along the top of its card, with its title: as high as the
  /// window's title bar over it (macOS's), and the side panel's tabs
  /// beside it.
  static const cardHeaderHeight = AppMetrics.titleBarHeight;

  /// From the card's right to the row's last button, less its padding (2):
  /// its right edge on the side panel's rail's under it, as far in as that
  /// (AgentSidePanelArea.railRight, [Islands.inset]).
  static const cardHeaderEnd = Islands.inset - 2;

  /// Left of the title bar's [leading]: by default clear of the native
  /// traffic lights, as when this is the whole window. The title and
  /// [trailing] keep to the conversation's column, clear of both.
  final double? titleBarInset;

  /// From the title bar's right to [trailing]: less where a gap is already
  /// between it and the window's edge, for the window's buttons to be
  /// where the IDE's title bar has its own.
  final double titleBarEnd;

  /// Given, a double click on the title edits it.
  final ValueChanged<String>? onRename;

  /// A new title summing the conversation up, offered under the title as
  /// it is renamed; null when none could be had.
  final Future<String?> Function()? onSummarizeTitle;

  /// After the title, fainter: e.g. a pane's project, and the host it is
  /// on.
  final Widget? subtitle;

  /// In the title bar in place of the title (and [subtitle]), but while
  /// it is renamed: e.g. a pane's tabs.
  final Widget? titleTabs;

  /// Wraps the title as a drag source, when not renaming. Its double click
  /// still renames; the title bar's controls are never part of the source.
  final Widget Function(Widget title)? titleDragBuilder;

  /// A drag from the title bar's empty area, alongside the title's source.
  final ValueChanged<PointerMoveEvent>? onTitleDragStart;

  /// Focuses the composer once shown, e.g. for a new agent.
  final bool autofocus;

  /// When true, omit the window title row so this screen can live in a pane.
  final bool embedded;

  /// Whether its title bar is in the window's own (at the top, under the
  /// macOS traffic lights' row): a double click on it does what one on the
  /// system's does. Not so for a pane below another.
  final bool windowTitleBar;

  /// Whether it shows its title row: not where the window's header shows
  /// the title (Windows' narrow window); renaming shows it all the same.
  final bool titleBar;

  /// Whether it is the conversation focused, of several side by side: the
  /// others' titles are dimmer.
  final bool focused;

  /// Given, the conversation and its input are on a card of this color
  /// (see [Island]), its title bar and [below] on the window's, outside it.
  final Color? island;

  /// The outline of the card ([island]): [Islands.border] by default.
  final Color? islandBorder;

  /// Opens a changed file's changes: against [original], its text before
  /// the agent changed it, or the file alone where that is not known.
  final void Function(FileChange change, Future<String> Function()? original)?
  onOpenChange;

  /// Opens a file the agent cited (see [CodeCitationCard]) with lines
  /// [start] to [end] (from 1) selected.
  final void Function(String path, int start, int end)? onOpenCode;

  /// Where the files the conversation names open: the files read and
  /// edited, those its links go to and its inline code names, the code it
  /// cites and the files it changed (in place of [onOpenCode] and
  /// [onOpenChange]). None: only those two open.
  final FileLinkTarget? fileLinks;

  /// Whether the agent writing its plan should open it beside the chat
  /// automatically: checked as it is written (e.g. false for a window behind
  /// another). Null means always, while on screen.
  final bool Function()? followPlan;

  final ValueChanged<KernelTask>? onOpenTerminalTask;

  /// Colors the code the agent cites.
  final CodeColorizer? colorizeCode;

  /// Colors code blocks by the language their fences name.
  final CodeBlockColorizer? colorizeCodeBlock;

  /// See [CodeCitationScope.syntax].
  final TextMateSyntax Function()? codeSyntax;

  /// Over the composer while nothing was sent, e.g. where the agent is to
  /// work: given, the composer waits in the middle of the screen until then.
  final Widget? start;

  /// In place of the hint over the composer while nothing was sent (with
  /// [start]): the setup checklist, say, which builds [hint] when it has
  /// nothing to show.
  final Widget Function(BuildContext context, Widget hint)? startHint;

  /// Under the composer, e.g. the branch it works on.
  final Widget? below;

  /// The other conversations its messages may refer to, which `@` in the
  /// composer offers (see [ComposerVocabulary.sessions]).
  final List<Suggestion> Function()? sessions;

  /// Where `@` looks files up, besides the kernel (see [FileMentions]).
  final FileMentions? fileMentions;

  /// The file of a `/command` (no `/`): a skill's SKILL.md, a command's
  /// markdown; null for one built in. Its menu and its tags open it, as
  /// [fileLinks] opens a file (see [CommandDetails]).
  final Future<String?> Function(String command)? commandFile;

  /// The file open in the editor beside it, where there is one: the agent
  /// is told of it with the messages sent (see [ChatSession.send]).
  final OpenEditor? Function()? openEditor;

  /// Given, `/btw …` sent here is not the agent's: what follows it, with
  /// the message's images and mentions, is asked in a conversation of its
  /// own beside this one, from all of this one so far.
  final ValueChanged<ComposerMessage>? onSideQuestion;

  /// Given, `/fork` sent here is not the agent's: the conversation is
  /// copied into a new one, as the sidebar's Fork, and what follows the
  /// command (empty for none) is sent there.
  final ValueChanged<ComposerMessage>? onFork;

  /// Given, a finished turn's footer forks the conversation from there:
  /// told the user's message after it (by its id) to copy up to, null for
  /// all of it (see [ChatSession.forkCutAfter]).
  final ValueChanged<String?>? onForkBefore;

  /// What shows under the conversation's item of the id given: the
  /// conversations asked beside it from there (see [onSideQuestion]).
  final Widget? Function(String itemId)? asideAt;

  /// Over the conversation, as over a subagent's: the way back to the one
  /// it was asked beside, [label] that one's title. None for most.
  final ({String label, VoidCallback onBack})? back;

  @override
  State<ChatScreen> createState() => _ChatScreenState();

  /// Shows or hides the context usage panel of the chat [key] is on, as the
  /// window's View menu asks (see window_header/), wherever the focus is.
  static void toggleContextPanel(GlobalKey key) =>
      (key.currentState as _ChatScreenState?)?._toggleContextPanel();

  /// Focuses the input of the chat [key] is on (e.g. an agent just opened
  /// by its keybinding).
  static void focusInput(GlobalKey key) =>
      (key.currentState as _ChatScreenState?)?._focusInput();

  /// Finds [query] in the conversation of the chat [key] is on (a search's
  /// hit there), its first match brought into view.
  /// Whether there was a chat at [key] to find [query] in.
  static bool find(GlobalKey key, String query) {
    final state = key.currentState as _ChatScreenState?;
    state?._findIn(query: query);
    return state != null;
  }
}

class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin, ChatKeyTarget {
  /// As wide as the setting lets the column grow (see [ChatWidth]); in the
  /// IDE ([ChatScreen.embedded]) across its pane, not in its middle.
  double get _maxContentWidth =>
      widget.embedded ? double.infinity : ChatWidth.current.value;

  /// Whether the conversation has a minimap: in the agents' window, not a
  /// pane of the IDE's, unless turned off (see [ChatMinimap.enabled]).
  bool get _minimap => !widget.embedded && ChatMinimap.enabled.value;

  void _widthChanged() => setState(() {});

  late ChatSession _session = widget.session ?? ChatSession();
  late bool _ownsSession = widget.session == null;
  late List<OrchestratorAgentOption> _cachedOrchestratorAgents =
      _session.orchestratorOrNull?.availableAgents ?? const [];
  late OrchestratorChatActions _orchestratorActions = _buildOrchestratorActions(
    _cachedOrchestratorAgents,
  );
  final GlobalKey<ChatComposerState> _composerKey = GlobalKey();

  /// The suggested replies put in the composer, as put in, each on a line:
  /// their bar stays while it holds just them, for more to be put in beside
  /// them, or a second click to send one.
  List<String> _pickedReplies = const [];
  final GlobalKey _historyKey = GlobalKey();
  bool _contextPanelOpen = false;
  bool _mcpPanelOpen = false;
  bool _renaming = false;
  String? _focusedOrchestratorMemberId;
  String? _inspectingOrchestratorArchiveId;
  final TransformationController _orchestratorCamera =
      TransformationController();
  final TransformationController _orchestratorDesignCamera =
      TransformationController();
  double _orchestratorDockHeight = 220;
  bool _wasOrchestratorLive = false;
  bool _wasDesigningOrchestrator = false;
  String? _lastActiveOrchestratorModeId;
  ChatRail? _hostRail;
  double _animatedOrchestratorDockInset = 0.0;
  double _lastReportedRailTopInset = -1;
  bool _lastReportedRailSuppressed = false;

  bool get _hasOrchestratorHeaderControls =>
      _session.isDesigningOrchestrator || _showOrchestratorTopDock;

  bool get _showOrchestratorBackdrop =>
      _session.isDesigningOrchestrator || _showOrchestratorTopDock;

  TransformationController get _activeOrchestratorCamera =>
      _session.isDesigningOrchestrator
      ? _orchestratorDesignCamera
      : _orchestratorCamera;

  bool get _usesNativeOrchestratorHeader => _titled;

  void _syncHostRail({double? topInset, bool? suppressed}) {
    final rail = _hostRail;
    if (rail == null || !_shown) return;
    if (topInset != null) {
      _animatedOrchestratorDockInset = topInset;
    }
    final nextSuppressed =
        (suppressed ?? false) || _session.isDesigningOrchestrator;
    final nextTop = nextSuppressed
        ? 0.0
        : (topInset ?? _animatedOrchestratorDockInset);
    if ((nextTop - _lastReportedRailTopInset).abs() < 0.25 &&
        nextSuppressed == _lastReportedRailSuppressed) {
      return;
    }
    _lastReportedRailTopInset = nextTop;
    _lastReportedRailSuppressed = nextSuppressed;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.transientCallbacks) {
      rail.setLayout(
        topInset: _lastReportedRailTopInset,
        suppressed: _lastReportedRailSuppressed,
      );
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_shown) return;
      _hostRail?.setLayout(
        topInset: _lastReportedRailTopInset,
        suppressed: _lastReportedRailSuppressed,
      );
    });
  }

  void _saveOrchestratorDesignDraft() {
    unawaited(() async {
      final saved = await _session.saveOrchestratorDraft();
      if (saved != null && mounted) {
        _session.startWithSavedOrchestratorMode();
        setState(() {
          _focusedOrchestratorMemberId = null;
          _inspectingOrchestratorArchiveId = null;
        });
        _composerKey.currentState?.focus();
      }
    }());
  }

  void _cancelOrchestratorDesign() {
    _session.cancelOrchestratorDesign();
    _composerKey.currentState?.focus();
  }

  Future<void> _exitOrchestratorMode() async {
    if (_session.hasRunningOrchestratorMembers) {
      final stopped = await stopTurn(context, _session);
      if (!stopped || !mounted) return;
    }
    _session.selectOrchestratorMode(null);
    setState(() {
      _focusedOrchestratorMemberId = null;
      _inspectingOrchestratorArchiveId = null;
    });
    _composerKey.currentState?.focus();
  }

  Future<void> _deleteOrchestratorMode(String modeId) async {
    final mode = _session.orchestratorStore.byId(modeId);
    if (mode == null) return;
    await confirmDeleteOrchestratorMode(context, _session, mode);
  }

  void _renameOrchestratorMode(String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final rt = _session.orchestratorOrNull;
    if (rt == null) return;
    if (rt.isDesigning) {
      rt.renameDesignMode(trimmed);
      return;
    }
    final active = rt.activeMode;
    if (active != null && active.name != trimmed) {
      unawaited(
        _session.updateActiveOrchestratorMode(active.copyWith(name: trimmed)),
      );
    }
  }

  bool get _isOrchestratorLive {
    final rt = _session.orchestratorOrNull;
    if (rt == null || rt.isDesigning || rt.activeMode == null) return false;
    if (rt.phase == OrchestratorPhase.completed) return false;
    return _session.isStreaming ||
        rt.phase == OrchestratorPhase.running ||
        rt.phase == OrchestratorPhase.awaitingDecision ||
        rt.members.any((m) => m.status == OrchestratorMemberStatus.working);
  }

  bool get _isOrchestratorStandby {
    final rt = _session.orchestratorOrNull;
    if (rt == null || rt.isDesigning || rt.activeMode == null) return false;
    return !_isOrchestratorLive && rt.phase != OrchestratorPhase.completed;
  }

  OrchestratorRunArchive? get _inspectingOrchestratorArchive {
    final id = _inspectingOrchestratorArchiveId;
    if (id == null) return null;
    return _session.orchestratorOrNull?.archivedRunById(id);
  }

  bool get _showOrchestratorTopDock =>
      _agentShown == null &&
      !_session.isDesigningOrchestrator &&
      (_inspectingOrchestratorArchive != null ||
          _isOrchestratorLive ||
          _isOrchestratorStandby);

  OrchestratorMemberState? get _focusedOrchestratorMember {
    final id = _focusedOrchestratorMemberId;
    if (id == null || !_showOrchestratorTopDock) return null;
    if (_inspectingOrchestratorArchive case final archive?) {
      return archive.memberByIdOrName(id);
    }
    return _session.orchestratorOrNull?.memberByIdOrName(id);
  }

  /// Nothing was sent yet: the composer is in the middle, under [start].
  bool get _starting =>
      widget.start != null &&
      _session.itemCount == 0 &&
      !_showOrchestratorTopDock &&
      !_session.isDesigningOrchestrator;
  late bool _wasStarting = _starting;

  /// Lays the screen out anew as the first message moves the composer down
  /// (the rest of the session's changes are the builders' below).
  void _checkStarting() {
    var dirty = false;
    final designing = _session.isDesigningOrchestrator;
    if (designing != _wasDesigningOrchestrator) {
      _wasDesigningOrchestrator = designing;
      dirty = true;
    }
    final activeModeId = _session.activeOrchestratorMode?.id;
    final isLive = _isOrchestratorLive;

    if (activeModeId != _lastActiveOrchestratorModeId) {
      _lastActiveOrchestratorModeId = activeModeId;
      if (activeModeId == null) {
        _focusedOrchestratorMemberId = null;
      } else if (!isLive) {
        _inspectingOrchestratorArchiveId = null;
        _focusedOrchestratorMemberId = null;
      }
      dirty = true;
    }

    if (isLive && !_wasOrchestratorLive) {
      _inspectingOrchestratorArchiveId = null;
      dirty = true;
    } else if (!isLive && _wasOrchestratorLive) {
      if (_inspectingOrchestratorArchiveId == null &&
          _focusedOrchestratorMemberId != null) {
        _focusedOrchestratorMemberId = null;
        dirty = true;
      }
    }
    _wasOrchestratorLive = isLive;

    if (_focusedOrchestratorMemberId != null) {
      final replay = _inspectingOrchestratorArchive;
      final stillExists = replay != null
          ? replay.memberByIdOrName(_focusedOrchestratorMemberId!) != null
          : (_showOrchestratorTopDock &&
                _session.orchestratorOrNull?.memberByIdOrName(
                      _focusedOrchestratorMemberId!,
                    ) !=
                    null);
      if (!stillExists) {
        _focusedOrchestratorMemberId = null;
        dirty = true;
      }
    }
    if (_starting != _wasStarting) {
      _wasStarting = _starting;
      dirty = true;
    }
    if (dirty && mounted) setState(() {});
  }

  void _inspectOrchestratorRunArchive(String deliveryId) {
    final archive = _session.orchestratorOrNull?.archivedRunById(deliveryId);
    if (archive == null) return;
    setState(() {
      _inspectingOrchestratorArchiveId = archive.id;
      _focusedOrchestratorMemberId = null;
    });
  }

  void _closeOrchestratorReplay() {
    if (_inspectingOrchestratorArchiveId == null) return;
    setState(() {
      _inspectingOrchestratorArchiveId = null;
      _focusedOrchestratorMemberId = null;
    });
  }

  void _focusOrchestratorNode(String? memberIdOrName) {
    if (memberIdOrName == null ||
        memberIdOrName.isEmpty ||
        memberIdOrName == 'leader') {
      if (_focusedOrchestratorMemberId != null) {
        setState(() => _focusedOrchestratorMemberId = null);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerKey.currentState?.focus();
      });
      return;
    }
    final member =
        _inspectingOrchestratorArchive?.memberByIdOrName(memberIdOrName) ??
        _session.orchestratorOrNull?.memberByIdOrName(memberIdOrName);
    if (member == null) {
      if (_focusedOrchestratorMemberId != null) {
        setState(() => _focusedOrchestratorMemberId = null);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerKey.currentState?.focus();
      });
      return;
    }
    if (_inspectingOrchestratorArchive == null) {
      _session.orchestratorOrNull?.ensureMemberSession(member.id);
    }
    setState(() => _focusedOrchestratorMemberId = member.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerKey.currentState?.focus();
    });
  }

  /// Refreshes [_orchestratorActions] whenever the session's discovered
  /// agent/model catalog changes (leaving streaming frames zero-rebuild).
  void _syncOrchestratorActions() {
    final agents = _session.orchestratorOrNull?.availableAgents ?? const [];
    if (listEquals(agents, _cachedOrchestratorAgents)) return;
    setState(() {
      _cachedOrchestratorAgents = List.unmodifiable(agents);
      _orchestratorActions = _buildOrchestratorActions(
        _cachedOrchestratorAgents,
      );
    });
  }

  /// Around the chat: has the focus while anything in it does, and sees
  /// the keys it lets through (see [ChatKeys.dispatch]).
  final FocusNode _keyScope = FocusNode(
    debugLabel: 'Chat',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The subagents opened, one in the other, innermost last: each shows
  /// over the conversation under it. One going back stays until it is out.
  final List<_AgentLayer> _layers = [];

  /// The subagent shown, if any (not one on its way out).
  _AgentLayer? get _agentShown =>
      _layers.lastOrNull?.leaving == false ? _layers.last : null;

  static const _layerDuration = ConversationLayer.duration;

  /// The subagents left open when this conversation last showed, as they
  /// were: no way in to play again.
  void _restoreAgents() {
    final path = _session.openAgents;
    for (var depth = 1; depth <= path.length; depth++) {
      final feed = SubagentFeed(_session, path.sublist(0, depth));
      // Gone since (its turn rewound): open no further in.
      if (feed.agent == null) {
        feed.dispose();
        _session.openAgents = path.sublist(0, depth - 1);
        return;
      }
      _layers.add(
        _AgentLayer(
          feed,
          AnimationController(vsync: this, duration: _layerDuration, value: 1),
        ),
      );
    }
    // Where Esc goes back from, as when it was opened.
    if (_layers.lastOrNull case final top?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) top.backFocus.requestFocus();
      });
    }
  }

  void _setGoal(String condition) => _session.setGoal(condition);

  /// Opens [agent], a card in the conversation shown; or at [path] (see
  /// [SubagentFeed.path]), wherever it is.
  void _openAgent(AgentItem agent, {List<String>? path}) {
    final id = agent.id;
    if (id == null) return;
    path ??= [...?_agentShown?.feed.path, id];
    // Elsewhere than the way back came from: forward goes nowhere.
    if (!_startsWith(_leftAgents ?? const [], path)) _leftAgents = null;
    _enter(SubagentFeed(_session, path));
  }

  void _enter(SubagentFeed feed) {
    final layer = _AgentLayer(
      feed,
      AnimationController(vsync: this, duration: _layerDuration),
    );
    setState(() => _layers.add(layer));
    _session.openAgents = layer.feed.path;
    layer.controller.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) layer.backFocus.requestFocus();
    });
  }

  /// Goes back to [depth] subagents in (0: the conversation itself); one
  /// level up without it. The innermost slides out; those between go at once.
  void _back([int? depth]) {
    final shown = _layers.where((layer) => !layer.leaving).length;
    final keep = depth ?? shown - 1;
    if (keep < 0 || keep >= shown) return;
    final top = _layers.last;
    final between = _layers.sublist(keep, _layers.length - 1);
    if (!_startsWith(_leftAgents ?? const [], top.feed.path)) {
      _leftAgents = top.feed.path;
    }
    setState(() {
      _layers.removeRange(keep, _layers.length - 1);
      top.leaving = true;
    });
    _session.openAgents = keep == 0 ? const [] : _layers[keep - 1].feed.path;
    for (final layer in between) {
      layer.dispose();
    }
    top.controller.reverse().whenComplete(() {
      if (!mounted) return;
      setState(() => _layers.remove(top));
      top.dispose();
    });
    if (keep == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerKey.currentState?.focus();
      });
    } else {
      _layers[keep - 1].backFocus.requestFocus();
    }
  }

  /// The subagent gone back from, the innermost of those since: where the
  /// mouse's forward button goes in again, a level at a time.
  List<String>? _leftAgents;

  static bool _startsWith(List<String> path, List<String> start) {
    if (path.length < start.length) return false;
    for (var i = 0; i < start.length; i++) {
      if (path[i] != start[i]) return false;
    }
    return true;
  }

  /// The mouse's back button: out of design overlay, back to coordinator
  /// focus, out of history replay, out of a subagent shown, or out of the
  /// conversation asked beside another ([ChatScreen.back]).
  bool _mouseBack() {
    if (_session.isDesigningOrchestrator) {
      _session.cancelOrchestratorDesign();
      return true;
    }
    if (_focusedOrchestratorMemberId != null) {
      _focusOrchestratorNode(null);
      return true;
    }
    if (_inspectingOrchestratorArchiveId != null) {
      _closeOrchestratorReplay();
      return true;
    }
    if (_agentShown != null) {
      _back();
      return true;
    }
    if (widget.back case final back?) {
      back.onBack();
      return true;
    }
    return false;
  }

  /// The mouse's forward button: into the subagent gone back from.
  bool _mouseForward() {
    final left = _leftAgents;
    final shown = _agentShown?.feed.path ?? const <String>[];
    if (left == null || left.length <= shown.length) return false;
    if (!_startsWith(left, shown)) return false;
    final feed = SubagentFeed(_session, left.sublist(0, shown.length + 1));
    // Gone since (its turn rewound).
    if (feed.agent == null) {
      feed.dispose();
      _leftAgents = null;
      return false;
    }
    _enter(feed);
    return true;
  }

  @override
  void initState() {
    super.initState();
    _session.attach();
    _wasOrchestratorLive = _isOrchestratorLive;
    _wasDesigningOrchestrator = _session.isDesigningOrchestrator;
    _lastActiveOrchestratorModeId = _session.activeOrchestratorMode?.id;
    _session.addListener(_checkStarting);
    _session.addListener(_syncOrchestratorActions);
    _planShown = _session.plan?.seq;
    _session.addListener(_followPlan);
    _restoreAgents();
    ChatWidth.current.addListener(_widthChanged);
    ChatMinimap.enabled.addListener(_widthChanged);
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerKey.currentState?.focus();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasShown = _shown;
    _shown = TickerMode.valuesOf(context).enabled;
    final nextRail = ChatColumnInset.railOf(context);
    if (!identical(nextRail, _hostRail)) {
      final prev = _hostRail;
      _hostRail = nextRail;
      if (prev != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          prev.setLayout(topInset: 0, suppressed: false);
        });
      }
      _lastReportedRailTopInset = -1;
      _lastReportedRailSuppressed = false;
    } else if (_shown && !wasShown) {
      _lastReportedRailTopInset = -1;
    }
    _syncHostRail();
  }

  @override
  void didUpdateWidget(ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      final previous = _session;
      final ownedPrevious = _ownsSession;
      if (!previous.isDisposed) {
        previous.removeListener(_checkStarting);
        previous.removeListener(_syncOrchestratorActions);
        previous.removeListener(_followPlan);
        previous.detach();
        if (ownedPrevious) previous.dispose();
      }
      for (final layer in _layers) {
        layer.dispose();
      }
      _layers.clear();
      _leftAgents = null;
      _session = widget.session ?? ChatSession();
      _ownsSession = widget.session == null;
      _session.attach();
      _cachedOrchestratorAgents =
          _session.orchestratorOrNull?.availableAgents ?? const [];
      _orchestratorActions = _buildOrchestratorActions(
        _cachedOrchestratorAgents,
      );
      _focusedOrchestratorMemberId = null;
      _inspectingOrchestratorArchiveId = null;
      _animatedOrchestratorDockInset = 0.0;
      _wasOrchestratorLive = _isOrchestratorLive;
      _wasDesigningOrchestrator = _session.isDesigningOrchestrator;
      _lastActiveOrchestratorModeId = _session.activeOrchestratorMode?.id;
      _planShown = _session.plan?.seq;
      _session.addListener(_checkStarting);
      _session.addListener(_syncOrchestratorActions);
      _session.addListener(_followPlan);
      _restoreAgents();
    }
    _wasStarting = _starting;
  }

  @override
  void dispose() {
    final rail = _hostRail;
    _hostRail = null;
    if (rail != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        rail.setLayout(topInset: 0, suppressed: false);
      });
    }
    _backMinimapRoom.dispose();
    _orchestratorCamera.dispose();
    _orchestratorDesignCamera.dispose();
    if (!_session.isDisposed) {
      _session.removeListener(_checkStarting);
      _session.removeListener(_syncOrchestratorActions);
      _session.removeListener(_followPlan);
    }
    ChatWidth.current.removeListener(_widthChanged);
    ChatMinimap.enabled.removeListener(_widthChanged);
    _existence?.dispose();
    _folderExistence?.dispose();
    _keyScope.dispose();
    for (final layer in _layers) {
      layer.dispose();
    }
    if (!_session.isDisposed) {
      _session.detach();
      if (_ownsSession) _session.dispose();
    }
    super.dispose();
  }

  void _toggleContextPanel() {
    setState(() {
      _contextPanelOpen = !_contextPanelOpen;
      if (_contextPanelOpen) _mcpPanelOpen = false;
    });
    if (_contextPanelOpen) unawaited(_session.refreshUsage());
  }

  void _toggleMcpPanel() {
    if (_mcpPanelOpen) {
      setState(() => _mcpPanelOpen = false);
    } else {
      _openMcpPanel();
    }
  }

  void _openMcpPanel() {
    setState(() {
      _mcpPanelOpen = true;
      _contextPanelOpen = false;
    });
    _session.refreshMcpServers();
  }

  /// Signs in to [server] in the browser, then reports where it stands.
  Future<void> _signInMcpServer(McpServer server) async {
    try {
      final url = await _session.authenticateMcpServer(server);
      if (url != null) await openExternal(url.toString());
    } on Object {
      // The panel's status says why; ask for it below.
    } finally {
      _session.refreshMcpServers();
    }
  }

  /// Compacts the conversation: the CLI's `/compact`, sent as a message.
  void _compact() => _session.send(const ComposerMessage(text: '/compact'));

  void _answer(InteractionAnswer answer) {
    _session.answer(answer);
    _composerKey.currentState?.focus();
  }

  /// The sequence of the plan writing last shown.
  int? _planShown;

  /// Whether this chat is on screen (not kept offstage in an inactive IDE
  /// chat tab, a hidden IDE chat panel, or under an aside).
  bool _shown = true;

  /// Shows the plan beside the chat as the agent writes it: the file read
  /// anew each time, only while this chat is on screen and allowed to follow
  /// (not from a background window).
  void _followPlan() {
    if (_session.plan case final plan? when plan.seq != _planShown) {
      _planShown = plan.seq;
      if (!_shown || !(widget.followPlan?.call() ?? true)) return;
      _openFile(FileOpenRequest(plan.path, plan: true));
    }
  }

  // --- Keys ------------------------------------------------------------------

  /// The input, back from the subagents shown (they have none).
  void _focusInput() {
    if (_agentShown != null) {
      _back(0);
    } else {
      _composerKey.currentState?.focus();
    }
  }

  /// The conversation shown, for its keys to scroll it.
  void _focusList() =>
      ChatHistoryView.focus(_agentShown?.historyKey ?? _historyKey);

  /// The find bar over the conversation shown.
  void _findIn({String? query}) => ChatHistoryView.find(
    _agentShown?.historyKey ?? _historyKey,
    query: query,
  );

  bool get _renames => widget.onRename != null && !widget.embedded;

  @override
  Object? chatContextKey(String key) => switch (key) {
    ChatContextKeys.inChat => _keyScope.hasFocus,
    ChatContextKeys.requestInProgress =>
      _session.isStreaming || _session.hasRunningOrchestratorMembers,
    ChatContextKeys.hasToolConfirmation =>
      _session.pendingInteraction is ApprovalRequest,
    ChatContextKeys.subagentVisible =>
      _session.isDesigningOrchestrator ||
          _agentShown != null ||
          _focusedOrchestratorMemberId != null ||
          _inspectingOrchestratorArchiveId != null,
    ChatContextKeys.asideVisible => widget.back != null && _agentShown == null,
    _ => null,
  };

  @override
  Map<String, VoidCallback> get chatCommands => {
    ChatCommandIds.focusInput: _focusInput,
    ChatCommandIds.focusList: _focusList,
    ChatCommandIds.find: _findIn,
    if (_session.isStreaming || _session.hasRunningOrchestratorMembers)
      ChatCommandIds.cancel: () => unawaited(stopTurn(context, _session)),
    if (_session.pendingInteraction is ApprovalRequest) ...{
      ChatCommandIds.acceptTool: () =>
          _answer(const ApprovalAnswer(ApprovalDecision.allowOnce)),
      ChatCommandIds.skipTool: () =>
          _answer(const ApprovalAnswer(ApprovalDecision.deny)),
    },
    ChatCommandIds.toggleContextPanel: _toggleContextPanel,
    if (_renames)
      ChatCommandIds.renameAgent: () => setState(() => _renaming = true),
    if (_session.isDesigningOrchestrator)
      ChatCommandIds.closeSubagent: _session.cancelOrchestratorDesign
    else if (_focusedOrchestratorMemberId != null)
      ChatCommandIds.closeSubagent: () => _focusOrchestratorNode(null)
    else if (_inspectingOrchestratorArchiveId != null)
      ChatCommandIds.closeSubagent: _closeOrchestratorReplay
    else if (_agentShown != null)
      ChatCommandIds.closeSubagent: _back
    else if (widget.back case final back?)
      ChatCommandIds.closeSubagent: back.onBack,
  };

  /// The session's title, renamed in place by a double click; its
  /// [ChatScreen.subtitle] after it, or [ChatScreen.titleTabs] instead.
  Widget _buildTitle() {
    final style = TextStyle(
      color: widget.focused ? AppColors.textMuted : AppColors.textFaint,
      fontSize: 12.5,
      fontWeight: FontWeight.w500,
    );
    final onRename = widget.onRename;
    Widget title;
    if (_renaming && onRename != null) {
      title = SizedBox(
        width: 320,
        child: InlineRenameField(
          initial: widget.title,
          style: style.copyWith(color: AppColors.textPrimary),
          // What was asked, to title it after instead.
          suggestions: askedTitles(_session),
          onSummarize: widget.onSummarizeTitle,
          onDone: (text) {
            if (text != null) onRename(text);
            setState(() => _renaming = false);
          },
        ),
      );
    } else {
      title = GestureDetector(
        onDoubleTap: onRename == null
            ? null
            : () => setState(() => _renaming = true),
        // Too long for the bar: scrolled to the rest while hovered.
        child: HoverScrollText(widget.title, style: style),
      );
      // A pane's title drags the pane; the chat's alone, the window, as the
      // system's title does: a long one leaves little of the bar empty.
      title =
          widget.titleDragBuilder?.call(title) ??
          (widget.windowTitleBar ? TitleBarDragHandle(child: title) : title);
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: switch (widget.subtitle) {
        _ when !_renaming && widget.titleTabs != null => widget.titleTabs!,
        final subtitle? when !_renaming => LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Flexible(child: title),
              const SizedBox(width: 8),
              // Its own width, up to some of the bar's: the title has the
              // rest.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.min(220, constraints.maxWidth * .4),
                ),
                child: subtitle,
              ),
            ],
          ),
        ),
        _ => title,
      },
    );
  }

  Widget _buildHeaderTitleRow() {
    final runtime = _session.orchestratorOrNull;
    final hasOrch = runtime != null && _hasOrchestratorHeaderControls;
    final designing = hasOrch && _session.isDesigningOrchestrator;
    Widget? capsule;
    if (hasOrch) {
      final replay = _inspectingOrchestratorArchive;
      final coord = _orchestratorCoordinatorMeta();
      capsule = OrchestratorHeaderTitle(
        runtime: runtime,
        designing: designing,
        isLive: _isOrchestratorLive,
        expanded: true,
        replayArchive: replay,
        coordinatorStreaming: _session.isStreaming,
        coordinatorAgentId: coord.agentId,
        coordinatorIconBuilder: coord.iconBuilder,
        focusedMember: _focusedOrchestratorMember,
        conversationTitle: widget.title,
        onRenameMode: _renameOrchestratorMode,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxCapsuleW = designing
            ? math.max(120.0, constraints.maxWidth)
            : math.min(280.0, math.max(0.0, constraints.maxWidth - 24.0));
        return Row(
          children: [
            OrchestratorHeaderSlotReveal(
              key: const ValueKey('orchestrator-header-title-slot'),
              visible: hasOrch,
              axisAlignment: -1.0,
              slideOffset: -6.0,
              resetKey: _session,
              child: hasOrch && capsule != null
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TitleBarControls(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: maxCapsuleW),
                            child: capsule,
                          ),
                        ),
                        if (!designing)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              '·',
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    )
                  : null,
            ),
            if (!designing) Expanded(child: _buildTitle()),
          ],
        );
      },
    );
  }

  Widget _buildOrchestratorHeaderActionsSlot({required bool trailingGap}) {
    final actions = _buildOrchestratorHeaderActions();
    final visible = actions != null;
    return OrchestratorHeaderSlotReveal(
      key: const ValueKey('orchestrator-header-actions-slot'),
      visible: visible,
      axisAlignment: 1.0,
      slideOffset: 6.0,
      resetKey: _session,
      child: visible
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: OrchestratorMotion.swapDuration,
                  switchInCurve: OrchestratorMotion.enterCurve,
                  switchOutCurve: OrchestratorMotion.enterCurve,
                  child: KeyedSubtree(
                    key: ValueKey(
                      _session.isDesigningOrchestrator
                          ? 'design-actions'
                          : (_inspectingOrchestratorArchive != null
                                ? 'replay-actions'
                                : 'active-actions'),
                    ),
                    child: actions,
                  ),
                ),
                if (trailingGap) const SizedBox(width: 4),
              ],
            )
          : null,
    );
  }

  Widget? _buildOrchestratorHeaderActions() {
    final runtime = _session.orchestratorOrNull;
    if (runtime == null || !_hasOrchestratorHeaderControls) return null;
    final replay = _inspectingOrchestratorArchive;
    final draft = runtime.draft;
    final canDelete = draft != null && draft.isEditingExisting;
    return OrchestratorHeaderActionsRow(
      designing: _session.isDesigningOrchestrator,
      hasDraft: draft != null,
      isLive: _isOrchestratorLive,
      expanded: true,
      isReplay: replay != null,
      canDeleteMode: canDelete,
      focusedMember: _focusedOrchestratorMember,
      onDeleteMode: canDelete
          ? () => unawaited(_deleteOrchestratorMode(draft.mode.id))
          : null,
      onCancelDesign: _cancelOrchestratorDesign,
      onSaveDraft: _saveOrchestratorDesignDraft,
      onEditMode: runtime.activeMode == null
          ? null
          : () => _session.startOrchestratorDesign(
              existingModeId: runtime.activeMode!.id,
            ),
      onReturnCoordinator: () => _focusOrchestratorNode(null),
      onExitOrchestrator: () => unawaited(_exitOrchestratorMode()),
      onCloseReplay: _closeOrchestratorReplay,
    );
  }

  /// The row along the top, on the window's color: the traffic lights'
  /// (macOS draws a title bar of its own over it; see AppMetrics), with
  /// [ChatScreen.leading] and [ChatScreen.trailing]; the title too where
  /// it is not on a card ([title]), and [ChatScreen.cardTrailing] then.
  Widget _buildTitleBar({required bool title}) {
    final inset = widget.titleBarInset ?? AppMetrics.trafficLightsWidth + 12;
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        final trailingWidgets = [
          if (title) ...[?widget.cardLeading, ?widget.cardTrailing],
          ?widget.trailing,
        ];
        final buttons = [
          if (title)
            _buildOrchestratorHeaderActionsSlot(
              trailingGap: trailingWidgets.isNotEmpty,
            ),
          ...trailingWidgets,
        ];
        final trailing = switch (buttons) {
          [] => null,
          [final one] => one,
          _ => Row(mainAxisSize: MainAxisSize.min, children: buttons),
        };
        final centered = !title && widget.titleBarCenter != null;
        final bar = SizedBox(
          height: AppMetrics.titleBarHeight,
          child: CustomMultiChildLayout(
            delegate: _TitleBarLayout(
              inset: inset,
              end: widget.titleBarEnd,
              centerTitle: centered,
            ),
            children: [
              if (widget.leading case final leading?)
                LayoutId(id: _TitleBarSlot.leading, child: leading),
              LayoutId(
                id: _TitleBarSlot.title,
                // The title at the bar's start, as the row macOS draws has it
                // (Windows draws none of it: see window_header/). When the title
                // lives on the card instead, show the centred command center if any.
                child: title
                    ? _buildHeaderTitleRow()
                    : centered
                    ? TitleBarControls(child: widget.titleBarCenter!)
                    : const SizedBox.shrink(),
              ),
              if (trailing != null)
                LayoutId(
                  id: _TitleBarSlot.trailing,
                  child: TitleBarControls(child: trailing),
                ),
            ],
          ),
        );
        // Beside the title (a double click renames it) and the buttons, a
        // double click does what one on the system's title bar does. A pane
        // drags by its title: from here only where the title is.
        return TitleBarDoubleClick(
          windowTitleBar: widget.windowTitleBar,
          onDragStart: title && !_renaming ? widget.onTitleDragStart : null,
          // Beside the traffic lights it is the window's, panes side by side or
          // not: with the sidebar hidden, nothing else along the top is.
          windowStart: inset >= AppMetrics.trafficLightsWidth ? inset : 0,
          child: bar,
        );
      },
    );
  }

  /// On its card, the row along its top: the title, then
  /// [ChatScreen.cardTrailing]; where the window draws no title bar of its
  /// own (under Windows' header), [ChatScreen.leading] before them and
  /// [ChatScreen.trailing] after, there being no row over the card.
  Widget _buildCardHeader() {
    final window = !WindowControls.drawsHeader;
    final start = widget.cardButtonsAtStart && widget.cardTrailing != null;
    final leading = [
      if (!window) ?widget.leading,
      if (start) ?widget.cardTrailing,
      ?widget.cardLeading,
    ];
    final trailing = [
      if (!start) ?widget.cardTrailing,
      if (!window) ?widget.trailing,
    ];
    // The title bar's ways all the same: a press drags the window (a
    // pane's, the pane), a double click does what the system's does.
    final header = ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        final hasOrch =
            _session.orchestratorOrNull != null &&
            _hasOrchestratorHeaderControls;
        final reduced = MediaQuery.disableAnimationsOf(context);
        return TitleBarDoubleClick(
          windowTitleBar: widget.windowTitleBar,
          onDragStart: _renaming ? null : widget.onTitleDragStart,
          child: SizedBox(
            height: ChatScreen.cardHeaderHeight,
            child: AnimatedPadding(
              duration: reduced
                  ? Duration.zero
                  : OrchestratorMotion.headerEnterDuration,
              curve: OrchestratorMotion.enterCurve,
              // When the rounded orchestrator capsule leads the card header,
              // give it equal 4px clearance on top, bottom, and left so it
              // sits concentrically inside the card's 16px rounded corner.
              padding: EdgeInsets.only(
                left: hasOrch && leading.isEmpty
                    ? 4.0
                    : (start && window
                          ? ChatScreen.cardHeaderEnd
                          : Islands.inset),
                right: ChatScreen.cardHeaderEnd,
              ),
              child: Row(
                children: [
                  if (leading.isNotEmpty) ...[
                    TitleBarControls(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: leading,
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  Expanded(child: _buildHeaderTitleRow()),
                  const SizedBox(width: 6),
                  TitleBarControls(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildOrchestratorHeaderActionsSlot(
                          trailingGap: trailing.isNotEmpty,
                        ),
                        ...trailing,
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (ThemeSurfaceStyle.current == null) return header;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10),
          child: OpticalFadeDivider(),
        ),
      ],
    );
  }

  /// What the agent suggests the user send next, while nothing is typed
  /// but those picked: each picked is put in the composer, on a line of its
  /// own, to be edited and sent with the others.
  Widget? _buildReplySuggestions() {
    final suggestions = _session.replySuggestions;
    if (suggestions.isEmpty) return null;
    final draft = _session.draft;
    final picked =
        _pickedReplies.isNotEmpty &&
            draft.images.isEmpty &&
            draft.content == _pickedReplies.join('\n')
        ? _pickedReplies
        : const <String>[];
    if (picked.isEmpty &&
        ((draft.content?.trim().isNotEmpty ?? false) ||
            draft.images.isNotEmpty)) {
      return null;
    }
    // In place of what the composer holds: only those picked, or nothing.
    void putIn(List<String> replies) {
      _composerKey.currentState?.clear();
      if (replies.isNotEmpty) draft.restore(replies.join('\n'), const []);
      setState(() => _pickedReplies = replies);
    }

    return ReplySuggestionBar(
      suggestions: suggestions,
      picked: picked,
      playKey:
          '${identityHashCode(_session)}\u0000${suggestions.join('\u0000')}',
      onPick: (said) => putIn([said]),
      onToggle: (said) => putIn(
        picked.contains(said)
            ? [
                for (final other in picked)
                  if (other != said) other,
              ]
            : [...picked, said],
      ),
      onSend: (said) {
        // Put in at the first click: sent now, not left there too.
        if (picked.isNotEmpty) _composerKey.currentState?.clear();
        setState(() => _pickedReplies = const []);
        _session.send(
          ComposerMessage(text: said),
          editor: widget.openEditor,
          from: UserPlace.computer,
        );
      },
    );
  }

  /// The strip over the composer, with the conversations this one handed
  /// work to as they stand (see [SessionLinks]).
  Widget _activityStrip() {
    final handed = SessionLinks.of(context)?.handedFrom(_session);
    if (handed == null) return _PanelSlot(child: _buildActivityStrip());
    return ValueListenableBuilder(
      valueListenable: handed,
      builder: (context, handed, _) =>
          _PanelSlot(child: _buildActivityStrip(handed)),
    );
  }

  Widget? _buildActivityStrip([List<HandedConversation> handed = const []]) {
    final tasks = _session.tasks ?? const [];
    final changes = _session.fileChanges;
    if (!ActivityStrip.hasContent(tasks, changes, handed: handed)) return null;
    final links = widget.fileLinks;
    final open = links == null
        ? widget.onOpenChange
        : (FileChange change, Future<String> Function()? original) => _openFile(
            FileOpenRequest(
              change.path,
              diff: true,
              change: change,
              original: original,
            ),
          );
    return ActivityStrip(
      stateKey: _session,
      tasks: tasks,
      changes: changes,
      handed: handed,
      onOpenHanded: switch (SessionLinks.of(context)) {
        final links? => (conversation) => links.open(conversation.id),
        null => null,
      },
      root: _session.root ?? '.',
      paths: _session.paths,
      onKeep: _session.keepAllChanges,
      onKeepPermanently: _session.keepAllChangesPermanently,
      onUndo: _session.undoAllChanges,
      onKeepFiles: _session.keepChanges,
      onUndoFiles: _session.undoChanges,
      onOpenFile: open == null
          ? null
          : (change) => open(change, _session.originalOf(change)),
      fileActions: _fileActions,
      onStopTask: _session.stopTask,
      canStopTask: _session.canStopTask,
      canOpenTask: (task) => task.kind == KernelTaskKind.command
          ? widget.onOpenTerminalTask != null
          : _session.agentOf(task) != null,
      onOpenTask: (task) {
        if (task.kind == KernelTaskKind.command) {
          widget.onOpenTerminalTask?.call(task);
        } else if (_session.agentOf(task) case (:final agent, :final path)) {
          // One a subagent started opens where it is, within that one's.
          _openAgent(agent, path: path);
        }
      },
      // A subagent's last step, as its card has it.
      detailOf: (task) => switch (_session.agentOf(task)) {
        (:final agent, path: _) => AgentStep.latest(agent, l10n: context.l10n),
        null => null,
      },
    );
  }

  /// The kernel's commands as suggestions, kept while its list is the same.
  List<Suggestion> _commandSuggestions() {
    final commands = _session.commands;
    final mcpServers = _session.mcpServers;
    final hasMcp = mcpServers != null && mcpServers.isNotEmpty;
    if (!identical(commands, _commandSource) ||
        !identical(mcpServers, _mcpSource)) {
      _commandSource = commands;
      _mcpSource = mcpServers;
      final aside = widget.onSideQuestion != null;
      final fork = widget.onFork != null;
      _commands = [
        // Taken here, not by the agent: a conversation beside this one
        // (see [ChatScreen.onSideQuestion]), in place of the CLI's own.
        if (aside)
          Suggestion(
            kind: SuggestionKind.command,
            label: _asideCommand,
            detail: context.l10n.btwCommandDetail,
            icon: Codicons.commentDiscussion,
          ),
        // And a copy of this one (see [ChatScreen.onFork]).
        if (fork)
          Suggestion(
            kind: SuggestionKind.command,
            label: _forkCommand,
            detail: context.l10n.forkCommandDetail,
            icon: Codicons.repoForked,
          ),
        // The kernel's servers, and the way to sign in to one: `/mcp` in
        // this run has no panel of its own (see [_interceptMcp]).
        if (hasMcp)
          Suggestion(
            kind: SuggestionKind.command,
            label: _mcpCommand,
            detail: context.l10n.mcpServers,
            icon: Codicons.server,
          ),
        for (final command in commands)
          if ((!aside || command.name != _asideCommand) &&
              (!fork || command.name != _forkCommand) &&
              (!hasMcp || command.name != _mcpCommand))
            Suggestion(
              kind: SuggestionKind.command,
              label: command.name,
              detail: command.argumentHint.isEmpty
                  ? command.description
                  : '${command.argumentHint}  ${command.description}',
              icon: command.icon,
            ),
      ];
    }
    return _commands;
  }

  static const _asideCommand = ComposerDraft.asideCommand;

  /// Text selected in the conversation, quoted in the message being
  /// written (see [ChatHistoryView.onQuote]).
  void _quote(String text) => _session.draft.insertQuote(text);

  /// …or in a `/btw` one, where there are conversations beside this one.
  ValueChanged<String>? get _quoteAside => widget.onSideQuestion == null
      ? null
      : (text) => _session.draft.insertQuote(text, aside: true);

  /// Takes `/btw …` for a conversation beside this one: true when it was
  /// one. What follows, on this line or the next, is asked there with the
  /// message's images and mentions; `/btw` alone asks nothing.
  bool _interceptSideQuestion(ComposerMessage message) {
    final handler = widget.onSideQuestion;
    if (handler == null) return false;
    final text = message.text.trimLeft();
    if (!text.startsWith(RegExp('^/$_asideCommand(\\s|\$)'))) return false;
    final question = ComposerMessage(
      text: text.substring(_asideCommand.length + 1).trim(),
      mentions: message.mentions,
      images: message.images,
    );
    if (!question.isEmpty) handler(question);
    return true;
  }

  static const _forkCommand = 'fork';

  /// Takes `/fork …` for a copy of this conversation: true when it was one.
  /// What follows, with the message's images and mentions, is sent there.
  bool _interceptFork(ComposerMessage message) {
    final handler = widget.onFork;
    if (handler == null) return false;
    final text = message.text.trimLeft();
    if (!text.startsWith(RegExp('^/$_forkCommand(\\s|\$)'))) return false;
    handler(
      ComposerMessage(
        text: text.substring(_forkCommand.length + 1).trim(),
        mentions: message.mentions,
        images: message.images,
      ),
    );
    return true;
  }

  static const _mcpCommand = 'mcp';

  /// Takes `/mcp` for the kernel's servers: true when it was, showing
  /// their panel (and the way to sign in) rather than asking the agent,
  /// which has no such command in this run.
  bool _interceptMcp(ComposerMessage message) {
    if (_session.mcpServers?.isNotEmpty != true) return false;
    final text = message.text.trimLeft();
    if (!text.startsWith(RegExp('^/$_mcpCommand(\\s|\$)'))) return false;
    _openMcpPanel();
    return true;
  }

  /// Routes messages typed while focused on a specific live orchestrator
  /// member straight to that member (with objective board logging & coordinator
  /// notification), unless the user explicitly `@`-mentions the coordinator or
  /// another teammate.
  bool _interceptFocusedOrchestratorMember(ComposerMessage message) {
    if (_inspectingOrchestratorArchive != null) {
      // Replay inspection is read-only; submitting a fresh chat prompt exits
      // replay cleanly and sends straight to the main conversation.
      _closeOrchestratorReplay();
      return false;
    }
    final focused = _focusedOrchestratorMember;
    if (focused == null) return false;
    final runtime = _session.orchestratorOrNull;
    if (runtime == null) return false;
    final trimmed = message.text.trim();
    if (trimmed.isEmpty && message.images.isEmpty) return false;
    final mention = runtime.parseUserMention(trimmed);
    if (mention != null) {
      if (mention.target == '指挥官') {
        setState(() => _focusedOrchestratorMemberId = null);
        return false;
      }
      final other = runtime.memberByIdOrName(mention.target);
      if (other != null && other.id != focused.id) {
        setState(() => _focusedOrchestratorMemberId = other.id);
        unawaited(
          _session.recordOrchestratorHumanIntervention(
            memberId: other.id,
            message: ComposerMessage(
              text: mention.body,
              images: message.images,
              mentions: message.mentions,
            ),
          ),
        );
        return true;
      }
    }
    unawaited(
      _session.recordOrchestratorHumanIntervention(
        memberId: focused.id,
        message: message,
      ),
    );
    return true;
  }

  bool _intercept(ComposerMessage message) =>
      _interceptFocusedOrchestratorMember(message) ||
      _interceptSideQuestion(message) ||
      _interceptFork(message) ||
      _interceptMcp(message);

  List<KernelCommand>? _commandSource;
  List<McpServer>? _mcpSource;
  List<Suggestion> _commands = const [];

  /// [ChatScreen.commandFile]'s answers, asked once each while the
  /// kernel's commands are the same.
  final Map<String, Future<String?>> _commandFiles = {};
  List<KernelCommand>? _commandFilesOf;

  String? _describeCommand(String name) {
    for (final command in _session.commands) {
      if (command.name != name) continue;
      if (command.argumentHint.isEmpty) return command.description;
      return '${command.argumentHint}  ${command.description}';
    }
    return null;
  }

  Future<String?> _commandFile(String name) {
    final find = widget.commandFile;
    if (find == null || widget.fileLinks == null) return Future.value();
    if (!identical(_session.commands, _commandFilesOf)) {
      _commandFilesOf = _session.commands;
      _commandFiles.clear();
    }
    return _commandFiles[name] ??= () async {
      try {
        return await find(name);
      } on Object {
        return null;
      }
    }();
  }

  void _openCommandFile(String path) => _openFile(FileOpenRequest(path));

  /// Which files the conversation's inline code names exist, asked once
  /// each (see [FileOpenScope]).
  FileExistence? _existence;
  FileExistence get _files => _existence ??= FileExistence(
    (path) => widget.fileLinks?.exists?.call(path) ?? Future.value(false),
  );

  /// And which folders, those of its links too.
  FileExistence? _folderExistence;
  FileExistence? get _folders => widget.fileLinks?.folderExists == null
      ? null
      : _folderExistence ??= FileExistence(
          (path) =>
              widget.fileLinks?.folderExists?.call(path) ?? Future.value(false),
        );

  /// Opens [request] where [ChatScreen.fileLinks] says: a file's changes
  /// with what the session knows of them.
  void _openFile(FileOpenRequest request) {
    final links = widget.fileLinks;
    if (links == null) return;
    final paths = request.local ? p.context : (links.paths ?? _session.paths);
    final native = nativePath(request.path, paths);
    var opened = native == request.path
        ? request
        : request.copyWith(path: paths.normalize(native));
    if (opened.diff && opened.change == null) {
      for (final change in _session.fileChanges) {
        if (change.path == opened.path) {
          opened = opened.copyWith(
            change: change,
            original: _session.originalOf(change),
          );
          break;
        }
      }
    }
    links.open(opened);
  }

  void _openCode(String path, int start, int end) =>
      _openFile(FileOpenRequest(path, range: FileLineRange(start, end)));

  /// What else a changed file's menu offers: the file itself opened, not
  /// its changes; on this machine, in the browser, its default app or an
  /// editor, shown in the file manager; its path copied.
  List<List<IdeMenuEntry>> _fileActions(FileChange change) {
    final l10n = context.l10n;
    final path = change.path;
    final local = switch (_session.kernelContext.cwd) {
      final cwd? => !RemoteLocation.isRemote(cwd),
      null => true,
    };
    final deleted = change.kind == FileChangeKind.deleted;
    final paths = _session.paths;
    final displayPath = normalizeLocalShellPath(path, paths: paths);
    final notifications = IdeNotificationsScope.maybeOf(context);
    final extension = paths.extension(displayPath).toLowerCase();
    final editors = [
      for (final editor in Editor.availableEditors)
        if (!editor.builtIn &&
            editor != Editor.folder &&
            editor != Editor.terminal)
          editor,
    ];
    Future<void> openDefault() async {
      if (await openExternal(displayPath)) return;
      notifications?.notify(
        IdeSeverity.error,
        l10n.openInDefaultAppFailed(paths.basename(displayPath)),
      );
    }

    Future<void> reveal() async {
      if (await WindowControls.revealInFileManager(displayPath)) return;
      notifications?.notify(
        IdeSeverity.error,
        l10n.revealFailed(paths.basename(displayPath)),
      );
    }

    return [
      [
        if (widget.fileLinks != null && !deleted)
          IdeMenuAction(
            l10n.scmOpenFile,
            onSelected: () => _openFile(FileOpenRequest(displayPath)),
          ),
        if (local && !deleted && !kIsWeb) ...[
          if (extension == '.html' || extension == '.htm')
            IdeMenuAction(
              l10n.fileLinkOpenInBrowser,
              onSelected: () => unawaited(openDefault()),
            ),
          if (WindowControls.canOpenInDefaultApp)
            IdeMenuAction(
              l10n.openInDefaultApp,
              onSelected: () => unawaited(openDefault()),
            ),
          IdeMenuAction(
            l10n.changeOpenWith,
            submenu: [
              for (final editor in editors)
                IdeMenuAction(
                  editor.localizedPlatformLabel(l10n),
                  onSelected: () =>
                      unawaited(openInEditor(editor, displayPath)),
                ),
            ],
          ),
        ],
      ],
      [
        IdeMenuAction(
          l10n.tabCopyPath,
          onSelected: () =>
              unawaited(Clipboard.setData(ClipboardData(text: displayPath))),
        ),
        if (local && !deleted && WindowControls.canRevealInFileManager)
          IdeMenuAction(
            l10n.revealInFileManager,
            onSelected: () => unawaited(reveal()),
          ),
      ],
    ];
  }

  /// The files `@` offers: [ChatScreen.fileMentions]' with the kernel's, or
  /// the kernel's alone; null when neither looks.
  Future<List<Suggestion>> Function(String query)? _suggestFiles(String? root) {
    final kernel = _session.suggestFiles;
    if (widget.fileMentions case final mentions?) {
      return (query) => mentions.suggest(query, root: root, kernel: kernel);
    }
    if (kernel == null) return null;
    return (query) async => [...(await kernel(query)).map(fileSuggestion)];
  }

  String _coordinatorMentionName(BuildContext context) {
    final locale = Localizations.maybeLocaleOf(context)?.languageCode;
    return locale == 'zh' ? '指挥官' : 'coordinator';
  }

  /// `@` suggestions for members of an active Antigravity native swarm or
  /// BaoCode Orchestrator team.
  List<Suggestion> _swarmMemberSuggestions() {
    final suggestions = <Suggestion>[];
    final l10n = context.l10n;
    if (_session.isOrchestratorSwarmActive) {
      final runtime = _session.orchestratorOrNull!;
      final group =
          _session.activeOrchestratorMode?.name ??
          l10n.orchestratorSavedModesHeading;
      suggestions.add(
        Suggestion.member(
          name: _coordinatorMentionName(context),
          detail: l10n.orchestratorCoordinatorName,
          group: group,
        ),
      );
      for (final member in runtime.members) {
        if (member.status == OrchestratorMemberStatus.killed) continue;
        suggestions.add(
          Suggestion.member(
            name: member.name,
            detail: member.failedOverFrom != null
                ? '${l10n.orchestratorFallbackActive} · ${member.model}'
                : member.model,
            group: group,
          ),
        );
      }
    }
    final swarm = _session.swarm;
    if (swarm != null) {
      final group = swarm.title;
      suggestions.addAll([
        for (final m in swarm.members)
          if (m.role != SwarmMemberRole.coordinator && !m.isKilled)
            Suggestion.member(
              name: m.name,
              detail: m.model == null
                  ? ''
                  : AgentStep.modelName(m.model!).label,
              group: group,
            ),
        Suggestion.member(name: 'all', group: group),
      ]);
    }
    return suggestions;
  }

  /// Inserts `@<memberName> ` into the chat composer and focuses it.
  void _insertOrchestratorMention(String memberName) {
    if (_agentShown != null) _back(0);
    _composerKey.currentState?.insertMention(memberName);
  }

  /// Routes clickable file pills inside orchestrator war-room cards to
  /// BaoCode's existing file/diff viewer callback (leaving the right-hand IDE
  /// pane untouched).
  void _openOrchestratorFileDiff(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return;
    final paths = widget.fileLinks?.paths ?? _session.paths;
    final normalized = nativePath(trimmed, paths);
    final root = _session.root;
    final resolved = root != null && !paths.isAbsolute(normalized)
        ? paths.normalize(paths.join(root, normalized))
        : paths.normalize(normalized);
    if (widget.fileLinks != null) {
      _openFile(FileOpenRequest(resolved, diff: true));
      return;
    }
    if (widget.onOpenChange case final openChange?) {
      FileChange? match;
      for (final change in _session.fileChanges) {
        if (change.path == resolved || change.path == trimmed) {
          match = change;
          break;
        }
      }
      final target = match ?? FileChange(path: resolved, added: 0, removed: 0);
      openChange(target, _session.originalOf(target));
      return;
    }
    widget.onOpenCode?.call(resolved, 1, 1);
  }

  /// Builds the callback bundle wired from [ChatScreen] -> [ChatHistoryView]
  /// -> [ChatItemView] -> in-chat orchestrator cards.
  OrchestratorChatActions _buildOrchestratorActions(
    List<OrchestratorAgentOption> availableAgents,
  ) {
    return OrchestratorChatActions(
      onPickDesignIntent: (prompt) {
        _session.send(
          ComposerMessage(text: prompt),
          editor: widget.openEditor,
          from: UserPlace.computer,
        );
        _composerKey.currentState?.focus();
      },
      onUpdateDraft: (mode) => _session.orchestrator.updateDraftMode(mode),
      onRefineDraft: (prompt) {
        _session.send(
          ComposerMessage(text: prompt),
          editor: widget.openEditor,
          from: UserPlace.computer,
        );
        _composerKey.currentState?.focus();
      },
      onSaveDraft: () => unawaited(_session.saveOrchestratorDraft()),
      onUseSavedMode: (modeId) {
        final saved = _session.orchestratorStore.byId(modeId);
        if (saved != null) _session.selectOrchestratorMode(saved);
        _session.startWithSavedOrchestratorMode();
        _composerKey.currentState?.focus();
      },
      onMentionMember: _insertOrchestratorMention,
      onOpenMember: _focusOrchestratorNode,
      onDirectMessageMember: (memberId, text) =>
          unawaited(_session.sendDirectToOrchestratorMember(memberId, text)),
      onSelectDecision: (decisionId, option) => unawaited(
        _session.resolveOrchestratorDecision(
          decisionId,
          optionId: option.id,
          answer: option.label,
        ),
      ),
      onOpenFileDiff: _openOrchestratorFileDiff,
      onInspectRunTopology: _inspectOrchestratorRunArchive,
      hasArchivedRun: (id) =>
          _session.orchestratorOrNull?.archivedRunById(id) != null,
      isMemberExpanded: (memberId) =>
          _session.orchestratorOrNull?.isMemberExpanded(memberId) ?? false,
      onToggleMemberExpanded: (memberId) =>
          _session.orchestratorOrNull?.toggleMemberExpanded(memberId),
      resolveMemberMeta: _resolveOrchestratorMemberMeta,
      availableAgents: availableAgents,
    );
  }

  OrchestratorMemberMeta? _resolveOrchestratorMemberMeta(String idOrName) {
    final trimmed = idOrName.trim();
    if (trimmed.isEmpty) return null;
    final runtime = _session.orchestratorOrNull;
    if (trimmed == '指挥官' || trimmed.toLowerCase() == 'coordinator') {
      final leader = runtime?.activeMode?.leader;
      final modelId = _session.models?.selected.id ?? leader?.model ?? '';
      final effortId =
          _session.selected(KernelChoiceKind.effort) ?? leader?.effort ?? '';
      return (agentId: _session.kernel.id, model: modelId, effort: effortId);
    }
    if (runtime?.memberByIdOrName(trimmed) case final member?) {
      return (
        agentId: member.agentId,
        model: member.model,
        effort: member.effort,
      );
    }
    final mode = runtime?.activeMode;
    if (mode != null) {
      final lower = trimmed.toLowerCase();
      for (final role in mode.roles) {
        if (role.id == trimmed ||
            role.name == trimmed ||
            role.id.toLowerCase() == lower ||
            role.name.toLowerCase() == lower) {
          return (
            agentId: role.agentId,
            model: role.model,
            effort: role.effort,
          );
        }
      }
    }
    return null;
  }

  /// Routes a direct message composed in a swarm worker's subagent view to the
  /// conversation's coordinator prefixed with `@<workerName>`, then returns to
  /// the main conversation where the message is delivered.
  void _sendToSwarmWorker(String workerName, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !_session.canSend) return;
    final prefix = '@$workerName';
    final alreadyPrefixed =
        trimmed.toLowerCase().startsWith(prefix.toLowerCase()) &&
        (trimmed.length == prefix.length ||
            !RegExp(r'[A-Za-z0-9_-]').hasMatch(trimmed[prefix.length]));
    final payload = alreadyPrefixed ? trimmed : '$prefix $trimmed';
    final sent = _session.send(ComposerMessage(text: payload));
    if (sent != null) _back(0);
  }

  /// Sends a targeted recovery prompt to wake a stalled Antigravity native
  /// swarm's coordinator.
  void _resumeStalledSwarm(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty || !_session.canSend) return;
    final sent = _session.send(ComposerMessage(text: trimmed));
    if (sent != null && _agentShown != null) _back(0);
  }

  @override
  Widget build(BuildContext context) {
    final links = widget.fileLinks;
    return ListenableBuilder(
      listenable: _session,
      builder: (context, child) {
        final root = _session.root;
        Widget scoped = CodeCitationScope(
          root: root,
          // A method's, the same with every change of the session's: a new
          // one would build every code block in the conversation again.
          onOpen: links == null ? widget.onOpenCode : _openCode,
          colorize: widget.colorizeCode,
          colorizeBlock: widget.colorizeCodeBlock,
          syntax: widget.codeSyntax,
          child: ComposerVocabulary(
            commands: _commandSuggestions(),
            suggestFiles: _suggestFiles(root),
            members:
                (_session.swarm != null || _session.isOrchestratorSwarmActive)
                ? _swarmMemberSuggestions
                : null,
            sessions: widget.sessions,
            // The stashes, after the files (see docs/stash.md).
            stashes: switch (StashStore.current) {
              final store? => () => stashSuggestions(
                store,
                context.l10n.stashHeading,
              ),
              null => null,
            },
            stash: switch (StashStore.current) {
              final store? => (id) => switch (store.byId(id)) {
                final note? => stashReferenceOf(store, note),
                null => null,
              },
              null => null,
            },
            child: child!,
          ),
        );
        if (links != null && root != null) {
          scoped = FileOpenScope(
            root: root,
            paths: links.paths,
            onOpen: _openFile,
            existence: _files,
            folders: _folders,
            readBytes: links.readBytes,
            sizeOf: links.sizeOf,
            fileStamp: links.fileStamp,
            inPanel: links.inPanel,
            onOpenInIde: links.openInIde,
            onOpenFolder: links.openFolder,
            roots: links.roots?.call() ?? const [],
            shownRoots: links.shownRoots?.call() ?? const [],
            seen: _session.filesSeen,
            home: links.home?.call(),
            local: switch (_session.kernelContext.cwd) {
              final cwd? => !RemoteLocation.isRemote(cwd),
              null => true,
            },
            host: switch (_session.kernelContext.cwd) {
              final cwd? => RemoteLocation.hostOf(cwd),
              null => null,
            },
            existsHere: links.existsHere,
            openOnHost: links.openOnHost,
            child: scoped,
          );
        }
        scoped = CommandDetails(
          // Methods: the same each build.
          describe: _describeCommand,
          fileOf: _commandFile,
          open: _openCommandFile,
          child: scoped,
        );
        return PlanStartScope(session: _session, child: scoped);
      },
      child: _buildBody(),
    );
  }

  Widget _buildBody() {
    // The keys the focus in it lets through: the chat's keybindings.
    return MouseNavigation(
      onBack: _mouseBack,
      onForward: _mouseForward,
      child: Focus(
        focusNode: _keyScope,
        // Never focused itself: nothing for assistive technologies.
        includeSemantics: false,
        onKeyEvent: (node, event) =>
            ChatKeys.dispatch(event) ?? KeyEventResult.ignored,
        child: _buildScaffold(),
      ),
    );
  }

  /// Whether it shows its title: in a row over it, or along its card's top
  /// ([_buildCardHeader]).
  bool get _titled => !widget.embedded && (widget.titleBar || _renaming);

  /// Full-bleed synchronized infinite dot-grid spanning continuously behind
  /// the single card header, topology canvas, stream area, and bottom composer
  /// whenever Design Studio or an expanded top topology is visible.
  Widget _withOrchestratorBackdrop(
    Widget content, {
    required double headerOffsetY,
  }) {
    return ListenableBuilder(
      listenable: _session,
      builder: (context, child) {
        final visible = _showOrchestratorBackdrop;
        final embeddedOffset =
            headerOffsetY == 0 && !_usesNativeOrchestratorHeader
            ? (_session.isDesigningOrchestrator ? 36.0 : 34.0)
            : 0.0;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: OrchestratorBackdropReveal(
                visible: visible,
                camera: _activeOrchestratorCamera,
                originOffset: Offset(0, headerOffsetY + embeddedOffset),
                resetKey: _session,
              ),
            ),
            child!,
          ],
        );
      },
      child: content,
    );
  }

  Widget _buildScaffold() {
    final island = widget.island;
    final conversation = _buildConversation();
    final footer = _footer;
    final titled = _titled;
    final showTopBar =
        titled &&
        (island == null || !WindowControls.drawsHeader && widget.rowOverCard);
    final bodyColumn = Column(
      children: [
        // The row the window's header leaves it (macOS draws a title bar
        // of its own over it; see AppMetrics): its title there, but on a
        // card, which has it along its top. Under Windows' header, none
        // over a card.
        if (showTopBar) _buildTitleBar(title: island == null),
        // Its card even with no row under it (the terminal's then).
        if (island == null && footer == 0)
          ...conversation
        else ...[
          Expanded(
            child: island == null
                ? Column(children: conversation)
                : Island(
                    color: island,
                    borderColor: widget.islandBorder,
                    child: _withOrchestratorBackdrop(
                      Column(
                        children: [
                          if (titled) _buildCardHeader(),
                          ...conversation,
                        ],
                      ),
                      headerOffsetY: titled ? ChatScreen.cardHeaderHeight : 0,
                    ),
                  ),
          ),
          if (footer > 0)
            // Under the card, at the composer's width: the row there with
            // nothing in it too, the card's foot where the side panel's is.
            // What the place it is in has after it (the IDE's status
            // bar's right items) is told how wide it is.
            SizedBox(
              height: footer,
              child: _ConversationColumn(
                maxWidth: _maxContentWidth,
                minimap: false,
                inset: Islands.inset,
                bottom: 0,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IslandFootTrailing.leading(context, _buildFoot()),
                ),
              ),
            ),
        ],
      ],
    );
    return Scaffold(
      // The window's color about the card, or the card's it is on (the
      // IDE's, a card or not): none of its own.
      backgroundColor: island == null && !IslandSurface.on(context)
          ? null
          : Colors.transparent,
      body: island == null
          ? _withOrchestratorBackdrop(
              bodyColumn,
              headerOffsetY: showTopBar ? AppMetrics.titleBarHeight : 0,
            )
          : bodyColumn,
    );
  }

  /// The row under the card: [ChatScreen.below] (where the agent works),
  /// and how full the context is, at the row's end; right after the other
  /// where the row has more after it (the IDE's status bar's items).
  Widget _buildFoot() {
    final below = _agentShown == null ? widget.below : null;
    final meter = _agentShown == null
        ? ListenableBuilder(
            listenable: _session,
            builder: (context, _) => switch (_session.context) {
              final usage? => ContextMeter(
                usage: usage,
                active: _contextPanelOpen,
                labeled: true,
                tooltip: ChatKeys.titleWithKey(
                  context.l10n.composerContextUsage,
                  ChatCommandIds.toggleContextPanel,
                  const {ChatContextKeys.inChat: true},
                ),
                onTap: _toggleContextPanel,
              ),
              null => const SizedBox.shrink(),
            },
          )
        : null;
    if (IslandFootTrailing.hosts(context)) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (below != null) Flexible(child: below),
          ?meter,
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Align(alignment: Alignment.centerLeft, child: below),
        ),
        ?meter,
      ],
    );
  }

  /// Whether the context's meter is in the row under the card (or on it,
  /// [_footOnCard]), not in the composer.
  bool get _meterInFoot => _footer > 0 || _footOnCard;

  /// Whether the row under the card is on it, under the composer (see
  /// [ChatScreen.footOnCard]): not where what is around it shows it.
  bool get _footOnCard =>
      widget.footOnCard &&
      widget.island != null &&
      !IslandFootHosted.of(context);

  /// Whether it is on a card: its own ([ChatScreen.island]), or the one
  /// it is put on (the IDE's, see [IslandSurface]).
  bool get _onCard =>
      widget.island != null || IslandSurface.colorOf(context) != null;

  /// The row under the card, on the window's color: its own card's, or the
  /// one it is on's (the IDE's), if that leaves one; else 0, [ChatScreen.below]
  /// under the input.
  double get _footer => IslandFootHosted.of(context) || _footOnCard
      ? 0
      : widget.island != null
      ? Islands.belowHeight
      : IslandSurface.footerOf(context);

  /// Full-viewport chrome-free infinite canvas + vertically resizable fixed
  /// dialogue stream anchored directly above the composer.
  ///
  /// Clicking any node on the live canvas switches the bottom stream & composer
  /// directly to that node (coordinator or live member) while keeping the whole
  /// live topology visible above.
  ({
    String agentId,
    Widget Function(double size, Color color)? iconBuilder,
    String? modelId,
    String? modelLabel,
    String? effort,
    List<OrchestratorModelOption> modelOptions,
    List<String> effortOptions,
  })
  _orchestratorCoordinatorMeta() {
    final selectedModel = _session.models?.selected;
    final pluginModelRef = parsePluginModelRef(selectedModel?.id);
    final coordinatorAgentId = pluginModelRef?.pluginId ?? _session.kernel.id;
    final coordinatorIconBuilder = pluginModelRef != null
        ? selectedModel?.group?.iconBuilder
        : null;
    final coordinatorModelOptions = [
      for (final opt in _session.models?.options ?? const <KernelOption>[])
        if (opt.id.isNotEmpty)
          OrchestratorModelOption(
            id: opt.id,
            label: opt.label.isEmpty ? opt.id : opt.label,
            description: opt.description,
            groupId: opt.group?.id ?? '',
            groupLabel: opt.group?.label ?? '',
            efforts: [
              for (final s in _session.modelSettings(opt.id))
                if (s.kind == KernelChoiceKind.effort)
                  for (final e in s.options)
                    if (e.id.isNotEmpty) e.id,
            ],
          ),
    ];
    final coordinatorEffortOptions = [
      if (selectedModel != null)
        for (final s in _session.modelSettings(selectedModel.id))
          if (s.kind == KernelChoiceKind.effort)
            for (final e in s.options)
              if (e.id.isNotEmpty) e.id,
    ];
    return (
      agentId: coordinatorAgentId,
      iconBuilder: coordinatorIconBuilder,
      modelId: selectedModel?.id,
      modelLabel: selectedModel?.label,
      effort: _session.selected(KernelChoiceKind.effort),
      modelOptions: coordinatorModelOptions,
      effortOptions: coordinatorEffortOptions,
    );
  }

  Widget _buildOrchestratorDesignOverlay() {
    final runtime = _session.orchestratorOrNull;
    if (runtime == null) return const SizedBox.shrink();
    final coord = _orchestratorCoordinatorMeta();
    return OrchestratorDesignOverlay(
      session: _session,
      runtime: runtime,
      maxContentWidth: _maxContentWidth,
      camera: _orchestratorDesignCamera,
      paintLocalBackdrop: false,
      showEmbeddedHeader: !_usesNativeOrchestratorHeader,
      coordinatorAgentId: coord.agentId,
      coordinatorIconBuilder: coord.iconBuilder,
      coordinatorModelId: coord.modelId,
      coordinatorModelLabel: coord.modelLabel,
      coordinatorEffort: coord.effort,
      coordinatorModelOptions: coord.modelOptions,
      coordinatorEffortOptions: coord.effortOptions,
      openEditor: widget.openEditor,
      onSaveDraft: _saveOrchestratorDesignDraft,
      onCancelDesign: _cancelOrchestratorDesign,
      onDeleteMode: (modeId) => unawaited(_deleteOrchestratorMode(modeId)),
    );
  }

  Widget _buildPrimaryChatHistoryStack() {
    return Stack(
      fit: StackFit.expand,
      children: [
        _withBack(
          ChatHistoryView(
            key: _historyKey,
            feed: _session,
            // Under its card's title, or a subagent's header.
            underTitle:
                !_showOrchestratorTopDock &&
                (widget.back != null || (_titled && widget.island != null)),
            maxContentWidth: _maxContentWidth,
            minimap: _minimap,
            minimapRoom: widget.back == null ? null : _backMinimapRoom,
            onOpenAgent: _openAgent,
            onSetGoal: _setGoal,
            onFindClosed: () => _composerKey.currentState?.focus(),
            after: switch (widget.asideAt) {
              final asideAt? => (index) => switch (_session.itemIdAt(index)) {
                final id? => asideAt(id),
                null => null,
              },
              null => null,
            },
            forkAfter: switch (widget.onForkBefore) {
              final onForkBefore? => (index) => switch (_session.forkCutAfter(
                index,
              )) {
                (:final before) => () => onForkBefore(before),
                null => null,
              },
              null => null,
            },
            onQuote: _quote,
            onQuoteAside: _quoteAside,
            orchestratorActions: _orchestratorActions,
          ),
        ),
        // The start hint, before the first message.
        switch (widget.startHint) {
          _ when _session.itemCount != 0 => const SizedBox.shrink(),
          final build? => Align(
            alignment: Alignment.bottomCenter,
            child: OrchestratorSoftCollapse(
              visible: _starting,
              animate: _session.itemCount == 0,
              resetKey: _session,
              child: SingleChildScrollView(
                // No minimap yet: nothing to scroll.
                child: _ConversationColumn(
                  maxWidth: _maxContentWidth,
                  minimap: false,
                  child: build(context, const SizedBox.shrink()),
                ),
              ),
            ),
          ),
          _ => const SizedBox.shrink(),
        },
        // An earlier conversation still being read (from a
        // remote host it may take a while). Listen directly to [_session]
        // outside any LayoutBuilder so the overlay always unmounts as soon as
        // messages arrive or history loading finishes.
        ListenableBuilder(
          listenable: _session,
          builder: (context, _) =>
              _session.loadingHistory && _session.itemCount == 0
              ? const IgnorePointer(child: _HistoryLoading())
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildConversationStreamWithDock() {
    final runtime = _session.orchestratorOrNull;
    final showDock = runtime != null && _showOrchestratorTopDock;
    final replay = showDock ? _inspectingOrchestratorArchive : null;
    final focusedMember = showDock ? _focusedOrchestratorMember : null;
    final coord = showDock ? _orchestratorCoordinatorMeta() : null;

    final focusedWorkerSession =
        (runtime == null || focusedMember == null || replay != null)
        ? null
        : runtime.memberSession(focusedMember.id);
    final boardSource = replay?.board ?? runtime?.board ?? const [];
    final focusedBoardPosts = focusedMember == null
        ? const <OrchestratorBoardPost>[]
        : [
            for (final post in boardSource)
              if (post.fromMemberId == focusedMember.id ||
                  post.from == focusedMember.name ||
                  post.to == focusedMember.name ||
                  post.to == 'all')
                post,
          ];

    final embeddedHeaderH = _usesNativeOrchestratorHeader ? 0.0 : 34.0;
    // Keep the stream (including ChatHistoryView's GlobalKey and
    // _HistoryLoading) outside any LayoutBuilder build scope: only the top
    // dock itself needs the clamped height from constraints.
    return CustomMultiChildLayout(
      delegate: _StreamDockLayout(embeddedHeaderHeight: embeddedHeaderH),
      children: [
        LayoutId(
          id: _StreamDockSlot.dock,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final availableDockH = math.max(
                0.0,
                constraints.maxHeight - embeddedHeaderH - 12.0,
              );
              final maxDockH = math.min(520.0, math.max(160.0, availableDockH));
              final dockH = _orchestratorDockHeight
                  .clamp(
                    math.min(128.0, availableDockH),
                    math.min(maxDockH, availableDockH),
                  )
                  .toDouble();
              final totalDockH = embeddedHeaderH + dockH + 12.0;

              return OrchestratorDockReveal(
                key: const ValueKey('orchestrator-top-dock-reveal'),
                visible: showDock,
                targetHeight: totalDockH,
                resetKey: _session,
                onAnimatedHeightChanged: (h) {
                  if (!_session.isDesigningOrchestrator) {
                    _syncHostRail(topInset: h, suppressed: false);
                  }
                },
                child: showDock && coord != null
                    ? OrchestratorTopDock(
                        runtime: runtime,
                        expanded: true,
                        expandedHeight: dockH,
                        isLive: _isOrchestratorLive,
                        showEmbeddedHeader: !_usesNativeOrchestratorHeader,
                        paintLocalBackdrop: false,
                        replayArchive: replay,
                        camera: _orchestratorCamera,
                        coordinatorStreaming: _session.isStreaming,
                        focusedMember: focusedMember,
                        coordinatorAgentId: coord.agentId,
                        coordinatorIconBuilder: coord.iconBuilder,
                        coordinatorModelId: coord.modelId,
                        coordinatorModelLabel: coord.modelLabel,
                        coordinatorEffort: coord.effort,
                        coordinatorModelOptions: coord.modelOptions,
                        coordinatorEffortOptions: coord.effortOptions,
                        onSelectCoordinatorModelAndEffort:
                            _session.selectCoordinatorModelAndEffort,
                        onResizeDelta: (dy) => setState(() {
                          _orchestratorDockHeight =
                              (_orchestratorDockHeight + dy).clamp(
                                128.0,
                                maxDockH,
                              );
                        }),
                        onRenameMode: _renameOrchestratorMode,
                        onSelectFocusNode: _focusOrchestratorNode,
                        onReturnCoordinator: () => _focusOrchestratorNode(null),
                        onEditMode: runtime.activeMode == null
                            ? null
                            : () {
                                _session.startOrchestratorDesign(
                                  existingModeId: runtime.activeMode!.id,
                                );
                              },
                        onExitOrchestrator: () =>
                            unawaited(_exitOrchestratorMode()),
                        onCloseReplay: _closeOrchestratorReplay,
                        onSelectDecision: (decisionId, option) => unawaited(
                          _session.resolveOrchestratorDecision(
                            decisionId,
                            optionId: option.id,
                            answer: option.label,
                          ),
                        ),
                        onUpdateActiveMode: (mode) => unawaited(
                          _session.updateActiveOrchestratorMode(mode),
                        ),
                        onDeleteMode: (modeId) =>
                            unawaited(_deleteOrchestratorMode(modeId)),
                        onStopMember: (memberId) => unawaited(
                          _session.stopOrchestratorMember(memberId),
                        ),
                        onFallbackMember: (memberId) => unawaited(
                          _session.switchOrchestratorMemberToFallback(memberId),
                        ),
                      )
                    : null,
              );
            },
          ),
        ),
        LayoutId(
          id: _StreamDockSlot.stream,
          child: focusedMember == null || runtime == null
              ? _buildPrimaryChatHistoryStack()
              : OrchestratorMemberStreamView(
                  key: ValueKey(
                    'orchestrator-focused-stream-${focusedMember.id}',
                  ),
                  member: focusedMember,
                  workerSession: focusedWorkerSession is ChatSession
                      ? focusedWorkerSession
                      : null,
                  orchestratorRuntime: replay == null ? runtime : null,
                  orchestratorLive:
                      replay == null &&
                      runtime.phase != OrchestratorPhase.completed &&
                      focusedMember.status != OrchestratorMemberStatus.killed &&
                      (_session.isStreaming || runtime.hasRunningMembers),
                  boardPosts: focusedBoardPosts,
                  maxContentWidth: _maxContentWidth,
                  minimap: false,
                  onOpenFileDiff: _openOrchestratorFileDiff,
                ),
        ),
      ],
    );
  }

  /// The history (with optional animated Orchestrator Top Dock above it) over
  /// the panels and input, paired with the smoothly staged Design Studio
  /// overlay while editing/creating a mode template.
  List<Widget> _buildConversation() {
    final designing = _session.isDesigningOrchestrator;
    if (designing) {
      _syncHostRail(suppressed: true);
    } else if (!_showOrchestratorTopDock &&
        _animatedOrchestratorDockInset == 0.0) {
      _syncHostRail(topInset: 0.0, suppressed: false);
    }
    final topArea = Stack(
      fit: StackFit.expand,
      children: [
        ListenableBuilder(
          listenable: _session,
          builder: (context, _) => ConversationLayer(
            entrance: kAlwaysCompleteAnimation,
            cover: _layers.firstOrNull?.animation,
            interactive: _agentShown == null,
            child: _buildConversationStreamWithDock(),
          ),
        ),
        for (final (i, layer) in _layers.indexed)
          ConversationLayer(
            key: ObjectKey(layer),
            entrance: layer.animation,
            cover: _layers.elementAtOrNull(i + 1)?.animation,
            interactive: identical(layer, _agentShown),
            child: _buildAgentPage(i, layer),
          ),
      ],
    );
    final bottomArea = ListenableBuilder(
      listenable: _session,
      // In the middle as the history's text is, laid out (not built)
      // for the width: a pane being resized does not build the
      // composer anew. The minimap stays beside the history, over
      // it: no room left for it here.
      builder: (context, _) => _ConversationColumn(
        maxWidth: _maxContentWidth,
        minimap: false,
        // On a card, as far from its sides as from its foot; the row
        // under it (the IDE's) closer.
        inset: _onCard ? Islands.inset : null,
        bottom: !_onCard
            ? 12
            : _footOnCard
            ? 0
            : _footer == 0 &&
                  widget.below != null &&
                  !IslandFootHosted.of(context)
            ? 4
            : Islands.inset,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Builder(
              builder: (context) {
                final location = _session.kernelContext.cwd;
                final model = _session.selected(KernelChoiceKind.model);
                final pluginSetupController =
                    RemotePluginSetupCard.resolveController(
                      location: location,
                      model: model,
                    );
                Widget buildPanels(BuildContext context) {
                  final health = _session.health;
                  final suppressHealth =
                      RemotePluginSetupCard.suppressesHealthBanner(
                        health,
                        pluginSetupController,
                      );
                  final showHealthBanner =
                      HealthBanner.shows(health) && !suppressHealth;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _PanelSlot(
                        child: showHealthBanner
                            ? HealthBanner(
                                stateKey: _session,
                                health: health,
                                kernelName: _session.kernel.label,
                                onRetry: _session.restart,
                                onSetUpModel: () =>
                                    unawaited(showModelWelcome(context)),
                              )
                            : null,
                      ),
                      // A remote project's host out of reach: said once, by
                      // the banner above when the agent failed on it.
                      if (!HealthBanner.shows(health))
                        SshHostBanner(location: location),
                      // Claude Code being downloaded for this machine, or put
                      // on a remote project's host.
                      ClaudeInstallBanner(location: location),
                      // Remote SSH/WSL plugin setup (confirm install,
                      // progress, and sign-in). Suppressed while an
                      // unrelated HealthBanner is shown so the two banners
                      // never stack.
                      if (!showHealthBanner)
                        RemotePluginSetupCard(
                          location: location,
                          model: model,
                          controller: pluginSetupController,
                          onReady: () {
                            if (HealthBanner.shows(_session.health)) {
                              _session.restart();
                            }
                          },
                        ),
                    ],
                  );
                }

                if (pluginSetupController == null) {
                  return buildPanels(context);
                }
                return ListenableBuilder(
                  listenable: pluginSetupController,
                  builder: (context, _) => buildPanels(context),
                );
              },
            ),
            // Windows: BaoCode Bash recommended to whoever runs commands
            // in neither it nor Git Bash, for a project on this machine.
            if (BaoBash.current case final bash?
                when !RemoteLocation.isRemote(_session.kernelContext.cwd ?? ''))
              BaoBashHint(bash: bash),
            // Reset credits of the model's ChatGPT accounts about to
            // expire: a plan to use them.
            ResetCreditsHint(model: _session.selected(KernelChoiceKind.model)),
            // Antigravity native swarm deadlocked / parked with unresolved
            // mentions or unread coordinator posts: offer one-click resume.
            if (_session.swarm case final swarm?
                when _session.pendingInteraction == null &&
                    !HealthBanner.shows(_session.health) &&
                    SwarmStallBanner.shows(
                      swarm,
                      isRunning: _session.isStreaming,
                    ))
              SwarmStallBanner(
                stateKey: _session,
                swarm: swarm,
                canSend: _session.canSend,
                onResume: _resumeStalledSwarm,
              ),
            _PanelSlot(
              child: switch (_session.pendingInteraction) {
                final request? => InteractionPanel(
                  key: ObjectKey(request),
                  stateKey: _session,
                  request: request,
                  onAnswer: _answer,
                ),
                null => null,
              },
            ),
            if (widget.start case final start?)
              OrchestratorSoftCollapse(
                visible: _starting,
                animate: _session.itemCount == 0,
                resetKey: _session,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: start,
                ),
              ),
            // Regular subagents are read-only; swarm workers can be messaged
            // directly via the conversation's coordinator (`@<worker>`).
            _BottomSwitcher(
              child: switch (_agentShown) {
                null => _buildDock(),
                final layer
                    when ClaudeTranslator.isSwarmWorkerId(
                      layer.feed.agent?.id,
                    ) =>
                  SwarmWorkerComposer(
                    key: ValueKey(('swarm-composer', layer.feed.agent!.id)),
                    workerName: layer.feed.agent!.id!.substring(
                      ClaudeTranslator.swarmWorkerPrefix.length,
                    ),
                    canSend: _session.canSend,
                    onSend: (text) => _sendToSwarmWorker(
                      layer.feed.agent!.id!.substring(
                        ClaudeTranslator.swarmWorkerPrefix.length,
                      ),
                      text,
                    ),
                  ),
                _ => const SizedBox.shrink(key: ValueKey('none')),
              },
            ),
          ],
        ),
      ),
    );
    final conversation = OrchestratorStartFlexLayout(
      starting: _starting,
      animate: _session.itemCount == 0,
      resetKey: _session,
      top: topArea,
      bottom: bottomArea,
    );
    return [
      Expanded(
        child: OrchestratorDesignStage(
          active: designing,
          resetKey: _session,
          conversation: conversation,
          overlay: designing ? _buildOrchestratorDesignOverlay() : null,
        ),
      ),
    ];
  }

  /// The subagent [layer], [index] in: the way here, and its conversation.
  /// Whether the history keeps the minimap's room, for the way back over
  /// it (see [ChatScreen.back]) to be level with it.
  final ValueNotifier<bool> _backMinimapRoom = ValueNotifier(false);

  /// [history] under the way back to the conversation this one was asked
  /// beside, as a subagent's is under its own (see [ChatScreen.back]).
  Widget _withBack(Widget history) {
    final back = widget.back;
    if (back == null) return history;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder(
          valueListenable: _backMinimapRoom,
          builder: (context, room, _) => SubagentHeader(
            trail: const [],
            backText: back.label,
            onBack: (_) => back.onBack(),
            maxContentWidth: _maxContentWidth,
            minimap: room,
          ),
        ),
        Expanded(child: history),
      ],
    );
  }

  Widget _buildAgentPage(int index, _AgentLayer layer) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([_session, layer.minimapRoom]),
          builder: (context, _) => SubagentHeader(
            trail: [
              for (final open in _layers.take(index + 1))
                open.feed.agent?.description ?? context.l10n.chatSubagent,
            ],
            onBack: _back,
            backFocusNode: layer.backFocus,
            maxContentWidth: _maxContentWidth,
            // Level with the history's column.
            minimap: layer.minimapRoom.value,
          ),
        ),
        Expanded(
          child: ChatHistoryView(
            key: layer.historyKey,
            feed: layer.feed,
            underTitle: true,
            maxContentWidth: _maxContentWidth,
            minimap: _minimap,
            minimapRoom: layer.minimapRoom,
            onOpenAgent: _openAgent,
            onSetGoal: _setGoal,
            onFindClosed: layer.backFocus.requestFocus,
            onQuote: _quote,
            onQuoteAside: _quoteAside,
          ),
        ),
      ],
    );
  }

  /// The usage limit the agent stopped at, while it holds and the agent is
  /// to go on once it resets: when. Nothing with the setting off.
  Widget? _buildLimitPanel() {
    final (at, id) = (_session.usageLimitResetsAt, _session.sessionId);
    if (at == null || id == null) return null;
    final resumes = ResumeAfterReset.current;
    if (!resumes.enabled || resumes[id] == null) return null;
    return LimitResetPanel(key: ValueKey(('limit', id)), resetsAt: at);
  }

  /// Under the session's own conversation: its panels and the composer.
  Widget _buildDock() {
    return Column(
      key: const ValueKey('dock'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // On top of all: what the agent suggests to put in the composer,
        // coming and going softly.
        ListenableBuilder(
          listenable: _session.draft,
          builder: (context, _) => _SoftSlot(child: _buildReplySuggestions()),
        ),
        // Right beneath suggestions and above all cards: the agent's live plan.
        TodoDock(
          key: ObjectKey(_session),
          stateKey: _session,
          board: todoBoardOf(
            _session.itemCount,
            _session.itemAt,
            running: _session.isStreaming,
          ),
        ),
        // Then: the agent stopped, till the usage limit resets.
        ListenableBuilder(
          listenable: ResumeAfterReset.current,
          builder: (context, _) => _PanelSlot(child: _buildLimitPanel()),
        ),
        // First: what all the rest works toward.
        _PanelSlot(
          child: switch (_session.goal) {
            final goal? => GoalPanel(
              stateKey: _session,
              goal: goal,
              activity: switch (_session) {
                ChatSession(pendingInteraction: _?) => GoalActivity.needsYou,
                ChatSession(isStreaming: true) => GoalActivity.working,
                _ => GoalActivity.waiting,
              },
              onSet: _session.canSend ? _setGoal : null,
              onClear: _session.canSend ? _session.clearGoal : null,
              onDismiss: _session.dismissGoal,
            ),
            null => null,
          },
        ),
        _PanelSlot(
          child: switch (_session.context) {
            final usage? when _contextPanelOpen => ContextUsagePanel(
              usage: usage,
              stats: _session.stats,
              onClose: _toggleContextPanel,
              onCompact: _session.canSend ? _compact : null,
              onRefreshUsage: () =>
                  unawaited(_session.refreshUsage(force: true)),
            ),
            _ => null,
          },
        ),
        _PanelSlot(
          child: switch ((_session.mcpServers, _mcpPanelOpen)) {
            (final servers?, true) => McpServersPanel(
              servers: servers,
              onClose: _toggleMcpPanel,
              onRefresh: _session.refreshMcpServers,
              onSetEnabled: _session.setMcpServerEnabled,
              onReconnect: _session.reconnectMcpServer,
              onSignIn: (server) => unawaited(_signInMcpServer(server)),
            ),
            _ => null,
          },
        ),
        // Last over the composer: what is sent next.
        _PanelSlot(
          child: switch (_session.queued) {
            final queued when queued.isNotEmpty => QueuePanel(
              stateKey: _session,
              messages: queued,
              onMove: _session.moveQueued,
              onEdit: (id) => unawaited(_session.editQueued(id)),
              onSendNow: _session.sendQueuedNow,
              onRemove: _session.cancelQueued,
            ),
            _ => null,
          },
        ),
        _activityStrip(),
        ChatComposer(
          key: _composerKey,
          session: _session,
          draft: _session.draft,
          openEditor: widget.openEditor,
          // A remote project's: this machine's files are copied there.
          hostFiles: switch (_session.kernelContext.cwd) {
            final cwd? when RemoteLocation.isRemote(cwd) =>
              widget.fileMentions?.files,
            _ => null,
          },
          contextPanelOpen: _contextPanelOpen,
          onToggleContextPanel: _meterInFoot ? null : _toggleContextPanel,
          onIntercept: _intercept,
          placeholderOverride: switch (_inspectingOrchestratorArchive == null
              ? _focusedOrchestratorMember
              : null) {
            final member? => '直接对「${member.name}」发消息（变更将客观同步给团队）…',
            null => null,
          },
          bypassCoordinatorStreaming:
              _inspectingOrchestratorArchive == null &&
              _focusedOrchestratorMember != null,
        ),
        // On a card, it is under the card (see [_buildScaffold]); a pane's
        // on it, here, in the row under the card's.
        if (_footOnCard)
          SizedBox(height: Islands.belowHeight, child: _buildFoot())
        else if (_footer == 0 && !IslandFootHosted.of(context))
          ?widget.below,
      ],
    );
  }
}

enum _TitleBarSlot { leading, title, trailing }

enum _StreamDockSlot { dock, stream }

/// Lays out the optional top orchestrator dock above the conversation stream
/// without placing the stream (or its keyed [ChatHistoryView]) inside a
/// [LayoutBuilder] build scope.
class _StreamDockLayout extends MultiChildLayoutDelegate {
  _StreamDockLayout({required this.embeddedHeaderHeight});

  final double embeddedHeaderHeight;

  @override
  void performLayout(Size size) {
    final maxDockCanvasH = math
        .max(160.0, size.height * 0.62)
        .clamp(160.0, 520.0);
    final maxDockTotalH = embeddedHeaderHeight + maxDockCanvasH + 12.0;
    var dockHeight = 0.0;
    if (hasChild(_StreamDockSlot.dock)) {
      final dockSize = layoutChild(
        _StreamDockSlot.dock,
        BoxConstraints(
          minWidth: size.width,
          maxWidth: size.width,
          minHeight: 0,
          maxHeight: math.min(size.height, maxDockTotalH),
        ),
      );
      positionChild(_StreamDockSlot.dock, Offset.zero);
      dockHeight = dockSize.height;
    }
    if (hasChild(_StreamDockSlot.stream)) {
      final streamHeight = math.max(0.0, size.height - dockHeight);
      layoutChild(
        _StreamDockSlot.stream,
        BoxConstraints.tight(Size(size.width, streamHeight)),
      );
      positionChild(_StreamDockSlot.stream, Offset(0, dockHeight));
    }
  }

  @override
  bool shouldRelayout(_StreamDockLayout oldDelegate) =>
      oldDelegate.embeddedHeaderHeight != embeddedHeaderHeight;
}

/// The width of the conversation's column (the history's text, the
/// composer) in a screen [width] wide: [chatGutter] in from either side, and
/// no wider than [maxWidth], in the middle. With a [minimap], narrower to
/// leave it its room where the column can (see [ChatColumn.room]).
double _columnWidth(double width, double maxWidth, {required bool minimap}) =>
    math.max(
      0,
      math.min(
        width - 2 * chatGutter(width),
        RenderChatColumn.roomy(
          width,
          maxWidth,
          room: minimap ? ChatMinimap.room : 0,
          roomFrom: ChatMinimap.roomFrom,
        ),
      ),
    );

/// The title bar's [_TitleBarSlot.leading] at [inset], clear of the traffic
/// lights; the title after it, at the bar's left, not the conversation's
/// column; the buttons ([_TitleBarSlot.trailing]) at the bar's right end,
/// the window's as the IDE's title bar has them, not the column's.
class _TitleBarLayout extends MultiChildLayoutDelegate {
  _TitleBarLayout({
    required this.inset,
    required this.end,
    this.centerTitle = false,
  });

  final double inset;

  /// From the right side to the buttons.
  final double end;

  /// Centres [_TitleBarSlot.title] across the full bar width while keeping
  /// clear of the leading and trailing controls when space gets tight.
  final bool centerTitle;

  /// Between the leading and the title.
  static const _gap = 6.0;

  @override
  void performLayout(Size size) {
    var start = inset;
    if (hasChild(_TitleBarSlot.leading)) {
      final leading = layoutChild(
        _TitleBarSlot.leading,
        BoxConstraints.loose(size),
      );
      positionChild(
        _TitleBarSlot.leading,
        Offset(inset, (size.height - leading.height) / 2),
      );
      start += leading.width + _gap;
    }
    var end = this.end;
    if (hasChild(_TitleBarSlot.trailing)) {
      final trailing = layoutChild(
        _TitleBarSlot.trailing,
        BoxConstraints.loose(size),
      );
      positionChild(
        _TitleBarSlot.trailing,
        Offset(
          size.width - this.end - trailing.width,
          (size.height - trailing.height) / 2,
        ),
      );
      end += trailing.width + _gap;
    }
    final width = math.max(0.0, size.width - start - end);
    if (centerTitle) {
      final center = layoutChild(
        _TitleBarSlot.title,
        BoxConstraints(maxWidth: width, maxHeight: size.height),
      );
      final maxLeft = math.max(start, size.width - end - center.width);
      final left = ((size.width - center.width) / 2).clamp(start, maxLeft);
      positionChild(
        _TitleBarSlot.title,
        Offset(left, (size.height - center.height) / 2),
      );
      return;
    }
    layoutChild(
      _TitleBarSlot.title,
      BoxConstraints.tightFor(width: width, height: size.height),
    );
    positionChild(_TitleBarSlot.title, Offset(start, 0));
  }

  @override
  bool shouldRelayout(_TitleBarLayout oldDelegate) =>
      oldDelegate.inset != inset ||
      oldDelegate.end != end ||
      oldDelegate.centerTitle != centerTitle;
}

/// [child] across the conversation's column (see [_columnWidth]), level
/// with the history's text, with 12 under it at any width. Worked out as it
/// is laid out, so a new width only lays [child] out again.
class _ConversationColumn extends SingleChildRenderObjectWidget {
  const _ConversationColumn({
    required this.maxWidth,
    required this.minimap,
    this.bottom = 12,
    this.inset,
    required super.child,
  });

  final double maxWidth;
  final bool minimap;

  /// The room under [child].
  final double bottom;

  /// [child] wider than the column by as much as the column's gutter is
  /// past this, at the most this far from the sides: the composer on a
  /// card, as far from its edges as from its foot.
  final double? inset;

  @override
  _RenderConversationColumn createRenderObject(BuildContext context) =>
      _RenderConversationColumn(maxWidth, minimap, bottom, inset);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderConversationColumn renderObject,
  ) {
    renderObject
      ..maxWidth = maxWidth
      ..minimap = minimap
      ..bottom = bottom
      ..inset = inset;
  }
}

class _RenderConversationColumn extends RenderShiftedBox {
  _RenderConversationColumn(
    this._maxWidth,
    this._minimap,
    this._bottom,
    this._inset,
  ) : super(null);

  double? get inset => _inset;
  double? _inset;
  set inset(double? value) {
    if (value == _inset) return;
    _inset = value;
    markNeedsLayout();
  }

  bool get minimap => _minimap;
  bool _minimap;
  set minimap(bool value) {
    if (value == _minimap) return;
    _minimap = value;
    markNeedsLayout();
  }

  double get maxWidth => _maxWidth;
  double _maxWidth;
  set maxWidth(double value) {
    if (value == _maxWidth) return;
    _maxWidth = value;
    markNeedsLayout();
  }

  double get bottom => _bottom;
  double _bottom;
  set bottom(double value) {
    if (value == _bottom) return;
    _bottom = value;
    markNeedsLayout();
  }

  double _width(double width) {
    final column = _columnWidth(width, _maxWidth, minimap: _minimap);
    final inset = _inset;
    if (inset == null) return column;
    return math.max(
      0,
      math.min(width - 2 * inset, column + 2 * (chatGutter(width) - inset)),
    );
  }

  BoxConstraints _childConstraints(BoxConstraints constraints) {
    return BoxConstraints.tightFor(width: _width(constraints.maxWidth))
        .copyWith(maxHeight: math.max(0.0, constraints.maxHeight - _bottom));
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final height =
        child?.getDryLayout(_childConstraints(constraints)).height ?? 0;
    return constraints.constrain(Size(constraints.maxWidth, height + _bottom));
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      (child?.getMinIntrinsicHeight(_width(width)) ?? 0) + _bottom;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      (child?.getMaxIntrinsicHeight(_width(width)) ?? 0) + _bottom;

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final child = this.child;
    var height = 0.0;
    if (child != null) {
      final childConstraints = _childConstraints(constraints);
      child.layout(childConstraints, parentUsesSize: true);
      (child.parentData! as BoxParentData).offset = Offset(
        (width - childConstraints.maxWidth) / 2,
        0,
      );
      height = child.size.height;
    }
    size = constraints.constrain(Size(width, height + _bottom));
  }
}

/// An open subagent: its conversation, and its way in and out.
class _AgentLayer {
  _AgentLayer(this.feed, this.controller)
    : animation = ConversationLayer.curve(controller);

  final SubagentFeed feed;
  final AnimationController controller;
  final CurvedAnimation animation;
  final FocusNode backFocus = FocusNode(debugLabel: 'Subagent back');
  final GlobalKey historyKey = GlobalKey();

  /// Whether its history keeps the minimap's room (see
  /// [ChatHistoryView.minimapRoom]).
  final ValueNotifier<bool> minimapRoom = ValueNotifier(false);

  /// Going back: sliding out, no longer the one shown.
  bool leaving = false;

  void dispose() {
    animation.dispose();
    controller.dispose();
    backFocus.dispose();
    minimapRoom.dispose();
    feed.dispose();
  }
}

/// The composer and its panels, or nothing in their place (a subagent's
/// conversation): the one shown fades in. The height changes at once, as the panels'
/// do (see [_PanelSlot]); one at a time, the composer having a global key.
class _BottomSwitcher extends StatefulWidget {
  const _BottomSwitcher({required this.child});

  final Widget child;

  @override
  State<_BottomSwitcher> createState() => _BottomSwitcherState();
}

class _BottomSwitcherState extends State<_BottomSwitcher> {
  /// Whether it has shown another child since the first: the one it opens
  /// with is simply there, with the conversation.
  bool _switched = false;

  @override
  void didUpdateWidget(_BottomSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child.key != oldWidget.child.key) _switched = true;
  }

  @override
  Widget build(BuildContext context) =>
      _FadeIn(key: widget.child.key, animate: _switched, child: widget.child);
}

/// Fades and rises into place once, when first built with [animate].
class _FadeIn extends StatelessWidget {
  const _FadeIn({super.key, required this.animate, required this.child});

  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: animate ? 0 : 1, end: 1),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 8),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// The conversation being read, in the middle of where it will show. Only
/// after [delay]: read at once (from this machine, most often), it would
/// only flash.
class _HistoryLoading extends StatefulWidget {
  const _HistoryLoading();

  static const delay = Duration(milliseconds: 300);

  @override
  State<_HistoryLoading> createState() => _HistoryLoadingState();
}

class _HistoryLoadingState extends State<_HistoryLoading> {
  late final Timer _timer;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_HistoryLoading.delay, () {
      if (mounted) setState(() => _shown = true);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.shrink();
    return _FadeIn(
      animate: true,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PixelLoader.agent(),
            const SizedBox(width: 8),
            Text(
              context.l10n.chatLoadingHistory,
              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

/// A panel above the composer, or nothing, a gap under it. It appears and
/// disappears at once (no size or fade transition): the history above
/// yields the height.
class _PanelSlot extends StatelessWidget {
  const _PanelSlot({super.key, required this.child});

  final Widget? child;

  static const gap = 8.0;

  @override
  Widget build(BuildContext context) {
    final panel = child;
    if (panel == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: gap),
      child: panel,
    );
  }
}

/// A [_PanelSlot] that, unlike the others, comes and goes softly: fading in
/// as its room opens, out as it closes, the history above giving way as
/// briefly. For the reply suggestions, which come at each turn's end and go
/// at the first key.
class _SoftSlot extends StatelessWidget {
  const _SoftSlot({required this.child});

  final Widget? child;

  static const _duration = Duration(milliseconds: 150);

  /// Its room opening: as a bot's message's on the phone (its Reveal), the
  /// suggestions coming into it one by one.
  static const _opening = Duration(milliseconds: 340);

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: _opening,
      reverseDuration: _duration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: _duration,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        // What goes takes no room, nor clicks: the room closes as it
        // fades, from the top down, it on the composer till gone.
        layoutBuilder: (current, gone) => Stack(
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            for (final panel in gone)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(child: panel),
              ),
            ?current,
          ],
        ),
        child: _PanelSlot(key: ValueKey(child != null), child: child),
      ),
    );
  }
}

/// Compact native reply composer docked at the bottom of a swarm worker's
/// subagent view so the user can directly message/steer `@<workerName>`.
@visibleForTesting
class SwarmWorkerComposer extends StatefulWidget {
  const SwarmWorkerComposer({
    super.key,
    required this.workerName,
    required this.canSend,
    required this.onSend,
    this.controller,
    this.focusNode,
  });

  final String workerName;
  final bool canSend;
  final ValueChanged<String> onSend;
  final TextEditingController? controller;
  final FocusNode? focusNode;

  @override
  State<SwarmWorkerComposer> createState() => _SwarmWorkerComposerState();
}

class _SwarmWorkerComposerState extends State<SwarmWorkerComposer> {
  static const _fontSize = 13.5;
  static const _lineHeight = 1.5;
  // 13.5 * 1.5 = 20.25px line box; with 3px vertical padding on each side,
  // a single-line field is 26.25px tall — aligning cleanly with the 26px send button.
  static const _fieldVerticalPadding = 3.0;
  static const _buttonSize = 26.0;
  static const _strutStyle = StrutStyle(
    fontSize: _fontSize,
    height: _lineHeight,
    leadingDistribution: TextLeadingDistribution.even,
    forceStrutHeight: true,
  );

  late TextEditingController _controller;
  late FocusNode _focus;
  late bool _ownsController;
  late bool _ownsFocus;
  bool _focused = false;
  bool _hasText = false;
  bool _isEmpty = true;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? TextEditingController();
    _ownsFocus = widget.focusNode == null;
    _focus = widget.focusNode ?? FocusNode(debugLabel: 'SwarmWorkerComposer');
    _focused = _focus.hasFocus;
    _isEmpty = _controller.text.isEmpty;
    _hasText = _controller.text.trim().isNotEmpty;
    _controller.addListener(_onTextChanged);
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(SwarmWorkerComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.removeListener(_onTextChanged);
      if (_ownsController) _controller.dispose();
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? TextEditingController();
      _isEmpty = _controller.text.isEmpty;
      _hasText = _controller.text.trim().isNotEmpty;
      _controller.addListener(_onTextChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      _focus.removeListener(_onFocus);
      if (_ownsFocus) _focus.dispose();
      _ownsFocus = widget.focusNode == null;
      _focus = widget.focusNode ?? FocusNode(debugLabel: 'SwarmWorkerComposer');
      _focused = _focus.hasFocus;
      _focus.addListener(_onFocus);
    }
  }

  void _onFocus() {
    if (_focused != _focus.hasFocus) {
      setState(() => _focused = _focus.hasFocus);
    }
  }

  void _onTextChanged() {
    final empty = _controller.text.isEmpty;
    final hasText = _controller.text.trim().isNotEmpty;
    if (empty != _isEmpty || hasText != _hasText) {
      setState(() {
        _isEmpty = empty;
        _hasText = hasText;
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _focus.removeListener(_onFocus);
    if (_ownsFocus) _focus.dispose();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!widget.canSend) return;
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    _controller.clear();
    widget.onSend(text);
    if (mounted) setState(() {});
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;
    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final hardware = HardwareKeyboard.instance;
    if (hardware.isShiftPressed ||
        hardware.isControlPressed ||
        hardware.isAltPressed ||
        hardware.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _submit();
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final hint = zh
        ? '给 @${widget.workerName} 发消息…'
        : 'Message @${widget.workerName}…';
    final enabled = widget.canSend && _hasText;
    final baseStyle = TextStyle(
      color: AppColors.textPrimary,
      fontSize: _fontSize,
      height: _lineHeight,
      leadingDistribution: TextLeadingDistribution.even,
    );
    final prefixStyle = baseStyle.copyWith(
      color: AppColors.accent,
      fontWeight: FontWeight.w500,
    );
    final hintStyle = baseStyle.copyWith(color: AppColors.textFaint);

    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.canSend ? _focus.requestFocus : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.only(top: 6),
        decoration: ThicknessBorderDecoration.fromSurface(
          color: AppColors.bubbleFill,
          borderRadius: 12,
          isDark: isDark,
          emphasized: _focused,
          tint: _focused ? AppColors.accent : null,
          tintStrength: 0.18,
        ),
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: _fieldVerticalPadding,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          '@${widget.workerName}',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: prefixStyle,
                          strutStyle: _strutStyle,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: _handleKeyEvent,
                        child: Stack(
                          alignment: Alignment.topLeft,
                          children: [
                            if (_isEmpty)
                              IgnorePointer(
                                child: Text(
                                  hint,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: hintStyle,
                                  strutStyle: _strutStyle,
                                ),
                              ),
                            TextField(
                              controller: _controller,
                              focusNode: _focus,
                              enabled: widget.canSend,
                              minLines: 1,
                              maxLines: 5,
                              style: baseStyle,
                              strutStyle: _strutStyle,
                              decoration: const InputDecoration.collapsed(
                                hintText: null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            MouseRegion(
              cursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              child: GestureDetector(
                onTap: enabled ? _submit : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: _buttonSize,
                  height: _buttonSize,
                  decoration: BoxDecoration(
                    color: enabled
                        ? AppColors.accent
                        : AppColors.textFaint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(
                    Icons.arrow_upward_rounded,
                    size: 16,
                    color: enabled ? AppColors.code : AppColors.textFaint,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
