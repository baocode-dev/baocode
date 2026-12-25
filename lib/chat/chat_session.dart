import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../kernel/agent_kernel.dart';
import '../kernel/kernel_event.dart';
import '../kernel/kernel_registry.dart';
import '../kernel/kernel_types.dart';
import '../kernel/prompt_suggestions.dart';
import '../kernel/transcript.dart';
import '../orchestrator/orchestrator_events.dart';
import '../orchestrator/orchestrator_mode.dart';
import '../orchestrator/orchestrator_runtime.dart';
import '../orchestrator/orchestrator_session_store.dart';
import '../orchestrator/orchestrator_store.dart';
import '../platform/native_path.dart';
import '../remote/remote_location.dart';
import '../swarm/swarm_model.dart';
import 'auto_keep_changes_setting.dart';
import 'chat_feed.dart';
import 'chat_models.dart';
import 'composer/composer_draft.dart';
import 'composer/paste_store.dart';
import 'mock_conversation.dart';
import 'open_editor.dart';
import 'reply_suggestions.dart';
import 'review/change_review.dart';
import 'review/review_store.dart';

/// Opens the review of a project's changes (see [ChangeReview.open]).
typedef ChangeReviewOpener = Future<ChangeReview?> Function(
  String root, {
  String? session,
});

/// A message submitted from the composer.
class ComposerMessage {
  const ComposerMessage({
    required this.text,
    this.mentions = const [],
    this.images = const [],
  });

  final String text;
  final List<String> mentions;
  final List<ImageAttachment> images;

  bool get isEmpty => text.trim().isEmpty && mentions.isEmpty && images.isEmpty;
}

/// Where the user writes to an agent from: told it, unseen, as that
/// changes (see [ChatSession.send]), for its replies to suit the screen
/// they are read on. Not its system prompt, which would break its cache.
enum UserPlace {
  /// The BaoCode app on their phone: replies read as chat bubbles.
  phone,

  /// The desktop app's composer.
  computer;

  /// What the agent is told when the user comes to write from here.
  String get note => switch (this) {
    phone =>
      '<system-reminder>The user is now writing to you from the BaoCode '
          'app on their phone, and reads your replies there as chat bubbles '
          'on a small screen. Reply as in a chat: plain, conversational text '
          'in short paragraphs, the outcome first. A little formatting is '
          'fine (bold, links, inline code, a short list); no headings, '
          'tables, long code blocks or wide layouts unless they ask for '
          'them. This holds until you are told they are back at their '
          'computer.</system-reminder>',
    computer =>
      '<system-reminder>The user is back at their computer, in the BaoCode '
          'desktop app: reply as you normally would there, Markdown and '
          'all.</system-reminder>',
  };

  /// What the agent is told with each message after the first from the
  /// phone: a word, that the way it replies there holds however long
  /// the conversation, whatever the model.
  static const stillOnPhone =
      '<system-reminder>Still on their phone: reply as in a chat, short, '
      'little formatting.</system-reminder>';
}

