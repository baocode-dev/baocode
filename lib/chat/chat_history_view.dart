import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../base/smooth_scroll.dart';
import '../diagnostics/frame_watch.dart';
import '../ide/ide_commands.dart' show IdeKeybinding;
import '../ide/ide_dialog.dart';
import '../ide/ide_find_widget.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_motion.dart';
import '../ide/ide_notifications.dart';
import '../ide/selection_bubble.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/plugins/plugin_model_ref.dart'
    show parsePluginModelRef, pluginDefaultModelId;
import '../l10n/l10n.dart';
import '../models/model_provider.dart' show parseModelRef;
import '../orchestrator/orchestrator_board.dart'
    show
        OrchestratorLiveStatus,
        OrchestratorMemberView,
        canonicalOrchestratorAgentId,
        orchestratorCoordinatorName;
import '../orchestrator/orchestrator_runtime.dart'
    show OrchestratorRuntime, OrchestratorRuntimeRegistry;
import '../swarm/swarm_model.dart' show SwarmMemberRole;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/pixel_snapped_text_scaler.dart';
import '../theme/svg_icons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../usage/usage_ledger.dart';
import '../usage/usage_prices.dart';
import '../usage/usage_query.dart';
import '../usage/usage_record.dart';
import '../workspace/editor_launcher.dart' show openExternal;
import 'chat_column.dart';
import 'chat_feed.dart';
import 'selection/chat_selection.dart';
import 'selection/selected_link.dart';
import 'chat_find.dart';
import 'chat_keys.dart';
import 'chat_message_marks.dart';
import 'chat_models.dart';
import 'chat_session.dart';
import 'chat_word_wrap.dart';
import 'composer/composer.dart';
import 'composer/composer_draft.dart';
import 'composer/composer_embeds.dart';
import 'message_times.dart';
import 'reply_scroll.dart';
import 'rewind_files_prompt.dart';
import 'side_panel/file_link_menu.dart';
import 'side_panel/file_open.dart';
import 'steadiness.dart';
import 'step_folds.dart';
import 'user_message_style.dart';
import 'verbose_steps.dart';
import 'widgets/activity_row.dart'
    show ActivityRow, ActivityStep, localizedActivityLabel;
import 'widgets/agent_message_block.dart'
    show ChatKernelAvatar, ChatKernelScope, formatAgentModelAndEffort;
import 'widgets/chat_item_view.dart';
import 'widgets/chat_minimap.dart';
import 'widgets/edge_fade_mask.dart';
import 'widgets/own_selection.dart';
import 'widgets/content_image.dart' show ChatImage, ChatImages;
import 'widgets/fold_line.dart';
import 'widgets/hover_builder.dart';
import 'widgets/message_time.dart';
import 'widgets/reply_image.dart';
import 'widgets/thinking_section.dart' show thoughtSummary;
import 'widgets/turn_footer.dart';
import 'widgets/user_message_bubble.dart';

/// Virtualized, selectable conversation history followed by the live turn.
/// Sticks to the bottom while the user is there.
class ChatHistoryView extends StatefulWidget {
  const ChatHistoryView({
    super.key,
    required this.feed,
    this.maxContentWidth = 760,
    this.minimap = false,
    this.minimapRoom,
    this.onOpenAgent,
    this.onSetGoal,
    this.orchestratorRuntime,
    this.orchestratorLive = false,
    this.onFindClosed,
    this.after,
    this.forkAfter,
    this.onQuote,
    this.onQuoteAside,
    this.onOpenLink,
    this.underTitle = false,
  });

  /// The conversation shown: a session's, or a subagent's.
  final ChatFeed feed;
  final double maxContentWidth;

  /// Whether a minimap of it shows in the margin beside its column (on
  /// [ChatMinimap.side]), when there is room for one (see [ChatMinimap]).
  /// Its room is kept only once the conversation is long: until then there
  /// is none to show.
  final bool minimap;

  /// Told whether the column keeps the minimap's room, for what is level
  /// with it (a subagent's header).
  final ValueNotifier<bool>? minimapRoom;

  /// Opens a subagent's own conversation, from its card.
  final ValueChanged<AgentItem>? onOpenAgent;

  /// Sets a goal the agent proposed as the session's, from its card.
  final ValueChanged<String>? onSetGoal;

  /// The [OrchestratorRuntime] this conversation participates in (for member
  /// worker sessions rendered outside the coordinator session). When null,
  /// falls back to the feed's own coordinator runtime or registry binding.
  final OrchestratorRuntime? orchestratorRuntime;

  /// True while the owning orchestration has not stopped (e.g. coordinator or
  /// teammates are still active), suppressing completion summary footers and
  /// premature work folds on the trailing turn.
  final bool orchestratorLive;

  /// Where the focus goes once its find bar closes (see [find]).
  final VoidCallback? onFindClosed;

  /// What shows under item [index], after its turn's footer, not of the
  /// conversation itself (the conversations asked beside it there); none
  /// for most.
  final Widget? Function(int index)? after;

  /// What forks the conversation from the end of the turn item [index]
  /// ends, its footer's button; none where it cannot be forked there.
  final VoidCallback? Function(int index)? forkAfter;

  /// Puts text selected in it in the message being written, as a quote of
  /// it (the selection's Quote); none where there is no message to put it
  /// in.
  final ValueChanged<String>? onQuote;

  /// Puts text selected in it in a `/btw` message, as a quote of it (the
  /// selection's By the Way); none where nothing is asked beside the
  /// conversation.
  final ValueChanged<String>? onQuoteAside;

  /// Opens a link selected in the conversation (the selection's Open);
  /// defaults to opening it in the system browser or mail app.
  final ValueChanged<Uri>? onOpenLink;

  /// Whether a row is right over it (its card's title): room of its own
  /// above the history, which then keeps less above its first item and a
  /// stuck message, and fades less deep at its top.
  final bool underTitle;

  @override
  State<ChatHistoryView> createState() => _ChatHistoryViewState();

  /// Focuses the history [key] is on, for its keys (the list's: ↑/↓,
  /// Page Up/Down, Home/End) to scroll it.
  static void focus(GlobalKey key) =>
      (key.currentState as _ChatHistoryViewState?)?._selectionFocusNode
          .requestFocus();

  /// Resolves the active kernel/plugin/provider identifier for [session],
  /// preferring the selected plugin or provider model ref (e.g.
  /// `@plugin:antigravity/gemini-4-neon-xhigh` -> `'antigravity'`,
  /// `@provider/deepseek-v4.1-flash` -> `'@provider/deepseek-v4.1-flash'`)
  /// before falling back to `session.kernel.id`.
  static String? resolveSessionKernelId(ChatSession session) {
    final selected = session.models?.selected.id.trim();
    if (selected != null && selected.isNotEmpty) {
      if (parsePluginModelRef(selected) case final pluginRef?) {
        return pluginRef.pluginId;
      }
      if (parseModelRef(selected) != null) {
        return selected;
      }
      if (session.kernel.id == 'claude-code') {
        final lower = selected.toLowerCase();
        if (lower != 'default' &&
            lower != 'sonnet' &&
            lower != 'opus' &&
            lower != 'haiku') {
          return selected;
        }
      }
    } else if (session.swarm != null && session.kernel.id == 'claude-code') {
      return 'antigravity';
    }
    return session.kernel.id;
  }

  /// Shows the find bar of the history [key] is on, looking for [query]
  /// when given (a search's), its first match brought into view.
  static void find(GlobalKey key, {String? query}) =>
      (key.currentState as _ChatHistoryViewState?)?._find.show(query: query);
}

/// Where a history was left, read up from its end: the row shown first and
/// how far its top was above the view's, the earlier history then read
/// ([ChatSession.prependedCount]), and the steps and folds opened or
/// closed. Its view is built anew when the conversation shows again
/// (another one shown in its place meanwhile), and goes back there.
typedef _LeftAt = ({
  int index,
  double above,
  int prepended,
  Map<int, bool> expanded,
  Map<(StepFoldKind, int), bool> folds,
  Set<int> unfolded,
});

/// Each conversation's, by its feed; none while at the end, followed.
final Expando<_LeftAt> _leftAt = Expando('chat history left at');

/// The conversations found long ([_ChatHistoryViewState._long]), by their
/// feeds: one shown again has its minimap (and the room for it) from its
/// first frame, not a few frames on, once it is laid out.
final Expando<bool> _longFeeds = Expando('chat history long');

typedef _SavedEditDraft = ({
  ComposerDraft draft,
  String? initialContent,
  List<ImageAttachment>? initialImages,
});

/// Unsent edit drafts kept per conversation and item index so switching to
/// another message does not discard uncommitted edits (#1353).
final Expando<Map<int, _SavedEditDraft>> _editDrafts = Expando(
  'chat history edit drafts',
);

enum _SelectionImageCopyState { idle, copying, copied }