/// A choice a kernel offers (its model, its mode, the kernel itself): the
/// options, the one in effect, and how to pick another.
class KernelChoice {
  const KernelChoice({
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<KernelOption> options;
  final KernelOption selected;
  final ValueChanged<KernelOption> onSelected;
}

/// A setting picked beside a model, e.g. its effort (see [ModelSetting]).
class ModelSettingChoice {
  const ModelSettingChoice({
    required this.kind,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.toggle = false,
  });

  /// The kernel's setting it is; null for the app's own, shown beside them
  /// (`chat.resumeAfterLimitReset`, in the model picker).
  final KernelChoiceKind? kind;
  final List<KernelOption> options;

  /// What is in effect, or would stay so with the model picked; null
  /// while not known.
  final KernelOption? selected;

  /// Whether this setting is on or off, shown and picked as a switch: what
  /// it shows under an option is not a check but a switch, and picking it
  /// leaves the menu open (see [ComposerPicker]).
  final bool toggle;

  /// Picks the option, and the model with it.
  final ValueChanged<KernelOption> onSelected;
}

/// One agent conversation, as the UI sees it, over an [AgentKernel].
///
/// It keeps only these things:
/// - the [Transcript], the kernel's conversation as reported;
/// - which kernel runs it, and where ([KernelContext]);
/// - the review of what it changed in the project ([ChangeReview]), where
///   there is one;
/// - UI state the kernel never hears of (changes kept, what is typed and
///   not sent).
///
/// Everything else (the status row, tasks, pending changes, the question
/// waiting, the model in effect) is projected from those or read from the
/// kernel. The UI reaches what the kernel can do through the facets here,
/// null when the kernel does not declare it.
class ChatSession extends ChangeNotifier implements ChatFeed {
  ChatSession({
    KernelDescriptor? kernel,
    List<KernelDescriptor>? kernels,
    this.kernelContext = const KernelContext(),
    int historyCount = MockConversation.itemCount,
    List<FileChange> changes = const [],
    ContextUsage? usage,
    this.quietAfterText = const Duration(seconds: 5),
    ChangeReviewOpener? openReview,
    OrchestratorStore? orchestratorStore,
    OrchestratorHostDelegate? orchestratorHost,
    OrchestratorRuntime? orchestratorRuntime,
    OrchestratorSessionStore? orchestratorSessionStore,
  }) : kernels = kernels ?? KernelRegistry.all,
       _openReview = openReview ?? (reviewSupported ? ChangeReview.open : null),
       _orchestratorStore = orchestratorStore ?? OrchestratorStore.instance,
       _orchestratorSessionStore =
           orchestratorSessionStore ?? OrchestratorSessionStore.instance,
       _hasExplicitOrchestratorSessionStore = orchestratorSessionStore != null,
       _customOrchestratorHost = orchestratorHost,
       _orchestrator = orchestratorRuntime,
       _ownsOrchestrator = orchestratorRuntime == null {
    _transcript = Transcript(
      historyCount: historyCount,
      history: historyCount > 0 ? MockConversation.itemAt : null,
      changes: changes,
      usage: usage ?? (historyCount > 0 ? MockConversation.usage : null),
      queuedInPlace: _queuedInPlace,
    );
    if (AutoKeepChangesSetting.current()) {
      _keptSeq = _transcript.lastSeq;
    }
    draft.addListener(_draftChanged);
    AutoKeepChangesSetting.changes?.addListener(_autoKeepChanged);
    _orchestratorStore.addListener(_orchestratorStoreChanged);
    _orchestrator?.addListener(_orchestratorChanged);
    _connect(kernel ?? this.kernels.first);
    final restoreId =
        kernelContext.resume?.id ??
        (_hasExplicitOrchestratorSessionStore ? _kernel.sessionId : null);
    if (restoreId != null && restoreId.isNotEmpty) {
      unawaited(_restoreOrchestratorSession(restoreId));
    }
  }

  final OrchestratorStore _orchestratorStore;
  final OrchestratorSessionStore _orchestratorSessionStore;
  final bool _hasExplicitOrchestratorSessionStore;
  final OrchestratorHostDelegate? _customOrchestratorHost;
  OrchestratorRuntime? _orchestrator;
  final bool _ownsOrchestrator;
  ChatSession? _orchestratorDesignSession;
  String? _boundOrchestratorSessionId;
  String? _restoredOrchestratorSessionId;
  bool _orchestratorRestoring = false;
  Timer? _orchestratorPersistTimer;
  int _lastOrchestratorPrepended = 0;
  final List<({DateTime timestamp, int anchor, UserMessageItem item})>
  _orchestratorDirectMessages = [];
  final Map<String, int> _orchestratorEntryAnchors = {};
  final Map<String, String> _orchestratorEntryAfterIds = {};

  /// Whether its messages sent while the agent works show where they
  /// were sent ([KernelWorkspace.queuedInPlace]).
  bool get _queuedInPlace =>
      kernelContext.workspace?.call()?.queuedInPlace ?? false;

  /// Kernels this session may switch to before its first message.
  final List<KernelDescriptor> kernels;

  /// Where its kernel works, and the session it continues.
  final KernelContext kernelContext;

  /// How long the status row keeps hidden after the agent's text, with
  /// nothing new: the text is most often followed at once, by a tool or the
  /// turn's end, and the row would only flash.
  final Duration quietAfterText;

  /// What is typed in its composer and not sent, while another
  /// conversation shows.
  final ComposerDraft draft = ComposerDraft();

  @override
  ({int index, ComposerDraft draft})? editing;

  /// The subagents opened in its view, one in the other (their ids,
  /// outermost first): shown again when the view comes back to it.
  List<String> openAgents = const [];

  late AgentKernel _kernel;
  StreamSubscription<KernelEvent>? _subscription;
  late Transcript _transcript;

  /// Changes reported at or below this sequence were kept.
  int _keptSeq = -1;

  /// Changes kept file by file: those to a path reported at or below its
  /// sequence.
  final Map<String, int> _keptPaths = {};

  void _connect(KernelDescriptor descriptor) {
    _kernel = descriptor.create(kernelContext);
    if ((_kernel, _openReview, kernelContext.cwd) case (
      final WatchesEdits kernel,
      _?,
      _?,
    )) {
      kernel.editWatch = _ReviewWatch(this);
    }
    _subscription = _kernel.events.listen(_apply);
  }

  bool _replayNotifyDeferred = false;

  void _apply(KernelEvent event) {
    if (_disposed) return;
    _syncOrchestratorBinding();
    if (event case SessionRenamed(:final title, :final automatic)) {
      if (!automatic || _renamed == null || _renamed!.automatic) {
        _renamed = (title: title, automatic: automatic);
      }
      notifyListeners();
      return;
    }
    if (event is KernelInfoChanged || _transcript.apply(event)) {
      _shiftOrchestratorAnchorsForPrependedHistory();
      if (AutoKeepChangesSetting.current()) {
        _keptSeq = _transcript.lastSeq;
        _keptPaths.clear();
      }
      _projectedFeedCache = null;
      _cache.clear();
      _timeQuiet();
      _reviewEvent(event);
      if (!loadingHistory && event is TurnEnded) {
        _orchestrator?.finishCoordinatorTurnIfIdle();
      }
      if (event is! KernelInfoChanged && loadingHistory) {
        if (!_replayNotifyDeferred) {
          _replayNotifyDeferred = true;
          scheduleMicrotask(_flushReplayNotify);
        }
        return;
      }
      _replayNotifyDeferred = false;
      notifyListeners();
    }
  }

  void _flushReplayNotify() {
    if (!_replayNotifyDeferred || _disposed) return;
    _replayNotifyDeferred = false;
    notifyListeners();
  }

  // --- The review of its changes ----------------------------------------------

  final ChangeReviewOpener? _openReview;

  /// The review of the changes, while it opens; null when there is none.
  Future<ChangeReview?>? _reviewOpening;
  ChangeReview? _review;

  /// The review, while it holds: null before it opened, or once it failed
  /// (the changes are then those the kernel reported).
  ChangeReview? get _activeReview => switch (_review) {
    final review? when review.failure == null => review,
    _ => null,
  };

  /// Opens the review of the agent's changes, the first time.
  Future<ChangeReview?>? _startReview() {
    if (_reviewOpening case final opening?) return opening;
    final open = _openReview;
    final root = kernelContext.cwd;
    if (open == null || root == null) return null;
    return _reviewOpening = open(root, session: kernelContext.resume?.id).then((
      review,
    ) {
      if (review == null) return null;
      if (_disposed) {
        review.dispose();
        return null;
      }
      _review = review
        ..session = sessionId
        ..addListener(_reviewChanged);
      if (AutoKeepChangesSetting.current() && review.changes.isNotEmpty) {
        unawaited(review.keepAll());
      }
      notifyListeners();
      return review;
    }, onError: (Object _) => null);
  }

  void _reviewChanged() {
    if (!_disposed) notifyListeners();
  }

  void _reviewEvent(KernelEvent event) {
    final review = _review;
    if (review == null) return;
    review.session = sessionId;
    switch (event) {
      case TurnEnded():
        unawaited(review.look());
      case FileEdited(:final change, :final original):
        review.report(change, original: original);
      default:
    }
  }

  Timer? _quietTimer;
  bool _quiet = false;

  /// Times the quiet after the agent's text, anew on every change.
  void _timeQuiet() {
    _quietTimer?.cancel();
    _quiet = false;
    if (!isStreaming || _last is! AssistantTextItem) return;
    _quietTimer = Timer(quietAfterText, () {
      _quiet = true;
      notifyListeners();
    });
  }

  ChatItem? get _last => _transcript.length == 0
      ? null
      : _transcript.itemAt(_transcript.length - 1);

  // --- The kernel -------------------------------------------------------------

  KernelDescriptor get kernel => _kernel.descriptor;

  KernelHealth get health => switch (healthAs) {
    final healthAs? => healthAs(_kernel.health),
    null => _kernel.health,
  };

  /// What its kernel's health shows as, where more is known than the
  /// kernel does: the welcome demo plays on no model, and tells the user
  /// they have none all the same.
  KernelHealth Function(KernelHealth health)? healthAs;

  /// Whether the conversation it continues is still being read.
  bool get loadingHistory => switch (_kernel) {
    LoadsHistory(:final loadingHistory) => loadingHistory,
    _ => false,
  };

  /// Whether there is more of that conversation before what was read.
  bool get hasEarlierHistory => switch (_kernel) {
    LoadsHistory(:final hasEarlierHistory) => hasEarlierHistory,
    _ => false,
  };

  /// How many items were put before the others by [loadEarlier] so far: the
  /// indexes of those there were moved by as many.
  int get prependedCount => _transcript.prepended;

  /// Whether that is being read.
  bool get loadingEarlier => switch (_kernel) {
    LoadsHistory(:final loadingEarlier) => loadingEarlier,
    _ => false,
  };

  /// Reads some more of the conversation, before what was.
  Future<void> loadEarlier() => switch (_kernel) {
    final LoadsHistory kernel => kernel.loadEarlier(),
    _ => Future.value(),
  };

  /// Searches unloaded earlier turns for [pattern] via the session's turn
  /// index. Returns matching turns oldest first, or empty when unavailable.
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) => switch (_kernel) {
    final LoadsHistory kernel => kernel.searchEarlier(pattern),
    _ => Future.value(const []),
  };

  /// Loads earlier history back at least through the turn starting at
  /// [promptUuid].
  Future<void> loadUntil(String promptUuid) => switch (_kernel) {
    final LoadsHistory kernel => kernel.loadUntil(promptUuid),
    _ => Future.value(),
  };

  /// The id the kernel keeps this conversation under, once known.
  String? get sessionId => _kernel.sessionId;

  /// Completes once the kernel has stopped, after [dispose].
  Future<void> get stopped => _kernel.stopped;

  /// Tries the kernel again after it failed.
  void restart() => _kernel.restart();

  int _views = 0;

  /// A view shows the conversation: the kernel gets ready.
  void attach() {
    _views++;
    _kernel.prepare();
    _startReview();
  }

  /// A view no longer shows it. With none left, an idle kernel frees what
  /// it holds (a view may come right back, e.g. as the layout changes).
  void detach() {
    _views--;
    if (_views <= 0 && _orchestratorPersistTimer != null) {
      unawaited(_persistOrchestratorSessionNow());
    }
    scheduleMicrotask(() {
      if (_views == 0 && !_disposed) _kernel.release();
    });
  }

  /// Once the conversation has started, its kernel stays: kernels cannot
  /// read each other's sessions.
  bool get kernelLocked =>
      _transcript.length > 0 || kernelContext.resume != null;

  late final List<KernelOption> _kernelOptions = [
    for (final descriptor in kernels) descriptor.option,
  ];

  /// Null once locked, or with nothing to choose from.
  KernelChoice? get kernelChoice {
    if (kernelLocked || kernels.length < 2) return null;
    return KernelChoice(
      options: _kernelOptions,
      selected: _kernelOptions[kernels.indexOf(kernel)],
      onSelected: (option) =>
          setKernel(kernels.firstWhere((k) => k.id == option.id)),
    );
  }

  void setKernel(KernelDescriptor descriptor) {
    if (kernelLocked || descriptor.id == kernel.id) return;
    unawaited(_subscription?.cancel());
    _kernel.dispose();
    _transcript = Transcript(
      changes: [for (final edit in _transcript.edits) edit.change],
      queuedInPlace: _queuedInPlace,
    );
    _connect(descriptor);
    notifyListeners();
  }

  // --- Facets: what the kernel declares ------------------------------------------

  KernelChoiceSource? _modelChoiceSource;
  List<KernelOption>? _modelChoiceOptions;
  String? _modelChoiceSelectedId;
  KernelChoice? _modelChoice;

  KernelChoice? get models {
    final source = switch (_kernel) {
      final SelectsModel kernel => kernel.model,
      _ => null,
    };
    if (source == null) return null;
    final options = source.options;
    if (options.isEmpty) {
      _modelChoiceSource = null;
      _modelChoiceOptions = null;
      _modelChoiceSelectedId = null;
      _modelChoice = null;
      return null;
    }
    final selectedId = source.selected;
    if (identical(source, _modelChoiceSource) &&
        identical(options, _modelChoiceOptions) &&
        selectedId == _modelChoiceSelectedId) {
      return _modelChoice;
    }
    final choice = _choiceFor(source, options, selectedId);
    _modelChoiceSource = source;
    _modelChoiceOptions = options;
    _modelChoiceSelectedId = selectedId;
    return _modelChoice = choice;
  }

  /// Whether picking [model] (one of [models]' options) restarts the
  /// conversation's agent on another upstream.
  bool switchRestarts(String model) => switch (_kernel) {
    final ConfirmsModelSwitch kernel => kernel.switchRestarts(model),
    _ => false,
  };

  /// The model answering in place of the one picked ([models]' selected),
  /// by name, since its safeguards flagged a message; null while the
  /// picked one answers.
  String? get fallbackModel => switch (_kernel) {
    final ReportsModelFallback kernel => kernel.fallbackModel,
    _ => null,
  };

  /// Back to the model picked, from [fallbackModel].
  void endModelFallback() {
    if (_kernel case final ReportsModelFallback kernel) kernel.endFallback();
  }

  KernelChoice? get modes => switch (_kernel) {
    final SelectsMode kernel => _modeChoice(kernel.mode),
    _ => null,
  };

  KernelChoice? _modeChoice(KernelChoiceSource source) {
    final options = source.options;
    if (options.isEmpty) return null;
    return KernelChoice(
      options: options,
      selected: options.firstWhere(
        (option) => option.id == source.selected,
        orElse: () => options.first,
      ),
      onSelected: (option) {
        if (_orchestrator != null && _orchestrator!.isActive) {
          if (isDesigningOrchestrator && _orchestrator!.draft != null) {
            unawaited(_orchestrator!.saveDraft(activate: false));
          }
          _disposeOrchestratorDesignSession();
          _orchestrator!.clearMode();
          unawaited(_persistOrchestratorSessionNow());
        }
        source.select(option.id);
      },
    );
  }

  // --- Reusable Cross-Agent Orchestrator Mode --------------------------------

  /// Store backing the saved reusable orchestrator modes in this session's
  /// mode dropdown.
  OrchestratorStore get orchestratorStore => _orchestratorStore;

  /// All saved reusable orchestrator modes available in the mode picker.
  List<OrchestratorMode> get orchestratorModes => _orchestratorStore.modes;

  /// Lazily initialized per-session [OrchestratorRuntime].
  OrchestratorRuntime get orchestrator {
    final existing = _orchestrator;
    if (existing != null) return existing;
    final runtime = OrchestratorRuntime(
      store: _orchestratorStore,
      host: _customOrchestratorHost,
      sessionId: sessionId,
      cwd: kernelContext.cwd,
    );
    _boundOrchestratorSessionId = sessionId;
    runtime.addListener(_orchestratorChanged);
    return _orchestrator = runtime;
  }

  /// The session's [OrchestratorRuntime] if it has been created, or null.
  OrchestratorRuntime? get orchestratorOrNull => _orchestrator;

  /// The currently selected saved [OrchestratorMode], or null when using a
  /// built-in kernel mode (`Agent`, `Ask`, `Plan`).
  OrchestratorMode? get activeOrchestratorMode => _orchestrator?.activeMode;

  /// Whether conversational mode design (inside the isolated Design Studio
  /// overlay) is active.
  bool get isDesigningOrchestrator => _orchestrator?.isDesigning ?? false;

  /// Ephemeral isolated [ChatSession] backing the Design Studio overlay when
  /// hosted on a live workspace (invisible in sidebar, zero pollution to this
  /// business conversation). Null in offline/test harnesses without a workspace.
  ChatSession? get orchestratorDesignSession => _orchestratorDesignSession;

  /// Whether an orchestration swarm is actively running or has live working
  /// members under an active orchestrator mode. Always false once the user exits
  /// orchestrator mode (`activeOrchestratorMode == null`), after completion, or
  /// for pre-restart idle members.
  bool get isOrchestratorSwarmActive =>
      !isDesigningOrchestrator &&
      _orchestrator != null &&
      _orchestrator!.activeMode != null &&
      _orchestrator!.phase != OrchestratorPhase.completed &&
      (_orchestrator!.isRunning ||
          _orchestrator!.members.any(
            (m) => m.status == OrchestratorMemberStatus.working,
          ));

  /// Number of actively running orchestrator team members under the active
  /// mode, regardless of whether the main coordinator turn is currently
  /// streaming.
  int get runningOrchestratorMemberCount {
    if (isDesigningOrchestrator) return 0;
    final runtime = _orchestrator;
    if (runtime == null ||
        runtime.activeMode == null ||
        runtime.phase == OrchestratorPhase.completed) {
      return 0;
    }
    return runtime.runningMemberCount;
  }

  /// Whether the active orchestrator mode currently has running team members
  /// (even after the main coordinator conversation has gone idle).
  bool get hasRunningOrchestratorMembers => runningOrchestratorMemberCount > 0;

  /// Stops all running orchestrator members immediately without cancelling an
  /// idle coordinator kernel.
  void stopOrchestratorMembers() {
    _orchestrator?.stopAllMembers();
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Direct user messages routed to a specific orchestrator member without
  /// blocking on the coordinator.
  List<({DateTime timestamp, UserMessageItem item})>
  get orchestratorDirectMessages => List.unmodifiable([
    for (final entry in _orchestratorDirectMessages)
      (timestamp: entry.timestamp, item: entry.item),
  ]);

  /// Selects a saved [OrchestratorMode] (keeping the underlying kernel in
  /// executable `Agent` mode and applying fixed leader agent/model when
  /// configured), or clears it when [mode] is null.
  ///
  /// When switching away from an active Design Studio session that already has
  /// a draft, the draft is saved automatically before switching to [mode].
  void selectOrchestratorMode(OrchestratorMode? mode) {
    var target = mode;
    if (isDesigningOrchestrator && _orchestrator?.draft != null) {
      final draftMode = _orchestrator!.draft!.mode;
      unawaited(_orchestrator!.saveDraft(activate: false));
      if (target != null && target.id == draftMode.id) {
        target = _orchestratorStore.byId(draftMode.id) ?? draftMode;
      }
    }
    _disposeOrchestratorDesignSession();
    if (target == null) {
      _orchestrator?.clearMode();
      unawaited(_persistOrchestratorSessionNow());
      return;
    }
    _applyFixedLeader(target);
    _ensureAgentKernelMode();
    orchestrator.selectMode(target);
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Opens the isolated Design Studio overlay to create a new orchestrator
  /// mode or edit [existingModeId] without polluting this business chat.
  void startOrchestratorDesign({
    String? existingModeId,
    String? initialPrompt,
  }) {
    if (isDesigningOrchestrator && _orchestrator?.draft != null) {
      final currentDraftId = _orchestrator!.draft!.mode.id;
      if (existingModeId == null || existingModeId != currentDraftId) {
        unawaited(_orchestrator!.saveDraft(activate: false));
      }
    }
    _disposeOrchestratorDesignSession();
    _ensureAgentKernelMode();
    orchestrator.startDesign(
      existingModeId: existingModeId,
      initialPrompt: initialPrompt,
    );
    _ensureOrchestratorDesignSession();
  }

  /// Exits the isolated Design Studio without saving.
  void cancelOrchestratorDesign() {
    _disposeOrchestratorDesignSession();
    _orchestrator?.cancelDesign();
  }

  /// Sends a prompt inside the isolated Design Studio overlay so mode-design
  /// turns never enter the user's business conversation transcript.
  String? sendOrchestratorDesignMessage(
    ComposerMessage message, {
    bool now = false,
    OpenEditor? Function()? editor,
    UserPlace? from,
  }) {
    if (message.isEmpty || !isDesigningOrchestrator) return null;
    final trimmed = message.text.trim();
    if (_orchestratorDesignSession case final designSession?) {
      if (!designSession.canSend && !now) return null;
      return designSession.send(
        message,
        now: now,
        editor: editor,
        from: from,
        notes: [
          '<system-reminder>$orchestratorInternalSessionMarker</system-reminder>',
          ?orchestrator.activeModeSystemNote(),
        ],
      );
    }
    if (orchestrator.host is! NoopOrchestratorHostDelegate && canSend) {
      return _sendToKernel(
        message,
        now: now,
        editor: editor,
        from: from,
        notes: [?orchestrator.activeModeSystemNote()],
      );
    }
    orchestrator.refineDraftFromPrompt(trimmed);
    return newTurnId();
  }

  void _ensureOrchestratorDesignSession() {
    if (_orchestratorDesignSession != null) return;
    final host = _orchestrator?.host;
    if (host case final OrchestratorDesignSessionHost designHost) {
      final created = designHost.createDesignSession(cwd: kernelContext.cwd);
      if (created is ChatSession) {
        _orchestratorDesignSession = created;
        notifyListeners();
      }
    }
  }

  void _disposeOrchestratorDesignSession() {
    final design = _orchestratorDesignSession;
    if (design == null) return;
    _orchestratorDesignSession = null;
    final host = _orchestrator?.host;
    if (host case final OrchestratorDesignSessionHost designHost) {
      designHost.disposeDesignSession(design);
    } else {
      if (design.isStreaming) design.stop();
      design.dispose();
    }
  }

  /// Deletes a saved [OrchestratorMode] from [orchestratorStore].
  Future<bool> deleteOrchestratorMode(String modeId) async {
    final removed = await _orchestratorStore.delete(modeId);
    if (removed) {
      final editingDeleted = _orchestrator?.draft?.mode.id == modeId;
      final activeDeleted = _orchestrator?.activeMode?.id == modeId;
      if (editingDeleted) {
        _disposeOrchestratorDesignSession();
        _orchestrator!.cancelDesign();
      }
      if (activeDeleted) {
        if (_orchestrator!.hasRunningMembers) {
          _orchestrator!.stopAllMembers();
        }
        _orchestrator!.clearMode();
      }
      unawaited(_persistOrchestratorSessionNow());
    }
    return removed;
  }

  /// Saves the active conversational design draft into [orchestratorStore] and
  /// selects it as the active mode.
  Future<OrchestratorMode?> saveOrchestratorDraft() async {
    final saved = await orchestrator.saveDraft();
    if (saved != null) _applyFixedLeader(saved);
    unawaited(_persistOrchestratorSessionNow());
    return saved;
  }

  /// Exits design mode and activates the saved orchestrator mode immediately.
  void startWithSavedOrchestratorMode() {
    _disposeOrchestratorDesignSession();
    final target = _orchestrator?.activeMode ?? _orchestrator?.draft?.mode;
    if (target != null) _applyFixedLeader(target);
    _ensureAgentKernelMode();
    orchestrator.startWithSavedMode();
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Routes a direct user message straight to an active team member without
  /// blocking on the coordinator, while objectively logging the intervention
  /// on the shared board so the coordinator and teammates stay aligned.
  Future<void> sendDirectToOrchestratorMember(
    String memberIdOrName,
    String text,
  ) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final runtime = orchestrator;
    await runtime.recordHumanIntervention(
      memberIdOrName: memberIdOrName,
      message: trimmed,
      deliveredDirectly: false,
    );
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Sends a direct human takeover message inside a member's independent
  /// conversation drawer, forwarding straight to the member's live
  /// [ChatSession] (when attached) and objectively recording the intervention
  /// onto the shared board for the coordinator and team.
  Future<void> recordOrchestratorHumanIntervention({
    required String memberId,
    required ComposerMessage message,
  }) async {
    final trimmed = message.text.trim();
    if (trimmed.isEmpty && message.images.isEmpty) return;
    final runtime = orchestrator;
    final workerSession = runtime.ensureMemberSession(memberId);
    var deliveredDirectly = false;
    if (workerSession is ChatSession) {
      final sentId = workerSession.send(
        message,
        now: true,
        from: UserPlace.computer,
      );
      deliveredDirectly = sentId != null;
    }
    await runtime.recordHumanIntervention(
      memberIdOrName: memberId,
      message: trimmed.isEmpty ? '[图片附件]' : trimmed,
      deliveredDirectly: deliveredDirectly,
    );
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Stops an active team member immediately from the workspace panel or
  /// member drawer.
  Future<void> stopOrchestratorMember(String memberId) async {
    final runtime = _orchestrator;
    if (runtime == null) return;
    await runtime.controlMember(
      memberId: memberId,
      action: OrchestratorControlAction.kill,
      force: true,
    );
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Manually hands an active team member over to its configured fallback
  /// agent/model from the workspace panel or member drawer.
  Future<void> switchOrchestratorMemberToFallback(String memberId) async {
    final runtime = _orchestrator;
    if (runtime == null) return;
    await runtime.handleMemberRateLimit(
      memberId,
      reason: '用户手动切换替补模型',
      forceFallback: true,
    );
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Updates the currently selected [activeOrchestratorMode] in place (e.g.
  /// tweaking model or thinking effort directly from a canvas node's FloatDOM
  /// popover) and persists the update to [orchestratorStore] when saved.
  Future<void> updateActiveOrchestratorMode(OrchestratorMode mode) async {
    await orchestrator.updateActiveMode(mode);
    _applyFixedLeader(mode);
    unawaited(_persistOrchestratorSessionNow());
  }

  /// Selects [modelId] and/or [effortId] on this main coordinator session
  /// directly (used when editing an `inherit` leader node on the canvas).
  void selectCoordinatorModelAndEffort({String? modelId, String? effortId}) {
    String? resolvedModelId;
    var modelChanged = false;
    if (modelId != null && modelId.trim().isNotEmpty) {
      final wanted = modelId.trim().toLowerCase();
      final choice = models;
      if (choice != null) {
        final match =
            choice.options
                .where((o) => o.id.toLowerCase() == wanted)
                .firstOrNull ??
            choice.options
                .where((o) => o.label.toLowerCase() == wanted)
                .firstOrNull;
        if (match != null) {
          resolvedModelId = match.id;
          if (choice.selected.id != match.id) {
            choice.onSelected(match);
            modelChanged = true;
          }
        }
      }
      resolvedModelId ??= modelId.trim();
    }
    if (effortId != null && effortId.trim().isNotEmpty) {
      final activeModelId = resolvedModelId ?? models?.selected.id ?? '';
      if (activeModelId.isNotEmpty) {
        final wantedEffort = effortId.trim().toLowerCase();
        final setting = modelSettings(activeModelId)
            .where((s) => s.kind == KernelChoiceKind.effort)
            .firstOrNull;
        if (setting != null) {
          final match =
              setting.options
                  .where((o) => o.id.toLowerCase() == wantedEffort)
                  .firstOrNull ??
              setting.options
                  .where((o) => o.label.toLowerCase() == wantedEffort)
                  .firstOrNull;
          if (match != null &&
              (modelChanged || setting.selected?.id != match.id)) {
            setting.onSelected(match);
          }
        }
      }
    }
  }

  void _applyFixedLeader(OrchestratorMode mode) {
    if (mode.leader.strategy != OrchestratorLeaderStrategy.fixed) return;
    final targetAgent = canonicalOrchestratorAgentId(mode.leader.agentId);
    if (!kernelLocked && targetAgent.isNotEmpty) {
      final kernelMatch = kernels
          .where(
            (k) =>
                canonicalOrchestratorAgentId(k.id) == targetAgent ||
                k.id.toLowerCase() == mode.leader.agentId.toLowerCase(),
          )
          .firstOrNull;
      if (kernelMatch != null && kernelMatch.id != kernel.id) {
        setKernel(kernelMatch);
      }
    }
    selectCoordinatorModelAndEffort(
      modelId: mode.leader.model,
      effortId: mode.leader.effort,
    );
  }

  /// Records a human decision on [decisionId] and resumes waiting team members.
  Future<void> resolveOrchestratorDecision(
    String decisionId, {
    String? optionId,
    required String answer,
  }) async {
    await orchestrator.resolveDecision(
      decisionId,
      optionId: optionId,
      answer: answer,
    );
    unawaited(_persistOrchestratorSessionNow());
  }

  void _ensureAgentKernelMode() {
    if (_kernel case final SelectsMode kernel) {
      final agent = kernel.mode.options
          .where((option) => option.id == 'agent')
          .firstOrNull;
      if (agent != null && kernel.mode.selected != agent.id) {
        kernel.mode.select(agent.id);
      }
    }
  }

  void _syncOrchestratorBinding() {
    final currentId = sessionId;
    if (currentId == null || currentId.isEmpty) return;

    final runtime = _orchestrator;
    if (runtime != null && currentId != _boundOrchestratorSessionId) {
      _boundOrchestratorSessionId = currentId;
      runtime.bindSession(sessionId: currentId, cwd: kernelContext.cwd);
      if (runtime.hasPersistentState ||
          _orchestratorDirectMessages.isNotEmpty) {
        unawaited(_persistOrchestratorSessionNow());
      }
    }

    final shouldRestore =
        (kernelContext.resume != null ||
            _hasExplicitOrchestratorSessionStore) &&
        currentId != _restoredOrchestratorSessionId &&
        (runtime == null || !runtime.hasPersistentState);
    if (shouldRestore) {
      unawaited(_restoreOrchestratorSession(currentId));
    }
  }

  void _shiftOrchestratorAnchorsForPrependedHistory() {
    final prepended = _transcript.prepended;
    if (prepended <= _lastOrchestratorPrepended) return;
    final delta = prepended - _lastOrchestratorPrepended;
    _lastOrchestratorPrepended = prepended;
    if (_orchestratorEntryAnchors.isEmpty &&
        _orchestratorDirectMessages.isEmpty) {
      return;
    }
    _orchestratorEntryAnchors.updateAll((_, anchor) => anchor + delta);
    for (var i = 0; i < _orchestratorDirectMessages.length; i++) {
      final dm = _orchestratorDirectMessages[i];
      _orchestratorDirectMessages[i] = (
        timestamp: dm.timestamp,
        anchor: dm.anchor + delta,
        item: dm.item,
      );
    }
    _scheduleOrchestratorPersist();
  }

  void _orchestratorChanged() {
    if (_disposed) return;
    _captureOrchestratorAnchors();
    _projectedFeedCache = null;
    _cache.clear();
    if (!_orchestratorRestoring) {
      _scheduleOrchestratorPersist();
    }
    notifyListeners();
  }

  /// Locks each newly emitted orchestrator timeline entry to the exact
  /// [_transcript.length] (and stable preceding transcript item id) where it
  /// occurred so later conversation turns stay strictly below earlier
  /// orchestrator cards in natural chronological order.
  void _captureOrchestratorAnchors() {
    final runtime = _orchestrator;
    if (runtime == null) return;
    final currentLen = _transcript.length;
    final lastId = currentLen > 0 ? _transcript.idAt(currentLen - 1) : null;
    for (final entry in runtime.timeline) {
      if (!_orchestratorEntryAnchors.containsKey(entry.id)) {
        _orchestratorEntryAnchors[entry.id] = currentLen;
        if (lastId != null && lastId.isNotEmpty) {
          _orchestratorEntryAfterIds[entry.id] = lastId;
        }
      }
    }
  }

  /// Clamps restored integer anchors down to the current transcript length
  /// right before a brand-new user turn is sent, preventing stale oversized
  /// pre-restart indices from drifting below newly sent messages.
  void _clampOversizedOrchestratorAnchors() {
    final len = _transcript.length;
    var changed = false;
    _orchestratorEntryAnchors.updateAll((_, anchor) {
      if (anchor > len) {
        changed = true;
        return len;
      }
      return anchor;
    });
    for (var i = 0; i < _orchestratorDirectMessages.length; i++) {
      final dm = _orchestratorDirectMessages[i];
      if (dm.anchor > len) {
        changed = true;
        _orchestratorDirectMessages[i] = (
          timestamp: dm.timestamp,
          anchor: len,
          item: dm.item,
        );
      }
    }
    if (changed) {
      _projectedFeedCache = null;
      _cache.clear();
    }
  }

  String? get _orchestratorPersistenceKey {
    final live = sessionId;
    if (live != null && live.isNotEmpty) return live;
    final resumed = kernelContext.resume?.id;
    if (resumed != null && resumed.isNotEmpty) return resumed;
    return null;
  }

  void _scheduleOrchestratorPersist() {
    if (_disposed || _orchestratorRestoring) return;
    final key = _orchestratorPersistenceKey;
    if (key == null) return;
    final runtime = _orchestrator;
    if (runtime == null ||
        (!runtime.hasPersistentState && _orchestratorDirectMessages.isEmpty)) {
      return;
    }
    _orchestratorPersistTimer?.cancel();
    _orchestratorPersistTimer = Timer(
      const Duration(milliseconds: 120),
      () => unawaited(_persistOrchestratorSessionNow()),
    );
  }

  Future<void> _persistOrchestratorSessionNow() async {
    _orchestratorPersistTimer?.cancel();
    _orchestratorPersistTimer = null;
    if (_orchestratorRestoring) return;
    final key = _orchestratorPersistenceKey;
    final runtime = _orchestrator;
    if (key == null || runtime == null) return;
    if (!runtime.hasPersistentState && _orchestratorDirectMessages.isEmpty) {
      return;
    }
    _captureOrchestratorAnchors();
    final payload = <String, Object?>{
      'version': 1,
      'runtime': runtime.toSnapshotJson(),
      'entryAnchors': Map<String, int>.of(_orchestratorEntryAnchors),
      if (_orchestratorEntryAfterIds.isNotEmpty)
        'entryAfterIds': Map<String, String>.of(_orchestratorEntryAfterIds),
      if (_orchestratorDirectMessages.isNotEmpty)
        'directMessages': [
          for (final dm in _orchestratorDirectMessages)
            {
              'timestamp': dm.timestamp.toIso8601String(),
              'anchor': dm.anchor,
              'text': dm.item.text,
            },
        ],
    };
    await _orchestratorSessionStore.save(key, payload);
  }

  Future<void> _restoreOrchestratorSession(String targetSessionId) async {
    if (_disposed || _restoredOrchestratorSessionId == targetSessionId) return;
    _restoredOrchestratorSessionId = targetSessionId;
    final snapshot = await _orchestratorSessionStore.load(targetSessionId);
    if (_disposed || snapshot == null) return;
    if (_orchestrator != null && _orchestrator!.hasPersistentState) return;

    final rawRuntime = snapshot['runtime'];
    if (rawRuntime is! Map) return;

    _orchestratorRestoring = true;
    try {
      if (snapshot['entryAnchors'] is Map) {
        for (final MapEntry(:key, :value)
            in (snapshot['entryAnchors'] as Map).entries) {
          if (key is String && value is num) {
            _orchestratorEntryAnchors[key] = value.toInt();
          }
        }
      }
      if (snapshot['entryAfterIds'] is Map) {
        for (final MapEntry(:key, :value)
            in (snapshot['entryAfterIds'] as Map).entries) {
          if (key is String && value is String && value.isNotEmpty) {
            _orchestratorEntryAfterIds[key] = value;
          }
        }
      }
      if (snapshot['directMessages'] is List) {
        _orchestratorDirectMessages.clear();
        for (final raw in snapshot['directMessages'] as List) {
          if (raw is! Map) continue;
          final text = (raw['text'] as String?) ?? '';
          if (text.isEmpty) continue;
          final ts =
              DateTime.tryParse('${raw['timestamp'] ?? ''}') ?? DateTime.now();
          final anchor = (raw['anchor'] as num?)?.toInt() ?? 0;
          _orchestratorDirectMessages.add((
            timestamp: ts,
            anchor: anchor,
            item: UserMessageItem(text: text, sentAt: ts),
          ));
        }
      }
      final runtime = orchestrator;
      runtime.bindSession(sessionId: targetSessionId, cwd: kernelContext.cwd);
      _boundOrchestratorSessionId = targetSessionId;
      runtime.restoreSnapshotJson(rawRuntime);
    } finally {
      _orchestratorRestoring = false;
    }
    _projectedFeedCache = null;
    _cache.clear();
    if (!_disposed) notifyListeners();
  }

  void _orchestratorStoreChanged() {
    if (_disposed) return;
    final active = _orchestrator?.activeMode;
    if (active != null) {
      final latest = _orchestratorStore.byId(active.id);
      if (latest == null) {
        _orchestrator!.clearMode();
        return;
      }
      if (latest != active) {
        _orchestrator!.selectMode(latest);
        return;
      }
    }
    notifyListeners();
  }

  KernelChoice? get permissions => switch (_kernel) {
    final SelectsPermission kernel => _choice(kernel.permission),
    _ => null,
  };

  /// The settings that go with [model] (one of [models]' options), in
  /// the order they are picked in: only those with a choice to make.
  List<ModelSettingChoice> modelSettings(String model) => [
    for (final (kind, setting) in _modelSettings)
      if (setting.optionsFor(model) case final options when options.isNotEmpty)
        ModelSettingChoice(
          kind: kind,
          options: options,
          // Another model's own, not the one in use's.
          selected: options
              .where((o) => o.id == setting.selectedFor(model))
              .firstOrNull,
          toggle: setting.toggle,
          onSelected: (option) => setting.select(model, option.id),
        ),
  ];

  List<(KernelChoiceKind, ModelSetting)> get _modelSettings => [
    if (_kernel case final SelectsContextSize kernel)
      (KernelChoiceKind.context, kernel.contextSize),
    if (_kernel case final SelectsEffort kernel)
      (KernelChoiceKind.effort, kernel.effort),
    if (_kernel case final SelectsFast kernel)
      (KernelChoiceKind.fast, kernel.fast),
  ];

  /// The choice [kind] as it stands, e.g. for a new agent to start with.
  String? selected(KernelChoiceKind kind) => switch (kind) {
    KernelChoiceKind.model => models?.selected.id,
    KernelChoiceKind.mode => modes?.selected.id,
    KernelChoiceKind.permission => permissions?.selected.id,
    KernelChoiceKind.effort ||
    KernelChoiceKind.context ||
    KernelChoiceKind.fast =>
      _modelSettings
          .where((setting) => setting.$1 == kind)
          .firstOrNull
          ?.$2
          .selected,
  };

  KernelChoice? _choice(KernelChoiceSource source) {
    final options = source.options;
    if (options.isEmpty) return null;
    return _choiceFor(source, options, source.selected);
  }

  KernelChoice _choiceFor(
    KernelChoiceSource source,
    List<KernelOption> options,
    String? selectedId,
  ) => KernelChoice(
    options: options,
    selected: options.firstWhere(
      (option) => option.id == selectedId,
      orElse: () => options.first,
    ),
    onSelected: (option) => source.select(option.id),
  );

  List<KernelCommand> get commands => switch (_kernel) {
    final ProvidesCommands kernel => kernel.commands,
    _ => const [],
  };

  /// Files matching an `@` query; null when the kernel does not look.
  Future<List<FileSuggestion>> Function(String query)? get suggestFiles =>
      switch (_kernel) {
        final SuggestsFiles kernel => kernel.suggestFiles,
        _ => null,
      };

  ContextUsage? get context => switch (_kernel) {
    final ReportsContext kernel =>
      _transcript.usage ?? ContextUsage(window: kernel.contextWindow, used: 0),
    _ => null,
  };

  /// Cost and account limits; null when the kernel does not report them.
  UsageStats? get stats => switch (_kernel) {
    final ReportsUsage kernel =>
      _transcript.stats ??
          UsageStats(
            limits: kernel.accountLimits,
            account: kernel.usageAccount,
          ),
    _ => null,
  };

  /// Asks for the account's limits now (see [ReportsUsage.refreshUsage]);
  /// done once they came.
  Future<void> refreshUsage({bool force = false}) async {
    if (_kernel case final ReportsUsage kernel) {
      await kernel.refreshUsage(force: force);
    }
  }

  /// When the usage limit the agent stopped at resets (see
  /// [ReportsUsageLimit]); null with none hit, and while a turn runs.
  DateTime? get usageLimitResetsAt => switch (_kernel) {
    ReportsUsageLimit(:final usageLimitResetsAt) when !isStreaming =>
      usageLimitResetsAt,
    _ => null,
  };

  /// Whether the next message is held to the account's usage limit: not
  /// once on another provider's model.
  bool get usageLimitApplies => switch (_kernel) {
    ReportsUsageLimit(:final usageLimitApplies) => usageLimitApplies,
    _ => true,
  };

  /// Whether an agent on [model] can go on by itself once the usage limit
  /// it stopped at resets: on the account's own plan, or ChatGPT accounts,
  /// which say when.
  bool continuesAfterLimit(String model) => switch (_kernel) {
    final ReportsUsageLimit kernel => kernel.usageLimitAppliesTo(model),
    _ => false,
  };

  bool get acceptsImages => _kernel is AcceptsImages;

  /// What the agent suggests the user send next, at the end of its last
  /// turn (see [ReplySuggestions]): offered while it waits for them, if
  /// they have them on.
  List<String> get replySuggestions {
    if (isStreaming ||
        pendingInteraction != null ||
        !PromptSuggestions.current()) {
      return const [];
    }
    return _lastSuggestions;
  }

  /// The suggestions of the agent's last reply in the current turn: none
  /// once the user has written since. Falls back across earlier text items in
  /// the same turn if the agent appended a trailing note after writing them.
  List<String> get _lastSuggestions {
    for (var i = _transcript.length - 1; i >= 0; i--) {
      switch (_transcript.itemAt(i)) {
        case UserMessageItem():
          return const [];
        case final AssistantTextItem text:
          if (text.suggestions.isNotEmpty) return text.suggestions;
        default:
      }
    }
    return const [];
  }

  /// The kernel's MCP servers; null when it has none to manage, empty
  /// until first reported.
  List<McpServer>? get mcpServers => switch (_kernel) {
    final ManagesMcpServers kernel => kernel.mcpServers ?? const [],
    _ => null,
  };

  void refreshMcpServers() {
    if (_kernel case final ManagesMcpServers kernel) kernel.refreshMcpServers();
  }

  void setMcpServerEnabled(McpServer server, bool enabled) {
    if (_kernel case final ManagesMcpServers kernel) {
      kernel.setMcpServerEnabled(server.name, enabled);
    }
  }

  void reconnectMcpServer(McpServer server) {
    if (_kernel case final ManagesMcpServers kernel) {
      kernel.reconnectMcpServer(server.name);
    }
  }

  /// Starts signing in to [server]: the page to open for the user, if any.
  Future<Uri?> authenticateMcpServer(McpServer server) async =>
      switch (_kernel) {
        final ManagesMcpServers kernel => kernel.authenticateMcpServer(
          server.name,
        ),
        _ => null,
      };

  @override
  bool get canEditMessages => _kernel is RewindsConversation;

  /// Messages can be sent while the agent works.
  bool get canQueue => _kernel is QueuesMessages;

  bool get canRename => _kernel is RenamesSession;

  /// Whether the conversation can be copied into a new one (see [fork]).
  bool get canFork => switch (_kernel) {
    final ForksConversation kernel => kernel.canFork,
    _ => false,
  };

  /// Copies the conversation into a new session titled [title] (see
  /// [ForksConversation.fork]): all of it but a turn under way, or up to
  /// the user's message [before] (by its id) when given; null when it
  /// could not.
  Future<SessionRecord?> fork({required String title, String? before}) async {
    if (_kernel case final ForksConversation kernel when kernel.canFork) {
      before ??= switch (_transcript.activeTurn) {
        final turn? when _transcript.indexOf(turn) != null => turn,
        _ => null,
      };
      return kernel.fork(before: before, title: title);
    }
    return null;
  }

  /// Where a fork from the end of the turn item [index] ends (see [fork]):
  /// before the user's next message, by its id, or at the end (null) when
  /// none follows. Null where it cannot be forked there: one that cannot
  /// be forked at all, or a next message of an earlier history read whole,
  /// which has no id.
  ({String? before})? forkCutAfter(int index) {
    if (!canFork) return null;
    final transcriptIndex = _transcriptIndexAt(index);
    if (transcriptIndex == null) return null;
    for (var i = transcriptIndex + 1; i < _transcript.length; i++) {
      if (_transcript.itemAt(i) is! UserMessageItem) continue;
      return switch (_transcript.idAt(i)) {
        final id? => (before: id),
        null => null,
      };
    }
    return (before: null);
  }

  /// The id of the last item a fork made now would hold (see [fork]): all
  /// of it but a turn under way. Null with nothing before that, or where
  /// that item has no id of its own.
  String? get forkEndsAt {
    final at = switch (_transcript.activeTurn) {
      final turn? => _transcript.indexOf(turn) ?? _transcript.length,
      null => _transcript.length,
    };
    return at == 0 ? null : _transcript.idAt(at - 1);
  }

  /// The id of the item at [index], as its kernel gave it; null for one
  /// of an earlier history read whole (see [Transcript.history]).
  String? itemIdAt(int index) => switch (_transcriptIndexAt(index)) {
    final ti? => _transcript.idAt(ti),
    null => null,
  };

  // --- Projections ------------------------------------------------------------

  @override
  bool get isStreaming => _transcript.activeTurn != null;

  @override
  bool get isUnprompted => _transcript.activeTurnUnprompted;

  /// Whether the composer may send now.
  bool get canSend => !isStreaming || canQueue;

  InteractionRequest? get pendingInteraction => _transcript.pendingInteraction;

  /// The plan the agent last wrote this run, and the sequence it was
  /// reported at: higher each time it writes it again.
  ({String path, int seq})? get plan => _transcript.plan;

  /// The session's Antigravity native swarm snapshot, if any.
  SwarmSnapshot? get swarm => _swarmOverride ?? _transcript.swarm;

  /// Sequence when the swarm first appeared, for opening the Swarm panel once.
  int get swarmSeq => _swarmOverrideSeq ?? _transcript.swarmSeq;

  SwarmSnapshot? _swarmOverride;
  int? _swarmOverrideSeq;

  /// Sets a mock or synthetic swarm snapshot (for widget & screenshot tests).
  @visibleForTesting
  void setSwarmForTest(SwarmSnapshot? snapshot) {
    _swarmOverride = snapshot;
    _swarmOverrideSeq = snapshot == null ? null : (_swarmOverrideSeq ?? 0) + 1;
    notifyListeners();
  }

  /// The plan put to the user for them to start (see [startPlan]): the
  /// last round's, until a message is sent after it.
  PlanItem? get awaitingPlan {
    if (_kernel is! StartsPlans) return null;
    // Looked up once a change: asked on each, as the turn streams.
    final key = (_transcript, _transcript.version, _transcript.length);
    if (_awaitingPlan case (final at, final plan) when at == key) return plan;
    PlanItem? found;
    for (var i = _transcript.length - 1; i >= 0; i--) {
      final item = _transcript.itemAt(i);
      if (item is UserMessageItem) break;
      if (item is PlanItem) {
        if (item.status == PlanStatus.awaiting) found = item;
        break;
      }
    }
    _awaitingPlan = (key, found);
    return found;
  }

  ((Transcript, int, int), PlanItem?)? _awaitingPlan;

  /// Whether the plan awaiting can be started now: not while the turn
  /// that put it is still under way.
  bool get canStartPlan => awaitingPlan != null && !isStreaming;

  /// Starts the plan awaiting: out of planning, into building with the
  /// approvals and the model picked, [text] sent to say so.
  void startPlan(String text) {
    if (!canStartPlan) return;
    (_kernel as StartsPlans).startBuilding();
    send(ComposerMessage(text: text));
  }

  /// Sequence of the last turn to end, to tell whether it was seen.
  int get lastTurnEndSeq => _transcript.lastTurnEndSeq;

  /// What the agent said last, if it said anything after the last message
  /// sent (this run, or in the history read).
  String? get lastReply {
    for (var i = _transcript.length - 1; i >= 0; i--) {
      switch (_transcript.itemAt(i)) {
        case UserMessageItem():
          return null;
        case AssistantTextItem(:final text) when text.trim().isNotEmpty:
          return text;
        default:
      }
    }
    return null;
  }

  /// All the agent said in its last turn, its texts in order, as the next
  /// message answers it; null for nothing said since the last message sent.
  String? get lastTurnReply {
    final texts = <String>[];
    for (var i = _transcript.length - 1; i >= 0; i--) {
      final item = _transcript.itemAt(i);
      if (item is UserMessageItem) break;
      if (item is AssistantTextItem && item.text.trim().isNotEmpty) {
        texts.add(item.text.trim());
      }
    }
    return texts.isEmpty ? null : texts.reversed.join('\n\n');
  }

  /// Whether the last turn to end was stopped rather than done.
  bool get lastTurnInterrupted => _transcript.lastTurnInterrupted;

  /// Whether the last turn to end was one the agent took up on its own,
  /// e.g. about a background subagent's report.
  bool get lastTurnUnprompted => _transcript.lastTurnUnprompted;

  /// Whether a raw [_transcript] item is internal orchestrator plumbing
  /// already rendered as structured in-chat cards (hidden unless it failed).
  static bool _isHiddenOrchestratorPlumbing(ChatItem item) {
    if (item case UserMessageItem(:final fromSession)
        when fromSession == orchestratorInternalSessionTag) {
      return true;
    }
    if (item case ToolCallItem(:final tool, :final status)
        when tool != null &&
            (tool.startsWith('mcp__baocode__orchestrator_') ||
                tool.startsWith('orchestrator_')) &&
            status != ToolStatus.failed) {
      return true;
    }
    return false;
  }

  /// Unified chronological feed interleaving visible [_transcript] items with
  /// anchored orchestrator cards (design blueprint, split contract, peer
  /// dialogue, auto-heal, human decision, delivery) and pinning the live
  /// member activity stack at the bottom while active.
  ///
  /// Null when no orchestrator is active on this session (zero overhead fast
  /// path directly indexing [_transcript]).
  List<({ChatItem item, int? transcriptIndex})>? get _projectedFeed {
    final runtime = _orchestrator;
    if (runtime == null) return null;
    final hasAnyOrchestrator =
        runtime.isDesigning ||
        runtime.timeline.isNotEmpty ||
        runtime.members.isNotEmpty ||
        _orchestratorDirectMessages.isNotEmpty ||
        runtime.isActive;
    if (!hasAnyOrchestrator) return null;

    final cached = _projectedFeedCache;
    if (cached != null) return cached;

    _captureOrchestratorAnchors();

    final transcriptLen = _transcript.length;

    // Pre-index stable transcript item IDs and turn-start timestamps so every
    // orchestrator card stays in strict natural chronological order even after
    // session restarts, history reloads, or legacy oversized anchors.
    final idToIndex = <String, int>{};
    final turnBoundaries = <({int index, DateTime timestamp})>[];
    int? openTurnIndex;
    bool openTurnTimestamped = false;
    for (var i = 0; i < transcriptLen; i++) {
      final id = _transcript.idAt(i);
      if (id != null && id.isNotEmpty) idToIndex[id] = i;
      final item = _transcript.itemAt(i);
      if (item is UserMessageItem &&
          item.fromSession != orchestratorInternalSessionTag) {
        openTurnIndex = i;
        if (item.sentAt case final sentAt?) {
          turnBoundaries.add((index: i, timestamp: sentAt));
          openTurnTimestamped = true;
        } else {
          openTurnTimestamped = false;
        }
      } else if (openTurnIndex != null && !openTurnTimestamped) {
        final ts = switch (item) {
          AssistantTextItem(:final at) => at,
          TerminalItem(:final startedAt) => startedAt,
          ThinkingItem(:final startedAt) => startedAt,
          AgentItem(:final startedAt) => startedAt,
          _ => null,
        };
        if (ts != null) {
          turnBoundaries.add((index: openTurnIndex, timestamp: ts));
          openTurnTimestamped = true;
        }
      }
    }

    int resolveSlot({
      String? entryId,
      required DateTime timestamp,
      int? rawAnchor,
    }) {
      int slot;
      final afterId = entryId == null
          ? null
          : _orchestratorEntryAfterIds[entryId];
      if (afterId != null && idToIndex.containsKey(afterId)) {
        slot = idToIndex[afterId]! + 1;
      } else {
        slot = (rawAnchor ?? transcriptLen).clamp(0, transcriptLen);
      }
      // Natural chronological guard: never let an earlier orchestrator card
      // drift below a strictly later user turn.
      final cutoff = timestamp.add(const Duration(seconds: 2));
      for (final turn in turnBoundaries) {
        if (turn.timestamp.isAfter(cutoff)) {
          if (slot > turn.index) slot = turn.index;
          break;
        }
      }
      return slot.clamp(0, transcriptLen);
    }

    final anchored =
        <int, List<({DateTime timestamp, int order, ChatItem item})>>{};
    var order = 0;

    void addAt(int slot, DateTime timestamp, ChatItem item) {
      (anchored[slot] ??= []).add((
        timestamp: timestamp,
        order: order++,
        item: item,
      ));
    }

    // Render all high-signal chronological orchestrator stream events
    // (contracts, peer dialogue, objective human interventions, auto-heal,
    // decisions, delivery). Design-studio items stay strictly isolated inside
    // the Design Studio overlay and never pollute the business chat stream.
    for (final entry in runtime.timeline) {
      if (entry is OrchestratorBlueprintItem ||
          entry is OrchestratorDesignUserItem ||
          entry is OrchestratorDesignGreetingItem) {
        continue;
      }
      final slot = resolveSlot(
        entryId: entry.id,
        timestamp: entry.timestamp,
        rawAnchor: _orchestratorEntryAnchors[entry.id],
      );
      addAt(slot, entry.timestamp, OrchestratorTimelineChatItem(entry));
    }
    for (final direct in _orchestratorDirectMessages) {
      final slot = resolveSlot(
        timestamp: direct.timestamp,
        rawAnchor: direct.anchor,
      );
      addAt(slot, direct.timestamp, direct.item);
    }

    final result = <({ChatItem item, int? transcriptIndex})>[];

    void emitSlot(int slot) {
      final bucket = anchored[slot];
      if (bucket == null || bucket.isEmpty) return;
      bucket.sort((a, b) {
        final cmp = a.timestamp.compareTo(b.timestamp);
        return cmp != 0 ? cmp : a.order.compareTo(b.order);
      });
      for (final entry in bucket) {
        result.add((item: entry.item, transcriptIndex: null));
      }
    }

    for (var i = 0; i < transcriptLen; i++) {
      emitSlot(i);
      final raw = _transcript.itemAt(i);
      if (!_isHiddenOrchestratorPlumbing(raw)) {
        result.add((item: raw, transcriptIndex: i));
      }
    }
    emitSlot(transcriptLen);

    // Scheme B: coalesce runs of 2+ consecutive peer messages into one
    // collapsible "团队通信 N 条" row while preserving single isolated posts
    // directly as one-line plain-text steps.
    final coalesced = <({ChatItem item, int? transcriptIndex})>[];
    for (var i = 0; i < result.length;) {
      if (result[i].item case OrchestratorTimelineChatItem(
        entry: final OrchestratorPeerMessageItem first,
      )) {
        final posts = <OrchestratorBoardPost>[first.post];
        var j = i + 1;
        while (j < result.length) {
          if (result[j].item case OrchestratorTimelineChatItem(
            entry: final OrchestratorPeerMessageItem next,
          )) {
            posts.add(next.post);
            j++;
          } else {
            break;
          }
        }
        if (posts.length >= 2) {
          coalesced.add((
            item: OrchestratorPeerMessageGroupChatItem(
              List.unmodifiable(posts),
            ),
            transcriptIndex: null,
          ));
        } else {
          coalesced.add(result[i]);
        }
        i = j;
      } else {
        coalesced.add(result[i]);
        i++;
      }
    }

    return _projectedFeedCache = List.unmodifiable(coalesced);
  }

  List<({ChatItem item, int? transcriptIndex})>? _projectedFeedCache;

  int? _transcriptIndexAt(int feedIndex) {
    if (feedIndex < 0) return null;
    final projected = _projectedFeed;
    if (projected == null) {
      return feedIndex < _transcript.length ? feedIndex : null;
    }
    return feedIndex < projected.length
        ? projected[feedIndex].transcriptIndex
        : null;
  }

  /// The history, projected orchestrator items (if any), and a status row at
  /// the end while a turn runs: the agent is live. Hidden (but there, to come
  /// and go smoothly) where something else says so, or it would only flash.
  @override
  int get itemCount {
    final projected = _projectedFeed;
    final base = projected?.length ?? _transcript.length;
    return base + (isStreaming ? 1 : 0);
  }

  @override
  ChatItem itemAt(int index) {
    final projected = _projectedFeed;
    if (projected != null) {
      if (index < projected.length) return projected[index].item;
    } else if (index < _transcript.length) {
      return _transcript.itemAt(index);
    }
    // Waiting on its model unless its kernel says otherwise.
    final output = _transcript.output;
    return switch (_transcript.activity?.kind) {
      KernelActivityKind.compacting => LiveStatusItem(
        'Compacting conversation',
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
      ),
      KernelActivityKind.retrying => LiveStatusItem(
        'Retrying request',
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
      ),
      KernelActivityKind.runningTool => LiveStatusItem(
        'Running tool',
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
      ),
      KernelActivityKind.waitingSubagent => LiveStatusItem(
        'Waiting for subagent',
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
      ),
      KernelActivityKind.stalled => LiveStatusItem(
        'Waiting for response (no progress)',
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
      ),
      _ => LiveStatusItem(
        'Planning next move',
        whimsical: true,
        visible: _statusVisible,
        output: output,
        startedAt: _transcript.turnStartedAt,
        cue: MusingCue.after(_last),
      ),
    };
  }

  /// Not while the agent waits on the user; nor after a thought under way,
  /// which says so itself; nor after its text, unless all has been quiet
  /// for [quietAfterText]. Always shown while retrying or stalled so a silent
  /// hang behind a streaming block never stays invisible.
  bool get _statusVisible {
    if (pendingInteraction != null) return false;
    final kind = _transcript.activity?.kind;
    if (kind == KernelActivityKind.stalled ||
        kind == KernelActivityKind.retrying) {
      return true;
    }
    return switch (_last) {
      ThinkingItem() => !_transcript.isStreamingAt(_transcript.length - 1),
      AssistantTextItem() => _quiet,
      _ => true,
    };
  }

  /// Tasks running beside the conversation, gone once they end (their
  /// outcome stays on their step); null when the kernel runs none.
  List<KernelTask>? get tasks {
    if (_kernel is! RunsBackgroundTasks) return null;
    return _cached(
      #tasks,
      () => [
        for (final task in _transcript.tasks)
          if (task.background && task.status == CommandStatus.running) task,
      ],
    );
  }

  /// Background commands, including completed ones for their output tabs
  /// (until cleared, [clearTasks]).
  List<KernelTask> get terminalTasks => _cached(
    #terminalTasks,
    () => [
      for (final task in _transcript.tasks)
        if (task.background &&
            task.kind == KernelTaskKind.command &&
            !_clearedTasks.contains(task.id))
          task,
    ],
  );

  /// The background commands ended and cleared from [terminalTasks], by id.
  final Set<String> _clearedTasks = {};

  void stopTask(KernelTask task) {
    if (!canStopTask(task)) return;
    if (_kernel case final RunsBackgroundTasks kernel) kernel.stopTask(task.id);
  }

  /// Whether stopping the running turn also stops running background tasks.
  bool get stopEndsBackgroundTasks => switch (_kernel) {
    final RunsBackgroundTasks kernel => kernel.interruptStopsBackgroundTasks,
    _ => false,
  };

  /// Takes [tasks] that have ended (done, failed, stopped) off
  /// [terminalTasks]: those running stay.
  void clearTasks(Iterable<KernelTask> tasks) {
    var cleared = false;
    for (final task in tasks) {
      if (task.status == CommandStatus.running) continue;
      cleared |= _clearedTasks.add(task.id);
    }
    if (!cleared) return;
    _cache.remove(#terminalTasks);
    notifyListeners();
  }

  /// Moves what the item at [index] runs (a command, a subagent) to the
  /// background, so the turn goes on; null unless the kernel reports it
  /// running in the foreground.
  @override
  VoidCallback? moveToBackgroundAt(int index) =>
      switch (_transcriptIndexAt(index)) {
        final ti? => moveToBackgroundOf(_transcript.idAt(ti)),
        null => null,
      };

  /// As [moveToBackgroundAt], for what the tool call [id] runs, wherever it
  /// shows (e.g. in a subagent).
  VoidCallback? moveToBackgroundOf(String? id) {
    if ((_kernel, _runningTask(id)) case (
      final RunsBackgroundTasks kernel,
      KernelTask(background: false),
    )) {
      return () => kernel.moveToBackground(id!);
    }
    return null;
  }

  /// The subagent [task] runs, wherever it shows: in the conversation
  /// itself or in another subagent's (one a subagent started). With the ids
  /// of those leading to it, outermost first and its own last: the path a
  /// [SubagentFeed] takes.
  ///
  /// Found by the tool call that started it; where the kernel did not say
  /// which, by its description, among those still running.
  ({AgentItem agent, List<String> path})? agentOf(KernelTask task) {
    final id = task.toolUseId;
    bool matches(AgentItem agent) => id != null
        ? agent.id == id
        : agent.status == CommandStatus.running &&
              agent.description == task.description;
    ({AgentItem agent, List<String> path})? within(
      AgentItem agent,
      List<String> path,
    ) {
      final own = agent.id;
      if (own == null) return null;
      final here = [...path, own];
      if (matches(agent)) return (agent: agent, path: here);
      for (final child in agent.children.reversed) {
        if (child is AgentItem) {
          if (within(child, here) case final found?) return found;
        }
      }
      return null;
    }

    if (id == null && task.kind != KernelTaskKind.agent) return null;
    for (var index = _transcript.length - 1; index >= 0; index--) {
      if (_transcript.itemAt(index) case final AgentItem agent) {
        if (within(agent, const []) case final found?) return found;
      }
    }
    return null;
  }

  /// The command the tool call [id] ran, in the conversation itself: what a
  /// background command's task does.
  String? commandOf(String? id) {
    final index = id == null ? null : _transcript.indexOf(id);
    if (index == null) return null;
    return switch (_transcript.itemAt(index)) {
      TerminalItem(:final command) when command.isNotEmpty => command,
      _ => null,
    };
  }

  /// Stops the subagent at [index]; null unless it runs as a task.
  @override
  VoidCallback? stopAt(int index) => switch (_transcriptIndexAt(index)) {
    final ti? => stopOf(_transcript.idAt(ti)),
    null => null,
  };

  /// Stops what the tool call [id] runs, e.g. a subagent; null unless it
  /// runs as a task the kernel can stop.
  VoidCallback? stopOf(String? id) => switch (_runningTask(id)) {
    final task? when _kernel is RunsBackgroundTasks && canStopTask(task) =>
      () => stopTask(task),
    _ => null,
  };

  /// Whether [task] can be stopped directly by the user from the UI.
  bool canStopTask(KernelTask task) => task.stoppable;

  KernelTask? _runningTask(String? toolUseId) => toolUseId == null
      ? null
      : _transcript.tasks
            .where(
              (task) =>
                  task.toolUseId == toolUseId &&
                  task.status == CommandStatus.running,
            )
            .firstOrNull;

  /// The goal the agent works toward (`/goal`), if any: just met, it is
  /// still here, met, until [dismissGoal].
  KernelGoal? get goal => switch (_transcript.goal) {
    final goal? when !identical(goal, _dismissedGoal) => goal,
    _ => null,
  };
  KernelGoal? _dismissedGoal;

  /// Hides the [goal] there is; a new one shows again.
  void dismissGoal() {
    if (goal == null) return;
    _dismissedGoal = _transcript.goal;
    notifyListeners();
  }

  /// Sets [condition] as the goal, in place of any there is, and sets the
  /// agent to work toward it. At once: Claude Code takes up `/goal` only
  /// between turns.
  void setGoal(String condition) =>
      send(ComposerMessage(text: '/goal ${condition.trim()}'), now: true);

  /// Clears the goal there is, at once.
  void clearGoal() =>
      send(const ComposerMessage(text: '/goal clear'), now: true);

  /// The project's directory, which [fileChanges]' paths are in (on its
  /// host, for a remote one).
  String? get root =>
      _activeReview?.root ??
      switch (kernelContext.cwd) {
        final cwd? => RemoteLocation.pathOf(cwd),
        null => null,
      };

  /// Files changed and neither kept nor undone, one entry per file, with
  /// absolute paths where the project is known: as the review of the
  /// project has them, else as the kernel reported them.
  List<FileChange> get fileChanges {
    if (_activeReview case final review?) return review.changes;
    return _cached(#fileChanges, () {
      final byPath = <String, FileChange>{};
      for (final (seq: _, :change, turnId: _) in _pendingEdits) {
        final path = _absolute(change.path);
        final before = byPath[path];
        byPath[path] = FileChange(
          path: path,
          added: (before?.added ?? 0) + change.added,
          removed: (before?.removed ?? 0) + change.removed,
        );
      }
      return byPath.values.toList();
    });
  }

  /// The files changed and neither kept nor undone, each with the turn
  /// that changed it (its id) and what that turn was asked, in the order
  /// they were changed: what the IDE's changelists of turns are made of.
  List<({String turn, String request, String path})> get turnEdits =>
      _cached(#turnEdits, () {
        return [
          for (final (seq: _, :change, :turnId) in _pendingEdits)
            if (turnId != null)
              (
                turn: turnId,
                request: _transcript.turnMessage(turnId)?.text ?? '',
                path: _absolute(change.path),
              ),
        ];
      });

  /// The files the agent read or changed (or was given: a picture a tool
  /// returned, saved), absolute: what its text may link to outside the
  /// project, and where a file it names by a path gone wrong (relative to
  /// some other folder) may be.
  ///
  /// The same list while they stay the same, as the reply streams: what
  /// looks a path up in it indexes each list once (FileOpenScope).
  List<String> get filesSeen => _cached(#filesSeen, () {
    final files = {
      for (var i = 0; i < _transcript.length; i++)
        if (_transcript.itemAt(i) case ToolCallItem(
          :final path,
          :final imageFiles,
        )) ...[
          if (path != null && path.isNotEmpty) _absolute(path),
          // The pictures the CLI saved for it: the agent may link them.
          for (final file in imageFiles) _absolute(file),
        ],
      for (final edit in _transcript.edits) _absolute(edit.change.path),
    }.toList();
    if (listEquals(files, _filesSeen)) return _filesSeen;
    return _filesSeen = files;
  });
  List<String> _filesSeen = const [];

  /// [path] absolute, on the project's host (a remote project's paths are
  /// its host's).
  /// How the project's paths are spelled: its host's way (POSIX) for a
  /// remote one, this machine's otherwise.
  p.Context get paths => switch (kernelContext.cwd) {
    final cwd? => RemoteLocation.pathsOf(cwd),
    null => p.context,
  };

  String _absolute(String path) {
    final cwd = kernelContext.cwd;
    if (cwd == null) return path;
    final paths = RemoteLocation.pathsOf(cwd);
    path = nativePath(path, paths);
    return paths.normalize(
      paths.isAbsolute(path)
          ? path
          : paths.join(RemoteLocation.pathOf(cwd), path),
    );
  }

  Iterable<({int seq, FileChange change, String? turnId})> get _pendingEdits {
    final settled = math.max(_keptSeq, _transcript.revertedSeq);
    return _transcript.edits.where(
      (edit) =>
          edit.seq > settled &&
          edit.seq > (_keptPaths[_absolute(edit.change.path)] ?? -1),
    );
  }

  void _autoKeepChanged() {
    if (_disposed || !AutoKeepChangesSetting.current()) return;
    keepAllChanges();
  }

  void keepAllChanges() {
    _keptSeq = _transcript.lastSeq;
    _keptPaths.clear();
    if (_activeReview case final review?) unawaited(review.keepAll());
    _cache.clear();
    notifyListeners();
  }

  /// Keeps all current changes and enables [AutoKeepChangesSetting] so future
  /// edits are accepted automatically without holding them for review.
  void keepAllChangesPermanently() {
    keepAllChanges();
    AutoKeepChangesSetting.write?.call(true);
  }

  /// Keeps the changes to [changes]' files: they are no longer listed.
  void keepChanges(List<FileChange> changes) {
    if (_activeReview case final review?) {
      unawaited(review.keep([for (final change in changes) change.path]));
      return;
    }
    for (final change in changes) {
      _keptPaths[change.path] = _transcript.lastSeq;
    }
    _cache.clear();
    notifyListeners();
  }

  /// Puts the pending changes back; null when there is no way to.
  VoidCallback? get undoAllChanges {
    if (_activeReview case final review?) {
      if (!review.changes.any((change) => change.tracked)) return null;
      return () => unawaited(review.undoAll());
    }
    if ((_kernel, _pendingEdits.firstOrNull?.turnId) case (
      final RevertsChanges kernel,
      final since?,
    )) {
      return () => kernel.revertChanges(sinceTurn: since);
    }
    return null;
  }

  /// Puts [changes]' files back; null when files cannot be undone one by
  /// one (no review of the project).
  ValueChanged<List<FileChange>>? get undoChanges => switch (_activeReview) {
    final review? => (changes) => unawaited(
      review.undo([for (final change in changes) change.path]),
    ),
    null => null,
  };

  /// Reads the text of [change]'s file before the agent changed it, for a
  /// diff; null when it is not known.
  Future<String> Function()? originalOf(FileChange change) =>
      _activeReview?.original(change.path);

  /// The review of the agent's changes while it holds (the editor keeps
  /// and undoes them part by part with it); null without one.
  ChangeReview? get changeReview => _activeReview;

  final Map<Symbol, Object> _cache = {};
  int _cacheVersion = -1;

  /// The number of the last image in the conversation (0 before any): a
  /// new one is numbered on from it, as Claude Code numbers what is pasted.
  /// Counts what its messages say (`[Image #3]`) too, as Claude Code does.
  int get lastImageNumber => _cached(#lastImageNumber, () {
    var last = 0;
    for (var i = 0; i < _transcript.length; i++) {
      if (_transcript.itemAt(i) case UserMessageItem(
        :final text,
        :final images,
      )) {
        for (final image in images) {
          last = math.max(last, image.number ?? 0);
        }
        for (final match in imageReferencePattern.allMatches(text)) {
          last = math.max(last, int.parse(match[1]!));
        }
      }
    }
    return last;
  });

  T _cached<T extends Object>(Symbol key, T Function() compute) {
    if (_cacheVersion != _transcript.version) {
      _cache.clear();
      _cacheVersion = _transcript.version;
    }
    return _cache.putIfAbsent(key, compute) as T;
  }

  // --- Commands ---------------------------------------------------------------

  /// The file the agent was last told is open, once told (see
  /// [_editorNotes]).
  OpenEditor? _toldEditor;
  bool _toldOfEditor = false;

  /// Where the user was last said to write from, once said (see
  /// [_placeNotes]).
  UserPlace? _toldPlace;

  /// What the agent is told of where the user writes [from]: on the phone
  /// still, a word ([UserPlace.stillOnPhone]); at the computer still,
  /// nothing, nor of the computer before any other (as its system prompt
  /// has it); nothing for a message the app sent.
  List<String> _placeNotes(UserPlace? from) {
    if (from == UserPlace.phone && _toldPlace == UserPlace.phone) {
      return const [UserPlace.stillOnPhone];
    }
    if (from == null || from == _toldPlace) return const [];
    final before = _toldPlace;
    _toldPlace = from;
    if (before == null && from == UserPlace.computer) return const [];
    return [from.note];
  }

  /// Whether the agent was last told to suggest replies, once told this
  /// run (see [_suggestionNotes]).
  bool? _toldToSuggest;

  /// What the agent is told of suggesting what the user sends next, as
  /// they have it on or off ([ReplySuggestions.notes]): with what the user
  /// writes, not what the app or another agent sends.
  List<String> _suggestionNotes() {
    final wanted = PromptSuggestions.current();
    final notes = ReplySuggestions.notes(
      wanted: wanted,
      told: _toldToSuggest,
      suggested: _toldToSuggest == null && _lastSuggestions.isNotEmpty,
    );
    if (notes.isNotEmpty) _toldToSuggest = wanted;
    return notes;
  }

  /// What the agent is told of [editor], the file open beside the chat now:
  /// nothing where it was told so already, nor of no file before any.
  List<String> _editorNotes(OpenEditor? editor) {
    if (_toldOfEditor ? editor == _toldEditor : editor == null) {
      return const [];
    }
    _toldOfEditor = true;
    _toldEditor = editor;
    return [editor?.note ?? OpenEditor.closedNote];
  }

  /// Sends [message]; [now], taken up at once, the turn running stopped
  /// for it (rather than queued behind it). With a plan awaiting (see
  /// [awaitingPlan]), it says what should change in it.
  ///
  /// [editor] gives the file open in the editor beside the chat, where
  /// there is one; the agent is told of it as it changes. [from], where
  /// the user wrote it (null for what the app sends): the agent is told as
  /// that changes ([UserPlace]). [notes] go to the agent with it, not
  /// shown (each a `<system-reminder>`).
  String? send(
    ComposerMessage message, {
    bool now = false,
    OpenEditor? Function()? editor,
    UserPlace? from,
    List<String> notes = const [],
  }) {
    if (message.isEmpty) return null;
    final trimmed = message.text.trim();
    if (isDesigningOrchestrator && !trimmed.startsWith('/')) {
      return sendOrchestratorDesignMessage(
        message,
        now: now,
        editor: editor,
        from: from,
      );
    }
    if (isOrchestratorSwarmActive && !trimmed.startsWith('/')) {
      final mention = _orchestrator!.parseUserMention(trimmed);
      if (mention != null && mention.target != '指挥官') {
        unawaited(sendDirectToOrchestratorMember(mention.target, mention.body));
        return newTurnId();
      }
    }
    if (!canSend) return null;
    if (_orchestrator != null) {
      _clampOversizedOrchestratorAnchors();
    }
    if (activeOrchestratorMode != null &&
        !isDesigningOrchestrator &&
        !trimmed.startsWith('/')) {
      _orchestrator!.beginCoordinatorTurn(prompt: trimmed);
    }
    final orchestratorNote =
        _orchestrator?.activeModeSystemNote() ?? _orchestrator?.takeExitNote();
    return _sendToKernel(
      message,
      now: now,
      editor: editor,
      from: from,
      notes: notes,
      trailingNotes: [?orchestratorNote],
    );
  }

  String? _sendToKernel(
    ComposerMessage message, {
    bool now = false,
    OpenEditor? Function()? editor,
    UserPlace? from,
    List<String> notes = const [],
    List<String> trailingNotes = const [],
  }) {
    int? targetIndex;
    final isAgentMessage = message.text.trimLeft().startsWith('<agent-message');
    if (!isAgentMessage && _editBeforeIds != null) {
      final before = _editBeforeIds!;
      _editBeforeIds = null;
      if (!now) {
        final current = _transcript.queued;
        for (final afterId in before) {
          final at = current.indexWhere((item) => item.$1 == afterId);
          if (at >= 0) {
            targetIndex = at;
            break;
          }
        }
      }
    }
    final turn = KernelTurn(
      id: newTurnId(),
      // Pastes too long to send, kept in files the agent reads; a remote
      // project's agent cannot, and is sent them.
      text: switch (kernelContext.cwd) {
        final cwd? when RemoteLocation.isRemote(cwd) => message.text.trim(),
        _ => PasteStore.offload(message.text.trim()),
      },
      mentions: message.mentions,
      images: acceptsImages ? message.images : const [],
      now: now,
      notes: [
        ...notes,
        ?_imageFilesNote(message.images),
        ..._placeNotes(from),
        if (editor != null) ..._editorNotes(editor()),
        if (from != null) ..._suggestionNotes(),
        ...trailingNotes,
      ],
    );
    _kernel.send(turn);
    if (targetIndex != null) {
      if (_kernel case final QueuesMessages kernel) {
        kernel.moveQueued(turn.id, targetIndex);
      }
    }
    return turn.id;
  }

  /// Where the agent finds [images] as files: they reach it as pictures
  /// alone, and a tool that wants a file (an upload, an attachment) had it
  /// look for one on the disk (#1129). None for a remote project's, which
  /// cannot read this machine's files.
  String? _imageFilesNote(List<ImageAttachment> images) {
    if (images.isEmpty || RemoteLocation.isRemote(kernelContext.cwd ?? '')) {
      return null;
    }
    final lines = [
      for (final (i, image) in images.indexed)
        if (PasteStore.saveImage(image.bytes, image.mediaType) case final path?)
          '${switch (image.number) {
            final number? => imageReference(number),
            null => 'Image ${i + 1}',
          }}: $path',
    ];
    if (lines.isEmpty) return null;
    return '<system-reminder>The images attached to this message are also '
        'saved as files, for when a file is needed rather than what you see '
        '(to upload or attach it, say):\n${lines.join('\n')}\n'
        '</system-reminder>';
  }

  static final _random = math.Random.secure();

  /// A random UUID (v4): kernels may use it as the message's id.
  static String newTurnId() {
    String hex(int length) =>
        [for (var i = 0; i < length; i++) _random.nextInt(16).toRadixString(16)]
            .join();
    final variant = (8 + _random.nextInt(4)).toRadixString(16);
    return '${hex(8)}-${hex(4)}-4${hex(3)}-$variant${hex(3)}-${hex(12)}';
  }

  /// The messages sent while the agent works, waiting their turn, with
  /// their ids: the next first. Not in the conversation until taken up.
  List<(String, UserMessageItem)> get queued => _transcript.queued;

  /// Takes back the queued message [id]; returns whether it was cancelled
  /// before starting.
  Future<bool> cancelQueued(String id) async {
    if (_kernel case final QueuesMessages kernel) {
      return kernel.cancelQueued(id);
    }
    return false;
  }

  /// Queued ids that followed a message taken back via [editQueued]: resending
  /// from the composer places the edited message ahead of the first of these
  /// still waiting in the queue instead of appending it to the end.
  List<String>? _editBeforeIds;

  void _draftChanged() {
    if (_editBeforeIds == null) return;
    if (draft.pendingMessage == null &&
        (draft.content?.trim().isEmpty ?? true) &&
        draft.images.isEmpty) {
      _editBeforeIds = null;
    }
  }

  /// Takes back the queued message [id] to be edited: into the composer's
  /// [draft], once taken back (not if it started meanwhile). Remembers its
  /// slot in the queue so resending restores its original order.
  Future<void> editQueued(String id) async {
    final queued = _transcript.queued;
    final index = queued.indexWhere((item) => item.$1 == id);
    if (index < 0) return;
    final message = queued[index].$2;
    final afterIds = [
      for (var i = index + 1; i < queued.length; i++) queued[i].$1,
    ];
    if (_kernel case final QueuesMessages kernel
        when await kernel.cancelQueued(id) && !_disposed) {
      _editBeforeIds = afterIds;
      draft.restore(message.text, message.images);
    }
  }

  /// Takes up the queued message [id] now: the turn running stops for it.
  void sendQueuedNow(String id) {
    if (_kernel case final QueuesMessages kernel) kernel.sendQueuedNow(id);
  }

  /// Puts the queued message [id] at [index] among those queued: the next
  /// first.
  void moveQueued(String id, int index) {
    if (_kernel case final QueuesMessages kernel) kernel.moveQueued(id, index);
  }

  /// Resends the user message at [index] as [message]: everything after it
  /// is discarded and the turn runs again from there. With [revertFiles],
  /// what those turns did to the files is undone first (see
  /// [ChangeReview.rewind]); else it is left, as the user's.
  @override
  void editMessage(
    int index,
    ComposerMessage message, {
    UserPlace? from,
    bool revertFiles = false,
  }) {
    final ti = _transcriptIndexAt(index);
    if (_kernel case final RewindsConversation kernel
        when ti != null &&
            !message.isEmpty &&
            _transcript.itemAt(ti) is UserMessageItem) {
      stop();
      var turns = 0;
      String? lastSeen;
      for (var i = ti; i < _transcript.length; i++) {
        if (_transcript.itemAt(i) case UserMessageItem(:final queued)) {
          turns++;
          if (!queued) lastSeen = _transcript.idAt(i) ?? lastSeen;
        }
      }
      final dropped = _turnsFrom(ti);
      // Sent once the agent has gone back: turned down, it would follow
      // all of the conversation.
      unawaited(
        kernel
            .rewind(
              itemId: _transcript.idAt(ti) ?? '$ti',
              index: ti,
              turns: turns,
              lastSeen: lastSeen,
            )
            .then((rewound) async {
              if (!rewound || _disposed) return;
              if (_activeReview case final review?) {
                if (revertFiles) {
                  // What a turn stopped just now may still be writing.
                  await review.look();
                  await review.rewind(dropped);
                } else {
                  await review.forgetTurns(dropped);
                }
              }
              if (!_disposed) send(message, from: from);
            }),
      );
    }
  }

  /// The user messages from [index] on (by their ids): the turns they
  /// began.
  Set<String> _turnsFrom(int index) => {
    for (var i = index; i < _transcript.length; i++)
      if (_transcript.itemAt(i) is UserMessageItem) ?_transcript.idAt(i),
  };

  /// What sending the message at [index] again could put back of the
  /// files the turns from it on changed: empty when nothing.
  Future<List<RewindFile>> rewindPlanAt(int index) async {
    final review = _activeReview;
    final ti = _transcriptIndexAt(index);
    if (review == null ||
        _kernel is! RewindsConversation ||
        ti == null ||
        _transcript.itemAt(ti) is! UserMessageItem) {
      return const [];
    }
    final turns = _turnsFrom(ti);
    if (!review.changedIn(turns)) return const [];
    return review.planRewind(turns);
  }

  /// The user message whose turn the agent's edits are of now: the last
  /// taken up (one the agent takes up on its own goes with it).
  String? get _editTurn {
    for (var i = _transcript.length - 1; i >= 0; i--) {
      if (_transcript.itemAt(i) case UserMessageItem(queued: false)) {
        return _transcript.idAt(i);
      }
    }
    return null;
  }

  void stop() {
    _kernel.cancel();
    _orchestrator?.stopAllMembers();
  }

  void answer(InteractionAnswer answer) {
    if (pendingInteraction case final request?) {
      _kernel.answer(request.id, answer);
    }
  }

  void rename(String title) {
    if (_kernel case final RenamesSession kernel) kernel.rename(title);
  }

  ({String title, bool automatic})? _renamed;

  /// The name it was last given in the agent itself (Claude Code's
  /// `/rename`, or a backend's automatic title), once: null after.
  ({String title, bool automatic})? takeRenamed() {
    final renamed = _renamed;
    _renamed = null;
    return renamed;
  }

  /// The conversation is deleted: what its review kept goes too.
  void discardChanges() => unawaited(_review?.discard());

  bool _disposed = false;

  /// Whether [dispose] has been called on this session.
  bool get isDisposed => _disposed;

  @override
  void dispose() {
    unawaited(_persistOrchestratorSessionNow());
    _orchestratorPersistTimer?.cancel();
    _disposed = true;
    _disposeOrchestratorDesignSession();
    draft.removeListener(_draftChanged);
    AutoKeepChangesSetting.changes?.removeListener(_autoKeepChanged);
    _orchestratorStore.removeListener(_orchestratorStoreChanged);
    final runtime = _orchestrator;
    if (runtime != null) {
      runtime.removeListener(_orchestratorChanged);
      if (_ownsOrchestrator) runtime.dispose();
    }
    _quietTimer?.cancel();
    _review
      ?..removeListener(_reviewChanged)
      ..dispose();
    unawaited(_subscription?.cancel());
    _kernel.dispose();
    super.dispose();
  }
}

/// What [session]'s agent tells of its edits as it makes them, for the
/// review of its changes (opened for them, where it was not yet).
class _ReviewWatch implements EditWatch {
  _ReviewWatch(this.session);

  final ChatSession session;

  Future<ChangeReview?> _review() async {
    final review = await session._startReview();
    review?.session = session.sessionId;
    return review;
  }

  @override
  Future<void> beforeEdit(String path) async {
    final turn = session._editTurn;
    return (await _review())?.before(path, turn: turn);
  }

  @override
  Future<void> afterEdit(String path) async {
    final turn = session._editTurn;
    return (await _review())?.after(path, turn: turn);
  }
}