class _ChatHistoryViewState extends State<ChatHistoryView>
    with TickerProviderStateMixin, ChatKeyTarget {
  final _BottomAnchoredScrollController _scrollController =
      _BottomAnchoredScrollController();
  final FocusNode _selectionFocusNode = FocusNode(
    debugLabel: 'BaoCode chat selection',
  );

  /// Steps the user opened (true) or closed (false). Others follow
  /// [defaultExpanded] (closed by default).
  final Map<int, bool> _expanded = {};

  // --- Folds ---------------------------------------------------------------
  //
  // Runs of quick steps fold into one line each, and a finished turn's work
  // into one line before its answer (see [StepFolds]). Every item keeps its
  // row: one a closed fold hides is laid out at no height.

  StepFolds _folds = StepFolds.none;

  /// Folds the user opened (true) or closed (false); others are closed.
  final Map<(StepFoldKind, int), bool> _foldOpen = {};

  /// Cached summaries of finished folds, bounded so very long conversations
  /// stay O(1) per row build without unbounded memory growth.
  final Map<(StepFoldKind, int), _CachedFoldSummary> _foldSummaries = {};

  /// Cached summaries of folds in the live turn, cleared on [_refold].
  final Map<(StepFoldKind, int), FoldSummary> _liveFoldSummaries = {};
  static const _maxCachedFoldSummaries = 512;

  /// Where the work of the turns that ended while the user read further up
  /// starts: it stays open, not to fold the history away under them, until
  /// they are back at the bottom or send again. (Turns the agent takes up on
  /// its own, one after another, may end meanwhile.)
  final Set<int> _unfoldedTurns = {};

  /// Whether a turn was under way, as last seen: to tell when it ends.
  bool _wasLive = false;

  /// Newly sent human prompt pinned to the top of the viewport ("clean-canvas"
  /// tail space shrinking 1:1 as the reply streams in); null on initial history
  /// load or in subagent views.
  int? _pinnedUserIndex;

  bool get _verboseSteps => ChatVerboseSteps.enabled.value;

  /// External [OrchestratorRuntime] listened to when viewing a member worker
  /// session (coordinator sessions already forward their own runtime changes).
  OrchestratorRuntime? _boundOrchestrator;
  int _lastOrchestratorStructureRevision = -1;

  /// Date dividers keyed by the item index above which each appears, populated
  /// when a conversation spans at least two local calendar days.
  Map<int, DateTime> _dateDividers = const {};

  void _refold() {
    final orchLive = _isOrchestrationActive;
    _folds = StepFolds.of(
      _feed.itemCount,
      _feed.itemAt,
      live: _feed.isStreaming || orchLive,
      mergeAgentMessages: _isOrchestratorConversation,
      orchestrationLive: orchLive,
      verbose: _verboseSteps,
    );
    _computeDateDividers();
    _liveFoldSummaries.clear();
    if (_foldSummaries.isNotEmpty) {
      final count = _feed.itemCount;
      _foldSummaries.removeWhere((_, entry) => entry.end > count);
    }
    _liveStart = null;
    if (!_feed.isStreaming) return;
    for (var index = _feed.itemCount - 1; index >= 0; index--) {
      if (_feed.itemAt(index) case UserMessageItem(queued: false)) {
        _liveStart = index + 1;
        break;
      }
    }
  }

  void _computeDateDividers() {
    final count = _feed.itemCount;
    final anchors = <(int, DateTime)>[];
    for (var i = 0; i < count; i++) {
      final item = _feed.itemAt(i);
      if (item case UserMessageItem(queued: false, sentAt: final at?)) {
        anchors.add((i, at.toLocal()));
      } else if (item case AssistantTextItem(at: final at?)
          when anchors.isEmpty && i == 0) {
        anchors.add((i, at.toLocal()));
      }
    }
    if (anchors.length < 2) {
      _dateDividers = const {};
      return;
    }
    final dividers = <int, DateTime>{};
    DateTime? prev;
    for (final (index, at) in anchors) {
      if (prev == null || !MessageTimes.isSameLocalDay(prev, at)) {
        dividers[index] = at;
        prev = at;
      }
    }
    _dateDividers = dividers.length >= 2 ? dividers : const {};
  }

  DateTime? _dateDividerAt(int index) =>
      MessageTimes.shown.value ? _dateDividers[index] : null;

  double _dateDividerExtent(int index) =>
      _dateDividerAt(index) != null ? DateDivider.height : 0;

  /// Vertical space above a user message's bubble inside its row (optional
  /// date divider).
  double _userHeaderExtent(int index) => _dateDividerExtent(index);

  /// Where the turn under way's items start; null when none is.
  int? _liveStart;

  /// What shows of the turn under way only while it lasts, steadied: a
  /// closed run's step under way. What is done in a blink never shows,
  /// rather than flash; what showed stays a moment before it folds away.
  late final Steadiness _steady = Steadiness(
    onChange: () {
      if (mounted) setState(() {});
    },
  );

  bool _isLive(int index) => switch (_liveStart) {
    final start? => index >= start,
    null => false,
  };

  bool _isFoldOpen(StepFold fold) =>
      _foldOpen[fold.key] ??
      (fold.kind == StepFoldKind.work && _unfoldedTurns.contains(fold.start));

  void _toggleFold(StepFold fold) {
    final open = !_isFoldOpen(fold);
    for (var index = fold.start; index < fold.end; index++) {
      _animateItem(index);
    }
    if (!MediaQuery.disableAnimationsOf(context)) {
      final items = [for (var i = fold.start; i < fold.end; i++) i];
      if (open) {
        _entering.addAll(items);
        WidgetsBinding.instance.addPostFrameCallback((_) => _entering.clear());
      } else {
        _leaving.addAll(items);
        _leavingDone?.cancel();
        _leavingDone = Timer(_motionDuration * 2, () {
          if (mounted) setState(_leaving.clear);
        });
      }
    }
    setState(() => _foldOpen[fold.key] = open);
  }

  /// What row [index] shows. In compact mode (default), skips [Steadiness]
  /// lingering rows and routes standalone live thoughts into the unified
  /// bottom [ActivityRow] (preventing bare "Thinking 6s" rows with a second
  /// conflicting timer). In verbose mode, keeps the step under way steady
  /// with [_steady].
  StepRow _rowAt(int index) {
    final item = _shownAt(index);
    final row = _folds.rowAt(index, item, _isFoldOpen);
    final verbose = _verboseSteps;
    if (!verbose) {
      if (_isLive(index) &&
          item is ThinkingItem &&
          item.seconds == null &&
          row.steps == null &&
          row.work == null &&
          !_isExpanded(index)) {
        return (work: null, steps: null, item: false);
      }
      return row;
    }
    if (!_isLive(index) ||
        !isQuickStep(item, verbose: verbose) ||
        row.work != null) {
      return row;
    }
    final steps = _folds.stepsAt(index);
    if (steps != null && _foldOpen.containsKey(steps.key)) return row;
    final key = (#row, index);
    final bool shown;
    if (steps == null) {
      // Showing anyway: from now, to keep it a moment once a run takes it.
      shown = _steady.shows(key, wanted: row.item, delayed: false);
    } else {
      // A closed run's: shown only while under way.
      shown = _steady.shows(key, wanted: row.item);
    }
    return (work: row.work, steps: row.steps, item: shown);
  }

  /// Whether row [index] shows nothing: a closed fold hides its item.
  bool _isHidden(int index) => switch (_rowAt(index)) {
    (work: null, steps: null, item: false) => true,
    _ => false,
  };

  FoldSummary _summaryOf(StepFold fold) {
    if (fold.start >= fold.end || fold.end > _feed.itemCount) {
      return FoldSummary.empty;
    }
    if (_isLive(fold.start)) {
      return _liveFoldSummaries[fold.key] ??= FoldSummary.of(
        fold.start,
        fold.end,
        _feed.itemAt,
      );
    }
    final first = _feed.itemAt(fold.start);
    final last = _feed.itemAt(fold.end - 1);
    final cached = _foldSummaries[fold.key];
    if (cached != null &&
        cached.end == fold.end &&
        identical(cached.first, first) &&
        identical(cached.last, last)) {
      return cached.summary;
    }
    final summary = FoldSummary.of(fold.start, fold.end, _feed.itemAt);
    if (_foldSummaries.length >= _maxCachedFoldSummaries) {
      _foldSummaries.remove(_foldSummaries.keys.first);
    }
    _foldSummaries[fold.key] = (
      end: fold.end,
      first: first,
      last: last,
      summary: summary,
    );
    return summary;
  }

  // --- Turn costs ------------------------------------------------------------
  //
  // Each finished turn's cost at the current model prices (UsagePrices),
  // from the session's calls kept in UsageLedger: updates as calls are
  // recorded and as prices change, without waiting on the CLI's own cost
  // (which is 0 for custom upstreams).

  String? _usageSessionId;
  int _usageSessionVersion = -1;
  int _usageSettingsVersion = -1;
  List<UsageCall> _usageCalls = const [];
  Map<int, TurnUsageSummary> _turnUsage = const {};

  void _syncUsageSession() {
    final id = _session?.sessionId;
    if (id == _usageSessionId) return;
    _usageSessionId = id;
    _usageSessionVersion = -1;
    _usageSettingsVersion = -1;
    _usageCalls = const [];
    _turnUsage = const {};
    if (id != null) unawaited(_loadUsageCalls(id));
  }

  Set<String>? _orchestratorChildSessionIds(String coordinatorId) {
    final runtime = _resolveOrchestratorRuntime();
    if (runtime == null) return null;
    if (runtime.sessionId != null && runtime.sessionId != coordinatorId) {
      return null;
    }
    final ids = <String>{
      for (final member in runtime.snapshot.members)
        if (member.sessionId case final sid?
            when sid.trim().isNotEmpty && sid != coordinatorId)
          sid.trim(),
    };
    return ids.isEmpty ? null : ids;
  }

  Future<void> _loadUsageCalls(String id) async {
    final ledger = UsageLedger.current;
    final version = ledger.sessionVersion(id);
    final settingsVersion = ledger.settingsVersion;
    final calls = await ledger.ofSessionCosts(
      id,
      childSessionIds: _orchestratorChildSessionIds(id),
    );
    if (!mounted || id != _usageSessionId) return;
    _usageSessionVersion = version;
    _usageSettingsVersion = settingsVersion;
    _usageCalls = calls;
    final next = _computeTurnUsage();
    if (_turnUsageChanged(_turnUsage, next)) {
      setState(() => _turnUsage = next);
    }
  }

  void _handleUsageLedgerChanged() {
    final id = _session?.sessionId;
    if (id == null) return;
    if (id != _usageSessionId) {
      _syncUsageSession();
      return;
    }
    final ledger = UsageLedger.current;
    if (ledger.settingsVersion != _usageSettingsVersion) {
      _usageSettingsVersion = ledger.settingsVersion;
      final next = _computeTurnUsage();
      if (_turnUsageChanged(_turnUsage, next)) {
        setState(() => _turnUsage = next);
      }
    }
    if (ledger.sessionVersion(id) == _usageSessionVersion) return;
    unawaited(_loadUsageCalls(id));
  }

  void _handleUsagePricesChanged() {
    if (_usageCalls.isEmpty) return;
    final next = _computeTurnUsage();
    if (_turnUsageChanged(_turnUsage, next)) {
      setState(() => _turnUsage = next);
    }
  }

  Map<int, TurnUsageSummary> _computeTurnUsage() {
    if (_usageCalls.isEmpty) return const {};
    final visibleCalls = UsageLedger.current.shown(_usageCalls);
    if (visibleCalls.isEmpty) return const {};
    final isOrchestrator = _isOrchestratorConversation;
    final indices = <int>[];
    final spans = <TurnSpan>[];
    final ends = <DateTime?>[];
    final count = _feed.itemCount;
    for (var i = 0; i < count; i++) {
      switch (_feed.itemAt(i)) {
        case final UserMessageItem msg when !msg.queued:
          // For orchestrator runs, internal peer wakeup messages stay folded
          // inside their owning top-level human turn instead of splitting the
          // time window or dropping worker usage when worked is null.
          if (isOrchestrator && msg.fromAgent != null) break;
          DateTime? wallEnd;
          if (!isOrchestrator) {
            for (var j = i + 1; j < count; j++) {
              final next = _feed.itemAt(j);
              if (next is UserMessageItem && next.fromAgent == null) break;
              if (_folds.turnEndingAt(j) == i) {
                wallEnd = _turnFinishedAt(i, j, msg);
                break;
              }
            }
          }
          indices.add(i);
          spans.add((sentAt: msg.sentAt, worked: msg.worked));
          ends.add(wallEnd);
        case AssistantTextItem(:final at?, :final worked?)
            when _folds.turnEndingAt(i) == null:
          indices.add(i);
          spans.add((sentAt: at.subtract(worked), worked: worked));
          ends.add(at);
        default:
          break;
      }
    }
    var liveIndex = _feed.isStreaming && _liveStart != null
        ? _liveStart! - 1
        : null;
    if (_feed.isStreaming && liveIndex == null && count > 0) {
      if (_feed.itemAt(count - 1) case LiveStatusItem(
        startedAt: final since?,
      )) {
        liveIndex = count - 1;
        indices.add(liveIndex);
        spans.add((sentAt: since, worked: null));
        ends.add(null);
      }
    }
    final totals = turnUsageOf(
      visibleCalls,
      spans,
      boundFinishedTurns: !isOrchestrator,
      turnEnds: isOrchestrator ? null : ends,
    );
    return {
      for (var i = 0; i < indices.length; i++)
        if (totals[i] != null &&
            (isOrchestrator ||
                spans[i].worked != null ||
                indices[i] == liveIndex))
          indices[i]: totals[i]!,
    };
  }

  static bool _turnUsageChanged(
    Map<int, TurnUsageSummary> a,
    Map<int, TurnUsageSummary> b,
  ) {
    if (a.length != b.length) return true;
    for (final MapEntry(:key, :value) in a.entries) {
      final other = b[key];
      if (other == null ||
          other.cost.text != value.cost.text ||
          other.cost.unpriced != value.cost.unpriced ||
          other.total != value.total ||
          other.workerCalls != value.workerCalls ||
          other.workerTokens != value.workerTokens) {
        return true;
      }
    }
    return false;
  }

  OrchestratorRuntime? _resolveOrchestratorRuntime() {
    if (widget.orchestratorRuntime case final explicit?) return explicit;
    final session = _session;
    if (session == null) return null;
    return session.orchestratorOrNull ??
        OrchestratorRuntimeRegistry.resolveBySession(session.sessionId);
  }

  void _syncOrchestratorBinding() {
    final runtime = _resolveOrchestratorRuntime();
    // Coordinator sessions already forward their own orchestrator updates via
    // ChatSession.notifyListeners(); only listen directly for worker sessions.
    final external =
        runtime != null && !identical(runtime, _session?.orchestratorOrNull)
        ? runtime
        : null;
    if (identical(external, _boundOrchestrator)) return;
    _boundOrchestrator?.removeListener(_handleOrchestratorChanged);
    _boundOrchestrator = external;
    _lastOrchestratorStructureRevision = external?.structureRevision ?? -1;
    _boundOrchestrator?.addListener(_handleOrchestratorChanged);
  }

  void _handleOrchestratorChanged() {
    if (!mounted) return;
    final rev = _boundOrchestrator?.structureRevision;
    if (rev != null && rev == _lastOrchestratorStructureRevision) return;
    _lastOrchestratorStructureRevision = rev ?? -1;
    setState(_refold);
  }

  /// Whether this history belongs to an orchestrated run (either the active
  /// coordinator conversation or an orchestrated member worker session).
  bool get _isOrchestratorConversation {
    if (widget.orchestratorRuntime != null || widget.orchestratorLive) {
      return true;
    }
    final runtime = _resolveOrchestratorRuntime();
    if (runtime == null) return false;
    final session = _session;
    if (session != null && identical(runtime, session.orchestratorOrNull)) {
      return runtime.isEnabled || runtime.hasActivity;
    }
    return true;
  }

  /// Whether the orchestration owning this conversation has active running
  /// members right now.
  bool get _isOrchestrationActive {
    if (widget.orchestratorLive) return true;
    final runtime = _resolveOrchestratorRuntime();
    if (runtime == null) return false;
    final session = _session;
    if (session != null && identical(runtime, session.orchestratorOrNull)) {
      return runtime.hasRunningMembers;
    }
    // Worker session participating in an orchestration: once this member has
    // been explicitly killed, treat its own conversation as stopped.
    final memberName = OrchestratorRuntimeRegistry.resolveWorkerMemberName(
      session?.sessionId,
    );
    if (memberName != null) {
      final status = runtime.snapshot.memberByNameOrSession(memberName)?.status;
      if (status == OrchestratorLiveStatus.killed) {
        return false;
      }
    }
    return runtime.hasRunningMembers;
  }

  /// Whether [index] is part of the trailing (most recent) human turn in the
  /// conversation. Peer `UserMessageItem(fromAgent: ...)` handoffs stay inside
  /// the same orchestration turn rather than starting a new human turn.
  bool _isInTrailingTurn(int index) {
    final mergePeers = _isOrchestratorConversation;
    for (var i = index + 1; i < _feed.itemCount; i++) {
      final item = _feed.itemAt(i);
      if (item is UserMessageItem && (!mergePeers || item.fromAgent == null)) {
        return false;
      }
    }
    return true;
  }

  /// The footer under item [index], when it ends a finished turn: its
  /// answer to copy, a fork from there, how fast, how long, and what it
  /// cost.
  Widget? _turnFooter(int index) {
    if (_isOrchestrationActive && _isInTrailingTurn(index)) return null;
    final prompt = _folds.turnEndingAt(index);
    if (prompt == null) return null;
    final message = _feed.itemAt(prompt);
    if (message is! UserMessageItem) return null;
    // The answer: the words after the turn's last step.
    final words = <String>[];
    final tail = _feed.itemAt(index);
    final tailFinal = tail is AssistantTextItem && tail.finalReply;
    for (var i = index; i > prompt; i--) {
      final item = _feed.itemAt(i);
      if (item is AssistantTextItem) {
        if (tailFinal && !item.finalReply) break;
        words.insert(0, item.text);
      } else if (item is! ThinkingItem) {
        break;
      }
    }
    var worked = message.worked;
    var usage = message.usage;
    final primaryLedgerUsage = _turnUsage[prompt];
    TurnUsageSummary? ledgerUsage = primaryLedgerUsage;
    if (_isOrchestratorConversation || message.fromAgent == null) {
      for (var i = prompt + 1; i <= index; i++) {
        if (_feed.itemAt(i) case UserMessageItem(
          queued: false,
          fromAgent: != null,
          worked: final extraWorked,
          usage: final extraUsage,
        )) {
          if (extraWorked != null) {
            worked = (worked ?? Duration.zero) + extraWorked;
          }
          usage = TurnUsage.merge(usage, extraUsage);
          if (!_isOrchestratorConversation) {
            if (_turnUsage[i] case final extraLedger?) {
              if (identical(ledgerUsage, primaryLedgerUsage)) {
                ledgerUsage = primaryLedgerUsage == null
                    ? TurnUsageSummary()
                    : (TurnUsageSummary()..addSummary(primaryLedgerUsage));
              }
              ledgerUsage!.addSummary(extraLedger);
            }
          }
        }
      }
    }
    return TurnFooter(
      answer: words.isEmpty ? null : words.join('\n\n'),
      onRetry: _canRetry(prompt, index)
          ? () => unawaited(_retryTurn(prompt))
          : null,
      onFork: widget.forkAfter?.call(index),
      at: _turnFinishedAt(prompt, index, message),
      worked: worked,
      usage: usage,
      cost: ledgerUsage?.cost,
      ledgerUsage: ledgerUsage,
    );
  }

  /// When the finished turn from [prompt] through [end] completed.
  DateTime? _turnFinishedAt(int prompt, int end, UserMessageItem message) {
    for (var i = end; i > prompt; i--) {
      if (_feed.itemAt(i) case AssistantTextItem(at: final at?)) {
        return at;
      }
    }
    if (_isOrchestratorConversation || message.fromAgent == null) {
      for (var i = end; i > prompt; i--) {
        if (_feed.itemAt(i) case UserMessageItem(
          queued: false,
          fromAgent: != null,
          finishedAt: final finished?,
        )) {
          return finished;
        }
      }
    }
    if (message.finishedAt case final finished?) return finished;
    if (message.sentAt case final sent?) {
      if (message.worked case final worked?) return sent.add(worked);
    }
    return null;
  }

  /// Footer under a finished [AssistantTextItem] that has no prompt-owned
  /// [TurnFooter] (e.g. an unprompted background-task follow-up reply, or an
  /// older reply whose prompt has no recorded duration): copy, fork, timestamp,
  /// and any duration, usage, or cost recorded on the reply itself.
  Widget? _standaloneFooter(int index) {
    if (_isOrchestrationActive && _isInTrailingTurn(index)) return null;
    final item = _feed.itemAt(index);
    if (item is! AssistantTextItem) return null;
    final finalized = item.finalReply || item.worked != null;
    final mergePeers = _isOrchestratorConversation;
    var hasFollowUp = false;
    for (var i = index + 1; i < _feed.itemCount; i++) {
      final next = _feed.itemAt(i);
      if (next is ThinkingItem || next is LiveStatusItem) continue;
      if (mergePeers && next is UserMessageItem && next.fromAgent != null) {
        // Intermediate commentary before a peer message is part of the same
        // ongoing team turn — suppress duplicate footers.
        return null;
      }
      if (next is AssistantTextItem) {
        if (next.worked == null) {
          // Consecutive assistant prose belongs to the same reply; show the
          // footer only under its last item.
          return null;
        }
        // The next item carries its own unprompted turn stats, so it starts a
        // separate follow-up reply.
        if (!finalized) return null;
        hasFollowUp = true;
        break;
      }
      if (next is UserMessageItem ||
          next is KernelSwitchItem ||
          (next is NoticeItem && next.kind == NoticeKind.compaction)) {
        break;
      }
      // Mid-turn commentary before a tool call has no footer unless this reply
      // was finalized before later unprompted work.
      if (!finalized) return null;
      hasFollowUp = true;
      break;
    }
    if (!hasFollowUp && _feed.isStreaming && _isLive(index)) return null;
    final words = <String>[];
    for (var i = index; i >= 0; i--) {
      if (i < index && _folds.turnEndingAt(i) != null) break;
      final current = _feed.itemAt(i);
      if (current is AssistantTextItem) {
        if (i < index && current.worked != null) break;
        if (current.text.isNotEmpty) words.insert(0, current.text);
      } else if (current is! ThinkingItem) {
        break;
      }
    }
    final answer = words.isEmpty ? null : words.join('\n\n');
    final onFork = widget.forkAfter?.call(index);
    if (answer == null &&
        onFork == null &&
        item.at == null &&
        item.worked == null &&
        item.usage == null) {
      return null;
    }
    return TurnFooter(
      answer: answer,
      onFork: onFork,
      at: item.at,
      worked: item.worked,
      usage: item.usage,
      cost: _turnUsage[index]?.cost,
      ledgerUsage: _turnUsage[index],
    );
  }

  /// Whether the turn begun by the message at [prompt] and ending at
  /// [index] can be run again ([_retryTurn]): the conversation's last, done
  /// with, stopped or ended on an error (#1251).
  bool _canRetry(int prompt, int index) {
    final feed = _feed;
    if (feed is! ChatSession || !feed.canEditMessages || feed.isStreaming) {
      return false;
    }
    for (var i = index + 1; i < feed.itemCount; i++) {
      if (feed.itemAt(i) is UserMessageItem) return false;
    }
    if (feed.lastTurnInterrupted) return true;
    for (var i = prompt + 1; i <= index; i++) {
      if (feed.itemAt(i) case NoticeItem(kind: NoticeKind.error)) return true;
    }
    return false;
  }

  /// Runs the turn begun by the message at [prompt] again, the message as
  /// sent: as if edited and sent unchanged, without a message to say go on.
  Future<void> _retryTurn(int prompt) async {
    final feed = _feed;
    if (feed is! ChatSession || _askingRewind) return;
    final message = feed.itemAt(prompt);
    if (message is! UserMessageItem) return;
    _askingRewind = true;
    final bool? revertFiles;
    try {
      revertFiles = await askRewindFiles(
        context,
        () => feed.rewindPlanAt(prompt),
      );
    } finally {
      _askingRewind = false;
    }
    if (revertFiles == null || !mounted || feed.isStreaming) return;
    setState(() {
      // Everything after the message is replaced; so are its steps.
      _expanded.removeWhere((i, _) => i > prompt);
      _foldOpen.removeWhere((key, _) => key.$2 > prompt);
      _unfoldedTurns.clear();
    });
    feed.editMessage(
      prompt,
      ComposerMessage(text: message.text, images: message.images),
      from: UserPlace.computer,
      revertFiles: revertFiles,
    );
  }

  /// Rewinds the conversation to before the user message at [index],
  /// without sending it; null where it cannot.
  VoidCallback? _rewindAt(int index) {
    if (!_feed.canEditMessages || index < 0 || index >= _feed.itemCount) {
      return null;
    }
    final item = _feed.itemAt(index);
    if (item is! UserMessageItem || item.queued || item.fromAgent != null) {
      return null;
    }
    return () => unawaited(_rewindToMessage(index));
  }

  /// Resolves a previously snapshotted rewind target after an async dialog,
  /// returning null if the message disappeared, changed, or became queued.
  int? _resolveRewindTarget(
    ChatSession feed, {
    required int originalIndex,
    required String? targetId,
    required UserMessageItem snapshot,
    required int userOrdinal,
  }) {
    bool matches(UserMessageItem item) =>
        !item.queued &&
        item.fromAgent == null &&
        item.text == snapshot.text &&
        listEquals(item.images, snapshot.images);

    if (targetId != null) {
      final at = feed.indexOfItem(targetId);
      if (at == null || at < 0 || at >= feed.itemCount) return null;
      final current = feed.itemAt(at);
      return current is UserMessageItem && matches(current) ? at : null;
    }
    if (originalIndex < 0 ||
        originalIndex >= feed.itemCount ||
        feed.itemIdAt(originalIndex) != null) {
      return null;
    }
    final current = feed.itemAt(originalIndex);
    if (current is! UserMessageItem || !matches(current)) return null;
    var ordinal = 0;
    for (var i = 0; i < originalIndex; i++) {
      if (feed.itemAt(i) is UserMessageItem) ordinal++;
    }
    return ordinal == userOrdinal ? originalIndex : null;
  }

  /// Rewinds the conversation to before the user message at [index]
  /// without sending it: asks about the files and whether to go ahead,
  /// drops it and everything after, and puts it back in the composer.
  Future<void> _rewindToMessage(int index) async {
    final feed = _feed;
    if (feed is! ChatSession || _askingRewind || !feed.canEditMessages) return;
    if (index < 0 || index >= feed.itemCount) return;
    final initial = feed.itemAt(index);
    if (initial is! UserMessageItem ||
        initial.queued ||
        initial.fromAgent != null) {
      return;
    }
    final targetId = feed.itemIdAt(index);
    var userOrdinal = 0;
    if (targetId == null) {
      for (var i = 0; i < index; i++) {
        if (feed.itemAt(i) is UserMessageItem) userOrdinal++;
      }
    }
    _askingRewind = true;
    try {
      final revertFiles = await askRewindFiles(
        context,
        () {
          final at = _resolveRewindTarget(
            feed,
            originalIndex: index,
            targetId: targetId,
            snapshot: initial,
            userOrdinal: userOrdinal,
          );
          return at == null ? Future.value(const []) : feed.rewindPlanAt(at);
        },
        sending: false,
        confirm: (revert, hasFiles) async {
          if (!mounted) return false;
          final l10n = context.l10n;
          final result = await showIdeInputDialog(
            context,
            message: l10n.rewindHereConfirmTitle,
            detail: [
              l10n.rewindHereConfirmDetail,
              if (hasFiles)
                revert ? l10n.rewindHereRevertFiles : l10n.rewindHereKeepFiles,
            ].join('\n\n'),
            buttons: [l10n.chatRewindToMessage],
            type: IdeDialogType.question,
          );
          return result != null && result.button >= 0;
        },
      );
      if (revertFiles == null || !mounted || !identical(_feed, feed)) return;
      final resolved = _resolveRewindTarget(
        feed,
        originalIndex: index,
        targetId: targetId,
        snapshot: initial,
        userOrdinal: userOrdinal,
      );
      final message = resolved == null
          ? null
          : await feed.rewindToMessage(resolved, rewindFiles: revertFiles);
      if (message == null || resolved == null) {
        if (mounted && identical(_feed, feed)) {
          await showIdeDialog(
            context,
            type: IdeDialogType.warning,
            message: context.l10n.rewindHereFailed,
            buttons: const [],
            cancel: context.l10n.commonOk,
          );
        }
        return;
      }
      _editDrafts[feed]?.removeWhere((i, _) => i >= resolved);
      if (_editDrafts[feed]?.isEmpty ?? false) _editDrafts[feed] = null;
      if (mounted && identical(_feed, feed)) {
        setState(() {
          // Everything from the message on is gone; so are its steps.
          _expanded.removeWhere((i, _) => i >= resolved);
          _foldOpen.removeWhere((key, _) => key.$2 >= resolved);
          _unfoldedTurns.clear();
          if (_pinnedUserIndex case final p? when p >= resolved) {
            _pinnedUserIndex = null;
          }
          if (_editingIndex case final editing? when editing >= resolved) {
            feed.editing = null;
            _editingIndex = _editingBaseline = _closingIndex = null;
            _setEditorRevealValueSilent(1);
            _clearEditorScrollTracking();
            _syncEditNotifiers(silent: true);
          }
        });
      }
      feed.draft.restore(message.text, message.images);
    } finally {
      _askingRewind = false;
    }
  }

  /// Under the status row of the turn under way, the last of all, whether
  /// the row shows or not: how long the turn has taken, how fast the model
  /// writes, live cost, and the tokens so far.
  Widget? _liveFooter(int index) {
    if (!_feed.isStreaming || index != _feed.itemCount - 1) return null;
    final liveUsage = _liveStart != null
        ? _turnUsage[_liveStart! - 1]
        : _turnUsage[index];
    return switch (_feed.itemAt(index)) {
      LiveStatusItem(:final output, :final startedAt)
          when startedAt != null ||
              (output?.tokens ?? 0) > 0 ||
              (liveUsage?.total ?? 0) > 0 =>
        TurnFooter(
          key: _liveFooterKey,
          live: output ?? const TurnOutput(tokens: 0),
          since: startedAt,
          cost: liveUsage?.cost,
          ledgerUsage: liveUsage,
        ),
      _ => null,
    };
  }

  /// The work fold of the last turn, if it folds.
  StepFold? _lastTurnWork() {
    for (var index = _feed.itemCount - 1; index >= 0; index--) {
      if (_folds.workAt(index) case final fold?) return fold;
      if (_feed.itemAt(index) is UserMessageItem) return null;
    }
    return null;
  }

  /// Row [index] as composer markdown when it is a user message carrying
  /// embeds (images, code refs, pastes, stashes, tokens), for copying unbuilt
  /// rows without losing their rich tags; null for plain rows.
  String? _richTextOf(int index) {
    final row = _rowAt(index);
    if (!row.item) return null;
    final item = _shownAt(index);
    if (item is! UserMessageItem) return null;
    final byNumber = {for (final image in item.images) ?image.number: image};
    var content = composerContentFromText(
      item.text,
      ComposerVocabulary.read(context),
      images: byNumber.keys.toSet(),
    );
    final tagged = {
      for (final (:embed, start: _, end: _) in composerEmbedsIn(content))
        if (embed.type == ComposerImageEmbed.type)
          ComposerImageEmbed.decode(embed.data),
    };
    final untagged = [
      for (final (i, image) in item.images.indexed)
        if (!tagged.contains(image.number)) (image.number ?? i + 1, image),
    ];
    final images = {
      ...byNumber,
      for (final (number, image) in untagged) number: image,
    };
    if (untagged.isNotEmpty) {
      final extra = [
        for (final (number, _) in untagged) ComposerImageEmbed.of(number).atom,
      ].join(' ');
      content = content.isEmpty ? extra : '$content $extra';
    }
    if (!content.contains(MdAtoms.open)) return null;
    final scope = FileOpenScope.find(context);
    final localRoot = scope != null && scope.local ? scope.root : null;
    final encoded = encodeComposerCopy(
      content,
      images: images,
      root: localRoot,
    );
    final body = item.fromAgent == null
        ? encoded
        : '${item.fromAgent}: $encoded';
    final l10n = context.l10n;
    return [
      if (row.work case StepFold(:final worked?) && final fold)
        () {
          final summary = _summaryOf(fold);
          return WorkFoldLine.text(
            worked,
            summary.edits,
            tally: !_verboseSteps || _isFoldOpen(fold) ? null : summary.tally,
            l10n: l10n,
            stopped: fold.stopped,
          );
        }(),
      if (row.steps case final fold?)
        StepsFoldLine.text(
          _summaryOf(fold).tally,
          l10n: l10n,
          compact: !_verboseSteps,
        ),
      body,
    ].where((text) => text.isNotEmpty).join('\n');
  }

  /// Row [index] as text, as it shows: the lines of the folds it begins,
  /// and its item unless folded away.
  String _plainTextOf(int index) {
    final item = _shownAt(index);
    final row = _rowAt(index);
    final l10n = context.l10n;
    return [
      if (row.work case StepFold(:final worked?) && final fold)
        () {
          final summary = _summaryOf(fold);
          return WorkFoldLine.text(
            worked,
            summary.edits,
            tally: !_verboseSteps || _isFoldOpen(fold) ? null : summary.tally,
            l10n: l10n,
            stopped: fold.stopped,
          );
        }(),
      if (row.steps case final fold?)
        StepsFoldLine.text(
          _summaryOf(fold).tally,
          l10n: l10n,
          compact: !_verboseSteps,
        ),
      if (row.item)
        chatItemCopyText(item, expanded: _isExpanded(index), l10n: l10n),
    ].where((text) => text.isNotEmpty).join('\n');
  }

  // --- Motion --------------------------------------------------------------
  //
  // An item grows or shrinks smoothly when the user changes it (a node
  // expanded, a message edited), and at once otherwise: streamed text must
  // not lag behind, nor the list's hold on its bottom.

  static const _motionDuration = Duration(milliseconds: 220);
  static const _motionCurve = Curves.easeOutCubic;

  /// Per item, how many times the user has changed it: each time, its
  /// next change of height animates (see [_HeightMotion]).
  final Map<int, int> _motions = {};

  /// Animates item [index]'s next change of height (unless motion is
  /// turned down).
  void _animateItem(int index) {
    if (MediaQuery.disableAnimationsOf(context)) return;
    _motions[index] = (_motions[index] ?? 0) + 1;
  }

  /// The editor opening: its placeholder grows from the message's height
  /// to the editor's, and the editor shows as much of itself as it does.
  late final AnimationController _editorReveal = AnimationController(
    vsync: this,
    duration: _motionDuration,
    value: 1,
  )..addStatusListener(_handleEditorRevealStatus);

  /// Suppresses listener notifications while syncing edit state during
  /// `initState`, `didUpdateWidget`, or an enclosing full `setState`.
  bool _syncingEditSilent = false;

  void _setEditorRevealValueSilent(double value) {
    final wasSilent = _syncingEditSilent;
    _syncingEditSilent = true;
    try {
      _editorReveal.stop();
      _editorReveal.value = value;
    } finally {
      _syncingEditSilent = wasSilent;
    }
  }

  void _handleEditorRevealStatus(AnimationStatus status) {
    if (!mounted || _syncingEditSilent) return;
    final morphing = _computeEditorMorphing();
    if (_editorMorphing.value != morphing) {
      _editorMorphing.value = morphing;
    }
  }

  bool _computeEditorMorphing() => _editingIndex != null && _editorFrom != null
      ? !_editorReveal.isCompleted
      : _closingIndex != null;

  void _syncEditNotifiers({bool silent = false}) {
    final next = (
      editingIndex: _editingIndex,
      closingIndex: _closingIndex,
      composerToken: _editingIndex == null && _closingIndex == null
          ? null
          : _editComposerKey,
    );
    final morphing = _computeEditorMorphing();
    if (silent) {
      _editState.setSilent(next);
      _editorMorphing.setSilent(morphing);
    } else {
      _editState.value = next;
      _editorMorphing.value = morphing;
    }
  }

  /// Whether the editor is kept in view during layout as it opens or grows:
  /// cleared once it has settled in view, or as soon as the user scrolls.
  bool _revealEditor = false;

  /// Distance from the bubble's bottom to the viewport's bottom when editing
  /// began: used during opening so a message with room below expands downward,
  /// while one near the bottom anchors its bottom edge and expands upward.
  double? _editorOpenBottomGap;

  /// Whether [_SizeReporter] has reported the opened editor's initial height.
  bool _editorHeightMeasured = false;

  /// Whether the current editor opened upward (anchored at its bottom edge),
  /// so closing it mirrors the motion downward from the same bottom edge.
  bool _editorOpenedUpward = false;

  /// While an upward-opened editor closes, the row whose bottom edge stays
  /// anchored at [_closingBottomGap] from the viewport's bottom.
  int? _closingAnchorIndex;
  double? _closingBottomGap;

  /// Whether to re-enable bottom following once the close animation finishes.
  bool _followAfterClose = false;

  /// The message's height, where the placeholder grows from.
  double _editorFromHeight = 0;

  /// The message's frame, which the editor's grows from; none if it was not
  /// on screen.
  UserMessageFrame? _editorFrom;

  /// The placeholder's height now, opening or open.
  double get _editorShownHeight =>
      lerpDouble(_editorFromHeight, _editorHeight, _editorOpened)!;

  /// How far the editor has opened (curved), 1 open.
  double get _editorOpened => _editorReveal.isCompleted
      ? 1
      : _motionCurve.transform(_editorReveal.value);

  /// The editor closed, its frame shrinking back into the message's, from
  /// as far as it had opened ([_closingFrom]); the message at [_closingIndex]
  /// is back in the list, under it. Gone once there.
  late final AnimationController _editorClose =
      AnimationController(vsync: this, duration: _motionDuration)
        ..addStatusListener((status) {
          if (status.isCompleted && _closingIndex != null) {
            _closingIndex = null;
            _syncEditNotifiers();
            _finishClosingAfterMotion();
          }
        });
  int? _closingIndex;
  double _closingFrom = 1;

  /// The user message open for editing, if any, and the text it started
  /// from. The editor lives above the list (see [_buildEditorLayer]); the
  /// list holds a placeholder of its height. Where messages cannot be
  /// edited (e.g. a subagent's), it opens read only, in a viewer in the
  /// editor's place ([_viewerScroll] scrolling it).
  int? _editingIndex;
  String _editingText = '';
  List<ImageAttachment> _editingImages = const [];
  ({String content, List<ImageAttachment> images})? _editingBaseline;
  final GlobalKey _editorPlaceholderKey = GlobalKey();

  /// The status row's, kept as the items before it grow in number: it
  /// goes on where it was rather than start over.
  final GlobalKey _statusKey = GlobalKey();

  /// The live turn footer's, kept as steps are appended above [LiveStatusItem]
  /// so [RollingText] digits roll smoothly rather than remounting every step.
  final GlobalKey _liveFooterKey = GlobalKey();

  // --- Items coming in -----------------------------------------------------
  //
  // In a live turn, an item comes in fading (see [_Appear]); where it takes
  // the place of the status row showing, the row fades out there, over it,
  // rather than drop below it and fold: the one gives way to the other.

  /// The items but the status row, and whether that showed, as last seen.
  int _seenItems = 0;
  bool _statusShown = false;

  /// Items come in a live turn, until they have faded in.
  final Set<int> _appearing = {};

  /// The item the showing status row gave way to, while the row fades out
  /// over it.
  int? _handoffIndex;
  late final AnimationController _handoff =
      AnimationController(vsync: this, duration: _motionDuration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && _handoffIndex != null) {
            setState(() => _handoffIndex = null);
          }
        });

  int get _contentCount {
    final count = _feed.itemCount;
    return count > 0 && _feed.itemAt(count - 1) is LiveStatusItem
        ? count - 1
        : count;
  }

  bool get _statusShowing {
    final count = _feed.itemCount;
    return count > 0 &&
        switch (_feed.itemAt(count - 1)) {
          LiveStatusItem(:final visible) => visible,
          _ => false,
        };
  }

  void _seeItems() {
    _itemCountSeen = _feed.itemCount;
    _userSendSeqSeen = _session?.userSendSeq ?? 0;
    _seenItems = _contentCount;
    _statusShown = _statusShowing;
    _appearing.clear();
    _endHandoff();
  }

  void _endHandoff() {
    _handoff.stop();
    _handoffIndex = null;
  }

  /// Marks the items come since last seen, in a live turn, to fade in, and
  /// hands the status row over to the first of them.
  void _itemsCame() {
    final count = _contentCount;
    final statusShown = _statusShowing;
    _appearing.removeWhere((index) => index >= count);
    if (count > _seenItems &&
        _feed.isStreaming &&
        !MediaQuery.disableAnimationsOf(context)) {
      for (var index = _seenItems; index < count; index++) {
        // The user's own messages are in place as they are sent.
        if (_feed.itemAt(index) is! UserMessageItem) _appearing.add(index);
      }
      if (_statusShown &&
          !statusShown &&
          _appearing.contains(_seenItems) &&
          !_isHidden(_seenItems)) {
        _handoffIndex = _seenItems;
        _handoff.forward(from: 0);
      }
    }
    // Showing again, or gone, it is in its place.
    if (_handoffIndex case final index?
        when statusShown || index >= count || !_feed.isStreaming) {
      _endHandoff();
    }
    _seenItems = count;
    _statusShown = statusShown;
  }

  // --- Words streaming in --------------------------------------------------
  //
  // Most of a turn's changes are a few more characters in its last item, or
  // its status row's time and tokens: many a second, from each session
  // streaming. Shown one by one, a long conversation's view is built anew
  // for each, and a dozen at once take the frames from everything else.
  // Such changes show together, at most every [_wordsGap]; the first after
  // a pause at once. An item coming or going, the status row showing or
  // not, a turn starting or ending, the earlier history coming: at once,
  // as before (items fade in, the status row hands over to them, and a
  // sent message's reply stops at its start, from what each change shows).
  // What came meanwhile is in the feed already: only showing it waits.

  /// The least time between showings of streamed words: while watched (at
  /// the end of the conversation in a visible window), and otherwise (scrolled
  /// up or hidden).
  static const _wordsGap = Duration(milliseconds: 66);
  static const _wordsGapUnwatched = Duration(milliseconds: 250);

  /// Running from the last showing of streamed words until the next may
  /// come; [_wordsWaiting] when words came meanwhile, to show at its end.
  Timer? _wordsCooldown;
  bool _wordsWaiting = false;

  /// The feed's items, as last seen: a change that keeps their number
  /// (and the status row as it was) only streams words.
  int _itemCountSeen = 0;

  /// Monotonic count of direct user sends already seen on [_session]
  /// (excludes `<agent-message>` wakeups, edits, and queued promotion).
  int _userSendSeqSeen = 0;

  bool get _watched =>
      _atBottom &&
      switch (SchedulerBinding.instance.lifecycleState) {
        null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => false,
      };

  /// Shows a change at once; streamed words waiting show with it.
  void _showNow() {
    _wordsWaiting = false;
    setState(() {});
  }

  /// Shows streamed words now, or at the end of the cooldown under way.
  void _showWords() {
    if (_wordsCooldown != null) {
      _wordsWaiting = true;
      return;
    }
    setState(() {});
    _wordsCooldown = Timer(
      _watched ? _wordsGap : _wordsGapUnwatched,
      _wordsCooledDown,
    );
  }

  void _wordsCooledDown() {
    _wordsCooldown = null;
    if (!mounted || !_wordsWaiting) return;
    _wordsWaiting = false;
    _showWords();
  }

  double _editorHeight = 0;
  final _SilentValueNotifier<double> _editorHeightNotifier =
      _SilentValueNotifier(0);
  final _SilentValueNotifier<_EditViewState> _editState = _SilentValueNotifier((
    editingIndex: null,
    closingIndex: null,
    composerToken: null,
  ));
  final _SilentValueNotifier<bool> _editorMorphing = _SilentValueNotifier(
    false,
  );
  final Object _editorTapRegion = Object();
  GlobalKey<ChatComposerState> _editComposerKey = GlobalKey();
  final ScrollController _viewerScroll = ScrollController();

  /// Pinged when the placeholder may have moved without a scroll.
  final ValueNotifier<int> _editorMoved = ValueNotifier(0);

  /// User messages with a copy ready to stick to the top: the one of the
  /// turn at the top of the view, and every one laid out, any of which the
  /// next scroll may bring there. The copy of the turn at the top shows once
  /// its message has scrolled past (see [_stickyTop]).
  Set<int> _stickyIndices = const {};
  bool _stickyUpdateScheduled = false;
  final Map<int, GlobalKey> _stickyKeys = {};

  /// The current press started in the message editor: it takes focus
  /// itself, the history must not.
  bool _pressInEditor = false;

  /// The press went to a sticky copy of a message, over the list.
  bool _pressOnSticky = false;

  /// The press went to the minimap, beside the list.
  bool _pressOnMinimap = false;

  /// The press went to the bar over the selection (see [_placeBubbleBy]).
  bool _pressOnBubble = false;

  /// The last press in the history, which [_handlePointerDown] saw (and,
  /// selecting, gave a bar of its own): not one outside the bar's to take
  /// that away again (see [_buildBubble]).
  int? _historyPress;

  // --- Scrubbing ---------------------------------------------------------------
  //
  // The minimap's glass or the bar's thumb dragged: each frame a jump to rows
  // not built yet. The list builds none ahead of the view meanwhile (it
  // would build three views' worth a frame, for nothing: the next frame is
  // somewhere else); after, it builds them again by steps.

  /// How far past the view, either side, the list builds rows ahead.
  static const _cacheExtent = 900.0;
  double _cache = _cacheExtent;
  bool _scrubbing = false;
  Timer? _scrubEnded;

  void _scrub(bool on) {
    _scrubEnded?.cancel();
    if (on) {
      _scrubbing = true;
      if (_cache != 0) setState(() => _cache = 0);
      return;
    }
    if (!_scrubbing) return;
    _scrubbing = false;
    _scrubEnded = Timer(const Duration(milliseconds: 150), _buildAhead);
  }

  /// A third of [_cacheExtent] more each frame, until all of it.
  void _buildAhead() {
    if (!mounted || _scrubbing || _cache >= _cacheExtent) return;
    setState(() => _cache = math.min(_cacheExtent, _cache + _cacheExtent / 3));
    SchedulerBinding.instance.addPostFrameCallback((_) => _buildAhead());
  }

  /// Where a press that selects the list's text went down, while held.
  Offset? _dragFrom;
  bool _isPointerInside = false;
  bool _shownAtBottom = true;

  /// Content extends below the viewport, so the bottom fade is needed. Unlike
  /// [_atBottom] this has no tolerance: a few pixels of overflow still show.
  bool _contentBelow = false;
  bool _contentAbove = false;

  /// The devices with a button held down in the list (drag, scrollbar), by
  /// [PointerEvent.device]. Held, or a wheel event just arrived: only then
  /// does a scroll change whether we stick to the bottom.
  final Set<int> _pressedDevices = {};
  int get _pointersDown => _pressedDevices.length;

  /// The conversation's selection: the one copy of it (see
  /// [ChatSelectionController]).
  late final ChatSelectionController _selection = ChatSelectionController(
    plainTextOf: _plainTextOf,
    richTextOf: _richTextOf,
    itemCount: () => _feed.itemCount,
  );
  bool _reselectScheduled = false;

  /// What the text in the list registers with: nothing comes of it (see
  /// [ChatSelectionController]).
  final _inertSelection = StaticSelectionContainerDelegate();

  /// Scrolls the list while a drag selection is held past its edge.
  Ticker? _autoScroll;
  Duration _autoScrolled = Duration.zero;

  final GlobalKey _listKey = GlobalKey();
  final ListController _listController = ListController();
  DateTime _lastWheel = DateTime(0);

  ChatFeed get _feed => widget.feed;
  bool get _atBottom => _scrollController.anchored;

  // --- Find ------------------------------------------------------------------

  final ChatFind _find = ChatFind();
  bool _findShown = false;

  /// The last of [ChatFind.reveals] seen.
  int _findReveals = 0;

  void _findChanged() {
    if (_find.visible != _findShown) {
      _findShown = _find.visible;
      if (!_findShown) widget.onFindClosed?.call();
    }
    if (_find.reveals == _findReveals) return;
    _findReveals = _find.reveals;
    final match = _find.currentMatch;
    if (match == null) return;
    if (match.isEarlier) {
      final session = _session;
      if (session != null && session.hasEarlierHistory) {
        _find.expectingEarlier(match);
        unawaited(session.loadUntil(match.promptUuid!));
      }
      return;
    }
    final index = match.item;
    _setAnchored(false);
    if (_isHidden(index)) {
      final folds = [?_folds.workAt(index), ?_folds.stepsAt(index)];
      setState(() {
        for (final fold in folds) {
          _foldOpen[fold.key] = true;
        }
      });
    } else if (_listController.isAttached) {
      // In view, its marks bring the match into view themselves.
      if (_listController.visibleRange case (final first, final last)
          when index >= _itemOfRow(first) && index <= _itemOfRow(last)) {
        return;
      }
    }
    // Brought near, its marks bring the match into view once built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _seek(index, match.fraction);
    });
  }

  @override
  void initState() {
    super.initState();
    _scrollController
      ..laidOut = _keepLaidOut
      ..stopAt = _replyStart
      ..pinTo = _pinnedTurnTop;
    _find
      ..feed = _feed
      ..addListener(_findChanged);
    _scrollController.addListener(_handleScroll);
    _feed.addListener(_handleSessionChanged);
    _selection.addListener(_selectionChanged);
    _statusIndex = _lastStatusIndex();
    UserMessageStyle.current.addListener(_handleStyleChanged);
    MessageTimes.shown.addListener(_handleStyleChanged);
    ChatVerboseSteps.enabled.addListener(_handleVerboseChanged);
    ChatMinimap.side.addListener(_handleStyleChanged);
    ChatWordWrap.on.addListener(_handleWordWrapChanged);
    UsageLedger.current.addListener(_handleUsageLedgerChanged);
    UsagePrices.current.addListener(_handleUsagePricesChanged);
    // Its size, for a slow frame's line in the event log.
    FrameWatch.notes[this] = _frameNote;
    _wasLive = _feed.isStreaming;
    _prependedSeen = _session?.prependedCount ?? 0;
    _long = _longFeeds[_feed] ?? false;
    _syncOrchestratorBinding();
    _refold();
    _syncUsageSession();
    _seeItems();
    _resumeEditing();
    _goBack();
  }

  /// What a slow frame's line says of it: its items, and what only a live
  /// session holds (subagents' tasks at work, their own conversations).
  String _frameNote() {
    var subagents = 0;
    void count(List<ChatItem> children) {
      subagents += children.length;
      for (final child in children) {
        if (child is AgentItem) count(child.children);
      }
    }

    for (var index = 0; index < _feed.itemCount; index++) {
      if (_feed.itemAt(index) case AgentItem(:final children)) count(children);
    }
    final running = [
      for (final task in _session?.tasks ?? const [])
        if (task.status == CommandStatus.running) task,
    ].length;
    return [
      '${_feed.itemCount} items',
      if (_feed.isStreaming) 'streaming',
      if (running > 0) '$running tasks running',
      if (subagents > 0) '$subagents in subagents',
    ].join(', ');
  }

  /// The row shown first, as last scrolled to while not at the end (see
  /// [_firstShown]): kept as where the history was left.
  ({int index, double above})? _shownFirst;
  bool _shownFirstScheduled = false;

  /// Notes where [feed] is left: none at its end.
  void _noteLeft(ChatFeed feed) {
    final shown = _shownFirst;
    _leftAt[feed] = _atBottom || shown == null
        ? null
        : (
            index: shown.index,
            above: shown.above,
            prepended: _session?.prependedCount ?? 0,
            expanded: {..._expanded},
            folds: {..._foldOpen},
            unfolded: {..._unfoldedTurns},
          );
  }

  /// Back where [_feed] was left, if read up from its end (see [_leftAt]):
  /// its rows moved on by the earlier history read since.
  void _goBack() {
    final left = _leftAt[_feed];
    if (left == null) return;
    final moved = math.max(0, (_session?.prependedCount ?? 0) - left.prepended);
    _expanded.addAll({
      for (final MapEntry(:key, :value) in left.expanded.entries)
        key + moved: value,
    });
    _foldOpen.addAll({
      for (final MapEntry(key: (kind, start), :value) in left.folds.entries)
        (kind, start + moved): value,
    });
    _unfoldedTurns.addAll({for (final start in left.unfolded) start + moved});
    final index = left.index + moved;
    if (index >= _feed.itemCount) return;
    _scrollController.anchored = false;
    _shownAtBottom = false;
    _shownFirst = (index: index, above: left.above);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keepAt(index, left.above);
    });
  }

  /// Opens the editor again on the message it was left open on, with what
  /// was typed in it.
  void _resumeEditing() {
    final editing = _feed.editing;
    if (editing == null) return;
    if (editing.index >= _feed.itemCount ||
        _feed.itemAt(editing.index) is! UserMessageItem) {
      _feed.editing = null;
      return;
    }
    final item = _feed.itemAt(editing.index) as UserMessageItem;
    _editingIndex = editing.index;
    _editingText = item.text;
    _editingImages = item.images;
    _editingBaseline = null;
    _editorFrom = null;
    _setEditorRevealValueSilent(1);
    if (_editDrafts[_feed]?[editing.index] case final saved?
        when saved.initialContent != null && saved.initialImages != null) {
      _editingBaseline = (
        content: saved.initialContent!,
        images: saved.initialImages!,
      );
    }
    _syncEditNotifiers(silent: true);
  }

  @override
  void didUpdateWidget(ChatHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      _long = _longFeeds[widget.feed] ?? false;
      _noteLeft(oldWidget.feed);
      _shownFirst = null;
      if (oldWidget.feed case final ChatSession s when s.isDisposed) {
        // Already disposed before unmount/swap.
      } else {
        _saveCurrentEditDraft(feed: oldWidget.feed, resetCleanDraft: true);
        oldWidget.feed.removeListener(_handleSessionChanged);
      }
      widget.feed.addListener(_handleSessionChanged);
      _statusIndex = _lastStatusIndex();
      _find.feed = widget.feed;
      // Another conversation: what was selected was in the one before.
      _selection.clear();
      _resetBubbleImageState();
      _stickyKeys.clear();
      _stickyIndices = const {};
      _editingIndex = null;
      _editingBaseline = null;
      _closingIndex = null;
      _editorFrom = null;
      _editorHeight = 0;
      _editorFromHeight = 0;
      _editorHeightNotifier.setSilent(0);
      _setEditorRevealValueSilent(1);
      _clearEditorScrollTracking();
      _syncEditNotifiers(silent: true);
      _foldOpen.clear();
      _foldSummaries.clear();
      _liveFoldSummaries.clear();
      _unfoldedTurns.clear();
      // Another conversation's rows: the list takes them as it finds them.
      _rows = const [];
      _leaving.clear();
      _entering.clear();
      _wasLive = widget.feed.isStreaming;
      _pinnedUserIndex = null;
      _usageSessionId = null;
      _usageSessionVersion = -1;
      _usageCalls = const [];
      _turnUsage = const {};
      _syncOrchestratorBinding();
      _refold();
      _syncUsageSession();
      _prependedSeen = _session?.prependedCount ?? 0;
      _seeItems();
      _resumeEditing();
      _goBack();
    } else if (oldWidget.orchestratorRuntime != widget.orchestratorRuntime ||
        oldWidget.orchestratorLive != widget.orchestratorLive) {
      _syncOrchestratorBinding();
      _refold();
    }
  }

  // --- Keys ------------------------------------------------------------------
  //
  // Focused (a click in it, or Focus Chat List), the list's keybindings
  // scroll it: by the steps Flutter's own scroll keys take.

  @override
  Object? chatContextKey(String key) => switch (key) {
    'listFocus' => _selectionFocusNode.hasPrimaryFocus,
    _ => null,
  };

  @override
  Map<String, VoidCallback> get chatCommands => {
    'list.focusDown': () => _scrollBy(_lineStep),
    'list.focusUp': () => _scrollBy(-_lineStep),
    'list.focusPageDown': () => _scrollBy(_pageStep),
    'list.focusPageUp': () => _scrollBy(-_pageStep),
    'list.focusFirst': () => _scrollBy(double.negativeInfinity),
    'list.focusLast': _jumpToBottom,
  };

  static const _lineStep = 50.0;
  double get _pageStep => _scrollController.hasClients
      ? _scrollController.position.viewportDimension * 0.8
      : 0;

  /// Scrolls by [delta], to either end at most: held to the bottom there.
  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    _clearEditorScrollTracking();
    final position =
        _scrollController.position as _BottomAnchoredScrollPosition;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target >= position.bottomPixels - 1) {
      _jumpToBottom();
      return;
    }
    _setAnchored(false);
    position.jumpTo(target);
  }

  static const Map<ShortcutActivator, Intent> _selectionShortcuts = {
    SingleActivator(LogicalKeyboardKey.keyA, meta: true): SelectAllTextIntent(
      SelectionChangedCause.keyboard,
    ),
    SingleActivator(LogicalKeyboardKey.keyA, control: true):
        SelectAllTextIntent(SelectionChangedCause.keyboard),
    SingleActivator(LogicalKeyboardKey.keyC, meta: true):
        CopySelectionTextIntent.copy,
    SingleActivator(LogicalKeyboardKey.keyC, control: true):
        CopySelectionTextIntent.copy,
  };

  @override
  void deactivate() {
    if (_editingIndex case final index?) _captureEditBaseline(index);
    super.deactivate();
  }

  @override
  void dispose() {
    FrameWatch.notes.remove(this);
    _noteLeft(_feed);
    _steady.dispose();
    _wordsCooldown?.cancel();
    if (_feed case final ChatSession s when s.isDisposed) {
      // Already disposed before unmount.
    } else {
      _saveCurrentEditDraft(feed: _feed, resetCleanDraft: true);
      _feed.removeListener(_handleSessionChanged);
    }
    _boundOrchestrator?.removeListener(_handleOrchestratorChanged);
    _boundOrchestrator = null;
    _lastOrchestratorStructureRevision = -1;
    _find
      ..removeListener(_findChanged)
      ..dispose();
    UserMessageStyle.current.removeListener(_handleStyleChanged);
    MessageTimes.shown.removeListener(_handleStyleChanged);
    ChatVerboseSteps.enabled.removeListener(_handleVerboseChanged);
    ChatMinimap.side.removeListener(_handleStyleChanged);
    ChatWordWrap.on.removeListener(_handleWordWrapChanged);
    UsageLedger.current.removeListener(_handleUsageLedgerChanged);
    UsagePrices.current.removeListener(_handleUsagePricesChanged);
    _scrubEnded?.cancel();
    _leavingDone?.cancel();
    _autoScroll?.dispose();
    _letGo();
    _editorMoved.dispose();
    _editorHeightNotifier.dispose();
    _editState.dispose();
    _editorMorphing.dispose();
    _editorReveal.dispose();
    _editorClose.dispose();
    _viewerScroll.dispose();
    _handoff.dispose();
    _selection
      ..removeListener(_selectionChanged)
      ..dispose();
    _bubble.dispose();
    _bubbleLinkTimer?.cancel();
    _bubbleLink.dispose();
    _bubbleImageTimer?.cancel();
    _bubbleImageState.dispose();
    _inertSelection.dispose();
    _listController.dispose();
    _scrollController.dispose();
    _selectionFocusNode.dispose();
    super.dispose();
  }

  /// Open as the user left it; else items follow [defaultExpanded].
  bool _isExpanded(int index) =>
      _expanded[index] ?? defaultExpanded(_shownAt(index));

  /// What row [index] shows: a run of thoughts as one (see [StepFolds]).
  ChatItem _shownAt(int index) => _folds.shownAt(index, _feed.itemAt(index));

  void _toggle(int index) {
    // A thought opens with its own motion.
    if (_feed.itemAt(index) is! ThinkingItem) _animateItem(index);
    setState(() => _expanded[index] = !_isExpanded(index));
  }

  /// A trackpad (macOS) scrolls the list as a pan gesture, with no press
  /// and no wheel signal: its drag, and the fling after it, set a scroll
  /// direction until they come to rest.
  bool get _userScrolling =>
      _pointersDown > 0 ||
      DateTime.now().difference(_lastWheel) <
          const Duration(milliseconds: 250) ||
      _scrollController.position.userScrollDirection != ScrollDirection.idle;

  // --- Earlier turns -----------------------------------------------------------
  //
  // A long conversation is read from its end (see [LoadsHistory]): the turns
  // before are read when the list is scrolled near its top, or the bar above
  // its first item is pressed. That bar is not a row of the list, so no index
  // is moved by it; the room for it is the list's top padding.

  /// The list's room above its first item: as at its sides (the gutter),
  /// where a message as wide as the chat lets it be sticks too (see
  /// [_stickyInset]); less under a row ([ChatHistoryView.underTitle]). And
  /// the bar's height after it.
  double get _chatTopPadding => widget.underTitle ? 12 : _gutter;
  static const _earlierBarHeight = 40.0;

  /// How near the top the list is scrolled before the earlier turns are read.
  static const _earlierReach = 300.0;

  ChatSession? get _session => switch (_feed) {
    final ChatSession session => session,
    _ => null,
  };

  /// There are earlier turns to read, or they are being read: room for
  /// the bar.
  bool get _earlierRoom => switch (_session) {
    final session? => session.hasEarlierHistory || session.loadingEarlier,
    null => false,
  };

  /// Whether the list was last laid out with room for the bar, and for
  /// whose turns.
  (ChatSession?, bool) _earlierRoomLaidOut = (null, false);

  /// [_earlierRoom], what is in the list kept where it is as the room comes
  /// or goes (the last of the earlier turns read): scrolled by as much,
  /// unless at the top, where the bar goes with it.
  bool _keepEarlierRoom() {
    final session = _session;
    final room = _earlierRoom;
    final (laidOutFor, laidOut) = _earlierRoomLaidOut;
    _earlierRoomLaidOut = (session, room);
    if (!identical(laidOutFor, session) || laidOut == room) return room;
    if (_scrollController.hasClients) {
      final position = _scrollController.position;
      if (position.hasPixels && position.pixels > 0) {
        position.correctBy(
          room
              ? _earlierBarHeight
              : -math.min(_earlierBarHeight, position.pixels),
        );
      }
    }
    return room;
  }

  /// Reading them brought nothing: not tried again until asked to.
  bool _earlierFailed = false;
  bool _earlierQueued = false;

  /// How many items were put before the others, as last seen.
  int _prependedSeen = 0;

  /// The first item shown, and how far its top is above the view's, when the
  /// earlier turns were asked for: to put it back where it was.
  ({int index, double above})? _held;

  /// Reads the earlier turns once the frame is done, if the list is near its
  /// top (and it is not the first read, nor under way).
  void _wantEarlier() {
    if (_earlierQueued || _session?.hasEarlierHistory != true) return;
    _earlierQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _earlierQueued = false;
      if (!mounted || _earlierFailed || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) return;
      if (position.pixels - position.minScrollExtent <= _earlierReach) {
        _loadEarlier();
      }
    });
  }

  Future<void> _loadEarlier() async {
    final session = _session;
    if (session == null || !session.hasEarlierHistory) return;
    if (session.loadingEarlier) return;
    final before = session.prependedCount;
    _held = _firstShown();
    await session.loadEarlier();
    // Its items come with the kernel's events, a moment later.
    await Future<void>.delayed(Duration.zero);
    _held = null;
    if (!mounted) return;
    final failed =
        session.hasEarlierHistory && session.prependedCount == before;
    if (failed != _earlierFailed) setState(() => _earlierFailed = failed);
    if (!failed) _wantEarlier();
  }

  /// The first row that shows any of it, and how far its top is above the
  /// view's (below it, if less than 0).
  ({int index, double above})? _firstShown() {
    for (final item in _laidOutItems()) {
      if (RenderAbstractViewport.maybeOf(item) case final RenderBox viewport) {
        final top = viewport.localToGlobal(Offset.zero).dy;
        final itemTop = item.localToGlobal(Offset.zero).dy;
        if (itemTop + item.size.height <= top) continue;
        return (index: _indexOf(item), above: top - itemTop);
      }
      return null;
    }
    return null;
  }

  /// [count] items were put before the others: what is kept by index moves
  /// with its items.
  void _shiftIndexes(int count) {
    final expanded = {
      for (final MapEntry(:key, :value) in _expanded.entries)
        key + count: value,
    };
    _expanded
      ..clear()
      ..addAll(expanded);
    final opened = {
      for (final MapEntry(key: (kind, start), :value) in _foldOpen.entries)
        (kind, start + count): value,
    };
    _foldOpen
      ..clear()
      ..addAll(opened);
    final summaries = {
      for (final MapEntry(key: (kind, start), :value) in _foldSummaries.entries)
        (kind, start + count): (
          end: value.end + count,
          first: value.first,
          last: value.last,
          summary: value.summary,
        ),
    };
    _foldSummaries
      ..clear()
      ..addAll(summaries);
    _liveFoldSummaries.clear();
    final unfolded = {for (final start in _unfoldedTurns) start + count};
    _unfoldedTurns
      ..clear()
      ..addAll(unfolded);
    final motions = {
      for (final MapEntry(:key, :value) in _motions.entries) key + count: value,
    };
    _motions
      ..clear()
      ..addAll(motions);
    // The same rows, of the items now at their indexes; the new ones come
    // with the next [_syncRows].
    _rows = [for (final index in _rows) index + count];
    _leaving.clear();
    _entering.clear();
    _seenItems += count;
    _appearing.clear();
    _endHandoff();
    _stickyKeys.clear();
    _stickyIndices = const {};
    if (_shownFirst case (:final index, :final above)) {
      _shownFirst = (index: index + count, above: above);
    }
    if (_pinnedUserIndex case final pinned?) {
      _pinnedUserIndex = pinned + count;
    }
    if (_keepWrap case final keep?) keep.index += count;
    if (_editingIndex case final index?) _editingIndex = index + count;
    if (_closingIndex case final index?) _closingIndex = index + count;
    _syncEditNotifiers(silent: true);
    if (_feed.editing case (:final index, :final draft)) {
      _feed.editing = (index: index + count, draft: draft);
    }
    if (_editDrafts[_feed] case final drafts?) {
      _editDrafts[_feed] = {
        for (final MapEntry(:key, :value) in drafts.entries) key + count: value,
      };
    }
    _selection.shiftItems(count);
  }

  /// [count] rows are put before the others, not laid out yet: the list
  /// takes them as new rows before its first (it would take them as rows
  /// after its last, the extents it measured moved to other rows), and
  /// moves down by them at once, so what is shown stays where it is, not a
  /// frame of them shown in its place. False when it cannot now.
  bool _keepAbove(int count) {
    if (!_scrollController.hasClients ||
        !_listController.isAttached ||
        _listController.isLocked ||
        _listController.numberOfItems != _rows.length) {
      return false;
    }
    final position = _scrollController.position;
    if (!position.hasPixels) return false;
    final shown = _firstShown();
    // Still laid out as it was, at its row before.
    final shownRow = shown == null ? null : _rowOf(shown.index);
    // The new rows, estimated.
    _syncRows(keepView: false);
    var added = 0;
    while (added < _rows.length && _rows[added] < count) {
      added++;
    }
    var above = 0.0;
    for (var row = 0; row < added; row++) {
      above += _listController.extentForIndex(row).$1;
    }
    if (shown case (:final index, above: _)) {
      _keepShown = switch (_endAboveOf(index, laidOutRow: shownRow)) {
        final end? => (
          index: index,
          above: end,
          scrolled: _scrollController.scrolled,
        ),
        null => null,
      };
    }
    // Not a jump: one would take the end as it was, and keep to it.
    position.correctBy(above);
    _forgetRows = true;
    _listKey.currentContext?.findRenderObject()?.markNeedsLayout();
    return true;
  }

  /// The row shown first when rows were put before it, and how far its end
  /// was above the view's top, and the list scrolled then (see
  /// [_BottomAnchoredScrollController.scrolled]): put back there once the
  /// list is laid out.
  ({int index, double above, double scrolled})? _keepShown;

  /// How far the list is to move to put the row shown first back where it
  /// was (see [_keepShown]), once laid out: the rows before it laid out,
  /// those estimated, but the one the view's top came to, measured below
  /// it. Moved on as far as the list was scrolled meanwhile (a wheel's
  /// notch, in the frame they came in), not back.
  double _keepShownLaidOut() {
    final keep = _keepShown;
    _keepShown = null;
    if (keep == null) return 0;
    final above = _endAboveOf(keep.index);
    if (above == null) return 0;
    return keep.above - above + _scrollController.scrolled - keep.scrolled;
  }

  /// How far the list is to move once laid out: the row under a press held
  /// to select kept where it was, if there is one ([_dragRow]); else a block
  /// whose word-wrap just toggled ([_keepWrap]); else an opening, growing, or
  /// closing editor anchored in view; else the row shown first, rows put
  /// before it ([_keepShown]).
  double _keepLaidOut() {
    final shown = _keepShownLaidOut();
    return _keepDragRowLaidOut() ??
        _keepWrapLaidOut() ??
        _keepEditorVisibleLaidOut() ??
        _keepEditorClosingLaidOut() ??
        shown;
  }

  /// Where the last context menu opened (global), kept until it closes so a
  /// Word Wrap toggle triggered from it can anchor to the exact line or cell
  /// under the pointer.
  Offset? _menuAt;

  /// Anchor captured when [ChatWordWrap.on] flips, before wrapped/unwrapped
  /// blocks lay out: applied during layout by [_keepWrapLaidOut] so earlier
  /// tables or code blocks expanding/shrinking shift the scroll offset instead
  /// of displacing what the user is reading.
  _KeepWrap? _keepWrap;

  /// Finds the laid-out sliver row containing [target] and [target]'s laid-out
  /// top offset within that row; null if [target] is not inside [sliver].
  static (RenderBox row, double inRow)? _rowContaining(
    RenderBox target,
    RenderSliverMultiBoxAdaptor sliver,
  ) {
    var top = 0.0;
    RenderObject node = target;
    while (true) {
      final parent = node.parent;
      if (parent == null) return null;
      if (identical(parent, sliver)) {
        return node is RenderBox ? (node, top) : null;
      }
      final data = node.parentData;
      if (data is BoxParentData) top += data.offset.dy;
      node = parent;
    }
  }

  static double _caretTopIn(RenderBox box, int? textOffset) {
    if (textOffset == null || box is! RenderParagraph) return 0;
    final length = box.text.toPlainText().length;
    final clamped = textOffset.clamp(0, length);
    return box.getOffsetForCaret(TextPosition(offset: clamped), Rect.zero).dy;
  }

  void _handleWordWrapChanged() {
    if (!mounted) return;
    _keepWrap = null;
    final sliver = _findSliver();
    if (sliver != null &&
        sliver.attached &&
        _scrollController.hasClients &&
        _scrollController.position.hasPixels) {
      final position = _scrollController.position;
      final pixels = position.pixels;
      final preceding = sliver.constraints.precedingScrollExtent;

      RenderBox? row;
      RenderBox? anchorBox;
      int? anchorLeaf;
      int? textOffset;
      var inRow = 0.0;
      var fromHere = false;

      // Prefer the block (and line/cell under the right-click point) that
      // triggered this toggle when it belongs to this history.
      final clicked = ChatWordWrap.toggleAnchor;
      if (clicked != null && clicked.attached) {
        if (_rowContaining(clicked, sliver) case (final r, final top)) {
          row = r;
          anchorBox = clicked;
          inRow = top;
          fromHere = true;
          if (_menuAt case final at?) {
            if (_selection.positionAt(at, shown: _shownRect()) case final pos?
                when pos.item == _indexOf(r)) {
              final item = _selection.builtItems[pos.item];
              final leaves = item != null && item.attached
                  ? item.leaves()
                  : null;
              if (leaves != null && pos.leaf < leaves.length) {
                final leafBox = leaves[pos.leaf].box;
                if (leafBox.attached &&
                    _laidOutTopIn(leafBox, clicked) != null) {
                  if (_laidOutTopIn(leafBox, r) case final leafTop?) {
                    anchorBox = leafBox;
                    anchorLeaf = pos.leaf;
                    textOffset = leafBox is RenderParagraph ? pos.offset : null;
                    inRow = leafTop + _caretTopIn(leafBox, textOffset);
                  }
                }
              }
            }
          }
        }
      }

      // When toggled elsewhere (another conversation or settings.json), keep
      // what is on screen steady if scrolled up; leave bottom-anchored views
      // pinned to the bottom. Prefer the first row whose top is in view so an
      // earlier row whose bottom padding barely peeks in expands upward above
      // the viewport; if one tall row spans the whole viewport, anchor to the
      // visible text near the top of the viewport.
      if (row == null && !_scrollController.anchored) {
        final shownRect = _shownRect();
        if (shownRect != null) {
          RenderBox? spanning;
          for (var child = sliver.firstChild; child != null;) {
            final data = child.parentData! as SliverMultiBoxAdaptorParentData;
            if (data.layoutOffset != null && child.hasSize) {
              final childTop = child.localToGlobal(Offset.zero).dy;
              final childBottom = childTop + child.size.height;
              if (childBottom > shownRect.top) {
                if (childTop >= shownRect.top && childTop < shownRect.bottom) {
                  row = child;
                  break;
                }
                spanning ??= child;
              }
            }
            child = sliver.childAfter(child);
          }
          if (row == null && spanning != null) {
            row = spanning;
            final probe = Offset(shownRect.center.dx, shownRect.top + 8);
            if (_selection.positionAt(probe, shown: shownRect) case final pos?
                when pos.item == _indexOf(spanning)) {
              final item = _selection.builtItems[pos.item];
              final leaves = item != null && item.attached
                  ? item.leaves()
                  : null;
              if (leaves != null && pos.leaf < leaves.length) {
                final leafBox = leaves[pos.leaf].box;
                if (leafBox.attached) {
                  if (_laidOutTopIn(leafBox, spanning) case final leafTop?) {
                    anchorBox = leafBox;
                    anchorLeaf = pos.leaf;
                    textOffset = leafBox is RenderParagraph ? pos.offset : null;
                    inRow = leafTop + _caretTopIn(leafBox, textOffset);
                  }
                }
              }
            }
          }
        }
      }

      if (row != null) {
        final data = row.parentData! as SliverMultiBoxAdaptorParentData;
        final offset = data.layoutOffset;
        if (offset != null) {
          final rowAbove = pixels - preceding - offset;
          final wasAnchored = _scrollController.anchored;
          if (fromHere && wasAnchored) {
            _scrollController.anchored = false;
          }
          final rowHeight = row.hasSize ? row.size.height : 0.0;
          _keepWrap = _KeepWrap(
            index: _indexOf(row),
            box: anchorBox,
            leaf: anchorLeaf,
            textOffset: textOffset,
            inRowFraction: rowHeight > 0
                ? (inRow / rowHeight).clamp(0.0, 1.0)
                : 0.0,
            above: rowAbove - inRow,
            rowAbove: rowAbove,
            scrolled: _scrollController.scrolled,
            wasAnchored: wasAnchored,
          );
        }
      }
    }

    if (_listController.isAttached && !_listController.isLocked) {
      _listController.invalidateAllExtents();
    }
    _bubbleStale = true;
    _editorMoved.value++;
    _scheduleStickyUpdate();

    final captured = _keepWrap;
    if (captured != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (identical(_keepWrap, captured)) {
          _finishKeepWrap(captured);
        }
      });
    }
  }

  void _finishKeepWrap(_KeepWrap keep) {
    _keepWrap = null;
    if (keep.wasAnchored && _scrollController.hasClients) {
      final position =
          _scrollController.position as _BottomAnchoredScrollPosition;
      if (position.hasContentDimensions &&
          position.pixels >= position.bottomPixels - 1) {
        _scrollController.anchored = true;
      }
    }
  }

  double? _keepWrapLaidOut() {
    final keep = _keepWrap;
    if (keep == null) return null;
    final sliver = _findSliver();
    if (sliver == null ||
        !_scrollController.hasClients ||
        !_scrollController.position.hasPixels) {
      _finishKeepWrap(keep);
      return null;
    }
    final position = _scrollController.position;
    final preceding = sliver.constraints.precedingScrollExtent;
    final scrollDelta = _scrollController.scrolled - keep.scrolled;

    RenderBox? row;
    double? offset;
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      if (data.layoutOffset != null && _indexOf(child) == keep.index) {
        row = child;
        offset = data.layoutOffset;
        break;
      }
      child = sliver.childAfter(child);
    }

    final double desiredMove;
    if (row != null && offset != null) {
      var nowAbove = position.pixels - preceding - offset;
      var targetAbove = keep.rowAbove;
      RenderBox? box = keep.box;
      if (box == null || !box.attached) {
        // Row was temporarily evicted and rebuilt during layout: re-acquire
        // the same text leaf by index.
        if (keep.leaf case final leafIdx?) {
          final item = _selection.builtItems[keep.index];
          if (item != null && item.attached) {
            final leaves = item.leaves();
            if (leafIdx < leaves.length) box = leaves[leafIdx].box;
          }
        }
      }
      if (box != null && box.attached) {
        if (_laidOutTopIn(box, row) case final inRow?) {
          nowAbove -= inRow + _caretTopIn(box, keep.textOffset);
          targetAbove = keep.above;
        }
      }
      desiredMove = targetAbove - nowAbove + scrollDelta;
    } else {
      // Anchor row was pushed outside the laid-out range (e.g. massive height
      // change above or inside it): estimate its anchor point from the
      // updated extents to pull it back into layout, then refine on the next
      // pass once laid out again.
      final rowIdx = _rowOf(keep.index);
      if (rowIdx < 0 ||
          rowIdx >= _rows.length ||
          _rows[rowIdx] != keep.index ||
          !_listController.isAttached ||
          _listController.numberOfItems != _rows.length) {
        _finishKeepWrap(keep);
        return null;
      }
      var estimatedOffset = 0.0;
      for (var r = 0; r < rowIdx; r++) {
        estimatedOffset += _listController.extentForIndex(r).$1;
      }
      final estimatedInRow =
          keep.inRowFraction * _listController.extentForIndex(rowIdx).$1;
      final nowAbove =
          position.pixels - preceding - estimatedOffset - estimatedInRow;
      desiredMove = keep.above - nowAbove + scrollDelta;
    }

    final target = (position.pixels + desiredMove).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final move = target - position.pixels;
    if (move.abs() < 0.5 || keep.passes >= 5) {
      _finishKeepWrap(keep);
      return null;
    }
    keep.passes++;
    return move;
  }

  /// The row under a press held to select, the text in it under the
  /// pointer (the piece the selection's end is in), how far that text's
  /// top was above the view's top, and the list scrolled then: rows above
  /// it folding away (a turn's steps into "Worked for…"), a thought
  /// closing, a line come in above the text in its own row, or a row laid
  /// out taller than taken for move what is under the pointer, and the
  /// selection's end with it, unless the list is moved back by as much (a
  /// browser's scroll anchoring, to the deepest thing under the pointer).
  ({int index, RenderBox? box, double above, double scrolled})? _dragRow;

  /// The row under the pointer held to select, remembered (see
  /// [_dragRow]): at the press, as it moves, and as the list scrolls on.
  void _rememberDragRow() {
    final at = _dragAt ?? _dragFrom;
    final shown = _shownRect();
    final sliver = _findSliver();
    if (at == null ||
        shown == null ||
        sliver == null ||
        !sliver.attached ||
        !_scrollController.hasClients) {
      _dragRow = null;
      return;
    }
    // On screen, as the rows are painted (not laid out: a row's place in
    // the list and where it shows differ by what is over the list).
    final y = at.dy.clamp(shown.top, shown.bottom - 1);
    final pixels = _scrollController.position.pixels;
    RenderBox? row;
    var above = 0.0;
    var bestGap = double.infinity;
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      final offset = data.layoutOffset;
      if (offset != null && child.hasSize) {
        final top = child.localToGlobal(Offset.zero).dy;
        final gap = y < top
            ? top - y
            : y > top + child.size.height
            ? y - top - child.size.height
            : 0.0;
        if (gap < bestGap) {
          bestGap = gap;
          row = child;
          above = pixels - sliver.constraints.precedingScrollExtent - offset;
        }
      }
      child = sliver.childAfter(child);
    }
    if (row == null) {
      _dragRow = null;
      return;
    }
    // The piece of text the end is in, if in this row: its top, not the
    // row's.
    RenderBox? box;
    final end = _dragAt != null ? _selection.focus : _selection.anchor;
    if (end != null) {
      final item = _selection.builtItems[end.item];
      final leaves = item != null && item.attached ? item.leaves() : null;
      if (leaves != null && end.leaf < leaves.length) {
        final leaf = leaves[end.leaf].box;
        final inRow = leaf.attached ? _laidOutTopIn(leaf, row) : null;
        if (inRow != null) {
          box = leaf;
          above -= inRow;
        }
      }
    }
    _dragRow = (
      index: _indexOf(row),
      box: box,
      above: above,
      scrolled: _scrollController.scrolled,
    );
  }

  /// Where [box]'s top is in [row], by where each box on the way is laid
  /// out in its parent (in layout: a paint transform may not be asked for
  /// then, and one only painted, as a row coming in slides, is not where
  /// the text is laid out); null if [box] is not in [row].
  static double? _laidOutTopIn(RenderBox box, RenderBox row) {
    var top = 0.0;
    RenderObject node = box;
    while (!identical(node, row)) {
      final data = node.parentData;
      final parent = node.parent;
      if (parent == null) return null;
      if (data is BoxParentData) top += data.offset.dy;
      node = parent;
    }
    return top;
  }

  /// How far the list is to move to put the text under a press held to
  /// select back where it was (see [_dragRow]), moved on as far as the
  /// list was scrolled meanwhile; null while no press is held, or its row
  /// is not laid out.
  double? _keepDragRowLaidOut() {
    final keep = _dragRow;
    if (keep == null) return null;
    if (_dragFrom == null || _pointersDown <= 0) {
      _dragRow = null;
      return null;
    }
    final sliver = _findSliver();
    if (sliver == null) return null;
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      final offset = data.layoutOffset;
      if (offset != null && _indexOf(child) == keep.index) {
        var above =
            _scrollController.position.pixels -
            sliver.constraints.precedingScrollExtent -
            offset;
        // Its text's top, where it is in the row now (laid out already);
        // gone (built anew), the row's, from here on.
        var box = keep.box;
        final inRow = box != null && box.attached
            ? _laidOutTopIn(box, child)
            : null;
        if (inRow == null) {
          box = null;
        } else {
          above -= inRow;
        }
        final index = keep.index;
        // Taken to the end, it follows what is written (see
        // [_BottomAnchoredScrollPosition]): that, not this, moves it.
        if (_scrollController.anchored) {
          _dragRow = (
            index: index,
            box: box,
            above: above,
            scrolled: _scrollController.scrolled,
          );
          return null;
        }
        // Built anew, nothing to keep to this time.
        if (keep.box != null && box == null) {
          _dragRow = (
            index: index,
            box: null,
            above: above,
            scrolled: _scrollController.scrolled,
          );
          return null;
        }
        // As far as the list goes: past its top or end it would be put
        // back, and moved again, each time it is laid out.
        final position = _scrollController.position;
        final move =
            (position.pixels +
                    keep.above -
                    above +
                    _scrollController.scrolled -
                    keep.scrolled)
                .clamp(position.minScrollExtent, position.maxScrollExtent) -
            position.pixels;
        // Too little to move it by (see
        // [_BottomAnchoredScrollPosition.applyContentDimensions]): kept to
        // where it was, not to here, for what is left to add up and be made
        // up for once it is enough.
        if (move.abs() < 0.5) return null;
        _dragRow = (
          index: index,
          box: box,
          above: above + move,
          scrolled: _scrollController.scrolled,
        );
        return move;
      }
      child = sliver.childAfter(child);
    }
    return null;
  }

  /// How far row [index]'s end is above the view's top, if it is laid out:
  /// by where the list has it, so also while it is laid out. Its end, not
  /// its top: the room above it is not the same when a turn comes before
  /// it.
  double? _endAboveOf(int index, {int? laidOutRow}) {
    final sliver = _findSliver();
    if (sliver == null || !_scrollController.hasClients) return null;
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      if (laidOutRow == null
          ? _indexOf(child) == index
          : data.index == laidOutRow) {
        final offset = data.layoutOffset;
        if (offset == null) return null;
        return _scrollController.position.pixels -
            sliver.constraints.precedingScrollExtent -
            offset -
            _listController.extentForIndex(_rowOf(index)).$1;
      }
      child = sliver.childAfter(child);
    }
    return null;
  }

  /// The rows laid out are let go before the list is next laid out (see
  /// [_forgetRowsLaidOut]).
  bool _forgetRows = false;

  /// Lets go of the rows laid out, once built with the items now at their
  /// indexes: kept where they are, each would show the item now at its
  /// index where the one before was, and the list keep to them. Laid out
  /// anew, from the extents, the list keeps what is shown in place as it
  /// measures the rows before it.
  void _forgetRowsLaidOut(RenderObject list) {
    if (!_forgetRows) return;
    _forgetRows = false;
    void forget(RenderObject node) {
      if (node is RenderSliverMultiBoxAdaptor) {
        node.visitChildren((child) {
          (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
              null;
        });
      } else {
        node.visitChildren(forget);
      }
    }

    forget(list);
  }

  /// Puts row [index] where it was (see [_held]), [above] its top above the
  /// view's, once the rows put before it are laid out.
  void _keepAt(int index, double above) {
    if (!_scrollController.hasClients || !_listController.isAttached) return;
    if (index >= _feed.itemCount || _rows.isEmpty) return;
    final height = _scrollController.position.viewportDimension;
    _listController.jumpToItem(
      index: _rowOf(index),
      scrollController: _scrollController,
      alignment: above < 0 && height > 0 ? -above / height : 0,
      rect: Rect.fromLTWH(0, math.max(above, 0), 0, 0),
    );
  }

  /// The bar above the first item: shows the earlier turns are read, as
  /// they are once it is near; reads them on a press, once that brought
  /// nothing. It scrolls with the list.
  Widget _earlierBar() => Positioned.fill(
    child: ListenableBuilder(
      listenable: Listenable.merge([_scrollController, _feed]),
      builder: (context, _) {
        final session = _session;
        final position = _scrollController.hasClients
            ? _scrollController.position
            : null;
        if (session == null ||
            position == null ||
            !position.hasPixels ||
            !(session.hasEarlierHistory || session.loadingEarlier) ||
            position.pixels > _chatTopPadding + _earlierBarHeight) {
          return const SizedBox.shrink();
        }
        return Stack(
          children: [
            Positioned(
              top: _chatTopPadding - position.pixels,
              left: 0,
              right: 0,
              height: _earlierBarHeight,
              child: Center(
                child: session.loadingEarlier || !_earlierFailed
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : HoverBuilder(
                        cursor: SystemMouseCursors.click,
                        builder: (context, hovered) => GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            setState(() => _earlierFailed = false);
                            _loadEarlier();
                          },
                          child: Container(
                            height: 24,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: hovered
                                  ? themeColors['toolbar.hoverBackground']
                                  : null,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              context.l10n.chatLoadEarlier,
                              style: TextStyle(
                                color: hovered
                                    ? AppColors.textPrimary
                                    : AppColors.textMuted,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ],
        );
      },
    ),
  );

  void _handleScroll() {
    // (Held to select, it follows nothing till let go: see
    // [_handlePointerUp].)
    if (_userScrolling && !(_dragFrom != null && _pointersDown > 0)) {
      _clearEditorScrollTracking();
      final position =
          _scrollController.position as _BottomAnchoredScrollPosition;
      final end = position.bottomPixels - 1;
      // Re-anchor only at the very end: any tolerance would snap a small
      // scroll up straight back to the bottom on the next layout. Nor while
      // a wheel's notch takes the list up from there: its first frame may
      // move it less than that.
      _scrollController.anchored =
          position.pixels >= end && position.headedTo >= end;
      // Taken to the end: what is written is followed again.
      if (_scrollController.anchored) _toReplyStart = false;
    }
    if (_shownAtBottom != _atBottom) {
      setState(() => _shownAtBottom = _atBottom);
    }
    if (!_atBottom && !_shownFirstScheduled) {
      // Once the rows are laid out where it scrolled to.
      _shownFirstScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _shownFirstScheduled = false;
        if (mounted && !_atBottom) _shownFirst = _firstShown() ?? _shownFirst;
      });
    }
    // Back at the bottom: the turn read meanwhile folds.
    if (_atBottom && _unfoldedTurns.isNotEmpty) {
      setState(_unfoldedTurns.clear);
    }
    _syncEdgeFades();
    _scheduleStickyUpdate();
    if (_dragAt != null) _scheduleDragReselect();
    _wantEarlier();
  }

  /// Scrolling with the wheel or trackpad mid-drag moves text under a
  /// still pointer: the selection's end goes with the pointer, once the
  /// rows are laid out where the list went.
  void _scheduleDragReselect() {
    if (_reselectScheduled) return;
    _reselectScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reselectScheduled = false;
      if (mounted) _extendToPointer();
    });
  }

  /// The strip at the right of the list, beside its text: the scrollbar's.
  static const _scrollbarGutter = 24.0;

  /// Where the press that selects is now, once it has moved: the
  /// selection's end follows it.
  Offset? _dragAt;

  /// Whether the list followed what is written before the press held now
  /// (see [_handlePointerDown]).
  bool _followedBeforePress = false;

  /// Whether this view's press holds [ChatSelectionHold] now.
  bool _holding = false;

  void _letGo() {
    if (!_holding) return;
    _holding = false;
    ChatSelectionHold.held.value = false;
  }

  /// Presses in a row in one place: two select a word, three a line.
  int _clicks = 0;
  Duration _lastPress = Duration.zero;
  Offset? _lastPressAt;

  /// Whether [event] landed on an interactive scrollbar anywhere inside this
  /// view (a table's sideways bar, a code block's, a step card's, …).
  bool _hitScrollbar(PointerDownEvent event) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final result = BoxHitTestResult();
    box.hitTest(result, position: box.globalToLocal(event.position));
    for (final entry in result.path) {
      if (entry is! BoxHitTestEntry) continue;
      final target = entry.target;
      if (target is RenderCustomPaint) {
        final foreground = target.foregroundPainter;
        if (foreground is ScrollbarPainter &&
            foreground.hitTestInteractive(entry.localPosition, event.kind)) {
          return true;
        }
        final background = target.painter;
        if (background is ScrollbarPainter &&
            background.hitTestInteractive(entry.localPosition, event.kind)) {
          return true;
        }
      }
    }
    return false;
  }

  void _handlePointerDown(PointerDownEvent event) {
    _pressedDevices.add(event.device);
    _historyPress = event.pointer;
    final onBubble = _pressOnBubble;
    _pressOnBubble = false;
    if (!onBubble) _hideBubble();
    // A press stops the list where it is (a trackpad swipe's fling carries
    // on for a while), as it does in the platform's lists: a mouse is not
    // one of the list's drag devices, so nothing else would, and a
    // selection started on moving text lands wherever it has gone by then.
    if (_scrollController.hasClients) {
      final position = _scrollController.position;
      if (position.isScrollingNotifier.value) position.jumpTo(position.pixels);
    }
    // A press beside the bar, just missing it, neither starts a selection
    // nor clears one (as a browser's scrollbar).
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    var onBar = false;
    if (list != null && list.hasSize) {
      final right = list.localToGlobal(Offset(list.size.width, 0)).dx;
      onBar = !_minimapShown && event.position.dx >= right - _scrollbarGutter;
    }
    // Nor one in what selects on its own (an edit card's editor) or on an
    // inner scrollbar (a table's, a code block's, a step card's): dragging a
    // bar must not select text under it or take focus.
    final own = OwnSelection.pressedIn(event);
    final onInnerBar =
        !onBar &&
        !own &&
        !_pressInEditor &&
        !_pressOnSticky &&
        !_pressOnMinimap &&
        _hitScrollbar(event);
    if ((_pressOnMinimap || onBar) && event.buttons == kPrimaryMouseButton) {
      _scrub(true);
    }
    final elsewhere =
        _pressInEditor ||
        onBubble ||
        own ||
        onBar ||
        onInnerBar ||
        _pressOnSticky ||
        _pressOnMinimap ||
        event.kind != PointerDeviceKind.mouse;
    _dragFrom = elsewhere || event.buttons != kPrimaryMouseButton
        ? null
        : event.position;
    // What it selects has the bar over it (see [_placeBubbleBy]).
    if (_dragFrom != null) _pointerSelects = true;
    _dragAt = null;
    // A press that may select stops the list following what is written,
    // while held: the text under the pointer would go on up, and the
    // selection's start or end with it. A click lets it follow again; a
    // drag leaves it where it is (taken to the end, it follows again).
    _followedBeforePress = _dragFrom != null && _scrollController.anchored;
    if (_followedBeforePress) _scrollController.anchored = false;
    final onSticky = _pressOnSticky;
    final onMinimap = _pressOnMinimap;
    final inEditor = _pressInEditor;
    _pressOnSticky = false;
    _pressOnMinimap = false;
    if (_pressInEditor) {
      _pressInEditor = false;
    } else if (!own && !onInnerBar && !onBubble) {
      _selectionFocusNode.requestFocus();
    }
    if (!elsewhere && event.buttons & kSecondaryMouseButton != 0) {
      _openMenu(event.position);
      return;
    }
    // A touch on the text (no drag selects with one) lets go of what is
    // selected, as a click does.
    if (elsewhere &&
        event.kind != PointerDeviceKind.mouse &&
        !onBubble &&
        !own &&
        !onBar &&
        !onInnerBar &&
        !onSticky &&
        !onMinimap &&
        !inEditor) {
      _selection.clear();
    }
    if (_dragFrom == null) return;
    // Presses in a row, near each other and soon after each other.
    final again =
        _lastPressAt != null &&
        (event.position - _lastPressAt!).distance <= kDoubleTapSlop &&
        event.timeStamp - _lastPress <= kDoubleTapTimeout;
    _clicks = again ? _clicks + 1 : 1;
    _lastPress = event.timeStamp;
    _lastPressAt = event.position;
    final pos = _selection.positionAt(event.position);
    if (pos == null) {
      _selection.clear();
      return;
    }
    // Shift+click extends the selection (desktop only, as in Flutter).
    final desktop = switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.linux ||
      TargetPlatform.windows => true,
      _ => false,
    };
    if (desktop && HardwareKeyboard.instance.isShiftPressed) {
      _selection.extendNearestTo(pos);
    } else if (_clicks >= 2) {
      final unit = _clicks == 2
          ? TextGranularity.word
          : TextGranularity.paragraph;
      if (_selection.unitAt(pos, unit) case (final start, final end)) {
        _selection.selectUnit(start, end, unit);
      }
    } else {
      _selection.start(pos);
    }
    _rememberDragRow();
    // What follows its own end in the conversation holds still meanwhile.
    ChatSelectionHold.held.value = _holding = true;
  }

  void _handlePointerUp(PointerEvent event) {
    if (!_pressedDevices.remove(event.device)) return;
    final selecting = _dragFrom != null;
    if (_followedBeforePress && _dragAt == null) {
      _scrollController.anchored = true;
    } else if (selecting && _dragAt != null && _scrollController.hasClients) {
      // A drag let go at the end: what is written is followed again (not
      // while held, see [_autoScrollTick]).
      final position =
          _scrollController.position as _BottomAnchoredScrollPosition;
      if (position.pixels >= position.bottomPixels - 1) {
        _setAnchored(true);
      }
    }
    _followedBeforePress = false;
    _dragFrom = null;
    _dragAt = null;
    _dragRow = null;
    _letGo();
    // Resolve deferred link parsing once the drag ends.
    if (_bubbleLinkStale &&
        _pointerSelects &&
        _selection.hasSelection &&
        !_selection.selectsAll) {
      _refreshBubbleLink();
    }
    // Its focus taken while held (a panel come up): back, for the keys to
    // copy what it selected.
    if (selecting && _selection.hasSelection && !_selectionFocusNode.hasFocus) {
      _selectionFocusNode.requestFocus();
    }
    if (_pointersDown <= 0) {
      _scrub(false);
      _autoScroll?.stop();
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    final from = _dragFrom;
    if (from == null) return;
    // A press that has not moved is a click, not a drag.
    if (_dragAt == null &&
        (event.position - from).distance < kPrecisePointerHitSlop) {
      return;
    }
    _dragAt = event.position;
    _extendToPointer();
    _rememberDragRow();
    _autoScrollToward(event.position);
  }

  /// What shows of the list, globally: below the stuck message, if one
  /// is.
  Rect? _shownRect() {
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (list == null || !list.attached || !list.hasSize) return null;
    final rect = MatrixUtils.transformRect(
      list.getTransformTo(null),
      Offset.zero & list.size,
    );
    final under = _stickyBottom();
    if (under == null || under < rect.top) return rect;
    return Rect.fromLTRB(
      rect.left,
      math.min(under + 1, rect.bottom - 1),
      rect.right,
      rect.bottom,
    );
  }

  /// The bottom of the stuck message, on screen; null while none is.
  double? _stickyBottom() {
    final cover = _stickyCover();
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (cover == null || list == null || !list.attached || !list.hasSize) {
      return null;
    }
    final bottom = cover + _stickyFade;
    if (bottom <= 0) return null;
    return list.localToGlobal(Offset(0, bottom)).dy;
  }

  /// The selection's moving end to where the pointer is, held, on the text
  /// that shows: past the list's top or bottom (on the title, the
  /// composer), the line at that edge, not one built beyond it and hidden;
  /// over the stuck message, the text just under it (what shows there is a
  /// copy of a message above, not the text the list has under it).
  void _extendToPointer() {
    final at = _dragAt;
    if (at == null) return;
    var used = at;
    final shown = _shownRect();
    if (shown != null) {
      used = Offset(
        at.dx,
        at.dy.clamp(shown.top, math.max(shown.top, shown.bottom - 1)),
      );
    }
    final pos = _selection.positionAt(used, shown: shown);
    if (pos != null) _selection.extendTo(pos, unitAt: _selection.unitAt);
  }

  /// A device moving with no button down, though its release never came
  /// here (let go outside the window, or as another window took the
  /// focus): released now. Held on, its drag's end went on following the
  /// pointer at each wheel step, and scrolling selected text.
  void _handlePointerHover(PointerHoverEvent event) {
    if (_pressedDevices.contains(event.device)) _handlePointerUp(event);
  }

  /// Scrolls while a drag selection is held past an edge.
  void _autoScrollToward(Offset globalPosition) {
    if (_autoScrollSpeed() == 0) return;
    final ticker = _autoScroll ??= createTicker(_autoScrollTick);
    if (ticker.isActive) return;
    _autoScrolled = Duration.zero;
    ticker.start();
  }

  /// How fast the list goes for the drag held where it is, in points a
  /// second (up, less than 0): 30 times how far past its edge, up to 20
  /// points. Over the stuck message as past the top: the list goes on up,
  /// the text under the message coming out from under it.
  double _autoScrollSpeed() {
    final at = _dragAt;
    if (at == null || _pointersDown <= 0 || !_scrollController.hasClients) {
      return 0;
    }
    final scrollable = _scrollController.position.context as ScrollableState;
    final box = scrollable.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return 0;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final under = _stickyBottom();
    final past = under != null && at.dy < under
        ? -math.max(under - at.dy, top - at.dy)
        : at.dy < top
        ? at.dy - top
        : at.dy > bottom
        ? at.dy - bottom
        : 0.0;
    return past.clamp(-20.0, 20.0) * 30;
  }

  /// A frame of it: the list moved on from where it is now (not toward a
  /// place set before, which a row laid out above, its height corrected,
  /// would have moved: the text under the pointer leaping).
  void _autoScrollTick(Duration elapsed) {
    final speed = _autoScrollSpeed();
    if (speed == 0) {
      _autoScroll?.stop();
      return;
    }
    final seconds = (elapsed - _autoScrolled).inMicroseconds / 1e6;
    _autoScrolled = elapsed;
    final position = _scrollController.position;
    final to = (position.pixels + speed * math.min(seconds, 0.05)).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((to - position.pixels).abs() < 0.01) return;
    // The row under the pointer as it is now, and the move counted as
    // scrolled: kept moving on, not put back (see [_dragRow]).
    _rememberDragRow();
    final before = position.pixels;
    position.jumpTo(to);
    _scrollController.scrolled += position.pixels - before;
    // Come to the end, it does not follow what is written while held: the
    // text under the pointer would go on up, and the selection's end with
    // it. Let go there, it does.
    _scrollController.anchored = false;
  }

  void _copySelection() {
    final copy = _selection.selectedCopy();
    if (copy == null) return;
    if (copy.rich case final rich?) {
      unawaited(
        MdClipboard.instance.write(
          MdClip(plain: copy.plain, markdown: rich, fromPlain: true),
        ),
      );
      return;
    }
    unawaited(Clipboard.setData(ClipboardData(text: copy.plain)));
  }

  late final Map<Type, Action<Intent>> _selectionActions = {
    CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
      onInvoke: (_) {
        _copySelection();
        return null;
      },
    ),
    SelectAllTextIntent: CallbackAction<SelectAllTextIntent>(
      onInvoke: (_) {
        _selection.selectAll();
        return null;
      },
    ),
  };

  /// What is selected, put in the message being written by [put] (as a
  /// quote of it, see [ChatHistoryView.onQuote]).
  void _quoteSelection(ValueChanged<String> put) {
    final text = _selection.selectedText();
    _hideBubble();
    if (text != null) put(text);
  }

  /// The link currently selected, when the selection is a single web or mail
  /// link within one item.
  Uri? _selectedLink() {
    if (_selection.selectsAll) return null;
    final range = _selection.range;
    if (range == null || range.$1.item != range.$2.item) return null;
    return parseSelectedLink(_selection.selectedText());
  }

  /// Opens [link] selected in the conversation (see
  /// [ChatHistoryView.onOpenLink]).
  void _openSelectedLink(Uri link) {
    _hideBubble();
    if (widget.onOpenLink case final open?) {
      open(link);
      return;
    }
    unawaited(openExternal(link.toString()));
  }

  /// A right click: a file link's menu on one; else what there is to do
  /// with the selection (the bar's, and select all) plus any extra actions
  /// contributed by the block under the pointer ([ChatMenuActionsRegion]),
  /// the word under the pointer selected when nothing is.
  void _openMenu(Offset at) {
    _hideBubble();
    if (fileLinkMenuAt(context, at) case final menu?) {
      unawaited(menu.show(context, at));
      return;
    }
    if (!_selection.hasSelection) {
      if (_selection.positionAt(at) case final pos?) {
        if (_selection.unitAt(pos, TextGranularity.word) case (
          final start,
          final end,
        )) {
          _selection.selectUnit(start, end, TextGranularity.word);
        }
      }
    }
    final l10n = context.l10n;
    final selected = _selection.hasSelection;
    final selectedLink = selected ? _selectedLink() : null;
    String? keys(LogicalKeyboardKey key) =>
        IdeKeybinding(key, primary: true).label();
    final extras = chatMenuActionsAt(context, at);
    _menuAt = at;
    unawaited(
      showIdeMenu(
        context,
        position: at,
        entries: ideMenuGroups([
          [
            IdeMenuAction(
              l10n.commonCopy,
              keybinding: keys(LogicalKeyboardKey.keyC),
              enabled: selected,
              onSelected: _copySelection,
            ),
            if (selected)
              IdeMenuAction(
                l10n.turnCopyAsImage,
                onSelected: () =>
                    unawaited(_copySelectionAsImage(fromBubble: false)),
              ),
            if (selectedLink case final link?)
              IdeMenuAction(
                l10n.chatOpenLink,
                onSelected: () => _openSelectedLink(link),
              ),
            if (widget.onQuote case final quote? when selected)
              IdeMenuAction(
                l10n.chatQuote,
                onSelected: () => _quoteSelection(quote),
              ),
            if (widget.onQuoteAside case final aside? when selected)
              IdeMenuAction(
                l10n.chatQuoteAside,
                onSelected: () => _quoteSelection(aside),
              ),
          ],
          [
            IdeMenuAction(
              l10n.commonSelectAll,
              keybinding: keys(LogicalKeyboardKey.keyA),
              onSelected: _selection.selectAll,
            ),
          ],
          ...extras,
        ]),
      ).whenComplete(() {
        if (_menuAt == at) _menuAt = null;
      }),
    );
  }

  // --- The bar over the selection ---------------------------------------------
  //
  // Text selected with the pointer has a small bar, with Copy, Open (when the
  // selection is a link), Quote and By the Way, as a document's editor has its
  // marks: over the selection (what of it shows), in its middle; under it
  // where there is no room over it. It comes in as soon as there is a
  // selection, while it is still dragged; as it grows, it goes there once it
  // holds still a moment (or is let go of), not at a quick drag's every step,
  // and at once then (it only comes and goes softly). It goes with the
  // selection, at the next press, or at a click anywhere else. Placed as it is
  // painted (see [_Follower]), it goes with the text as the list scrolls,
  // nothing built or laid out for it meanwhile.

  /// Which showing of the bar this is (see [_bubbleShows]), while it shows;
  /// 0 while it does not (fading out).
  final ValueNotifier<int> _bubble = ValueNotifier(0);

  /// The link the bar's Open button opens, when what is selected is one.
  final ValueNotifier<Uri?> _bubbleLink = ValueNotifier(null);

  /// Copy-as-Image button feedback state in the floating selection bar.
  final ValueNotifier<_SelectionImageCopyState> _bubbleImageState =
      ValueNotifier(_SelectionImageCopyState.idle);
  Timer? _bubbleImageTimer;
  int _bubbleImageGen = 0;

  /// Delays parsing [_bubbleLink] during active drags so moving the pointer
  /// does not walk the item's RenderObject subtree every frame.
  Timer? _bubbleLinkTimer;

  /// Whether the selection changed since [_bubbleLink] was last parsed.
  bool _bubbleLinkStale = false;

  static const _bubbleLinkDebounce = Duration(milliseconds: 150);

  /// The bar's showings so far: each comes in anew, where the last one, if
  /// still fading out, goes at once.
  int _bubbleShows = 0;

  /// Whether the selection is the pointer's (a drag, a double click, a
  /// Shift+click in the text), which has the bar; one by the keys (Select
  /// All) has none.
  bool _pointerSelects = false;

  /// What the bar is over: the first and last characters of the text
  /// selected, each where it is built (none where its item is not).
  ({_SelectionEnd? start, _SelectionEnd? end})? _bubbleAt;

  /// The selection changed since [_bubbleAt] was read from it, the bar
  /// showing: read again as the bar is painted, in the frame the selection
  /// is (not the next one, the bar behind what it is over).
  bool _bubbleStale = false;

  /// The item the selection started in as the bar was placed: as it is
  /// renumbered (earlier history read in), so are the ends the bar is by.
  int _bubbleFrom = 0;

  bool _bubbleScheduled = false;

  /// The bar gone till the next press selects (a button of it used, a
  /// click elsewhere).
  void _hideBubble() {
    _pointerSelects = false;
    _bubbleLinkTimer?.cancel();
    _bubbleLinkTimer = null;
    _bubbleLinkStale = false;
    _resetBubbleImageState();
    _bubble.value = 0;
  }

  void _resetBubbleImageState() {
    _bubbleImageGen++;
    _bubbleImageTimer?.cancel();
    _bubbleImageTimer = null;
    if (_bubbleImageState.value != _SelectionImageCopyState.idle) {
      _bubbleImageState.value = _SelectionImageCopyState.idle;
    }
  }

  double? _selectionImageWidth() {
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (list == null || !list.attached || !list.hasSize) return null;
    final width = _columnIn(list.size.width).width;
    return width > 0 ? width : null;
  }

  Future<void> _copySelectionAsImage({required bool fromBubble}) async {
    if (fromBubble &&
        _bubbleImageState.value == _SelectionImageCopyState.copying) {
      return;
    }
    final notifications = IdeNotificationsScope.maybeOf(context);
    final failedText = context.l10n.chatCopyAsImageFailed;
    final blocks = resolveSelectionImageBlocks(
      selected: _selection.selectedItemBlocks(),
      itemCount: _feed.itemCount,
      itemAt: _shownAt,
      rowAt: _rowAt,
      isExpanded: _isExpanded,
      isFoldOpen: _isFoldOpen,
      summaryOf: _summaryOf,
      isHistoricalTodo: _folds.isSupersededTodo,
      isLiveTodo: _folds.isLiveTodo,
    );
    if (blocks.isEmpty) {
      if (fromBubble) {
        _hideBubble();
      } else {
        notifications?.notify(IdeSeverity.warning, failedText);
      }
      return;
    }
    final gen = ++_bubbleImageGen;
    _bubbleImageTimer?.cancel();
    _bubbleImageTimer = null;
    if (fromBubble) {
      _bubbleImageState.value = _SelectionImageCopyState.copying;
    }
    final image = await renderSelectionBlocksImage(
      context,
      blocks,
      contentWidth: _selectionImageWidth(),
    );
    if (!mounted || gen != _bubbleImageGen) return;
    final ok = image != null && await writeReplyImageToClipboard(image);
    if (!mounted || gen != _bubbleImageGen) return;
    if (ok) {
      if (fromBubble && _bubble.value != 0) {
        _bubbleImageState.value = _SelectionImageCopyState.copied;
        _bubbleImageTimer = Timer(const Duration(milliseconds: 900), () {
          if (mounted && gen == _bubbleImageGen) _hideBubble();
        });
      } else {
        _bubbleImageState.value = _SelectionImageCopyState.idle;
      }
      return;
    }
    _bubbleImageState.value = _SelectionImageCopyState.idle;
    if (fromBubble) _hideBubble();
    notifications?.notify(IdeSeverity.warning, failedText);
  }

  void _refreshBubbleLink() {
    _bubbleLinkTimer?.cancel();
    _bubbleLinkTimer = null;
    _bubbleLinkStale = false;
    _bubbleLink.value = _selectedLink();
  }

  void _scheduleBubbleLink() {
    _bubbleLinkStale = true;
    _bubbleLinkTimer?.cancel();
    _bubbleLinkTimer = Timer(_bubbleLinkDebounce, () {
      _bubbleLinkTimer = null;
      if (!mounted ||
          !_pointerSelects ||
          !_selection.hasSelection ||
          _selection.selectsAll) {
        return;
      }
      _refreshBubbleLink();
    });
  }

  void _selectionChanged() {
    _resetBubbleImageState();
    if (!_selection.hasSelection || _selection.selectsAll) {
      _bubbleLinkTimer?.cancel();
      _bubbleLinkTimer = null;
      _bubbleLinkStale = false;
      _bubble.value = 0;
    } else if (_pointerSelects) {
      if (_bubble.value == 0) {
        _bubbleLinkStale = true;
        _bubbleSoon();
      } else {
        _bubbleStale = true;
        if (_dragAt != null) {
          // Clear any stale Open action in O(1) and wait for the drag to
          // settle or end before calling selectedText().
          if (_bubbleLink.value != null) _bubbleLink.value = null;
          _scheduleBubbleLink();
        } else {
          _refreshBubbleLink();
        }
      }
    }
  }

  /// [_placeBubbleBy] the selection once it is laid out, for the bar to
  /// come in: once a frame however often it changed.
  void _bubbleSoon() {
    if (!mounted || _bubbleScheduled) return;
    _bubbleScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _bubbleScheduled = false;
      if (mounted) _placeBubbleBy();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// The bar over the selection as it is now, coming in.
  void _placeBubbleBy() {
    if (!_pointerSelects ||
        !_selection.hasSelection ||
        _selection.selectsAll ||
        !_readBubbleAt()) {
      return;
    }
    if (_dragAt != null) {
      if (_bubbleLink.value != null) _bubbleLink.value = null;
      _scheduleBubbleLink();
    } else if (_bubbleLinkStale || _bubble.value == 0) {
      _refreshBubbleLink();
    }
    if (_bubble.value == 0) _bubble.value = ++_bubbleShows;
  }

  /// [_bubbleAt] the selection as it is laid out now: over its text, not
  /// over a line break or blanks it starts or ends with (dragged from
  /// beside a message), which may be far from it. Whether any of it is
  /// built.
  bool _readBubbleAt() {
    _bubbleStale = false;
    final range = _selection.textRange() ?? _selection.range!;
    final (first, last) = range;
    _SelectionEnd? end(ChatTextPos pos, {required bool after}) =>
        switch (_selection.charRectAt(pos, after: after)) {
          (:final char, :final leaf) => (
            item: pos.item,
            char: char,
            leaf: leaf,
          ),
          null => null,
        };
    final next = (start: end(first, after: true), end: end(last, after: false));
    if (next.start == null && next.end == null) return false;
    _bubbleFrom = _selection.range!.$1.item;
    _bubbleAt = next;
    return true;
  }

  /// Where the bar goes in [layer] (the history's box), [size] as it is,
  /// by what shows of the selection as it is laid out now (see
  /// [SelectionBubble.placeBy]). None while none of it shows.
  Offset? _placeBubble(RenderBox layer, Size size) {
    if (_bubbleStale && _pointerSelects && _selection.hasSelection) {
      _readBubbleAt();
    }
    final at = _bubbleAt;
    if (at == null || size.isEmpty || !layer.hasSize) return null;
    // Its items renumbered (earlier history read in): where the ends are
    // now; fading out, where they were (not where the next press went).
    final shift = switch (_selection.range) {
      (final start, _) => start.item - _bubbleFrom,
      null => 0,
    };
    ({Rect char, Rect leaf})? shown(_SelectionEnd? end) {
      if (end == null) return null;
      final item = _selection.builtItems[end.item + shift];
      if (item == null || !item.attached || !item.hasSize) return null;
      final to = item.getTransformTo(layer);
      return (
        char: MatrixUtils.transformRect(to, end.char),
        leaf: MatrixUtils.transformRect(to, end.leaf),
      );
    }

    final start = shown(at.start);
    final end = shown(at.end);
    if (start == null && end == null) return null;
    final view = Offset.zero & layer.size;
    // An end built nowhere is past the view's edge on its side.
    final top = start?.char.top ?? view.top - 1;
    final bottom = end?.char.bottom ?? view.bottom + 1;
    final Rect across;
    if (start != null &&
        end != null &&
        (start.char.center.dy - end.char.center.dy).abs() <
            start.char.height / 2) {
      // Within a line: the characters selected.
      across = Rect.fromLTRB(start.char.left, 0, end.char.right, 0);
    } else {
      // Over lines: the text they are in.
      across = [
        ?start?.leaf,
        ?end?.leaf,
      ].reduce((a, b) => a.expandToInclude(b));
    }
    final around = Rect.fromLTRB(across.left, top, across.right, bottom);
    if (!around.overlaps(view)) return null;
    return SelectionBubble.placeBy(around.intersect(view), view, size);
  }

  /// The bar, while [_bubble] says it shows.
  Widget _buildBubble() => Listener(
    onPointerDown: (_) => _pressOnBubble = true,
    child: ValueListenableBuilder(
      valueListenable: _bubble,
      builder: (context, shown, _) {
        final l10n = context.l10n;
        // Between the user's messages' text and their muted text: the bar
        // reads, but does not outshine what is selected.
        final color = Color.lerp(AppColors.textMuted, AppColors.text, 0.45);
        return FadeAway(
          key: ValueKey(_bubbleShows),
          child: shown != 0
              ? TapRegion(
                  // A press elsewhere in the app. One in the history was
                  // seen there first (it hears it first, being deeper): it
                  // took the bar away and, starting a selection, may have
                  // had it come back, which this would undo.
                  onTapOutside: (event) {
                    if (event.pointer != _historyPress) _hideBubble();
                  },
                  child: PopIn(
                    // As the user's messages are: their fill and line.
                    child: ListenableBuilder(
                      listenable: Listenable.merge([
                        _bubbleLink,
                        _bubbleImageState,
                      ]),
                      builder: (context, _) {
                        final link = _bubbleLink.value;
                        final imageState = _bubbleImageState.value;
                        final imageCopied =
                            imageState == _SelectionImageCopyState.copied;
                        final imageCopying =
                            imageState == _SelectionImageCopyState.copying;
                        return SelectionBubble(
                          color: AppColors.bubbleFill,
                          border: AppColors.bubbleBorder(),
                          children: [
                            SelectionBubbleButton(
                              icon: SvgIcons.copy,
                              label: l10n.commonCopy,
                              color: color,
                              hover: AppColors.bubbleHover,
                              onTap: () {
                                _copySelection();
                                _hideBubble();
                              },
                            ),
                            SelectionBubbleButton(
                              icon: imageCopied
                                  ? Codicons.check
                                  : SvgIcons.image,
                              label: imageCopied
                                  ? l10n.turnCopied
                                  : l10n.turnCopyAsImage,
                              color: color,
                              hover: AppColors.bubbleHover,
                              active: imageCopied,
                              busy: imageCopying,
                              onTap: imageCopying
                                  ? null
                                  : () => unawaited(
                                      _copySelectionAsImage(fromBubble: true),
                                    ),
                            ),
                            if (link != null)
                              SelectionBubbleButton(
                                icon: Codicons.linkExternal,
                                label: l10n.chatOpenLink,
                                color: color,
                                hover: AppColors.bubbleHover,
                                onTap: () => _openSelectedLink(link),
                              ),
                            if (widget.onQuote case final quote?)
                              SelectionBubbleButton(
                                icon: SvgIcons.quote,
                                label: l10n.chatQuote,
                                color: color,
                                hover: AppColors.bubbleHover,
                                onTap: () => _quoteSelection(quote),
                              ),
                            if (widget.onQuoteAside case final aside?)
                              SelectionBubbleButton(
                                icon: SvgIcons.aside,
                                label: l10n.chatQuoteAside,
                                color: color,
                                hover: AppColors.bubbleHover,
                                onTap: () => _quoteSelection(aside),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                )
              : null,
        );
      },
    ),
  );

  /// Item [index]'s row, its text in the conversation's selection.
  Widget _selectable(int index, Widget child) => ChatSelectionItemScope(
    index: index,
    controller: _selection,
    // Text scrolled in it (a code block's) has its highlight move with it,
    // and a drag held over it its end with the pointer.
    child: NotificationListener<ScrollNotification>(
      onNotification: (_) {
        _selection.builtItems[index]?.markNeedsPaint();
        if (_dragAt != null) _scheduleDragReselect();
        return false;
      },
      child: ChatSelectionItem(
        index: index,
        controller: _selection,
        color:
            DefaultSelectionStyle.of(context).selectionColor ??
            AppColors.textSelection,
        child: child,
      ),
    ),
  );

  // --- Item-relative selection points --------------------------------------

  RenderSliverMultiBoxAdaptor? _findSliver() {
    RenderSliverMultiBoxAdaptor? found;
    void visit(RenderObject object) {
      if (found != null) return;
      if (object is RenderSliverMultiBoxAdaptor) {
        found = object;
      } else {
        object.visitChildren(visit);
      }
    }

    final root = _listKey.currentContext?.findRenderObject();
    if (root != null) visit(root);
    return found;
  }

  /// Laid-out items (built and positioned, not merely kept alive).
  Iterable<RenderBox> _laidOutItems() sync* {
    final sliver = _findSliver();
    if (sliver == null || !sliver.attached) return;
    for (var child = sliver.firstChild; child != null;) {
      // (One given no place in this layout yet, after a jump: not where it
      // shows.)
      final placed =
          (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset !=
          null;
      if (placed && child.hasSize && _indexOf(child) < _feed.itemCount) {
        yield child;
      }
      child = sliver.childAfter(child);
    }
  }

  /// Whether item [index] is scrolled past the top, where the editor on it
  /// sticks (see [_editorTop]).
  bool _scrolledPast(int index) {
    for (final item in _laidOutItems()) {
      if (_indexOf(item) > index) return true;
      if (_indexOf(item) < index) continue;
      final viewport = RenderAbstractViewport.maybeOf(item);
      if (viewport is! RenderBox) return false;
      final top =
          item.localToGlobal(Offset.zero, ancestor: viewport).dy +
          _gapBefore(index);
      return top < _editorInset;
    }
    return false;
  }

  /// The item of a laid-out row.
  int _indexOf(RenderBox item) =>
      _itemOfRow((item.parentData! as SliverMultiBoxAdaptorParentData).index!);

  void _syncEdgeFades() {
    if (!_scrollController.hasClients) return;
    final position =
        _scrollController.position as _BottomAnchoredScrollPosition;
    if (!position.hasContentDimensions) return;
    final below = position.pixels < position.bottomPixels - 0.5;
    final above = position.pixels > position.minScrollExtent + 0.5;
    final long =
        _long ||
        position.maxScrollExtent - position.minScrollExtent >=
            position.viewportDimension * ChatMinimap.longAfter;
    if (long) _longFeeds[_feed] = true;
    if (below != _contentBelow || above != _contentAbove || long != _long) {
      setState(() {
        _contentBelow = below;
        _contentAbove = above;
        _long = long;
      });
    }
  }

  bool _handleMetricsChanged(ScrollMetricsNotification notification) {
    // Let go of as it laid out (see [_replyStart]).
    if (_shownAtBottom != _atBottom) {
      setState(() => _shownAtBottom = _atBottom);
    }
    _syncEdgeFades();
    _scheduleStickyUpdate();
    _editorMoved.value++;
    _wantEarlier();
    return false;
  }

  /// Whether the list, following the reply to a message sent, stops with
  /// the message at the top ([ReplyScroll.start]): until the user takes it
  /// back to the end, or the turn ends.
  bool _toReplyStart = false;

  /// The offset that has the message of the turn under way at the top,
  /// as its stuck copy would be, while the list stops there; null while it
  /// does not, or the message is not laid out. Read during layout.
  double? _replyStart() {
    if (!_toReplyStart || ReplyScroll.current.value != ReplyScroll.start) {
      return null;
    }
    final index = (_liveStart ?? 0) - 1;
    if (index < 0) return null;
    for (final item in _laidOutItems()) {
      if (_indexOf(item) != index) continue;
      final offset =
          (item.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset;
      final sliver = _findSliver();
      if (offset == null || sliver == null) return null;
      return sliver.constraints.precedingScrollExtent +
          offset +
          _gapBefore(index) -
          _stickyInset;
    }
    return null;
  }

  int? _latestHumanPromptIndex() {
    for (var i = _feed.itemCount - 1; i >= 0; i--) {
      if (_feed.itemAt(i) case UserMessageItem(
        queued: false,
        fromAgent: null,
      )) {
        return i;
      }
    }
    return null;
  }

  /// Scroll offset that pins the newly sent human prompt to the top of the
  /// viewport ("clean-canvas" tail space shrinking 1:1 as the reply grows).
  /// Returns null when no turn is pinned or the pinned prompt has already
  /// scrolled above the viewport.
  double? _pinnedTurnTop() {
    final pinned = _pinnedUserIndex;
    if (pinned == null ||
        widget.underTitle ||
        pinned <= 0 ||
        pinned >= _feed.itemCount ||
        !_isHumanPrompt(_feed.itemAt(pinned))) {
      return null;
    }
    final sliver = _findSliver();
    if (sliver == null || !sliver.attached) return null;
    int? firstLaidOut;
    for (final item in _laidOutItems()) {
      final idx = _indexOf(item);
      firstLaidOut ??= idx;
      if (idx != pinned) continue;
      final offset =
          (item.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset;
      if (offset == null) break;
      final top =
          sliver.constraints.precedingScrollExtent +
          offset +
          _gapBefore(pinned) -
          _chatTopPadding;
      return math.max(0.0, top);
    }
    if (firstLaidOut != null && firstLaidOut > pinned) return null;
    if (_listController.isAttached &&
        _listController.numberOfItems == _rows.length) {
      final rowIdx = _rowOf(pinned);
      var sum = 0.0;
      for (var r = 0; r < rowIdx; r++) {
        sum += _listController.extentForIndex(r).$1;
      }
      final top =
          sliver.constraints.precedingScrollExtent +
          sum +
          _gapBefore(pinned) -
          _chatTopPadding;
      return math.max(0.0, top);
    }
    return null;
  }

  void _setAnchored(bool value) {
    _scrollController.anchored = value;
    if (_shownAtBottom != value) setState(() => _shownAtBottom = value);
  }

  /// Where the turn's status row is, while it is the last item.
  int? _statusIndex;

  int? _lastStatusIndex() {
    final count = _feed.itemCount;
    return count > 0 && _feed.itemAt(count - 1) is LiveStatusItem
        ? count - 1
        : null;
  }

  /// Whether the live turn currently streaming was initiated by an inbound
  /// `<agent-message>` (peer/worker/watchdog wakeup) rather than typed by the
  /// user.
  bool get _liveTurnFromAgent {
    for (var i = _feed.itemCount - 1; i >= 0; i--) {
      if (_feed.itemAt(i) case UserMessageItem(
        queued: false,
        :final fromAgent,
      )) {
        return fromAgent != null;
      }
    }
    return false;
  }

  void _handleSessionChanged() {
    final prepended = _session?.prependedCount ?? 0;
    final moved = prepended - _prependedSeen;
    _prependedSeen = prepended;
    if (moved > 0) _shiftIndexes(moved);
    // The turn's status row, the last, put on below what came in before
    // it: what is selected in it with it, not on what came in its place.
    final statusWas = _statusIndex == null ? null : _statusIndex! + moved;
    final count = _feed.itemCount;
    _statusIndex = _lastStatusIndex();
    if (statusWas != null &&
        _statusIndex != null &&
        statusWas < count &&
        _feed.itemAt(statusWas) is! LiveStatusItem) {
      _selection.moveItem(statusWas, _statusIndex!);
      if (_dragRow case final row? when row.index == statusWas) {
        _dragRow = (
          index: _statusIndex!,
          box: row.box,
          above: row.above,
          scrolled: row.scrolled,
        );
      }
    }
    final startedStreaming = _feed.isStreaming && !_wasLive;
    final ended = _wasLive && !_feed.isStreaming;
    _wasLive = _feed.isStreaming;
    if (moved > 0 || ended || startedStreaming) _steady.clear();
    // A turn the agent took up on its own (a background task's report or an
    // inbound `<agent-message>` peer wakeup) leaves the user reading where
    // they are, the turns they read open.
    final sent =
        _feed.isStreaming && !_feed.isUnprompted && !_liveTurnFromAgent;
    _syncOrchestratorBinding();
    _refold();
    if (_bubble.value != 0 && _pointerSelects) _bubbleStale = true;
    // Once folded: what of them is hidden takes no room.
    if (moved > 0) {
      // If prepending earlier history completed a split turn (or split quick
      // step run) whose tail was already shown at index 0, keep that fold open
      // so items the user was looking at do not suddenly collapse away.
      if (moved < _feed.itemCount) {
        if (_folds.workAt(moved) case final fold? when fold.start < moved) {
          _foldOpen[fold.key] = true;
        }
        if (_folds.stepsAt(moved) case final fold? when fold.start < moved) {
          _foldOpen[fold.key] = true;
        }
      }
      if (_keepAbove(moved)) {
        _held = null;
      } else if (_held case (:final index, :final above)) {
        _held = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _keepAt(index + moved, above);
        });
      }
    }
    if (sent) _unfoldedTurns.clear();
    if (ended && !_atBottom) {
      if (_lastTurnWork() case final fold?) _unfoldedTurns.add(fold.start);
    }
    final wordsOnly =
        _feed.isStreaming &&
        !startedStreaming &&
        moved == 0 &&
        count == _itemCountSeen &&
        _statusShowing == _statusShown;
    final userSendSeq = _session?.userSendSeq ?? 0;
    final sentHumanMessage = userSendSeq > _userSendSeqSeen;
    _userSendSeqSeen = userSendSeq;
    final editing = _editingIndex;
    if (startedStreaming) _closingIndex = null;
    if (sentHumanMessage) _editDrafts[_feed] = null;
    if (_editDrafts[_feed] case final drafts?) {
      drafts.removeWhere(
        (i, _) => i >= _feed.itemCount || _feed.itemAt(i) is! UserMessageItem,
      );
      if (drafts.isEmpty) _editDrafts[_feed] = null;
    }
    if (sentHumanMessage ||
        (editing != null &&
            (editing >= _feed.itemCount ||
                _feed.itemAt(editing) is! UserMessageItem))) {
      _editingIndex = null;
      _editingBaseline = null;
      _setEditorRevealValueSilent(1);
      _clearEditorScrollTracking();
      _feed.editing = null;
    }
    _syncEditNotifiers();
    if (_pinnedUserIndex case final p?
        when p >= _feed.itemCount || !_isHumanPrompt(_feed.itemAt(p))) {
      _pinnedUserIndex = null;
    }
    // Sending a message always brings the live turn into view and pins the
    // newly sent prompt to the top of a clean canvas.
    if ((startedStreaming && sent) || sentHumanMessage) {
      if (!widget.underTitle) {
        final prompt = _latestHumanPromptIndex();
        _pinnedUserIndex = prompt != null && prompt > 0 ? prompt : null;
      }
      _jumpToBottom();
      if (startedStreaming && sent) _toReplyStart = true;
    }
    if (ended) _toReplyStart = false;
    if (!wordsOnly) {
      _syncUsageSession();
      if (_usageCalls.isNotEmpty) _turnUsage = _computeTurnUsage();
    }
    _itemCountSeen = count;
    _itemsCame();
    _scheduleStickyUpdate();
    if (wordsOnly) {
      _showWords();
    } else {
      _showNow();
    }
    _wantEarlier();
  }

  bool _sameImages(List<ImageAttachment> a, List<ImageAttachment> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.number != y.number) return false;
      if (identical(x, y)) continue;
      if (x.mediaType != y.mediaType || !listEquals(x.bytes, y.bytes)) {
        return false;
      }
    }
    return true;
  }

  void _captureEditBaseline(int index, {ChatFeed? feed}) {
    final target = feed ?? _feed;
    if (_editingIndex != index) return;
    if (_editDrafts[target]?[index] case final saved?
        when saved.initialContent != null && saved.initialImages != null) {
      _editingBaseline = (
        content: saved.initialContent!,
        images: saved.initialImages!,
      );
      return;
    }
    final composer = _editComposerKey.currentState;
    if (composer?.initialContent case final content?
        when composer?.initialImages != null) {
      _editingBaseline = (content: content, images: composer!.initialImages!);
    }
  }

  ({String? content, List<ImageAttachment>? images}) _editBaseline(
    int index, {
    ChatFeed? feed,
  }) {
    final target = feed ?? _feed;
    final saved = _editDrafts[target]?[index];
    if (saved?.initialContent != null && saved?.initialImages != null) {
      return (content: saved!.initialContent, images: saved.initialImages);
    }
    final composer = _editComposerKey.currentState;
    if (composer?.initialContent != null && composer?.initialImages != null) {
      return (
        content: composer!.initialContent,
        images: composer.initialImages,
      );
    }
    if (target == _feed && _editingIndex == index && _editingBaseline != null) {
      return (
        content: _editingBaseline!.content,
        images: _editingBaseline!.images,
      );
    }
    return (content: null, images: null);
  }

  bool _isEditingDirty(int index, {ChatFeed? feed}) {
    final target = feed ?? _feed;
    if (!target.canEditMessages) return false;
    final editing = target.editing;
    if (editing == null || editing.index != index) return false;
    final draft = editing.draft;
    if (!draft.saved) return false;
    final baseline = _editBaseline(index, feed: target);
    if (baseline.content == null || baseline.images == null) return true;
    return draft.content != baseline.content ||
        !_sameImages(draft.images, baseline.images!);
  }

  void _saveCurrentEditDraft({ChatFeed? feed, bool resetCleanDraft = false}) {
    final target = feed ?? _feed;
    final index = _editingIndex;
    final editing = target.editing;
    if (index == null ||
        editing == null ||
        editing.index != index ||
        !target.canEditMessages) {
      return;
    }
    if (_isEditingDirty(index, feed: target)) {
      final baseline = _editBaseline(index, feed: target);
      if (baseline.content != null && baseline.images != null) {
        (_editDrafts[target] ??= {})[index] = (
          draft: editing.draft,
          initialContent: baseline.content,
          initialImages: baseline.images,
        );
      }
    } else {
      _clearEditDraft(index, feed: target);
      if (resetCleanDraft && editing.draft.saved) {
        target.editing = (index: index, draft: ComposerDraft());
      }
    }
  }

  void _clearEditDraft(int index, {ChatFeed? feed}) {
    final target = feed ?? _feed;
    final drafts = _editDrafts[target];
    if (drafts == null) return;
    drafts.remove(index);
    if (drafts.isEmpty) _editDrafts[target] = null;
  }

  void _startEditing(int index) {
    final item = _feed.itemAt(index);
    if (item is! UserMessageItem) return;
    if (_editingIndex == index) return;
    _saveCurrentEditDraft();
    // Until the editor reports its height, hold the message's.
    final box = _laidOutItems()
        .where((box) => _indexOf(box) == index)
        .firstOrNull;
    if (_feed.canEditMessages) {
      final saved = _editDrafts[_feed]?[index];
      _feed.editing = (index: index, draft: saved?.draft ?? ComposerDraft());
    }
    _editorClose.stop();
    // Not following the end as the editor grows: that would push its top out
    // of a short view, the end of the list in view but not the editor
    // (#1257). It is brought into view as it grows (_ensureEditorVisible);
    // closed, it follows again. A click opened it: the press stopped the list
    // following while held, to follow again as it is let go, after this
    // (the message hears it first, see _handlePointerUp); it is this that
    // has it follow again now.
    final followedBeforeEdit =
        _scrollController.anchored || _followedBeforePress;
    _followedBeforePress = false;
    _scrollController.anchored = false;
    _clearEditorScrollTracking();
    _followedBeforeEdit = followedBeforeEdit;
    _revealEditor = true;
    _editorHeightMeasured = false;
    _editorOpenBottomGap = null;
    if (box != null && _scrollController.hasClients) {
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport != null) {
        _editorOpenBottomGap =
            _scrollController.position.pixels -
            viewport.getOffsetToReveal(box, 1).offset;
      }
    }
    final previousEditing = _editingIndex;
    final needsRowSync =
        _isHidden(index) ||
        (previousEditing != null && _isHidden(previousEditing));
    final initialHeight = box == null
        ? 0.0
        : math.max(
            0.0,
            box.size.height - _gapBefore(index) - _userHeaderExtent(index),
          );
    final editorFrom = box == null ? null : UserMessageBubble.frameIn(box);
    // Stuck to the top, it takes the place of the message's copy there, in
    // one go: nothing moves under it to follow.
    final immediate =
        MediaQuery.disableAnimationsOf(context) || _scrolledPast(index);

    void apply() {
      _closingIndex = null;
      _editingIndex = index;
      _editingText = item.text;
      _editingImages = item.images;
      _editingBaseline = null;
      _editComposerKey = GlobalKey();
      _editorHeight = _editorFromHeight = initialHeight;
      _editorHeightNotifier.setSilent(initialHeight);
      _editorFrom = editorFrom;
      _setEditorRevealValueSilent(immediate ? 1 : 0);
    }

    if (needsRowSync) {
      setState(() {
        apply();
        _syncEditNotifiers(silent: true);
      });
    } else {
      apply();
      _syncEditNotifiers();
    }
    _editorMoved.value++;
    if (!immediate) {
      _editorReveal.animateWith(
        _EditorRevealSimulation(
          _motionDuration.inMicroseconds / Duration.microsecondsPerSecond,
        ),
      );
    }
  }

  /// A press elsewhere in this conversation's column (its title bar, its
  /// history, the composer below) closes an unmodified editor. Unsent edits
  /// (changed text or images) stay open until explicitly canceled (Esc) or
  /// replaced by sending a new message (#1353). One beside the column (the
  /// sidebar, to go to another conversation) leaves it open as well.
  void _handleTapOutsideEditor(PointerDownEvent event) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final column = box.localToGlobal(Offset.zero) & box.size;
    final x = event.position.dx;
    if (x < column.left || x > column.right) return;
    final index = _editingIndex;
    if (index != null && _isEditingDirty(index)) return;
    _cancelEditing();
  }

  /// Whether the list followed its end when the editor opened.
  bool _followedBeforeEdit = false;

  void _clearEditorScrollTracking() {
    _revealEditor = false;
    _editorOpenedUpward = false;
    _followedBeforeEdit = false;
    _closingAnchorIndex = null;
    _closingBottomGap = null;
    _followAfterClose = false;
  }

  /// Releases the close-animation bottom anchor and restores bottom following
  /// once [_HeightMotion] finishes its final frame (one frame after
  /// [_editorClose] because [_HeightMotion] starts in a post-frame callback).
  void _finishClosingAfterMotion({int frames = 2}) {
    final anchor = _closingAnchorIndex;
    final follow = _followAfterClose;
    void finish() {
      if (!mounted || _editingIndex != null) return;
      if (_closingAnchorIndex == anchor) {
        _closingAnchorIndex = null;
        _closingBottomGap = null;
      }
      if (follow && _followAfterClose) {
        _followAfterClose = false;
        _scrollController.anchored = true;
        _listKey.currentContext?.findRenderObject()?.markNeedsLayout();
      }
    }

    void step(int remaining) {
      if (remaining <= 0) {
        finish();
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _editingIndex != null) return;
        step(remaining - 1);
      });
    }

    step(frames);
  }

  void _cancelEditing() {
    if (_editingIndex case final index?) _clearEditDraft(index);
    _editingBaseline = null;
    _feed.editing = null;
    _revealEditor = false;
    // A click on text below the editor closes it on pointer down, right after
    // [_handlePointerDown] remembered [_dragRow]: keeping that anchor while the
    // button is still held would scroll the list backward as the editor shrinks
    // above it, then snap back when closing finishes.
    _dragRow = null;
    final followAfter = _editingIndex != null && _followedBeforeEdit;
    final openedUpward = _editorOpenedUpward;
    _editorOpenedUpward = false;
    if (_editingIndex case final index?) {
      // Back to the message: from the editor's height to its own, the
      // editor's frame shrinking back into the message's (stuck to the top,
      // to the message's copy there, in one go).
      final animate = !_scrolledPast(index);
      if (animate) _animateItem(index);
      final close =
          animate &&
          _editorFrom != null &&
          !MediaQuery.disableAnimationsOf(context);
      _closingAnchorIndex = null;
      _closingBottomGap = null;
      if (animate && openedUpward && _scrollController.hasClients) {
        final placeholder = _editorPlaceholderKey.currentContext
            ?.findRenderObject();
        final viewport = placeholder == null
            ? null
            : RenderAbstractViewport.maybeOf(placeholder);
        if (placeholder != null && viewport != null) {
          _closingAnchorIndex = index;
          _closingBottomGap =
              _scrollController.position.pixels -
              viewport.getOffsetToReveal(placeholder, 1).offset;
        }
      }
      _followAfterClose = followAfter;
      _editorReveal.stop();
      final needsRowSync = _isHidden(index);
      void apply() {
        _editingIndex = null;
        _closingIndex = close ? index : null;
        _closingFrom = _editorOpened;
      }

      if (needsRowSync) {
        setState(() {
          apply();
          _syncEditNotifiers(silent: true);
        });
      } else {
        apply();
        _syncEditNotifiers();
      }
      _editorMoved.value++;
      if (close) {
        _editorClose.forward(from: 0);
      } else {
        // Without a close animation, let the single shrunk layout settle with
        // the bottom anchor (if any) before restoring bottom following.
        if (_closingAnchorIndex != null) {
          _finishClosingAfterMotion(frames: 1);
        } else if (followAfter) {
          _followAfterClose = false;
          _scrollController.anchored = true;
        }
      }
    }
  }

  void _setEditorHeight(double height) {
    if (height == _editorHeight || _editingIndex == null) return;
    if (_editorHeightMeasured && _editorReveal.isCompleted) {
      _editorOpenBottomGap = null;
    }
    _editorHeightMeasured = true;
    _revealEditor = true;
    _editorHeight = height;
    _editorHeightNotifier.value = height;
    _editorMoved.value++;
  }

  /// Room below the last item of the history list.
  static const _chatBottomPadding = 24.0;

  /// Bottom margin preserved under the editor while revealing it:
  /// - When opening with enough room below the bubble for the full editor plus
  ///   [_chatBottomPadding], keep [_chatBottomPadding] so the list stays still
  ///   and the editor opens purely downward.
  /// - Otherwise anchor the editor's bottom at the bubble's original bottom
  ///   (smoothly lifting to at least [_chatBottomPadding] if it started closer),
  ///   so the editor opens purely upward instead of dipping toward the composer.
  double _editorRevealBottomInset() {
    final gap = _editorOpenBottomGap;
    if (gap == null) return _chatBottomPadding;
    final grow = math.max(0.0, _editorHeight - _editorFromHeight);
    if (gap >= grow + _chatBottomPadding) {
      _editorOpenedUpward = false;
      return _chatBottomPadding;
    }
    _editorOpenedUpward = true;
    final target = math.max(gap, _chatBottomPadding);
    return lerpDouble(gap, target, _editorOpened)!;
  }

  /// How far the list is to move during layout so an opening or growing editor
  /// stays in view each frame without dipping under the composer or snapping
  /// once the reveal animation finishes. Capped so the editor's top never
  /// leaves the view (or scrolls past its sticky position when stuck).
  double? _keepEditorVisibleLaidOut() {
    if (!_revealEditor) return null;
    final index = _editingIndex;
    if (index == null || !_scrollController.hasClients) {
      _revealEditor = false;
      return null;
    }
    final sliver = _findSliver();
    if (sliver == null) return null;
    final placeholder =
        (_editorPlaceholderKey.currentContext as Element?)?.renderObject
            as RenderBox?;
    if (placeholder == null || !placeholder.attached) {
      return null;
    }
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      final offset = data.layoutOffset;
      if (offset != null && _indexOf(child) == index) {
        final inRow = _laidOutTopIn(placeholder, child);
        if (inRow == null) return null;
        final position = _scrollController.position;
        final top = sliver.constraints.precedingScrollExtent + offset + inRow;
        final bottom = top + _editorShownHeight;
        final revealBottom =
            bottom + _editorRevealBottomInset() - position.viewportDimension;
        final revealTop = top - _editorInset;
        var target = math.max(position.pixels, revealBottom);
        target = _sticks
            ? math.min(target, math.max(position.pixels, revealTop))
            : math.min(target, revealTop);
        target = target.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        final move = target - position.pixels;
        if (move.abs() < 0.5) {
          if (_editorReveal.isCompleted) _revealEditor = false;
          return null;
        }
        return move;
      }
      child = sliver.childAfter(child);
    }
    return null;
  }

  /// While an upward-opened editor closes, keeps its row's bottom edge
  /// anchored at [_closingBottomGap] so it shrinks downward into its bubble
  /// rather than pulling the bubble upward.
  double? _keepEditorClosingLaidOut() {
    final index = _closingAnchorIndex;
    final gap = _closingBottomGap;
    if (index == null || gap == null || !_scrollController.hasClients) {
      return null;
    }
    final sliver = _findSliver();
    if (sliver == null) return null;
    for (var child = sliver.firstChild; child != null;) {
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      final offset = data.layoutOffset;
      if (offset != null && _indexOf(child) == index) {
        final position = _scrollController.position;
        final extent = _listController.extentForIndex(_rowOf(index)).$1;
        final bottom =
            sliver.constraints.precedingScrollExtent + offset + extent;
        final target = (bottom + gap - position.viewportDimension).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        final move = target - position.pixels;
        return move.abs() < 0.5 ? null : move;
      }
      child = sliver.childAfter(child);
    }
    return null;
  }

  /// Room above the editor stuck to the top of the list: as above the
  /// stuck message it opens from.
  double get _editorInset => _stickyInset;

  /// Where the editor goes, relative to [layer]: on its placeholder, but
  /// never above the top of the list (it sticks there once scrolled past),
  /// unless the user's messages do not stick ([_sticks]). Null when the
  /// placeholder is out of the built items, out of view.
  double? _editorTop(RenderBox layer) {
    final inset = _editorInset;
    // Closing: on the message, below its gap (its placeholder is gone).
    if (_closingIndex case final index?) {
      final item = _laidOutItems()
          .where((box) => _indexOf(box) == index)
          .firstOrNull;
      if (item == null) return null;
      final top = _topIn(
        layer,
        item,
        _gapBefore(index) + _userHeaderExtent(index),
      );
      return _sticks ? math.max(top, inset) : top;
    }
    // Not findRenderObject: painted in the frame whose layout dropped the
    // placeholder's item, its element is inactive (and its box detached)
    // until the frame ends.
    final placeholder =
        (_editorPlaceholderKey.currentContext as Element?)?.renderObject
            as RenderBox?;
    if (placeholder != null && placeholder.attached && placeholder.hasSize) {
      final top = _topIn(layer, placeholder, 0);
      return _sticks ? math.max(top, inset) : top;
    }
    final first = _laidOutItems().firstOrNull;
    final index = _editingIndex;
    if (_sticks && first != null && index != null && index < _indexOf(first)) {
      return inset;
    }
    return null;
  }

  /// How far [y] in [box] is below the top of [layer], in [layer]'s units:
  /// not the difference of their places on screen, which the window's zoom
  /// scales (see [UiZoom]) while [layer] paints in units of its own.
  static double _topIn(RenderBox layer, RenderBox box, double y) =>
      MatrixUtils.transformPoint(box.getTransformTo(layer), Offset(0, y)).dy;

  // --- The sticky user message ---------------------------------------------

  /// Room above the stuck message: as above the list's first item, and at
  /// its sides where it is as wide as the chat lets it be (the gutter).
  double get _stickyInset => _chatTopPadding;

  /// Height of the fade under the stuck message, over the transcript
  /// scrolling beneath it.
  static const _stickyFade = 16.0;

  /// How far the list scrolls while the stuck message comes in (and goes
  /// as the next pushes it away): as far as the list's top fade reaches.
  double get _stickyEase => _topFade;

  /// How deep the list's top fade is: less under a row, which keeps it
  /// apart from what is above already ([ChatHistoryView.underTitle]).
  double get _topFade => widget.underTitle ? 24 : 32;

  /// Which copies are built is settled after layout, with the items where
  /// the scroll put them: a frame late, but ready before any scroll brings
  /// their message to the top (the one at the top now is built in layout,
  /// besides). Which one shows, and where, is read at paint ([_stickyTop]),
  /// so a copy takes over in the very frame its message scrolls past.
  /// Whether the user's messages stick to the top (see [UserMessageStyle]).
  static bool get _sticks =>
      UserMessageStyle.current.value == UserMessageStyle.sticky;

  void _handleStyleChanged() {
    setState(() {});
    _editorMoved.value++;
    _scheduleStickyUpdate();
  }

  void _handleVerboseChanged() {
    _steady.clear();
    _foldSummaries.clear();
    _liveFoldSummaries.clear();
    _refold();
    _syncRows();
    setState(() {});
  }

  void _scheduleStickyUpdate() {
    if (_stickyUpdateScheduled) return;
    _stickyUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stickyUpdateScheduled = false;
      if (!mounted) return;
      final indices = {
        ?_topTurnMessage(),
        if (_sticks)
          for (final item in _laidOutItems())
            if (_sticksAt(_indexOf(item))) _indexOf(item),
      };
      if (setEquals(indices, _stickyIndices)) return;
      _stickyKeys.removeWhere((index, _) => !indices.contains(index));
      setState(() => _stickyIndices = indices);
    });
  }

  /// Whether the item at [index] is a message the user sent, which sticks
  /// at the top: not a subagent's.
  bool _sticksAt(int index) => switch (_feed.itemAt(index)) {
    UserMessageItem(fromAgent: null) => true,
    _ => false,
  };

  /// The user message of the turn at the top of the view: the last one
  /// scrolled past the top. (It keeps the top while the next one, below,
  /// pushes it away.)
  int? _topTurnMessage() {
    if (!_sticks) return null;
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (list == null || !list.attached || !list.hasSize) return null;
    int? first;
    int? passed;
    for (final item in _laidOutItems()) {
      final index = _indexOf(item);
      first ??= index;
      if (!_sticksAt(index)) continue;
      if (_messageTop(index, list)! >= _stickyInset) break;
      passed = index;
    }
    if (passed != null || first == null) return passed;
    // Scrolled past long ago: above the laid-out items.
    for (var index = first - 1; index >= 0; index--) {
      if (_sticksAt(index)) return index;
    }
    return null;
  }

  /// Top of the laid-out message [index] (below its gap), relative to the
  /// [list]; null when it is not laid out. Measured within the list, which
  /// is laid out when this is read from the sticky's layout (its ancestors
  /// may not be yet).
  double? _messageTop(int index, RenderBox list) {
    for (final item in _laidOutItems()) {
      if (_indexOf(item) != index) continue;
      return item
          .localToGlobal(
            Offset(0, _gapBefore(index) + _userHeaderExtent(index)),
            ancestor: list,
          )
          .dy;
    }
    return null;
  }

  /// Where the stuck message goes (its layer and the list share their top):
  /// at the top once its own copy has scrolled past, pushed up and away by
  /// the next message. Null (not shown) while its own copy is in place.
  double? _stickyTop(int index) {
    if (_topTurnMessage() != index) return null;
    final sticky =
        _stickyKeys[index]?.currentContext?.findRenderObject() as RenderBox?;
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (sticky == null || !sticky.hasSize || list == null) return null;
    for (final item in _laidOutItems()) {
      final next = _indexOf(item);
      if (next <= index || !_sticksAt(next)) {
        continue;
      }
      final nextTop = _messageTop(next, list)!;
      if (nextTop <= 0) return null;
      return math.min(0.0, nextTop - sticky.size.height);
    }
    return 0;
  }

  /// How far in the stuck message [index] has come, 0 to 1; null while it is
  /// not stuck. It takes over from its message in the list faded at the top
  /// as that one was, by the list's top fade, and loses that fade as the
  /// list scrolls on, the fade below it coming in; pushed away by the next
  /// message, it fades at the top as the list does again.
  double? _stickyIn(int index) {
    final top = _stickyTop(index);
    if (top == null) return null;
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    final message = list == null ? null : _messageTop(index, list);
    // Not laid out: scrolled past long ago.
    final past = message == null ? _stickyEase : _stickyInset - message;
    return (math.min(past, _stickyEase + top) / _stickyEase).clamp(0.0, 1.0);
  }

  /// How much of the list's top fade there is: under the stuck message,
  /// the fade below it comes in with it; the list's own is always there.
  double _listTopFade() {
    final cover = _stickyCover();
    if (cover == null || cover <= 0) return 1;
    return _stickyIn(_topTurnMessage()!) ?? 1;
  }

  /// How far down the stuck message covers the list, above its fade; null
  /// while none is. Read as the list is painted, the stuck one being where
  /// [_stickyTop] puts it.
  double? _stickyCover() {
    final index = _topTurnMessage();
    if (index == null || index == _editingIndex) return null;
    final top = _stickyTop(index);
    final sticky =
        _stickyKeys[index]?.currentContext?.findRenderObject() as RenderBox?;
    if (top == null || sticky == null || !sticky.hasSize) return null;
    return top + sticky.size.height - _stickyFade;
  }

  Widget _buildSticky(int index) {
    final item = _feed.itemAt(index) as UserMessageItem;
    final repaint = Listenable.merge([_scrollController, _editorMoved]);
    // A copy of the message in the list: not read out twice.
    return ExcludeSemantics(
      child: ClipRect(
        // Faded at the top as the list is, while it comes in and goes.
        child: EdgeFadeMask(
          top: true,
          bottom: false,
          topFadeLength: _topFade,
          topFadeAmount: () => 1 - (_stickyIn(index) ?? 1),
          repaint: repaint,
          child: _StickyFollower(
            top: (_) => _stickyTop(index),
            repaint: repaint,
            child: Align(
              alignment: Alignment.topCenter,
              child: Listener(
                onPointerDown: (_) => _pressOnSticky = true,
                // Not in the list: pass scrolling on.
                onPointerSignal: _forwardWheel,
                onPointerPanZoomStart: _startForwardedPan,
                onPointerPanZoomUpdate: _updateEditorPan,
                onPointerPanZoomEnd: _endForwardedPan,
                child: Column(
                  key: _stickyKeys.putIfAbsent(index, GlobalKey.new),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Nothing under it: the transcript is hidden there (see
                    // _stickyCover), not painted over, as over the window's
                    // material no color would match the page around it.
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        _gutter,
                        _stickyInset,
                        _gutter,
                        0,
                      ),
                      child: ChatColumn(
                        maxWidth: widget.maxContentWidth,
                        right: _columnRight,
                        left: _columnLeft,
                        room: _room,
                        roomFrom: ChatMinimap.roomFrom,
                        roomRight: _roomRight,
                        child: UserMessageBubble(
                          key: ValueKey(('sticky', index)),
                          text: item.text,
                          images: item.images,
                          onEdit: () => _startEditing(index),
                          onRewind: !item.queued && item.fromAgent == null
                              ? _rewindAt(index)
                              : null,
                        ),
                      ),
                    ),
                    // Where the transcript fades back in.
                    const SizedBox(height: _stickyFade),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorLayer(int index) {
    final closing = _editingIndex == null;
    final morphTarget = _editorFrom != null;
    // The editor's text area scrolls on its own. It is not inside the list,
    // so its scroll notifications would reach the history's scrollbar as
    // if they were the list's (depth 0) and move its thumb: keep them here.
    return NotificationListener<ScrollNotification>(
      key: const ValueKey('editor'),
      onNotification: (_) => true,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) => true,
        child: ClipRect(
          child: _StickyFollower(
            top: _editorTop,
            repaint: Listenable.merge([
              _scrollController,
              _editorMoved,
              _editorReveal,
              _editorClose,
            ]),
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: _gutter),
                child: ChatColumn(
                  maxWidth: widget.maxContentWidth,
                  right: _columnRight,
                  left: _columnLeft,
                  room: _room,
                  roomFrom: ChatMinimap.roomFrom,
                  roomRight: _roomRight,
                  // Opening, the message's frame grows into the editor's;
                  // without one, as much of it as its placeholder has room
                  // for. It does not cover what is below it yet.
                  child: AnimatedBuilder(
                    animation: Listenable.merge([
                      _editorReveal,
                      _editorClose,
                      if (!morphTarget) _editorHeightNotifier,
                    ]),
                    builder: (context, child) => morphTarget
                        ? UserMessageEditMorph(
                            from: _editorFrom!,
                            progress: closing
                                ? _closingFrom *
                                      (1 -
                                          _motionCurve.transform(
                                            _editorClose.value,
                                          ))
                                : _editorOpened,
                            closing: closing,
                            border: _feed.canEditMessages
                                ? AppColors.bubbleBorder(focused: true)
                                : AppColors.bubbleBorder(),
                            child: child,
                          )
                        : ClipRect(
                            clipper: _RevealClipper(_editorShownHeight),
                            clipBehavior: _editorReveal.isCompleted
                                ? Clip.none
                                : Clip.hardEdge,
                            child: child,
                          ),
                    child: ListenableBuilder(
                      listenable: _editorMorphing,
                      builder: (context, _) {
                        final morphing = _editorMorphing.value;
                        return OpticalRepaintBoundary(
                          enabled: morphing,
                          child: _SizeReporter(
                            // Its own for each message opened: the one before's
                            // editor (closed by the same press) is still here;
                            // were it as tall as this one, its height reported
                            // already, the placeholder would keep the message's.
                            key: ObjectKey(_editComposerKey),
                            onSize: (size) => _setEditorHeight(size.height),
                            // Closing, it is only to be seen.
                            child: IgnorePointer(
                              ignoring: closing,
                              child: ExcludeFocus(
                                excluding: closing,
                                child: Listener(
                                  // The editor takes focus itself; see _handlePointerDown.
                                  onPointerDown: (_) => _pressInEditor = true,
                                  // The editor is not in the list: pass the wheel on.
                                  onPointerSignal: _forwardWheel,
                                  onPointerPanZoomStart: _startForwardedPan,
                                  onPointerPanZoomUpdate: _updateEditorPan,
                                  onPointerPanZoomEnd: _endForwardedPan,
                                  child: TapRegion(
                                    groupId: _editorTapRegion,
                                    onTapOutside: _handleTapOutsideEditor,
                                    child: !_feed.canEditMessages
                                        ? UserMessageViewer(
                                            text: _editingText,
                                            images: _editingImages,
                                            controller: _viewerScroll,
                                            onClose: _cancelEditing,
                                          )
                                        : ChatComposer(
                                            key: _editComposerKey,
                                            // Only a session's own messages are edited.
                                            session: _feed as ChatSession,
                                            initialText: _editingText,
                                            initialImages: _editingImages,
                                            draft: _feed.editing?.draft,
                                            tapRegionGroupId: _editorTapRegion,
                                            suppressShadows:
                                                morphTarget && morphing,
                                            onSubmit: (message) => unawaited(
                                              _submitEdit(index, message),
                                            ),
                                            onCancel: _cancelEditing,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // --- Scrolling over the editor ------------------------------------------
  //
  // The editor is above the list, not in it, so the list never sees a wheel
  // or trackpad scroll over the editor. Like CSS `overscroll-behavior:
  // contain`: while the editor's text area has anything to scroll, scrolling
  // over the editor scrolls only that, and stops at its ends; nothing spills
  // over into the list (its momentum would move the page on its own). Only a
  // text area with nothing to scroll passes scrolling on to the list, or the
  // editor stuck to the top would be a dead spot for scrolling the page.
  // Nor does it over the minimap, beside it: that passes all of it on.

  /// Whether the editor's text area has anything to scroll.
  bool get _editorScrolls {
    final inner = _feed.canEditMessages
        ? _editComposerKey.currentState?.editorScrollPosition
        : _viewerScroll.hasClients
        ? _viewerScroll.position
        : null;
    return inner != null && inner.maxScrollExtent > inner.minScrollExtent;
  }

  void _forwardWheel(PointerSignalEvent event) {
    if (_editorScrolls) return; // The text area's, even at its ends.
    _wheelList(event);
  }

  void _wheelList(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    _clearEditorScrollTracking();
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      _scrollController.position.pointerScroll(
        (event as PointerScrollEvent).scrollDelta.dy,
      );
    });
  }

  VelocityTracker? _panVelocity;
  double _panForwarded = 0;

  void _startForwardedPan(PointerPanZoomStartEvent event) {
    _panVelocity = VelocityTracker.withKind(event.kind);
    _panForwarded = 0;
  }

  void _updateEditorPan(PointerPanZoomUpdateEvent event) {
    if (!_editorScrolls) _panList(event);
  }

  void _panList(PointerPanZoomUpdateEvent event) {
    if (!_scrollController.hasClients) return;
    _clearEditorScrollTracking();
    // Fingers moving down reveal what is above: the offset goes down.
    final delta = -event.panDelta.dy;
    if (delta == 0) return;
    final position = _scrollController.position;
    _lastWheel = DateTime.now(); // Counts as the user scrolling.
    position.jumpTo(
      (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
    _panForwarded += delta;
    _panVelocity?.addPosition(event.timeStamp, Offset(0, _panForwarded));
  }

  void _endForwardedPan(PointerPanZoomEndEvent event) {
    final tracker = _panVelocity;
    _panVelocity = null;
    if (tracker == null || _panForwarded == 0) return;
    if (!_scrollController.hasClients) return;
    final velocity = tracker.getVelocity().pixelsPerSecond.dy;
    final position = _scrollController.position;
    if (velocity.abs() > kMinFlingVelocity &&
        position is ScrollPositionWithSingleContext) {
      _lastWheel = DateTime.now();
      position.goBallistic(velocity);
    }
  }

  /// Whether the edited message waits on whether the files go back.
  bool _askingRewind = false;

  Future<void> _submitEdit(int index, ComposerMessage message) async {
    if (_askingRewind) return;
    _askingRewind = true;
    final feed = _feed;
    final bool? revertFiles;
    try {
      revertFiles = feed is ChatSession
          ? await askRewindFiles(context, () => feed.rewindPlanAt(index))
          : false;
    } finally {
      _askingRewind = false;
    }
    // Turned down: still being edited.
    if (revertFiles == null || !mounted || _editingIndex != index) return;
    final drafts = _editDrafts[_feed];
    if (drafts != null) {
      drafts.removeWhere((i, _) => i >= index);
      if (drafts.isEmpty) _editDrafts[_feed] = null;
    }
    _feed.editing = null;
    _editingBaseline = null;
    _clearEditorScrollTracking();
    if (!_scrolledPast(index)) _animateItem(index);
    setState(() {
      _editingIndex = null;
      _editingBaseline = null;
      _closingIndex = null;
      _setEditorRevealValueSilent(1);
      _syncEditNotifiers(silent: true);
      // Everything after the message is replaced; so are its steps.
      _expanded.removeWhere((i, _) => i > index);
      _foldOpen.removeWhere((key, _) => key.$2 > index);
      _unfoldedTurns.clear();
    });
    if (feed is ChatSession) {
      feed.editMessage(
        index,
        message,
        from: UserPlace.computer,
        revertFiles: revertFiles,
      );
    } else {
      feed.editMessage(index, message, from: UserPlace.computer);
    }
  }

  /// Row [index] of the list: [buildChild] in the column, [gap] below the row
  /// before it. Human prompt rows listen selectively to [_editState] so
  /// entering or leaving edit mode rebuilds only the targeted row instead of
  /// every visible item in the history list.
  Widget _row(
    int index, {
    required double gap,
    required Widget Function() buildChild,
    bool editTarget = false,
  }) {
    Widget motion() => _HeightMotion(
      motion: _motions[index] ?? 0,
      fromNothing: _entering.contains(index),
      child: buildChild(),
    );
    return ChatColumn(
      maxWidth: widget.maxContentWidth,
      right: _columnRight,
      left: _columnLeft,
      room: _room,
      roomFrom: ChatMinimap.roomFrom,
      roomRight: _roomRight,
      child: Padding(
        // All but the user's messages a little narrower than those.
        padding: EdgeInsets.only(
          top: gap,
          left: _insetOf(index),
          right: _insetOf(index),
        ),
        child: ChatFindRow(
          index: index,
          child: editTarget
              ? _EditTargetRow(
                  index: index,
                  editState: _editState,
                  builder: (_) => motion(),
                )
              : motion(),
        ),
      ),
    );
  }

  // --- Rows ------------------------------------------------------------------
  //
  // The list has a row for each item that shows; a closed fold's items have
  // none. A long conversation is mostly turns' work folded away, thousands
  // of items: rows of no height for them would all be within the list's
  // reach, all built and laid out each time the history is (a second a
  // frame for 5,600 of them). So the list's rows are numbered apart from
  // the items: [_rows] has the item of each.

  /// The item of each row of the list, in order.
  List<int> _rows = const [];

  /// Items a fold closing hides: rows still while they shrink to nothing.
  final Set<int> _leaving = {};
  Timer? _leavingDone;

  /// Items a fold opening shows: their rows, new, grow from nothing.
  final Set<int> _entering = {};

  bool _hasFooter(int index) =>
      _folds.turnEndingAt(index) != null &&
      !(_isOrchestrationActive && _isInTrailingTurn(index));

  bool _hasRow(int index) =>
      !_isHidden(index) ||
      _hasFooter(index) ||
      index == _editingIndex ||
      _leaving.contains(index) ||
      widget.after?.call(index) != null;

  /// The row of item [index]; for one with none, the row before it (the
  /// first, if none is).
  int _rowOf(int index) {
    var low = 0;
    var high = _rows.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_rows[mid] <= index) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return math.max(0, low - 1);
  }

  /// The item of [row]; past the last item for one past the last row.
  int _itemOfRow(int row) => row < _rows.length ? _rows[row] : _feed.itemCount;

  /// The rows as the items show now. The list is told of each row come or
  /// gone, so the extents it measured stay with their rows.
  ///
  /// When rows come or go at or before the first row laid out, the list's
  /// kept layout offsets no longer match its extent manager (leaving blank
  /// space or clipped content at the bottom): let them go so it lays out
  /// anew from the updated extents, keeping the scroll offset steady when
  /// [keepView] is true.
  void _syncRows({bool keepView = true}) {
    final rows = [
      for (var index = 0; index < _feed.itemCount; index++)
        if (_hasRow(index)) index,
    ];
    if (listEquals(rows, _rows)) return;
    final before = _rows;
    _rows = rows;
    // Not laid out yet, or with other rows (another conversation's): it
    // takes them as it finds them.
    if (!_listController.isAttached ||
        _listController.numberOfItems != before.length) {
      return;
    }
    final firstLaidOut = switch (_findSliver()?.firstChild) {
      final child? =>
        (child.parentData! as SliverMultiBoxAdaptorParentData).index,
      null => null,
    };
    var old = 0;
    var row = 0;
    var shiftedBeforeFirst = false;
    var deltaBeforeFirst = 0.0;
    while (old < before.length || row < rows.length) {
      if (row == rows.length ||
          (old < before.length && before[old] < rows[row])) {
        final atOrBeforeFirst = firstLaidOut != null && old <= firstLaidOut;
        if (atOrBeforeFirst) {
          shiftedBeforeFirst = true;
          deltaBeforeFirst -= _listController.extentForIndex(row).$1;
        }
        _listController.removeItem(row);
        old++;
      } else if (old == before.length || rows[row] < before[old]) {
        final atOrBeforeFirst = firstLaidOut != null && old <= firstLaidOut;
        _listController.addItem(row);
        if (atOrBeforeFirst) {
          shiftedBeforeFirst = true;
          deltaBeforeFirst += _listController.extentForIndex(row).$1;
        }
        row++;
      } else {
        old++;
        row++;
      }
    }
    if (!shiftedBeforeFirst || !keepView) return;
    _forgetRows = true;
    _listKey.currentContext?.findRenderObject()?.markNeedsLayout();
    if (_scrollController.hasClients && deltaBeforeFirst != 0) {
      final position = _scrollController.position;
      if (position.hasPixels) {
        final next = math.max(0.0, position.pixels + deltaBeforeFirst);
        position.correctBy(next - position.pixels);
      }
    }
  }

  /// Row [index], folded away while it shrinks to nothing (see [_leaving]).
  Widget _hiddenRow(int index) => _row(
    index,
    gap: 0,
    buildChild: () => const SizedBox(width: double.infinity),
  );

  double _insetOf(int index) => switch (_feed.itemAt(index)) {
    UserMessageItem(fromAgent: null) => 0,
    _ => UserMessageBubble.radius,
  };

  AgentItem? _agentByName(String name) {
    final bare = name.startsWith('@') ? name.substring(1) : name;
    final swarmId = 'swarm-worker:$bare';
    for (var i = _feed.itemCount - 1; i >= 0; i--) {
      if (_feed.itemAt(i) case final AgentItem agent when agent.id != null) {
        if (agent.id == swarmId || agent.description == name) return agent;
      }
    }
    return null;
  }

  /// Resolves the live [ActivityRow] state in compact mode:
  /// hides while prose streams, approval is pending, or the currently running
  /// step is already shown directly above (lone first step or expanded fold);
  /// otherwise collects the real lines of every folded step in the active
  /// trailing batch so [ActivityRow] types them out FIFO with a minimum
  /// display duration instead of showing canned whimsical musings.
  ({String label, bool visible, List<ActivityStep> steps}) _compactLiveActivity(
    LiveStatusItem status,
    AppLocalizations l10n,
  ) {
    if (_session?.pendingInteraction != null) {
      return (label: status.label, visible: false, steps: const []);
    }
    final start = _liveStart ?? 0;
    final lastIdx = _feed.itemCount - 2;
    for (var i = lastIdx; i >= start; i--) {
      final it = _feed.itemAt(i);
      if (isHiddenTodo(it) || isEmptyAssistantText(it)) continue;
      if (it is AssistantTextItem && !status.visible) {
        return (label: status.label, visible: false, steps: const []);
      }
      break;
    }

    // If a running action or live thought is already rendered directly above
    // (lone first step or user expanded the fold), hide to avoid duplication.
    for (var i = lastIdx; i >= start; i--) {
      final it = _feed.itemAt(i);
      if (it is AssistantTextItem && !isEmptyAssistantText(it)) break;
      final isLiveStep =
          (it is ToolCallItem &&
              it.status == ToolStatus.running &&
              !isHiddenTodo(it)) ||
          (it is TerminalItem &&
              it.status == CommandStatus.running &&
              !it.background) ||
          (it is AgentItem &&
              it.status == CommandStatus.running &&
              !it.background) ||
          (it is ThinkingItem && it.seconds == null);
      if (isLiveStep && _rowAt(i).item) {
        return (label: status.label, visible: false, steps: const []);
      }
    }

    // Collect the real text of every folded step in the trailing run since the
    // last visible non-folded item (e.g. an edit or intermediate text block).
    var runFrom = start;
    for (var i = lastIdx; i >= start; i--) {
      final it = _feed.itemAt(i);
      if (isHiddenTodo(it) || isEmptyAssistantText(it)) continue;
      if (_folds.stepsAt(i) == null && _rowAt(i).item) {
        runFrom = i + 1;
        break;
      }
    }

    final steps = <ActivityStep>[];
    for (var i = runFrom; i <= lastIdx; i++) {
      final it = _feed.itemAt(i);
      if (isHiddenTodo(it) || isEmptyAssistantText(it)) continue;
      if (_rowAt(i).item) continue;
      switch (it) {
        case ToolCallItem(:final target, :final status, :final kind):
          // Wait for a streaming tool call's target to arrive before typing so
          // we don't spend a full slot on a bare verb like "Reading".
          if (status == ToolStatus.running &&
              target.isEmpty &&
              kind != ToolKind.browser &&
              kind != ToolKind.image &&
              kind != ToolKind.goal) {
            continue;
          }
          final text = chatItemPlainText(it, l10n: l10n).trim();
          if (text.isNotEmpty) {
            steps.add((id: (start, i), text: text, since: null));
          }
        case TerminalItem(:final command, :final description, :final status):
          if (status == CommandStatus.running &&
              command.trim().isEmpty &&
              (description?.trim().isEmpty ?? true)) {
            continue;
          }
          final text = chatItemPlainText(it, l10n: l10n).trim();
          if (text.isNotEmpty) {
            steps.add((id: (start, i), text: text, since: null));
          }
        case AgentItem():
          final text = chatItemPlainText(it, l10n: l10n).trim();
          if (text.isNotEmpty) {
            steps.add((id: (start, i), text: text, since: null));
          }
        case ThinkingItem(:final text, :final seconds, :final startedAt):
          final title = _completedThoughtTitle(
            text,
            streaming: seconds == null,
          );
          final liveSince = seconds == null ? startedAt : null;
          if (title != null && title.isNotEmpty) {
            steps.add((
              id: (#thoughtTitle, start, i, title),
              text: title,
              since: liveSince,
            ));
          } else if (seconds == null) {
            steps.add((
              id: (#thought, start, i),
              text: l10n.stepThinking,
              since: liveSince,
            ));
          }
        default:
          break;
      }
    }

    if (status.label == 'Compacting conversation' ||
        status.label == 'Retrying request' ||
        status.label == 'Waiting for subagent') {
      final text = localizedActivityLabel(status.label, l10n);
      steps.add((id: (#kernel, start, status.label), text: text, since: null));
      return (label: text, visible: true, steps: steps);
    }

    if (steps.isNotEmpty) {
      return (label: steps.last.text, visible: true, steps: steps);
    }

    if (!status.visible) {
      return (label: status.label, visible: false, steps: const []);
    }
    return (label: l10n.stepThinking, visible: true, steps: const []);
  }

  Widget _buildItem(int index) {
    final item = _shownAt(index);
    final dateDivider = switch (_dateDividerAt(index)) {
      final date? => DateDivider(date: date),
      null => null,
    };
    if (index == _editingIndex) {
      final placeholder = AnimatedBuilder(
        animation: Listenable.merge([_editorReveal, _editorHeightNotifier]),
        builder: (context, _) =>
            SizedBox(key: _editorPlaceholderKey, height: _editorShownHeight),
      );
      if (dateDivider == null) return placeholder;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [dateDivider, placeholder],
      );
    }
    final row = _rowAt(index);
    final folds = [?row.work, ?row.steps];
    final footer = switch ((
      _turnFooter(index) ?? _liveFooter(index) ?? _standaloneFooter(index),
      widget.after?.call(index),
    )) {
      (final footer, null) => footer,
      (null, final after?) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: after,
      ),
      (final footer?, final after?) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          footer,
          Padding(padding: const EdgeInsets.only(top: 10), child: after),
        ],
      ),
    };
    // Folded away (what the turn under way has written showing still).
    if (folds.isEmpty && !row.item) {
      return footer == null
          ? const SizedBox(width: double.infinity)
          : SizedBox(width: double.infinity, child: footer);
    }
    final compact = !_verboseSteps;
    Widget? shown;
    if (row.item) {
      final Widget view = item is LiveStatusItem
          ? _buildLiveStatus(item)
          : ChatItemView(
              key: ValueKey(index),
              item: item,
              expanded: _isExpanded(index),
              historicalTodo: _folds.isSupersededTodo(index),
              liveTodo: _folds.isLiveTodo(index),
              onToggle: () => _toggle(index),
              onEdit: item is UserMessageItem && item.fromAgent == null
                  ? () => _startEditing(index)
                  : null,
              onRewind:
                  item is UserMessageItem &&
                      !item.queued &&
                      item.fromAgent == null
                  ? _rewindAt(index)
                  : null,
              onMoveToBackground: _feed.moveToBackgroundAt(index),
              onStop: _feed.stopAt(index),
              onOpen: switch ((item, widget.onOpenAgent)) {
                (final AgentItem agent, final open?) when agent.id != null =>
                  () => open(agent),
                (
                  UserMessageItem(fromAgent: final sender?, fromSession: null),
                  final open?,
                ) =>
                  switch (_agentByName(sender)) {
                    final agent? => () => open(agent),
                    null => null,
                  },
                _ => null,
              },
              onSetGoal: widget.onSetGoal,
            );
      shown = ChatSelectionBlock(
        tag: ChatSelectionPart.itemBody,
        child: switch (item) {
          // Meanwhile over the item it gave way to.
          LiveStatusItem() when _handoffIndex != null => const SizedBox(
            width: double.infinity,
          ),
          LiveStatusItem() => view,
          _ => _Appear(
            key: ValueKey(('appear', index)),
            appear: _appearing.contains(index),
            onShown: () => _appearing.remove(index),
            ghost: index == _handoffIndex ? _statusGhost(index) : null,
            child: view,
          ),
        },
      );
    }
    return _selectable(
      index,
      dateDivider == null && folds.isEmpty && footer == null
          ? shown!
          // Steps line up on the left, folds' lines too.
          : SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ?dateDivider,
                  if (row.work case StepFold(:final worked?) && final fold) ...[
                    ChatSelectionBlock(
                      tag: ChatSelectionPart.workFold,
                      child: () {
                        final summary = _summaryOf(fold);
                        return WorkFoldLine(
                          worked: worked,
                          stopped: fold.stopped,
                          compact: compact,
                          tally: summary.tally,
                          edits: summary.edits,
                          images: summary.images,
                          imageFiles: summary.imageFiles,
                          webIcons: summary.webIcons,
                          expanded: _isFoldOpen(fold),
                          onToggle: () => _toggleFold(fold),
                        );
                      }(),
                    ),
                    // Words under it stand apart, as under any step.
                    if (row.steps == null && row.item && !_isStepRow(item))
                      const SizedBox(height: 10),
                  ],
                  if (row.steps case final fold?)
                    ChatSelectionBlock(
                      tag: ChatSelectionPart.stepsFold,
                      child: () {
                        final summary = _summaryOf(fold);
                        return StepsFoldLine(
                          tally: summary.tally,
                          compact: compact,
                          live: _isLive(fold.start),
                          images: summary.images,
                          imageFiles: summary.imageFiles,
                          webIcons: summary.webIcons,
                          expanded: _isFoldOpen(fold),
                          onToggle: () => _toggleFold(fold),
                        );
                      }(),
                    ),
                  ?shown,
                  ?footer,
                ],
              ),
            ),
    );
  }

  /// Returns the latest complete bold heading (`**...**`) of a thinking block,
  /// avoiding partial mid-stream heading fragments while still advancing across
  /// multi-part summaries (`**Part 1**` → `**Part 2**`).
  static String? _completedThoughtTitle(
    String text, {
    required bool streaming,
  }) {
    final summary = thoughtSummary(text);
    if (summary == null) return null;
    if (!streaming || summary.body.isNotEmpty) return summary.title;
    final trimmed = text.trim();
    if (trimmed.length >= 5 &&
        trimmed.startsWith('**') &&
        trimmed.endsWith('**')) {
      return summary.title;
    }
    return null;
  }

  Widget _buildLiveStatus(LiveStatusItem status) {
    if (_verboseSteps) return ChatItemView(key: _statusKey, item: status);
    final live = _compactLiveActivity(status, context.l10n);
    return ActivityRow(
      key: _statusKey,
      label: live.label,
      whimsical: false,
      visible: live.visible,
      steps: live.steps,
      minDisplayDuration: const Duration(milliseconds: 1600),
    );
  }

  /// The status row, fading out over [index], where it was: as much above
  /// the item's top as its gap was less than the item's.
  ({Widget row, double top})? _statusGhost(int index) {
    final status = _feed.itemAt(_feed.itemCount - 1);
    if (status is! LiveStatusItem) return null;
    final previous = index == 0 ? null : _feed.itemAt(index - 1);
    return (
      row: _buildLiveStatus(status),
      top: _gapBetween(previous, status) - _gapBefore(index),
    );
  }

  /// The height taken for [row] until it is laid out, toward the list's
  /// extent (and so its scrollbar): none for one a closed fold hides (see
  /// [_leaving]). (Asked with no row, the list wants one height for all,
  /// unless none: 0.)
  double _estimateExtent(int? row, double crossAxisExtent) => switch (row) {
    null => 0,
    _
        when row < _rows.length &&
            _isHidden(_rows[row]) &&
            !_hasFooter(_rows[row]) =>
      0,
    _ => 100,
  };

  void _jumpToBottom() {
    _toReplyStart = false;
    _setAnchored(true);
    if (_scrollController.hasClients) {
      final position = _scrollController.position;
      position.jumpTo(position.maxScrollExtent);
    }
  }

  void _setPointerInside(bool value) {
    if (_isPointerInside != value) setState(() => _isPointerInside = value);
  }

  // --- Minimap ---------------------------------------------------------------

  /// Row [index] as the minimap samples it.
  ChatMinimapRow _minimapRow(int index) {
    final item = _shownAt(index);
    final row = _rowAt(index);
    final hidden = row.work == null && row.steps == null && !row.item;
    return (
      item: item,
      shown: row.item,
      foldLines:
          (row.work?.worked != null ? 1 : 0) + (row.steps != null ? 1 : 0),
      gap: hidden ? 0 : _gapBefore(index),
    );
  }

  /// The list's sliver, as last found; found again once it is gone.
  RenderSliverMultiBoxAdaptor? _sliver;

  /// The rows in view, as laid out: the first and the last, and how far
  /// down each the view's edge is. Read every frame of a scroll (by the
  /// minimap, as it paints): from where the list laid them out, along it.
  ChatMinimapSpan? _spanInView() {
    var sliver = _sliver;
    if (sliver == null || !sliver.attached) sliver = _sliver = _findSliver();
    if (sliver == null || sliver.geometry == null) return null;
    final view = sliver.constraints.viewportMainAxisExtent;
    // Where the sliver paints from in the view: its padding's and its own
    // offsets.
    var lead = 0.0;
    for (
      RenderObject? node = sliver;
      node is RenderSliver;
      node = node.parent
    ) {
      if (node.parentData case final SliverPhysicalParentData data) {
        lead += data.paintOffset.dy;
      }
    }
    final count = _feed.itemCount;
    int? first;
    int? last;
    var firstAt = 0.0;
    var lastAt = 1.0;
    for (var item = sliver.firstChild; item != null;) {
      final index = _indexOf(item);
      final height = item.hasSize ? item.size.height : 0.0;
      if (index < count && height > 0) {
        final top = lead + sliver.childMainAxisPosition(item);
        if (top >= view) break;
        if (top + height > 0) {
          if (first == null) {
            first = index;
            firstAt = (-top / height).clamp(0.0, 1.0);
          }
          last = index;
          lastAt = ((view - top) / height).clamp(0.0, 1.0);
        }
      }
      item = sliver.childAfter(item);
    }
    if (first == null || last == null) return null;
    return (first: first, firstAt: firstAt, last: last, lastAt: lastAt);
  }

  /// Scrolls row [index] to the top of the view, [fraction] of the way
  /// down it, laid out yet or not.
  void _seek(int index, double fraction) {
    if (!_scrollController.hasClients || !_listController.isAttached) return;
    if (index >= _feed.itemCount || _rows.isEmpty) return;
    _clearEditorScrollTracking();
    _setAnchored(false);
    final row = _rowOf(index);
    final (extent, _) = _listController.extentForIndex(row);
    _listController.jumpToItem(
      index: row,
      scrollController: _scrollController,
      alignment: 0,
      rect: Rect.fromLTWH(0, fraction * extent, 0, 0),
    );
  }

  /// The column's left and width in the history, [width] wide: as
  /// [_buildHistory] lays it out.
  ({double left, double width}) _columnIn(double width) {
    final gutter = chatGutter(width);
    final column = RenderChatColumn.place(
      width - 2 * gutter,
      maxWidth: widget.maxContentWidth,
      right: math.max(0.0, _inset - gutter),
      left: math.max(0.0, _insetLeft - gutter),
      room: _roomAt(gutter),
      roomFrom: ChatMinimap.roomFrom,
      roomRight: _roomRight,
    );
    return (left: gutter + column.left, width: column.width);
  }

  /// Vertical gap above [index]: roomy between turns, none between steps.
  double _gapBefore(int index) => _gapBetween(
    index == 0 ? null : _feed.itemAt(index - 1),
    _feed.itemAt(index),
  );

  static bool _isHumanPrompt(ChatItem item) =>
      item is UserMessageItem && item.fromAgent == null;

  static bool _isStepRow(ChatItem item) =>
      isStep(item) || (item is UserMessageItem && item.fromAgent != null);

  double _gapBetween(ChatItem? previous, ChatItem item) {
    if (previous == null) return 0;
    if (_isHumanPrompt(item)) {
      return previous is KernelSwitchItem ? 16 : 32;
    }
    if (item is KernelSwitchItem) return 22;
    if (_isHumanPrompt(previous)) return 14;
    // Steps and peer agent message rows follow one another cleanly as a list.
    if (_isStepRow(item) && _isStepRow(previous)) return 0;
    return 10;
  }

  /// The side margin for the width the history has; see [chatGutter].
  double _gutter = 24;

  /// How far the column keeps clear of the right margin's inner edge, for
  /// what floats at the right of the chat (see [ChatColumnInset]).
  double _columnRight = 0;

  /// What floats at the right of the chat takes, as last built (see
  /// [ChatColumnInset]).
  double _inset = 0;

  /// As [_columnRight] and [_inset], at the left (the side panel at the
  /// conversations' left).
  double _columnLeft = 0;
  double _insetLeft = 0;

  /// Whether the history is long: what it does not show is more than
  /// [ChatMinimap.longAfter] of what it does, as last laid out (estimated
  /// past what is built: near enough). Once it is, it stays so for the
  /// conversation: its steps folded and unfolded, an early one most of
  /// all, do not take the minimap away and bring it back.
  bool _long = false;

  /// Whether there is a minimap to show: once the history is [_long].
  bool get _wantsMinimap => _long && _feed.itemCount > 0;

  /// Whether the column keeps room for the minimap: once there is one to
  /// show. Narrower then, the history only grows taller, and scrolls on.
  bool get _keepsRoom => widget.minimap && _wantsMinimap;

  /// The room the column keeps either side of it for the minimap, within
  /// the margin of [gutter] (see [ChatColumn.room]).
  double _roomAt(double gutter) =>
      _keepsRoom ? math.max(0.0, ChatMinimap.room - gutter) : 0;

  double get _room => _roomAt(_gutter);

  /// Whether the room is the column's right (see [ChatMinimap.side]).
  bool get _roomRight => ChatMinimap.side.value == ChatMinimapSide.right;

  /// Whether the minimap has room beside the column, as last built.
  bool _minimapFits = false;

  /// Whether the minimap shows: the scrollbar then does not, it stands in
  /// for it.
  bool get _minimapShown => _minimapFits && _wantsMinimap;

  /// The history as built for [_gutter] and [_columnRight], until this
  /// builds again: a new width with the same margin (a pane being resized)
  /// only lays it out anew, rather than build (and parse) every message
  /// shown each frame.
  Widget? _built;

  String? get _feedKernelId => switch (widget.feed) {
    final ChatSession s => ChatHistoryView.resolveSessionKernelId(s),
    final SubagentFeed f => ChatHistoryView.resolveSessionKernelId(f.session),
    _ => null,
  };

  static String? _resolveSessionModelBadge(ChatSession session) {
    final selectedId = session.models?.selected.id.trim() ?? '';
    final pluginRef = parsePluginModelRef(selectedId);
    final rawModel = pluginRef != null
        ? (pluginRef.modelId == pluginDefaultModelId ? '' : pluginRef.modelId)
        : selectedId;
    var effort = session.selected(KernelChoiceKind.effort)?.trim() ?? '';
    if (effort.isEmpty && selectedId.isNotEmpty) {
      effort =
          session
              .modelSettings(selectedId)
              .where((s) => s.kind == KernelChoiceKind.effort)
              .firstOrNull
              ?.selected
              ?.id
              .trim() ??
          '';
    }
    final formatted = formatAgentModelAndEffort(rawModel, effort);
    return formatted.isEmpty ? null : formatted;
  }

  String? get _feedModelBadge => switch (widget.feed) {
    final ChatSession s => _resolveSessionModelBadge(s),
    final SubagentFeed f => _resolveSessionModelBadge(f.session),
    _ => null,
  };

  Map<String, String> get _feedPeerModels {
    final owningSession = switch (widget.feed) {
      final ChatSession s => s,
      final SubagentFeed f => f.session,
      _ => null,
    };
    final swarm = owningSession?.swarm;
    final runtime = _resolveOrchestratorRuntime();
    final orchestrator = runtime?.snapshot;
    if (swarm == null && orchestrator == null) return const {};
    final map = <String, String>{};

    if (swarm != null) {
      for (final member in swarm.members) {
        final key = ChatKernelScope.normalizePeerKey(member.name);
        final formatted = formatAgentModelAndEffort(member.model);
        if (key.isNotEmpty && formatted.isNotEmpty) {
          map[key] = formatted;
        }
      }
    }

    if (runtime != null && orchestrator != null) {
      final coordDefaults = runtime.host.coordinatorDefaults();
      final coordBadge = coordDefaults != null
          ? formatAgentModelAndEffort(
              coordDefaults.modelId,
              coordDefaults.effort,
            )
          : (_feedModelBadge ?? '');
      if (coordBadge.isNotEmpty) {
        map[ChatKernelScope.normalizePeerKey(orchestratorCoordinatorName)] =
            coordBadge;
        map['coordinator'] = coordBadge;
      }
      for (final member in orchestrator.members) {
        final formatted = formatAgentModelAndEffort(
          member.model,
          member.effort,
        );
        if (formatted.isEmpty) continue;
        final nameKey = ChatKernelScope.normalizePeerKey(member.name);
        if (nameKey.isNotEmpty) map[nameKey] = formatted;
        final sid = member.sessionId?.trim().toLowerCase();
        if (sid != null && sid.isNotEmpty) map[sid] = formatted;
      }
    }
    return map;
  }

  static String? _resolveOrchestratorMemberKernel(
    OrchestratorMemberView member,
  ) {
    final model = member.model.trim();
    final agent = member.agent.trim();
    if (model.isNotEmpty) {
      if (parsePluginModelRef(model) case final pluginRef?) {
        return pluginRef.pluginId;
      }
      if (parseModelRef(model) != null) {
        return model;
      }
    }
    if (agent.isNotEmpty &&
        canonicalOrchestratorAgentId(agent) != 'claude-code') {
      return agent;
    }
    if (model.isNotEmpty &&
        model.toLowerCase() != 'default' &&
        model.toLowerCase() != 'inherit') {
      return model;
    }
    return agent.isNotEmpty ? agent : null;
  }

  Map<String, String> get _feedPeerKernels {
    final owningSession = switch (widget.feed) {
      final ChatSession s => s,
      final SubagentFeed f => f.session,
      _ => null,
    };
    final swarm = owningSession?.swarm;
    final orchestrator = _resolveOrchestratorRuntime()?.snapshot;
    if (swarm == null && orchestrator == null) return const {};
    final map = <String, String>{};

    if (swarm != null) {
      final selectedId = owningSession?.models?.selected.id.trim();
      final selectedPluginRef = parsePluginModelRef(selectedId);
      String? coordinatorModel;
      for (final m in swarm.members) {
        if (m.role == SwarmMemberRole.coordinator) {
          coordinatorModel = m.model?.trim();
          break;
        }
      }
      final defaultModel =
          (selectedPluginRef != null && selectedPluginRef.modelId != 'default')
          ? selectedPluginRef.modelId.toLowerCase()
          : coordinatorModel?.toLowerCase();
      for (final member in swarm.members) {
        final key = ChatKernelScope.normalizePeerKey(member.name);
        final rawModel = member.model?.trim();
        if (key.isEmpty || rawModel == null || rawModel.isEmpty) continue;
        // When running inside a plugin (e.g. Antigravity) and a worker runs on
        // the coordinator's default model, let it inherit the plugin icon from
        // ChatKernelScope rather than overriding with a raw model brand.
        if (selectedPluginRef != null &&
            defaultModel != null &&
            rawModel.toLowerCase() == defaultModel) {
          continue;
        }
        if (ChatKernelAvatar.isRecognizedKernel(rawModel)) {
          map[key] = rawModel;
        }
      }
    }

    if (orchestrator != null) {
      for (final member in orchestrator.members) {
        final kernel = _resolveOrchestratorMemberKernel(member);
        if (kernel == null) continue;
        final nameKey = ChatKernelScope.normalizePeerKey(member.name);
        if (nameKey.isNotEmpty) map[nameKey] = kernel;
        final sid = member.sessionId?.trim().toLowerCase();
        if (sid != null && sid.isNotEmpty) map[sid] = kernel;
      }
    }
    return map;
  }

  @override
  Widget build(BuildContext context) {
    _built = null;
    _syncRows();
    if (widget.minimapRoom case final room? when room.value != _keepsRoom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) room.value = _keepsRoom;
      });
    }
    final inset = _inset = ChatColumnInset.of(context);
    final insetLeft = _insetLeft = ChatColumnInset.leftOf(context);
    // A picture shown whole goes on to the others: ← and →.
    return ChatKernelScope(
      kernelId: _feedKernelId,
      peerKernels: _feedPeerKernels,
      modelBadge: _feedModelBadge,
      peerModels: _feedPeerModels,
      child: ChatImages(
        all: _images,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final gutter = chatGutter(constraints.maxWidth);
            final right = math.max(0.0, inset - gutter);
            final left = math.max(0.0, insetLeft - gutter);
            final minimapFits =
                widget.minimap &&
                ChatMinimap.besides(
                      _columnIn(constraints.maxWidth),
                      width: constraints.maxWidth,
                      side: ChatMinimap.side.value,
                    ) !=
                    null;
            if (_built == null ||
                gutter != _gutter ||
                right != _columnRight ||
                left != _columnLeft ||
                minimapFits != _minimapFits) {
              _gutter = gutter;
              _columnRight = right;
              _columnLeft = left;
              _minimapFits = minimapFits;
              _built = _buildHistory(context);
            }
            return _built!;
          },
        ),
      ),
    );
  }

  /// Every picture the chat's tools returned, in order.
  List<ChatImage> _images() =>
      foldImages([for (var i = 0; i < _feed.itemCount; i++) _feed.itemAt(i)]);

  Widget _buildHistory(BuildContext context) {
    final outerBars = ScrollbarTheme.of(context);
    return Shortcuts(
      shortcuts: _selectionShortcuts,
      // Sees every press and wheel event, the scrollbar's too.
      child: Listener(
        onPointerDown: _handlePointerDown,
        onPointerUp: _handlePointerUp,
        onPointerCancel: _handlePointerUp,
        onPointerMove: _handlePointerMove,
        onPointerHover: _handlePointerHover,
        // Runs before the list handles the signal (that is resolved after
        // every target has seen it).
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) _lastWheel = DateTime.now();
        },
        child: MouseRegion(
          onEnter: (_) => _setPointerInside(true),
          onExit: (_) => _setPointerInside(false),
          // The list's own bar, shown while the pointer is in and the minimap
          // is not.
          child: ScrollbarTheme(
            data: outerBars.copyWith(
              thumbColor: WidgetStateProperty.resolveWith((states) {
                if (!_isPointerInside || _minimapShown) {
                  return Colors.transparent;
                }
                final colors = themeColors;
                if (states.contains(WidgetState.dragged)) {
                  return colors['scrollbarSlider.activeBackground'];
                }
                if (states.contains(WidgetState.hovered)) {
                  return colors['scrollbarSlider.hoverBackground'];
                }
                return colors['scrollbarSlider.background'];
              }),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Above the selection: the bar takes a press on it alone (what
                // it covers is not hit-tested), so dragging it never selects.
                Scrollbar(
                  controller: _scrollController,
                  thumbVisibility: true,
                  interactive: !_minimapShown,
                  // What is in the list keeps the bars it had (a table's).
                  child: ScrollbarTheme(
                    data: outerBars,
                    // Focused on a press rather than hover, so the composer
                    // keeps the keys while the pointer passes over the
                    // history.
                    // (Its actions around the focus, which looks for them
                    // from where it is up.)
                    child: Actions(
                      actions: _selectionActions,
                      child: Focus(
                        focusNode: _selectionFocusNode,
                        // The text's selection is the conversation's (see
                        // [_selectable]), not Flutter's: the text registers
                        // here, which says it is text to select (an icon is
                        // not), and is sent nothing.
                        child: SelectionContainer(
                          delegate: _inertSelection,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              NotificationListener<ScrollMetricsNotification>(
                                onNotification: _handleMetricsChanged,
                                // Soft fades where content continues past an edge
                                // (none when nothing is there, e.g. pinned to the
                                // bottom).
                                child: EdgeFadeMask(
                                  top: _contentAbove,
                                  bottom: _contentBelow,
                                  topFadeLength: _topFade,
                                  // Hidden under the stuck message, fading in
                                  // below it.
                                  topCover: _stickyCover,
                                  coverFade: _stickyFade,
                                  topFadeAmount: _listTopFade,
                                  repaint: Listenable.merge([
                                    _scrollController,
                                    _editorMoved,
                                  ]),
                                  // Its bar is the one around the selection, above; not a second
                                  // one of the platform's own.
                                  child: ScrollConfiguration(
                                    behavior: ScrollConfiguration.of(context)
                                        .copyWith(scrollbars: false),
                                    child: ChatFindScope(
                                      find: _find,
                                      child: _BeforeLayout(
                                        key: _listKey,
                                        onLayout: _forgetRowsLaidOut,
                                        child: SuperListView.builder(
                                          controller: _scrollController,
                                          listController: _listController,
                                          itemCount: _rows.length,
                                          // Rows come and go before others
                                          // (folds opening and closing):
                                          // each keeps its own.
                                          findChildIndexCallback: (key) =>
                                              switch (key) {
                                                ValueKey<int>(:final value)
                                                    when _rows.isNotEmpty &&
                                                        _rows[_rowOf(value)] ==
                                                            value =>
                                                  _rowOf(value),
                                                _ => null,
                                              },
                                          extentEstimation: _estimateExtent,
                                          cacheExtent: _cache,
                                          padding: EdgeInsets.fromLTRB(
                                            _gutter,
                                            _chatTopPadding +
                                                (_keepEarlierRoom()
                                                    ? _earlierBarHeight
                                                    : 0),
                                            _gutter,
                                            _chatBottomPadding,
                                          ),
                                          itemBuilder: (context, row) {
                                            final index = _rows[row];
                                            return KeyedSubtree(
                                              key: ValueKey(index),
                                              child:
                                                  _isHidden(index) &&
                                                      !_hasFooter(index) &&
                                                      index != _editingIndex &&
                                                      widget.after?.call(
                                                            index,
                                                          ) ==
                                                          null
                                                  ? _hiddenRow(index)
                                                  : _row(
                                                      index,
                                                      gap: _isHidden(index)
                                                          ? 0
                                                          : _gapBefore(index),
                                                      editTarget:
                                                          _isHumanPrompt(
                                                            _feed.itemAt(index),
                                                          ),
                                                      buildChild: () =>
                                                          _buildItem(index),
                                                    ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              _earlierBar(),
                              // Built in layout, after the list: the copy of
                              // the message at the top is there in the very frame
                              // the list is laid out (a conversation just opened
                              // has it from its first frame).
                              Positioned.fill(
                                child: ListenableBuilder(
                                  listenable: _editState,
                                  builder: (context, _) {
                                    final editState = _editState.value;
                                    return LayoutBuilder(
                                      builder: (context, _) => Stack(
                                        children: [
                                          for (final index in {
                                            ..._stickyIndices,
                                            ?_topTurnMessage(),
                                          })
                                            if (index !=
                                                    editState.editingIndex &&
                                                index < _feed.itemCount &&
                                                _isHumanPrompt(
                                                  _feed.itemAt(index),
                                                ))
                                              Positioned.fill(
                                                key: ValueKey((
                                                  'sticky',
                                                  index,
                                                )),
                                                child: _buildSticky(index),
                                              ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                              Positioned(
                                right: 0,
                                left: 0,
                                bottom: 12,
                                child: Center(
                                  child: ListenableBuilder(
                                    listenable: _editState,
                                    builder: (context, _) {
                                      final editState = _editState.value;
                                      return _JumpToBottomButton(
                                        visible:
                                            editState.editingIndex == null &&
                                            editState.closingIndex == null &&
                                            !_shownAtBottom &&
                                            _contentBelow,
                                        onTap: _jumpToBottom,
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Over the list, outside its selection: the editor's presses,
                // keys and right clicks are its own, its text selected by it
                // alone (the history's selection took drags begun in it, and
                // ⌘C with nothing selected in it copied what the history had).
                Positioned.fill(
                  key: const ValueKey('editor-slot'),
                  child: ListenableBuilder(
                    listenable: _editState,
                    builder: (context, _) {
                      final editState = _editState.value;
                      return switch (editState.editingIndex ??
                          editState.closingIndex) {
                        final index? => _buildEditorLayer(index),
                        null => const IgnorePointer(),
                      };
                    },
                  ),
                ),
                // Beside the list, not over it: a press on it selects nothing.
                if (widget.minimap)
                  Positioned.fill(
                    key: const ValueKey('minimap'),
                    child: ChatMinimap(
                      // Another conversation's: its glass not sprung over
                      // from where the last one's was.
                      key: ObjectKey(_feed),
                      cacheKey: _feed,
                      rowCount: _feed.itemCount,
                      rowAt: _minimapRow,
                      span: _spanInView,
                      moved: Listenable.merge([
                        _scrollController,
                        _editorMoved,
                      ]),
                      columnIn: _columnIn,
                      at: ChatMinimap.side.value,
                      marked: (row, message) {
                        final session = _session;
                        final id = session?.sessionId;
                        if (session == null || id == null) return false;
                        final itemId = session.itemIdAt(row);
                        return ChatMessageMarks.isMarked(
                          id,
                          message,
                          itemId: itemId,
                          occurrence: itemId == null
                              ? ChatMessageMarks.occurrenceAt(
                                  row,
                                  message,
                                  _feed.itemAt,
                                )
                              : 0,
                        );
                      },
                      onToggleMark: (row, message) {
                        final session = _session;
                        final id = session?.sessionId;
                        if (session == null || id == null) return;
                        final itemId = session.itemIdAt(row);
                        ChatMessageMarks.toggle(
                          id,
                          message,
                          itemId: itemId,
                          occurrence: itemId == null
                              ? ChatMessageMarks.occurrenceAt(
                                  row,
                                  message,
                                  _feed.itemAt,
                                )
                              : 0,
                        );
                      },
                      marks: ChatMessageMarks.current,
                      long: _long,
                      scrolling: () =>
                          _scrollController.hasClients && _userScrolling,
                      onSeek: _seek,
                      onSeekEnd: _jumpToBottom,
                      onPointerDown: (_) => _pressOnMinimap = true,
                      onPointerSignal: _wheelList,
                      onPointerPanZoomStart: _startForwardedPan,
                      onPointerPanZoomUpdate: _panList,
                      onPointerPanZoomEnd: _endForwardedPan,
                    ),
                  ),
                // By the selection (see [_placeBubbleBy]).
                Positioned.fill(
                  key: const ValueKey('selectionBubble'),
                  child: SelectionBubbleFollower(
                    place: _placeBubble,
                    repaint: Listenable.merge([
                      _scrollController,
                      _editorMoved,
                      _selection,
                      _bubble,
                      _bubbleLink,
                      _bubbleImageState,
                    ]),
                    child: Listener(
                      onPointerSignal: _wheelList,
                      child: _buildBubble(),
                    ),
                  ),
                ),
                // Over the history's top right, as the editor's; over the
                // side panel's rail too, where it floats there.
                Positioned(
                  key: const ValueKey('findBar'),
                  top: 0,
                  left: _gutter,
                  right: _gutter,
                  child: ListenableBuilder(
                    listenable: _find,
                    builder: (context, _) {
                      if (!_find.visible) return const SizedBox.shrink();
                      return _inset > 0
                          ? _OverRail(child: _findBar())
                          : _findBar();
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _findBar() => Align(
    alignment: Alignment.topRight,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: IdeFindWidget.width),
      child: ChatFindBar(find: _find),
    ),
  );
}

/// [child] where it would be laid out, but in the overlay: over what floats
/// over the chat (the side panel's rail, which is outside it).
///
/// Only mounted while the find bar is visible, and drops its [OverlayPortal]
/// while the chat is hidden under [TickerMode] disabled (such as an offstage
/// IDE chat tab), creating a fresh controller when shown again so the desktop
/// accessibility tree receives the overlay subtree anew rather than keeping a
/// portal entry whose anchor is hidden (see FloatingLayer).
class _OverRail extends StatefulWidget {
  const _OverRail({required this.child});

  final Widget child;

  @override
  State<_OverRail> createState() => _OverRailState();
}

class _OverRailState extends State<_OverRail> {
  OverlayPortalController? _portal;

  @override
  Widget build(BuildContext context) {
    if (!TickerMode.valuesOf(context).enabled) {
      _portal = null;
      return const SizedBox.shrink();
    }
    final portal = _portal ??= OverlayPortalController()..show();
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: portal,
      overlayChildBuilder: (context, info) {
        final rect = MatrixUtils.transformRect(
          info.childPaintTransform,
          Offset.zero & info.childSize,
        );
        return Stack(
          children: [
            Positioned(
              left: rect.left,
              top: rect.top,
              width: rect.width,
              child: widget.child,
            ),
          ],
        );
      },
      child: const SizedBox(height: 0),
    );
  }
}

/// The conversation's side margin at [width]: roomy in a wide window, and
/// tighter in a narrow pane (e.g. beside the Fast Ide), where a wide margin
/// on both sides would crowd the text and the composer. Never under the
/// scrollbar's track (its thumb and margins), so a press at the end of a
/// line selects text rather than grabbing the bar.
double chatGutter(double width) => width < 600 ? 16 : 24;

class _JumpToBottomButton extends StatelessWidget {
  const _JumpToBottomButton({required this.visible, required this.onTap});

  final bool visible;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: AnimatedSlide(
          offset: visible ? Offset.zero : const Offset(0, 0.4),
          duration: const Duration(milliseconds: 150),
          // With the key that does the same in the conversation (End: the
          // list's Focus Last).
          child: IdeHover(
            message: ChatKeys.titleWithKey(
              context.l10n.cmdTerminalScrollToBottom,
              'list.focusLast',
              const {'listFocus': true, 'inputFocus': false},
            ),
            position: IdeHoverPosition.above,
            child: Semantics(
              button: true,
              label: context.l10n.cmdTerminalScrollToBottom,
              child: switch (ThemeSurfaceStyle.current) {
                final style? => HoverBuilder(
                  cursor: SystemMouseCursors.click,
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: OpticalHoverRim(
                      scale: SpecularScale.micro,
                      borderRadius: BorderRadius.circular(14),
                      enabled: !themeColors.highContrast,
                      showStaticRim: true,
                      staticRimTopColor: hovered ? style.hoverRimTop : null,
                      staticRimBottomColor: hovered
                          ? style.hoverRimBottom
                          : null,
                      showInnerTopHighlight: false,
                      outsetShadows: themeColors.highContrast
                          ? null
                          : style.elev2Shadows,
                      child: OpticalFrostedSurface(
                        borderRadius: BorderRadius.circular(14),
                        topColor: hovered
                            ? Color.alphaBlend(
                                style.hoverFillStart,
                                style.composerFrostedTop,
                              )
                            : style.composerFrostedTop,
                        bottomColor: hovered
                            ? Color.alphaBlend(
                                style.hoverFillEnd,
                                style.composerFrostedBottom,
                              )
                            : style.composerFrostedBottom,
                        child: SizedBox.square(
                          dimension: 28,
                          child: Icon(
                            Icons.arrow_downward_rounded,
                            size: 15,
                            color: hovered
                                ? AppColors.textPrimary
                                : AppColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                null => MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceRaised,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.borderStrong),
                        boxShadow: [
                          BoxShadow(
                            color: themeColors['widget.shadow'],
                            blurRadius: 12,
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.arrow_downward_rounded,
                        size: 15,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ),
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the viewport pinned to the end while [anchored], applied during
/// layout so growing content or a shrinking viewport never shows a frame
/// that is off the bottom.
class _BottomAnchoredScrollController extends SmoothScrollController {
  bool anchored = true;

  /// While [anchored]: the furthest it follows to, if anywhere; there it
  /// lets go (see [ReplyScroll.start]).
  double? Function()? stopAt;

  /// Clean-canvas tail extension: minimum [maxScrollExtent] so a newly sent
  /// user message stays pinned at the top of the viewport while its reply
  /// streams in beneath it.
  double? Function()? pinTo;

  /// Once the list is laid out: how far to move it, laid out again then.
  double Function()? laidOut;

  /// How far the list has been scrolled in all (a wheel, a drag, a fling):
  /// not what layout corrects it by.
  double scrolled = 0;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _BottomAnchoredScrollPosition(
    controller: this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

/// A mouse wheel's notches glide it ([WheelGliding]), each frame by what
/// the curve went since the last: the list moves itself as it lays out a
/// row above for the first time, taller or shorter than it took it for
/// (see [_ChatHistoryViewState._estimateExtent]), to keep what shows where
/// it was; all the way up a conversation just opened. That stays moved.
class _BottomAnchoredScrollPosition extends ScrollPositionWithSingleContext
    with WheelGliding {
  _BottomAnchoredScrollPosition({
    required this.controller,
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final _BottomAnchoredScrollController controller;

  @override
  double setPixels(double newPixels) {
    final before = pixels;
    final overscroll = super.setPixels(newPixels);
    controller.scrolled += pixels - before;
    return overscroll;
  }

  double? get _pixelRatio {
    final notificationContext = context.notificationContext;
    if (notificationContext == null) return null;
    final scaler = MediaQuery.maybeTextScalerOf(notificationContext);
    return scaler == null ? null : PixelSnappedTextScaler.ratioFrom(scaler);
  }

  /// The bottom scroll offset snapped onto a whole device pixel on Windows so
  /// streaming growth never shifts earlier rows across sub-pixel boundaries.
  double _snapBottom(double min, double max) {
    final dpr = _pixelRatio;
    if (dpr == null) return max;
    return PixelSnappedTextScaler.floorPixel(max, dpr).clamp(min, max);
  }

  double _snapOffset(double value, double min, double max) {
    final dpr = _pixelRatio;
    if (dpr == null) return value;
    final bottom = _snapBottom(min, max);
    if (value >= bottom) return bottom;
    return PixelSnappedTextScaler.snapPixel(value, dpr).clamp(min, bottom);
  }

  double get bottomPixels => _snapBottom(minScrollExtent, maxScrollExtent);

  @override
  void jumpTo(double value) {
    if (hasContentDimensions) {
      final bottom = _snapBottom(minScrollExtent, maxScrollExtent);
      controller.anchored = value >= bottom - 1;
      super.jumpTo(_snapOffset(value, minScrollExtent, maxScrollExtent));
      return;
    }
    super.jumpTo(value);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final pin = controller.pinTo?.call();
    final effectiveMax = pin != null && pin > maxScrollExtent
        ? pin
        : maxScrollExtent;
    final accepted = super.applyContentDimensions(
      minScrollExtent,
      effectiveMax,
    );
    final bottom = _snapBottom(minScrollExtent, effectiveMax);
    if (controller.anchored && hasPixels && activity is! DragScrollActivity) {
      if (controller.stopAt?.call() case final stop? when stop < bottom - 1) {
        // As far as it follows: let go there (or here, past it already).
        controller.anchored = false;
        final target = _snapOffset(
          math.max(stop, pixels).clamp(minScrollExtent, effectiveMax),
          minScrollExtent,
          effectiveMax,
        );
        if (target != pixels) {
          correctPixels(target);
          return false;
        }
      }
    }
    if (controller.anchored &&
        hasPixels &&
        pixels != bottom &&
        activity is! DragScrollActivity) {
      // Re-run layout at the new offset; the virtual list may refine its
      // extent estimate for the tail, which converges in a pass or two.
      correctPixels(bottom);
      return false;
    }
    final move = hasPixels ? controller.laidOut?.call() ?? 0.0 : 0.0;
    if (move.abs() >= 0.5) {
      final target = _snapOffset(
        (pixels + move).clamp(minScrollExtent, effectiveMax),
        minScrollExtent,
        effectiveMax,
      );
      if (target != pixels) {
        correctPixels(target);
        return false;
      }
    }
    return accepted;
  }
}

/// Paints [child] at the offset [top] gives, read at paint time: after
/// layout, so it tracks a widget elsewhere in the tree in the same frame.
/// Paints nothing when [top] is null. [repaint] says when it may change.
class _StickyFollower extends SingleChildRenderObjectWidget {
  const _StickyFollower({
    required this.top,
    required this.repaint,
    required super.child,
  });

  final double? Function(RenderBox layer) top;
  final Listenable repaint;

  @override
  _RenderStickyFollower createRenderObject(BuildContext context) =>
      _RenderStickyFollower(top, repaint);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStickyFollower renderObject,
  ) {
    renderObject
      ..top = top
      ..repaint = repaint;
  }
}

class _RenderStickyFollower extends RenderProxyBox {
  _RenderStickyFollower(this.top, this._repaint);

  double? Function(RenderBox layer) top;
  double? _paintedTop;

  Listenable _repaint;
  set repaint(Listenable value) {
    if (identical(value, _repaint)) return;
    if (attached) {
      _repaint.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _repaint = value;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintedTop = top(this);
    if (child case final child? when _paintedTop != null) {
      context.paintChild(child, offset + Offset(0, _paintedTop!));
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final painted = _paintedTop;
    final child = this.child;
    if (painted == null || child == null) return false;
    return result.addWithPaintOffset(
      offset: Offset(0, painted),
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(0, _paintedTop ?? 0, 0, 1);
  }

  // Not painted: nothing of the child shows (floating elements anchored in
  // it hide, see FloatingLayer.hideWhenClipped).
  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _paintedTop == null ? Rect.zero : null;
}

/// An end of the selection, as the bar over it has it: its character
/// ([char]) and the piece of text that is in ([leaf]), in the box of its
/// item [item].
typedef _SelectionEnd = ({int item, Rect char, Rect leaf});

/// Reports [child]'s size after layout whenever it changes.
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({super.key, required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  _RenderSizeReporter createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReporter renderObject,
  ) {
    renderObject.onSize = onSize;
  }
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize);

  ValueChanged<Size> onSize;
  Size? _reported;

  @override
  void performLayout() {
    super.performLayout();
    if (size == _reported) return;
    _reported = size;
    final reported = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onSize(reported);
    });
  }
}

/// Down to [height], and wide of the sides for the shadows.
class _RevealClipper extends CustomClipper<Rect> {
  const _RevealClipper(this.height);

  final double height;

  static const _shadowRoom = 80.0;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -_shadowRoom,
    -_shadowRoom,
    size.width + _shadowRoom,
    height,
  );

  @override
  bool shouldReclip(_RevealClipper old) => old.height != height;
}

/// An item come in a live turn: it fades in, rising a little, where it is
/// (its height at once, as streamed text's is, so the list keeps its hold
/// on its bottom). [ghost], the status row whose place it took, fades out
/// over it meanwhile, where the row was. At once where motion is turned
/// down.
class _Appear extends StatefulWidget {
  const _Appear({
    super.key,
    required this.appear,
    required this.onShown,
    required this.child,
    this.ghost,
  });

  final bool appear;

  /// Once it has faded in.
  final VoidCallback onShown;
  final ({Widget row, double top})? ghost;
  final Widget child;

  static const duration = Duration(milliseconds: 260);

  /// How far below its place it begins.
  static const rise = 6.0;

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  /// Only for one come in: what was there already stays as it is.
  AnimationController? _controller;
  late final Animation<double> _eased = CurvedAnimation(
    parent: _controller!,
    curve: Curves.easeOutCubic,
  );

  @override
  void initState() {
    super.initState();
    if (!widget.appear) return;
    _controller = AnimationController(vsync: this, duration: _Appear.duration)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) widget.onShown();
      })
      ..forward();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null) return widget.child;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        FadeTransition(
          opacity: _eased,
          child: AnimatedBuilder(
            animation: _eased,
            builder: (context, child) => Transform.translate(
              offset: Offset(0, _Appear.rise * (1 - _eased.value)),
              child: child,
            ),
            child: widget.child,
          ),
        ),
        if (widget.ghost case (:final row, :final top))
          Positioned(
            top: top,
            left: 0,
            right: 0,
            child: IgnorePointer(child: ChatUnselectable(child: row)),
          ),
      ],
    );
  }
}

/// Its child, and when [motion] changes, the child's next change of height
/// over a moment rather than at once; any other change at once. Moving
/// already, it takes a new height in its stride.
class _HeightMotion extends StatefulWidget {
  const _HeightMotion({
    required this.motion,
    this.fromNothing = false,
    required this.child,
  });

  final int motion;

  /// New, it grows from no height (with [motion] changed, as it would
  /// have, had it been there).
  final bool fromNothing;
  final Widget child;

  @override
  State<_HeightMotion> createState() => _HeightMotionState();
}

class _HeightMotionState extends State<_HeightMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _ChatHistoryViewState._motionDuration,
    value: 1,
  );

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _HeightMotionBox(
    motion: widget.motion,
    fromNothing: widget.fromNothing,
    progress: _progress,
    onStart: () {
      if (mounted) _progress.forward(from: 0);
    },
    child: widget.child,
  );
}

class _HeightMotionBox extends SingleChildRenderObjectWidget {
  const _HeightMotionBox({
    required this.motion,
    required this.fromNothing,
    required this.progress,
    required this.onStart,
    super.child,
  });

  final int motion;
  final bool fromNothing;
  final Animation<double> progress;
  final VoidCallback onStart;

  @override
  _RenderHeightMotion createRenderObject(BuildContext context) =>
      _RenderHeightMotion(
        motion,
        progress,
        onStart: onStart,
        fromNothing: fromNothing,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeightMotion renderObject,
  ) {
    renderObject
      ..motion = motion
      ..progress = progress
      ..onStart = onStart;
  }
}

class _RenderHeightMotion extends RenderProxyBox {
  _RenderHeightMotion(
    this._motion,
    this._progress, {
    required this.onStart,
    bool fromNothing = false,
  }) {
    if (fromNothing) {
      _from = _to = 0;
      _armed = true;
    }
  }

  VoidCallback onStart;

  int _motion;
  set motion(int value) {
    if (value == _motion) return;
    _motion = value;
    _armed = true;
    markNeedsLayout();
  }

  Animation<double> _progress;
  set progress(Animation<double> value) {
    if (value == _progress) return;
    if (attached) _progress.removeListener(markNeedsLayout);
    _progress = value;
    if (attached) _progress.addListener(markNeedsLayout);
  }

  /// The next change of height animates.
  bool _armed = false;

  /// Moving from the next frame on (the animation cannot start in layout).
  bool _starting = false;

  double? _from;
  double? _to;

  final _clip = LayerHandle<ClipRectLayer>();

  bool get _moving => _starting || _progress.isAnimating;

  double get _height => lerpDouble(
    _from,
    _to,
    _starting
        ? 0
        : _ChatHistoryViewState._motionCurve.transform(_progress.value),
  )!;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _progress.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final target = child.size.height;
    if (_to == null || !(_armed || _moving)) {
      _from = _to = target;
    } else if (target != _to) {
      _from = _height;
      _to = target;
      if (!_starting) {
        _starting = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _starting = false;
          if (attached) onStart();
        });
      }
    }
    _armed = false;
    size = constraints.constrain(Size(child.size.width, _height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    if (size.height >= child.size.height) {
      _clip.layer = null;
      super.paint(context, offset);
      return;
    }
    // Growing, what is not in yet; room at the sides for shadows.
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset,
      _clipRect,
      super.paint,
      oldLayer: _clip.layer,
    );
  }

  Rect get _clipRect => Rect.fromLTRB(-80, -80, size.width + 80, size.height);

  // What is cut off does not show: not a place to select in (see
  // RenderChatSelectionItem.positionAt), nor where floating elements show.
  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      this.child != null && size.height < this.child!.size.height
      ? _clipRect
      : null;
}

/// [child], [onLayout] called with it before it is laid out (once what is
/// in it is built).
class _BeforeLayout extends SingleChildRenderObjectWidget {
  const _BeforeLayout({super.key, required this.onLayout, super.child});

  final void Function(RenderObject child) onLayout;

  @override
  _RenderBeforeLayout createRenderObject(BuildContext context) =>
      _RenderBeforeLayout(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBeforeLayout renderObject,
  ) {
    renderObject.onLayout = onLayout;
  }
}

class _RenderBeforeLayout extends RenderProxyBox {
  _RenderBeforeLayout(this.onLayout);

  void Function(RenderObject child) onLayout;

  @override
  void performLayout() {
    if (child case final child?) onLayout(child);
    super.performLayout();
  }
}

typedef _CachedFoldSummary = ({
  int end,
  ChatItem first,
  ChatItem last,
  FoldSummary summary,
});

/// Scroll anchor captured before [ChatWordWrap] flips, so layout can shift the
/// viewport by whatever expanded or shrank above the anchor.
class _KeepWrap {
  _KeepWrap({
    required this.index,
    required this.box,
    required this.leaf,
    required this.textOffset,
    required this.inRowFraction,
    required this.above,
    required this.rowAbove,
    required this.scrolled,
    required this.wasAnchored,
  });

  int index;
  final RenderBox? box;
  final int? leaf;
  final int? textOffset;
  final double inRowFraction;
  final double above;
  final double rowAbove;
  final double scrolled;
  final bool wasAnchored;
  int passes = 0;
}

typedef _EditViewState = ({
  int? editingIndex,
  int? closingIndex,
  Object? composerToken,
});

/// A [ValueListenable] that also allows updating its stored value silently
/// during `initState`, `didUpdateWidget`, or an enclosing full `setState`
/// without triggering nested `setState` calls during build.
class _SilentValueNotifier<T> extends ChangeNotifier
    implements ValueListenable<T> {
  _SilentValueNotifier(this._value);

  T _value;

  @override
  T get value => _value;

  set value(T next) {
    if (_value == next) return;
    _value = next;
    notifyListeners();
  }

  void setSilent(T next) {
    _value = next;
  }
}

/// Rebuilds a single editable user-message row only when it enters or leaves
/// edit mode, keeping all sibling history items untouched.
class _EditTargetRow extends StatefulWidget {
  const _EditTargetRow({
    required this.index,
    required this.editState,
    required this.builder,
  });

  final int index;
  final ValueListenable<_EditViewState> editState;
  final WidgetBuilder builder;

  @override
  State<_EditTargetRow> createState() => _EditTargetRowState();
}

class _EditTargetRowState extends State<_EditTargetRow> {
  late bool _isEditing = widget.editState.value.editingIndex == widget.index;

  @override
  void initState() {
    super.initState();
    widget.editState.addListener(_handleEditChanged);
  }

  @override
  void didUpdateWidget(_EditTargetRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editState != widget.editState) {
      oldWidget.editState.removeListener(_handleEditChanged);
      widget.editState.addListener(_handleEditChanged);
    }
    _isEditing = widget.editState.value.editingIndex == widget.index;
  }

  @override
  void dispose() {
    widget.editState.removeListener(_handleEditChanged);
    super.dispose();
  }

  void _handleEditChanged() {
    final next = widget.editState.value.editingIndex == widget.index;
    if (next == _isEditing) return;
    setState(() => _isEditing = next);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Linear 0→1 reveal over [durationSeconds] that caps only the first non-zero
/// frame step to one 60Hz frame when frame 1 (cold mount/layout/first raster)
/// stalls for part of the duration, so a cold first frame never eats most of
/// the 220ms `easeOutCubic` curve. Jumps that meet or exceed [durationSeconds]
/// (e.g. instant settle pumps) still complete immediately.
class _EditorRevealSimulation extends Simulation {
  _EditorRevealSimulation(this.durationSeconds);

  final double durationSeconds;
  static const _nominalFirstStepSeconds = 1.0 / 60.0;

  bool _firstStepSeen = false;
  double _offsetSeconds = 0;

  double _readEffectiveTime(double time) =>
      math.max(0.0, time - _offsetSeconds);

  @override
  double x(double time) {
    if (!_firstStepSeen && time > 0) {
      _firstStepSeen = true;
      if (time > _nominalFirstStepSeconds && time < durationSeconds) {
        _offsetSeconds = time - _nominalFirstStepSeconds;
      }
    }
    return (_readEffectiveTime(time) / durationSeconds).clamp(0.0, 1.0);
  }

  @override
  double dx(double time) =>
      _readEffectiveTime(time) >= durationSeconds ? 0.0 : 1.0 / durationSeconds;

  @override
  bool isDone(double time) => _readEffectiveTime(time) >= durationSeconds;
}
