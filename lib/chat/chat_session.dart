import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../kernel/agent_kernel.dart';
import '../kernel/kernel_event.dart';
import '../kernel/kernel_registry.dart';
import '../kernel/kernel_types.dart';
import '../kernel/plugins/plugin_model_ref.dart';
import '../kernel/prompt_suggestions.dart';
import '../kernel/transcript.dart';
import '../models/model_provider.dart' show parseModelRef;
import '../orchestrator/orchestrator_runtime.dart';
import '../platform/native_path.dart';
import '../remote/remote_location.dart';
import '../scheduler/builtin_scheduler.dart';
import '../scheduler/schedule_reminder.dart';
import '../swarm/swarm_model.dart';
import 'auto_keep_changes_setting.dart';
import 'chat_feed.dart';
import 'chat_message_marks.dart';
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
    OrchestratorHostDelegate? orchestratorHost,
    OrchestratorRuntime? orchestratorRuntime,
    OrchestratorBoardStore? orchestratorBoardStore,
  }) : kernels = kernels ?? KernelRegistry.all,
       _openReview = openReview ?? (reviewSupported ? ChangeReview.open : null),
       _customBoardStore = orchestratorBoardStore,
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
    if (_orchestrator case final runtime?) {
      _lastOrchestratorStructureRevision = runtime.structureRevision;
      runtime.addListener(_orchestratorChanged);
    }
    final initialModeSetting = kernelContext
        .settings[KernelChoiceKind.mode.name]
        ?.trim();
    if (initialModeSetting != null && initialModeSetting.isNotEmpty) {
      _preferredSessionMode = initialModeSetting;
      if (initialModeSetting == orchestratorModeId) {
        _initialOrchestratorMode = true;
      } else if (initialModeSetting != 'agent') {
        _initialOrchestratorMode = false;
        _pendingModeToApply = initialModeSetting;
      } else {
        _pendingModeToApply = initialModeSetting;
      }
    }
    _connect(kernel ?? this.kernels.first);
    if (_initialOrchestratorMode == true) {
      _ensureAgentKernelMode();
      orchestrator.restoreEnabled(true);
    } else if (_initialOrchestratorMode == false) {
      _orchestrator?.restoreEnabled(false);
      _applyPendingModeIfReady();
    } else if (_pendingModeToApply != null) {
      _applyPendingModeIfReady();
    }
    final restoreId =
        kernelContext.resume?.id ??
        (_customBoardStore != null ? _kernel.sessionId : null);
    if (restoreId != null && restoreId.isNotEmpty) {
      unawaited(_restoreOrchestratorBoard(restoreId));
    }
  }

  final OrchestratorBoardStore? _customBoardStore;
  final OrchestratorHostDelegate? _customOrchestratorHost;
  OrchestratorRuntime? _orchestrator;
  final bool _ownsOrchestrator;
  String? _boundOrchestratorSessionId;
  String? _restoredOrchestratorSessionId;
  int? _lastOrchestratorStructureRevision;
  bool? _initialOrchestratorMode;
  String? _preferredSessionMode;
  String? _pendingModeToApply;
  bool _modePickedThisRun = false;
  bool _exitingOrchestrator = false;
  bool _exitBeforeRestore = false;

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

  KernelContext _kernelContextFor({String? modeId}) {
    final rawMode =
        modeId ?? kernelContext.settings[KernelChoiceKind.mode.name];
    if (rawMode == null || rawMode.isEmpty) return kernelContext;
    final sanitizedMode = rawMode == orchestratorModeId ? 'agent' : rawMode;
    if (kernelContext.settings[KernelChoiceKind.mode.name] == sanitizedMode) {
      return kernelContext;
    }
    return KernelContext(
      cwd: kernelContext.cwd,
      resume: kernelContext.resume,
      settings: {
        ...kernelContext.settings,
        KernelChoiceKind.mode.name: sanitizedMode,
      },
      workspace: kernelContext.workspace,
    );
  }

  void _connect(KernelDescriptor descriptor) {
    _toldSchedulerTarget = null;
    _kernel = descriptor.create(
      _kernelContextFor(modeId: _preferredSessionMode),
    );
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
    if (event is KernelInfoChanged) {
      if (isOrchestratorMode) {
        if (!_exitingOrchestrator) {
          _ensureAgentKernelMode();
        }
      } else {
        _applyPendingModeIfReady();
      }
    }
    if (event case SessionRenamed(:final title, :final automatic)) {
      if (!automatic || _renamed == null || _renamed!.automatic) {
        _renamed = (title: title, automatic: automatic);
      }
      notifyListeners();
      return;
    }
    if (event is QueuedReplaced) {
      _transcript.apply(event);
      _applyQueuedReplaced(event.replacements);
      return;
    }
    if (event is QueueReordered) {
      final changed = _transcript.apply(event);
      final orderChanged = _applyKernelQueueOrder(event.ids);
      if (changed || orderChanged) {
        _cache.clear();
        notifyListeners();
      }
      return;
    }
    if (event is KernelInfoChanged || _transcript.apply(event)) {
      switch (event) {
        case ItemRemoved(:final id, hold: final item?):
          _holdQueued(id, item);
        case TurnStarted(:final turnId):
          _userStoppedTurnId = null;
          _lastTurnUserStopped = false;
          _turnSawReply = false;
          _pendingQueuedIds.remove(turnId);
          _queueOrder.remove(turnId);
        case TurnEnded(:final turnId, :final interrupted):
          final wasUserStop = _userStoppedTurnId == turnId;
          _lastTurnUserStopped = wasUserStop;
          if (wasUserStop) _userStoppedTurnId = null;
          // A turn that failed, or produced no reply, did not take the
          // telling in: the next message tells it in full again (see
          // [_suggestionNotes]), even after mid-turn text before an
          // error. Whether a reply was seen resets either way, for a
          // turn that ends without ever starting.
          if ((interrupted && !wasUserStop) || !_turnSawReply) {
            _toldSuggestionsTarget = null;
          }
          _turnSawReply = false;
          final kernelHandlesErrorHold = switch (_kernel) {
            final QueuesMessages q => q.holdsQueuedOnError,
            _ => false,
          };
          if (interrupted &&
              !wasUserStop &&
              !kernelHandlesErrorHold &&
              _transcript.queued.isNotEmpty) {
            final liveIds = [for (final (id, _) in _transcript.queued) id];
            scheduleMicrotask(() {
              if (_disposed || isStreaming) return;
              for (final id in liveIds) {
                if (_transcript.queued.any((e) => e.$1 == id)) {
                  unawaited(setQueuedHeld(id, held: true));
                }
              }
            });
          }
        case ItemUpserted(:final id, :final item):
          _pendingQueuedIds.remove(id);
          if (item is AssistantTextItem) _turnSawReply = true;
          if (item is! UserMessageItem || !item.queued) {
            _queueOrder.remove(id);
          }
        default:
      }
      _syncQueueOrder();
      if (AutoKeepChangesSetting.current()) {
        _keptSeq = _transcript.lastSeq;
        _keptPaths.clear();
      }
      _cache.clear();
      _timeQuiet();
      _reviewEvent(event);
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

  /// Pre-allocated id for a brand-new launch before the backend confirms
  /// [sessionId]; null once [sessionId] is known or when none is pending.
  String? get pendingSessionId => switch (_kernel) {
    final HasPendingSessionId kernel => kernel.pendingSessionId,
    _ => null,
  };

  /// Whether this session's kernel exposes BaoCode's in-process SDK MCP tools
  /// (e.g. `session_read`).
  bool get exposesSdkTools => switch (_kernel) {
    final ExposesSdkTools kernel => kernel.exposesSdkTools,
    _ => false,
  };

  /// Resolves `<system-reminder>` notes for `[Session <id>: <title>]`
  /// references in a user-sent message (wired by the workspace).
  List<String> Function(String text)? sessionReferenceNotes;

  /// Completes once the kernel has stopped, after [dispose].
  Future<void> get stopped => _kernel.stopped;

  /// Tries the kernel again after it failed.
  void restart() => _kernel.restart();

  int _views = 0;

  /// Whether at least one UI view is currently attached to this session.
  bool get hasView => _views > 0;

  /// Frees the underlying kernel runtime/process when idle and not shown in
  /// any view, or immediately regardless of view/busy state when [force] is
  /// true (e.g. a killed, paused, or finished orchestrator worker). The
  /// session and its transcript stay intact and resumable on the next [send].
  void release({bool force = false}) {
    if (_disposed) return;
    if (force) {
      if (_transcript.activeTurn case final activeTurn?) {
        _userStoppedTurnId = activeTurn;
      }
      _kernel.release(force: true);
      return;
    }
    if (_views == 0) _kernel.release();
  }

  /// Opens the review of the agent's changes without starting the kernel.
  Future<ChangeReview?>? ensureReview() => _startReview();

  /// Whether read-only history browsing needs [attach] (`prepare()`).
  ///
  /// Local `claude-code` sessions replay history on construction without
  /// spawning the CLI; plugin-hosted kernels (e.g. Codex/Antigravity) and
  /// remote sessions rely on `prepare()` to replay history and load choices.
  bool get needsPrepareForOpen =>
      kernel.id != 'claude-code' ||
      (kernelContext.cwd != null &&
          RemoteLocation.isRemote(kernelContext.cwd!));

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
    if (isOrchestratorMode) {
      _ensureAgentKernelMode();
    } else if (_preferredSessionMode case final wanted?
        when wanted.isNotEmpty) {
      _pendingModeToApply = wanted;
      _applyPendingModeIfReady();
    }
    _syncOrchestratorBinding();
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

  /// The session's active unified mode id (`agent`, `ask`, `plan`, or
  /// [orchestratorModeId]), or null when the kernel declares no modes.
  String? get activeModeId =>
      isOrchestratorMode ? orchestratorModeId : modes?.selected.id;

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
        _modePickedThisRun = true;
        _preferredSessionMode = option.id;
        _pendingModeToApply = null;
        if (isOrchestratorMode) {
          // Guard against synchronous broadcast re-entrancy (`sync: true` in
          // production AgentKernel): select the target mode on the kernel
          // before exiting Orchestrator so listeners never see an intermediate
          // `agent` state, while suppressing `_ensureAgentKernelMode()` during
          // the synchronous `KernelInfoChanged` callback.
          _exitingOrchestrator = true;
          try {
            source.select(option.id);
          } finally {
            _exitingOrchestrator = false;
          }
          exitOrchestratorMode(nextMode: option.id);
          return;
        }
        if (kernelContext.resume != null || _customBoardStore != null) {
          _exitBeforeRestore = true;
          _exitBeforeRestoreMode = option.id;
        }
        source.select(option.id);
      },
    );
  }

  // --- Orchestrator v3 (event-sourced board) --------------------------------

  /// Lazily initialized per-session [OrchestratorRuntime].
  OrchestratorRuntime get orchestrator {
    final existing = _orchestrator;
    if (existing != null) return existing;
    final runtime = OrchestratorRuntime(
      host: _customOrchestratorHost,
      boardStore: _customBoardStore,
      sessionId: sessionId,
      cwd: kernelContext.cwd,
    );
    _boundOrchestratorSessionId = sessionId;
    _lastOrchestratorStructureRevision = runtime.structureRevision;
    runtime.addListener(_orchestratorChanged);
    return _orchestrator = runtime;
  }

  /// The session's [OrchestratorRuntime] if it has been created, or null.
  OrchestratorRuntime? get orchestratorOrNull => _orchestrator;

  /// Whether Orchestrator mode is currently enabled on this conversation.
  bool get isOrchestratorMode => _orchestrator?.isEnabled ?? false;

  /// Whether this conversation has any recorded orchestration board activity
  /// or live running workers.
  bool get isOrchestratorSwarmActive =>
      _orchestrator != null && _orchestrator!.hasActivity;

  /// Number of actively running orchestrator members under this session,
  /// regardless of whether the main coordinator turn is currently streaming.
  int get runningOrchestratorMemberCount =>
      _orchestrator?.runningMemberCount ?? 0;

  /// Whether this session currently has running orchestrator worker members
  /// (even after the main coordinator turn has gone idle).
  bool get hasRunningOrchestratorMembers => runningOrchestratorMemberCount > 0;

  /// Whether this session has queued orchestrator coordinator wakes waiting
  /// for delivery before the next turn starts.
  bool get hasPendingCoordinatorWakes =>
      _orchestrator?.hasPendingCoordinatorWakes ?? false;

  /// Stops all running orchestrator workers immediately without cancelling an
  /// idle coordinator kernel.
  void stopOrchestratorMembers() {
    _orchestrator?.stopAllMembers();
  }

  String? _exitBeforeRestoreMode;

  /// Enters Orchestrator mode (keeping the underlying kernel in executable
  /// `Agent` mode).
  void enterOrchestratorMode() {
    _modePickedThisRun = true;
    _exitBeforeRestore = false;
    _exitBeforeRestoreMode = null;
    _preferredSessionMode = orchestratorModeId;
    _pendingModeToApply = null;
    _ensureAgentKernelMode();
    final runtime = orchestrator;
    final targetId = sessionId ?? kernelContext.resume?.id;
    if (targetId != null &&
        targetId.isNotEmpty &&
        _boundOrchestratorSessionId != targetId) {
      _boundOrchestratorSessionId = targetId;
      runtime.bindSession(sessionId: targetId, cwd: kernelContext.cwd);
    }
    runtime.enter();
  }

  /// Exits Orchestrator mode and returns to regular single-agent mode.
  ///
  /// When [nextMode] is provided (e.g. `agent`, `ask`, `plan`), it is stored
  /// as the session's remembered mode across restarts.
  void exitOrchestratorMode({String? nextMode}) {
    final targetMode = (nextMode != null && nextMode.trim().isNotEmpty)
        ? nextMode.trim()
        : 'agent';
    _modePickedThisRun = true;
    _exitBeforeRestore = true;
    _exitBeforeRestoreMode = targetMode;
    _preferredSessionMode = targetMode;
    _pendingModeToApply = null;
    final runtime = _orchestrator;
    if (runtime == null) return;
    final targetId = sessionId ?? kernelContext.resume?.id;
    if (targetId != null &&
        targetId.isNotEmpty &&
        _boundOrchestratorSessionId != targetId) {
      _boundOrchestratorSessionId = targetId;
      runtime.bindSession(sessionId: targetId, cwd: kernelContext.cwd);
    }
    runtime.exit(nextMode: targetMode);
  }

  /// Selects a model and/or effort on this session while strictly respecting
  /// [agentId] plugin scoping (`@plugin:<pluginId>/<modelId>`).
  ///
  /// When [agentId] targets a plugin (e.g. `codex`, `antigravity`) on a
  /// `claude-code` host kernel, selection is restricted exclusively to options
  /// belonging to that plugin (falling back to the plugin's default/first
  /// model when [modelId] is empty), preventing same-named Claude provider
  /// models from hijacking plugin workers.
  void selectModelAndEffort({
    String? agentId,
    String? modelId,
    String? effortId,
  }) {
    String? resolvedModelId;
    var modelChanged = false;
    final choice = models;
    final rawModel = modelId?.trim() ?? '';
    final explicitPlugin = parsePluginModelRef(rawModel);
    final canonicalAgent = switch (agentId?.trim()) {
      final String raw when raw.isNotEmpty => canonicalOrchestratorAgentId(raw),
      _ => explicitPlugin?.pluginId.toLowerCase() ?? '',
    };
    final effectiveModel = explicitPlugin?.modelId.trim() ?? rawModel;
    final wanted = effectiveModel.toLowerCase();

    if (choice != null && (canonicalAgent.isNotEmpty || rawModel.isNotEmpty)) {
      KernelOption? match;
      final sessionKernelId = canonicalOrchestratorAgentId(kernel.id);
      final isPluginTarget =
          canonicalAgent.isNotEmpty &&
          canonicalAgent != 'claude-code' &&
          sessionKernelId != canonicalAgent;

      if (isPluginTarget) {
        final pluginOptions = [
          for (final o in choice.options)
            if (parsePluginModelRef(o.id)?.pluginId.toLowerCase() ==
                    canonicalAgent ||
                parsePluginGroupId(o.group?.id)?.toLowerCase() ==
                    canonicalAgent)
              o,
        ];
        if (pluginOptions.isNotEmpty) {
          if (wanted.isNotEmpty) {
            final fullRef = pluginModelRef(
              canonicalAgent,
              effectiveModel,
            ).toLowerCase();
            match =
                pluginOptions
                    .where((o) => o.id.toLowerCase() == fullRef)
                    .firstOrNull ??
                pluginOptions
                    .where(
                      (o) =>
                          parsePluginModelRef(o.id)?.modelId.toLowerCase() ==
                          wanted,
                    )
                    .firstOrNull ??
                pluginOptions
                    .where((o) => o.id.toLowerCase() == wanted)
                    .firstOrNull ??
                pluginOptions
                    .where((o) => o.label.toLowerCase() == wanted)
                    .firstOrNull;
          }
          match ??=
              pluginOptions
                  .where(
                    (o) =>
                        parsePluginModelRef(o.id)?.modelId.toLowerCase() ==
                        pluginDefaultModelId,
                  )
                  .firstOrNull ??
              pluginOptions.first;
        } else if (wanted.isNotEmpty) {
          final providerOptions = [
            for (final o in choice.options)
              if (parsePluginModelRef(o.id) == null &&
                  (parseModelRef(o.id)?.provider.toLowerCase() ==
                          canonicalAgent ||
                      o.group?.id.toLowerCase() == canonicalAgent ||
                      o.group?.label.toLowerCase() == canonicalAgent))
                o,
          ];
          if (providerOptions.isNotEmpty) {
            final rawLower = rawModel.toLowerCase();
            match =
                providerOptions
                    .where((o) => o.id.toLowerCase() == rawLower)
                    .firstOrNull ??
                providerOptions
                    .where((o) => o.id.toLowerCase() == wanted)
                    .firstOrNull ??
                providerOptions
                    .where(
                      (o) => parseModelRef(o.id)?.model.toLowerCase() == wanted,
                    )
                    .firstOrNull ??
                providerOptions
                    .where((o) => o.label.toLowerCase() == wanted)
                    .firstOrNull;
          } else if (!choice.options.any(
            (o) => parsePluginModelRef(o.id) != null,
          )) {
            // Fallback only for mocked/non-plugin kernels that do not expose
            // `@plugin:` options at all.
            match =
                choice.options
                    .where((o) => o.id.toLowerCase() == wanted)
                    .firstOrNull ??
                choice.options
                    .where((o) => o.label.toLowerCase() == wanted)
                    .firstOrNull;
          }
        }
      } else if (wanted.isNotEmpty) {
        final pool = canonicalAgent == 'claude-code'
            ? [
                for (final o in choice.options)
                  if (parsePluginModelRef(o.id) == null) o,
              ]
            : choice.options;
        final rawLower = rawModel.toLowerCase();
        match =
            pool.where((o) => o.id.toLowerCase() == rawLower).firstOrNull ??
            pool.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
            pool.where((o) => o.label.toLowerCase() == wanted).firstOrNull ??
            pool
                .where(
                  (o) => parseModelRef(o.id)?.model.toLowerCase() == wanted,
                )
                .firstOrNull;
      }

      if (match != null) {
        resolvedModelId = match.id;
        if (choice.selected.id != match.id) {
          choice.onSelected(match);
          modelChanged = true;
        }
      }
      resolvedModelId ??= choice.selected.id;
    }

    if (effortId != null && effortId.trim().isNotEmpty) {
      final activeModelId = resolvedModelId ?? models?.selected.id ?? rawModel;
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

  void _applyPendingModeIfReady() {
    final wanted = _pendingModeToApply;
    if (wanted == null || wanted.isEmpty || isOrchestratorMode) return;
    if (_kernel case final SelectsMode kernel) {
      final options = kernel.mode.options;
      if (options.isEmpty) return;
      _pendingModeToApply = null;
      final match = options.where((option) => option.id == wanted).firstOrNull;
      if (match != null) {
        if (kernel.mode.selected != match.id) {
          kernel.mode.select(match.id);
        }
        return;
      }
      // Graceful fallback when the target kernel does not support the
      // remembered mode (e.g. switching from Ask/Plan to a kernel without it).
      final fallback =
          options.where((option) => option.id == 'agent').firstOrNull ??
          options.first;
      if (kernel.mode.selected != fallback.id) {
        kernel.mode.select(fallback.id);
      }
    }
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
    }

    final shouldRestore =
        (kernelContext.resume != null || _customBoardStore != null) &&
        currentId != _restoredOrchestratorSessionId &&
        (runtime == null || !runtime.hasActivity);
    if (shouldRestore) {
      unawaited(_restoreOrchestratorBoard(currentId));
    }
  }

  void _orchestratorChanged() {
    if (_disposed) return;
    final runtime = _orchestrator;
    if (runtime == null) return;
    final rev = runtime.structureRevision;
    if (rev == _lastOrchestratorStructureRevision) return;
    _lastOrchestratorStructureRevision = rev;
    _cache.clear();
    notifyListeners();
  }

  Future<void> _restoreOrchestratorBoard(String targetSessionId) async {
    if (_disposed || _restoredOrchestratorSessionId == targetSessionId) return;
    _restoredOrchestratorSessionId = targetSessionId;
    final store = _customBoardStore ?? OrchestratorBoardStore.instance;
    final existing = await store.readEvents(targetSessionId);
    if (_disposed) return;
    final persistedMode = await store.readSessionMode(targetSessionId);
    if (_disposed) return;
    final isImplicit = await store.readImplicitBoard(targetSessionId);
    if (_disposed) return;
    if (existing.isEmpty && persistedMode == null && !isImplicit) return;
    if (_orchestrator != null && _orchestrator!.hasActivity) return;

    final runtime = orchestrator;
    _boundOrchestratorSessionId = targetSessionId;
    if (_exitBeforeRestore) {
      runtime.exit(nextMode: _exitBeforeRestoreMode);
    } else if (_initialOrchestratorMode case final initial?) {
      runtime.restoreEnabled(initial);
    }
    await runtime.loadFromDisk(targetSessionId);
    if (_disposed) return;
    if (runtime.isEnabled) {
      _preferredSessionMode = orchestratorModeId;
      _pendingModeToApply = null;
      _ensureAgentKernelMode();
    } else if (!_modePickedThisRun &&
        !runtime.isImplicitBoardActive &&
        runtime.restoredSessionMode != null &&
        runtime.restoredSessionMode != orchestratorModeId) {
      _preferredSessionMode = runtime.restoredSessionMode;
      _pendingModeToApply = runtime.restoredSessionMode;
      _applyPendingModeIfReady();
    }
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
  bool get canEditMessages => switch (_kernel) {
    final DynamicCapabilities dyn =>
      _kernel is RewindsConversation &&
          dyn.capabilities.contains(KernelCapability.rewind),
    RewindsConversation() => true,
    _ => false,
  };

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
    if (index < 0 || index >= _transcript.length) return null;
    for (var i = index + 1; i < _transcript.length; i++) {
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
  String? itemIdAt(int index) =>
      index >= 0 && index < _transcript.length ? _transcript.idAt(index) : null;

  /// The current position of a message, or null if it left the conversation.
  int? indexOfItem(String id) => _transcript.indexOf(id);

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

  /// Whether the last turn to end was stopped explicitly by [stop] or
  /// preempted via `send(now: true)` / [sendQueuedNow].
  bool get lastTurnUserStopped => _lastTurnUserStopped;

  /// Whether the last turn to end was one the agent took up on its own,
  /// e.g. about a background subagent's report.
  bool get lastTurnUnprompted => _transcript.lastTurnUnprompted;

  /// The history and a status row at the end while a turn runs: the agent is
  /// live. Hidden (but there, to come and go smoothly) where something else
  /// says so, or it would only flash.
  @override
  int get itemCount => _transcript.length + (isStreaming ? 1 : 0);

  @override
  ChatItem itemAt(int index) {
    if (index < _transcript.length) {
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
  /// for [quietAfterText]. Always shown while retrying so an active retry
  /// behind a streaming block stays visible.
  bool get _statusVisible {
    if (pendingInteraction != null) return false;
    final kind = _transcript.activity?.kind;
    if (kind == KernelActivityKind.retrying) {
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
      index >= 0 && index < _transcript.length
      ? moveToBackgroundOf(_transcript.idAt(index))
      : null;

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
  VoidCallback? stopAt(int index) => index >= 0 && index < _transcript.length
      ? stopOf(_transcript.idAt(index))
      : null;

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

  /// Whether the agent was last told of suggesting replies, and what of
  /// the switch, this run (see [_suggestionNotes]): the state itself is
  /// kept even when a round never answered, so a later off is still said.
  bool? _toldToSuggest;

  /// The kernel/model target last told of suggestions in full (see
  /// [_suggestionsTargetKey]): cleared when a turn ends without a reply,
  /// and another target is told in full again.
  String? _toldSuggestionsTarget;

  /// Whether the running turn has produced a reply (see [_suggestionNotes]).
  bool _turnSawReply = false;

  /// The kernel and model last told of suggestions, after
  /// [_schedulerTargetKey] but keyed on the model itself: a plugin's
  /// models are told apart (e.g. one out of quota, another taking over).
  String get _suggestionsTargetKey {
    final selected = switch (_kernel) {
      final SelectsModel kernel => kernel.model.selected,
      _ => null,
    };
    return selected == null ? kernel.id : '${kernel.id}:$selected';
  }

  /// What the agent is told of suggesting what the user sends next, as
  /// they have it on or off ([ReplySuggestions.notes]): with what the user
  /// writes, not what the app or another agent sends. A target that has
  /// not seen the full note (another model, a round without a reply) is
  /// told in full; the rest get a word ([ReplySuggestions.stillOn]).
  List<String> _suggestionNotes() {
    final target = _suggestionsTargetKey;
    final wanted = PromptSuggestions.current();
    // The switch state [_toldToSuggest] is known whatever the target;
    // only a full telling is per-target: a target that has not seen one
    // (another model, a round without a reply) is told in full again,
    // once wanted.
    final told = wanted && _toldSuggestionsTarget != target
        ? null
        : _toldToSuggest;
    final notes = ReplySuggestions.notes(
      wanted: wanted,
      told: told,
      suggested: told == null && _lastSuggestions.isNotEmpty,
    );
    if (notes.isNotEmpty) {
      _toldToSuggest = wanted;
      _toldSuggestionsTarget = target;
    }
    return notes;
  }

  /// The kernel/plugin target last told about BaoCode's built-in scheduler
  /// CLI (see [_schedulerNotes]).
  String? _toldSchedulerTarget;

  String get _schedulerTargetKey {
    final selected = switch (_kernel) {
      final SelectsModel kernel => kernel.model.selected,
      _ => null,
    };
    final pluginId = parsePluginModelRef(selected)?.pluginId;
    return pluginId == null ? kernel.id : '${kernel.id}:$pluginId';
  }

  /// What the agent is told of BaoCode's built-in `baocode-schedule` CLI:
  /// once per local kernel/plugin target while the scheduler is running.
  /// Remote (SSH/WSL) sessions do not reach desktop loopback and are skipped.
  List<String> _schedulerNotes() {
    if (!BuiltinScheduler.isAvailable) return const [];
    if (RemoteLocation.isRemote(kernelContext.cwd ?? '')) return const [];
    final target = _schedulerTargetKey;
    if (_toldSchedulerTarget == target) return const [];
    _toldSchedulerTarget = target;
    return const [ScheduleReminder.note];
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
  /// Monotonic count of direct user sends via [send] with `fromUser: true`
  /// (including queued sends, excluding `<agent-message>`, automated/bot/
  /// resume sends, and [editMessage] resends).
  int get userSendSeq => _userSendSeq;
  int _userSendSeq = 0;

  String? send(
    ComposerMessage message, {
    bool now = false,
    OpenEditor? Function()? editor,
    UserPlace? from,
    List<String> notes = const [],
    bool fromUser = false,
  }) {
    if (message.isEmpty) return null;
    if (!canSend) return null;
    final trimmed = message.text.trim();
    final isAgentMsg = trimmed.startsWith('<agent-message');
    if (!isAgentMsg && (_orchestrator?.snapshot.coordinatorPaused ?? false)) {
      _orchestrator!.onUserDirectMessage();
    }
    final hasCoordinatorNote = notes.any(
      (n) => n.contains('BaoCode Orchestrator'),
    );
    final orchestratorNote = (isAgentMsg && hasCoordinatorNote)
        ? null
        : (_orchestrator?.buildCoordinatorReminder() ??
              _orchestrator?.takeExitNote());
    return _sendInternal(
      message,
      now: now,
      editor: editor,
      from: from,
      notes: notes,
      trailingNotes: [?orchestratorNote],
      restoreEditSlot: true,
      fromUser: fromUser,
    );
  }

  String? _sendInternal(
    ComposerMessage message, {
    bool now = false,
    OpenEditor? Function()? editor,
    UserPlace? from,
    List<String> notes = const [],
    List<String> trailingNotes = const [],
    required bool restoreEditSlot,
    bool fromUser = false,
    String? replaceVisualId,
    int? targetKernelIndex,
  }) {
    if (message.isEmpty || !canSend) return null;
    int? visualIndex;
    int? kernelIndex = targetKernelIndex;
    final isAgentMessage = message.text.trimLeft().startsWith('<agent-message');
    if (restoreEditSlot && !isAgentMessage && _editBeforeIds != null) {
      final before = _editBeforeIds!;
      _editBeforeIds = null;
      if (!now) {
        final current = queued;
        for (final afterId in before) {
          final at = current.indexWhere((item) => item.$1 == afterId);
          if (at >= 0) {
            visualIndex = at;
            kernelIndex = current
                .take(at)
                .where((item) => !item.$2.held)
                .length;
            break;
          }
        }
      }
    }
    final wasBusy = isStreaming;
    final turn = KernelTurn(
      id: newTurnId(),
      // Pastes too long to send, kept in files the agent reads; a remote
      // project's agent cannot, and is sent them inline.
      text: switch (kernelContext.cwd) {
        final cwd? when RemoteLocation.isRemote(cwd) => PasteStore.inline(
          message.text.trim(),
        ),
        _ => PasteStore.offload(message.text.trim()),
      },
      mentions: message.mentions,
      images: acceptsImages ? message.images : const [],
      now: now,
      notes: [
        ...notes,
        if (fromUser && !isAgentMessage)
          ...?sessionReferenceNotes?.call(message.text),
        ?_imageFilesNote(message.images),
        ..._placeNotes(from),
        if (editor != null) ..._editorNotes(editor()),
        if (from != null) ..._suggestionNotes(),
        ..._schedulerNotes(),
        ...trailingNotes,
      ],
    );
    if (canQueue) {
      _queuedMeta[turn.id] = _QueuedSendMeta(
        message: message,
        from: from,
        notes: [...notes, ...trailingNotes],
      );
      _pendingQueuedIds.add(turn.id);
      _syncQueueOrder();
      if (replaceVisualId != null) {
        if (wasBusy) {
          final at = _queueOrder.indexOf(replaceVisualId);
          if (at >= 0) {
            _queueOrder[at] = turn.id;
          } else {
            _queueOrder.add(turn.id);
          }
        } else {
          _queueOrder.remove(replaceVisualId);
        }
      } else if (visualIndex != null) {
        _queueOrder.insert(visualIndex.clamp(0, _queueOrder.length), turn.id);
      } else {
        _queueOrder.add(turn.id);
      }
    } else if (replaceVisualId != null) {
      _queueOrder.remove(replaceVisualId);
    }
    // Increment before calling the kernel so synchronous listeners see it,
    // and notify afterward so async kernels (e.g. PluginKernel) close the
    // history edit box immediately rather than on a later unrelated event.
    final countsAsUserSend = fromUser && !isAgentMessage;
    if (countsAsUserSend) _userSendSeq++;
    if (!wasBusy) _lastTurnUserStopped = false;
    final prevUserStoppedTurnId = _userStoppedTurnId;
    if (wasBusy && now) _userStoppedTurnId = _transcript.activeTurn;
    try {
      _kernel.send(turn);
    } catch (_) {
      _pendingQueuedIds.remove(turn.id);
      _queuedMeta.remove(turn.id);
      _queueOrder.remove(turn.id);
      _userStoppedTurnId = prevUserStoppedTurnId;
      rethrow;
    }
    if (wasBusy && kernelIndex != null) {
      if (_kernel case final QueuesMessages kernel) {
        kernel.moveQueued(turn.id, kernelIndex);
      }
    }
    if (countsAsUserSend && !_disposed) notifyListeners();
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

  /// Messages marked as held (待定) in the queue: cancelled from the kernel's
  /// queue so they will not auto-send when the running turn ends, kept here
  /// until resumed, edited, sent manually, or removed.
  ///
  /// Restart behavior: on app quit, `Workspace.keepQueued()` moves user-typed
  /// queued items (including held ones) back into the composer draft so they
  /// are not lost across restarts, matching normal queued prompts.
  final Map<String, _HeldQueuedMessage> _heldQueued = {};

  /// Original send metadata for recently sent messages, so holding and later
  /// resuming a queued message preserves its mentions, notes, and source.
  final Map<String, _QueuedSendMeta> _queuedMeta = {};

  /// Unified visual order across live kernel-queued ids and held ids.
  final List<String> _queueOrder = [];

  /// Turn ids recently passed to `_kernel.send` whose `ItemUpserted` event has
  /// not arrived on the stream yet.
  final Set<String> _pendingQueuedIds = {};

  /// Turn id stopped explicitly by the user via [stop] or preempted via
  /// [sendQueuedNow] / `send(now: true)`, so [TurnEnded] distinguishes an
  /// explicit user stop from an unexpected/error interruption.
  String? _userStoppedTurnId;

  bool _lastTurnUserStopped = false;

  /// Turn ids currently being cancelled from the kernel to move into
  /// [_heldQueued], kept in [_queueOrder] so their slot is preserved.
  final Set<String> _holdingIds = {};

  /// Maps old live queued ids to replacement ids emitted via [QueuedReplaced]
  /// so in-flight actions targeting pre-resend ids still resolve while the
  /// replacement remains queued.
  final Map<String, String> _queuedIdAliases = {};

  String _resolveQueuedId(String id) {
    var current = id;
    for (var i = 0; i < 8; i++) {
      final next = _queuedIdAliases[current];
      if (next == null || next == current) break;
      current = next;
    }
    return current;
  }

  void _applyQueuedReplaced(Map<String, String> replacements) {
    if (replacements.isEmpty) return;
    _syncQueueOrder();
    for (final entry in replacements.entries) {
      final oldId = entry.key;
      final newId = entry.value;
      if (oldId == newId) continue;
      if (_heldQueued.containsKey(oldId) || _heldQueued.containsKey(newId)) {
        continue;
      }
      final at = _queueOrder.indexOf(oldId);
      if (at >= 0) _queueOrder[at] = newId;
      if (_queuedMeta.remove(oldId) case final meta?) {
        _queuedMeta[newId] = meta;
      }
      if (_holdingIds.remove(oldId)) _holdingIds.add(newId);
      _pendingQueuedIds.remove(oldId);
      _pendingQueuedIds.add(newId);
      _queuedIdAliases.updateAll(
        (_, target) => target == oldId ? newId : target,
      );
      _queuedIdAliases[oldId] = newId;
    }
    _cache.clear();
    notifyListeners();
  }

  void _syncQueueOrder() {
    final liveIds = {for (final (id, _) in _transcript.queued) id};
    final keep = <String>{
      ...liveIds,
      ..._heldQueued.keys,
      ..._pendingQueuedIds,
      ..._holdingIds,
    };
    _queueOrder.removeWhere((id) => !keep.contains(id));
    final present = _queueOrder.toSet();
    for (final (id, _) in _transcript.queued) {
      if (present.add(id)) _queueOrder.add(id);
    }
    for (final id in _heldQueued.keys) {
      if (present.add(id)) _queueOrder.add(id);
    }
    _queuedMeta.removeWhere((id, _) => !keep.contains(id));
    _queuedIdAliases.removeWhere((_, target) => !keep.contains(target));
  }

  bool _applyKernelQueueOrder(List<String> ids) {
    _syncQueueOrder();
    final idSet = ids.toSet();
    final positions = <int>[
      for (var i = 0; i < _queueOrder.length; i++)
        if (idSet.contains(_queueOrder[i])) i,
    ];
    if (positions.length != ids.length) return false;
    var changed = false;
    for (var i = 0; i < ids.length; i++) {
      if (_queueOrder[positions[i]] != ids[i]) {
        _queueOrder[positions[i]] = ids[i];
        changed = true;
      }
    }
    return changed;
  }

  /// The messages sent while the agent works, waiting their turn (and any held
  /// pending/todo prompts), with their ids: the next first. Not in the
  /// conversation until taken up.
  List<(String, UserMessageItem)> get queued {
    final live = _transcript.queued;
    if (_heldQueued.isEmpty) return live;
    final liveMap = {for (final (id, item) in live) id: item};
    final result = <(String, UserMessageItem)>[];
    final seen = <String>{};
    for (final id in _queueOrder) {
      if (liveMap[id] case final item?) {
        seen.add(id);
        result.add((id, item));
      } else if (_heldQueued[id] case final held?) {
        seen.add(id);
        result.add((id, held.item));
      }
    }
    for (final (id, item) in live) {
      if (seen.add(id)) result.add((id, item));
    }
    for (final entry in _heldQueued.values) {
      if (seen.add(entry.id)) result.add((entry.id, entry.item));
    }
    return result;
  }

  void _holdQueued(String id, UserMessageItem item) {
    final meta = _queuedMeta[id];
    _heldQueued[id] = _HeldQueuedMessage(
      id: id,
      item: item.copyWith(queued: true, held: true),
      message:
          meta?.message ??
          ComposerMessage(text: item.text, images: item.images),
      from: meta?.from,
      notes: meta?.notes ?? const [],
    );
  }

  /// Marks the queued message [id] as held (待定, will not auto-send when the
  /// current turn ends) or restores it back to auto-send ([held] == false).
  /// Returns the item's resulting id when the state was applied, or `null` if
  /// the item was not found or could not be changed.
  ///
  /// When resuming a held item, a new turn id is generated and returned. On
  /// app quit, `Workspace.keepQueued()` moves user-typed held prompts back into
  /// the composer draft so they survive restart as drafts.
  Future<String?> setQueuedHeld(String id, {required bool held}) async {
    id = _resolveQueuedId(id);
    if (held) {
      if (_heldQueued.containsKey(id)) return id;
      if (_holdingIds.contains(id)) return null;
      final live = _transcript.queued;
      final index = live.indexWhere((item) => item.$1 == id);
      if (index < 0) return null;
      final item = live[index].$2;
      if (_kernel case final QueuesMessages kernel) {
        _syncQueueOrder();
        _holdingIds.add(id);
        try {
          final cancelled = await kernel.cancelQueued(id);
          if (!cancelled || _disposed) return null;
          final currentId = _resolveQueuedId(id);
          if (_heldQueued.containsKey(currentId)) return currentId;
          if (currentId != id &&
              _transcript.queued.any((entry) => entry.$1 == currentId)) {
            return null;
          }
          _holdQueued(id, item);
          _cache.clear();
          notifyListeners();
          return id;
        } finally {
          _holdingIds
            ..remove(id)
            ..remove(_resolveQueuedId(id));
          _syncQueueOrder();
        }
      }
      return null;
    }

    // Restoring a held item back to normal queued (or sending immediately if idle).
    final entry = _heldQueued[id];
    if (entry == null) {
      return _transcript.queued.any((item) => item.$1 == id) ? id : null;
    }
    if (!canSend || entry.message.isEmpty) return null;
    _syncQueueOrder();
    final visualIndex = _queueOrder.indexOf(id);
    final liveIds = {for (final (liveId, _) in _transcript.queued) liveId};
    final targetKernelIndex = visualIndex < 0
        ? _transcript.queued.length
        : _queueOrder.take(visualIndex).where(liveIds.contains).length;
    final newId = _sendInternal(
      entry.message,
      now: false,
      from: entry.from,
      notes: entry.notes,
      restoreEditSlot: false,
      replaceVisualId: id,
      targetKernelIndex: targetKernelIndex,
    );
    if (newId == null) return null;
    _heldQueued.remove(id);
    _queuedMeta.remove(id);
    _queuedIdAliases[id] = newId;
    _cache.clear();
    notifyListeners();
    return newId;
  }

  /// Takes back the queued message [id]; returns whether it was cancelled
  /// before starting.
  Future<bool> cancelQueued(String id) async {
    id = _resolveQueuedId(id);
    if (_heldQueued.remove(id) != null) {
      _queueOrder.remove(id);
      _queuedMeta.remove(id);
      _cache.clear();
      notifyListeners();
      return true;
    }
    if (_kernel case final QueuesMessages kernel) {
      final cancelled = await kernel.cancelQueued(id);
      if (cancelled && !_disposed) {
        final resolved = _resolveQueuedId(id);
        if (_heldQueued.remove(resolved) != null) {
          _queueOrder.remove(resolved);
          _queuedMeta.remove(resolved);
          _cache.clear();
          notifyListeners();
        }
      }
      return cancelled;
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
    id = _resolveQueuedId(id);
    final current = queued;
    final index = current.indexWhere((item) => item.$1 == id);
    if (index < 0) return;
    final message = current[index].$2;
    final afterIds = [
      for (var i = index + 1; i < current.length; i++) current[i].$1,
    ];
    if (_heldQueued.remove(id) != null) {
      _queueOrder.remove(id);
      _queuedMeta.remove(id);
      _editBeforeIds = afterIds;
      draft.restore(message.text, message.images);
      _cache.clear();
      notifyListeners();
      return;
    }
    if (_kernel case final QueuesMessages kernel
        when await kernel.cancelQueued(id) && !_disposed) {
      final resolved = _resolveQueuedId(id);
      if (_heldQueued.remove(resolved) != null) {
        _queueOrder.remove(resolved);
        _queuedMeta.remove(resolved);
        _cache.clear();
        notifyListeners();
      }
      _editBeforeIds = afterIds;
      draft.restore(message.text, message.images);
    }
  }

  /// Takes up the queued message [id] now: the turn running stops for it.
  void sendQueuedNow(String id) {
    id = _resolveQueuedId(id);
    if (_heldQueued[id] case final entry?) {
      if (!canSend || entry.message.isEmpty) return;
      final wasBusy = isStreaming;
      final newId = _sendInternal(
        entry.message,
        now: false,
        from: entry.from,
        notes: entry.notes,
        restoreEditSlot: false,
      );
      if (newId == null) return;
      _heldQueued.remove(id);
      _queueOrder.remove(id);
      _queuedMeta.remove(id);
      _queuedIdAliases[id] = newId;
      if (wasBusy) {
        _userStoppedTurnId = _transcript.activeTurn;
        if (_kernel case final QueuesMessages kernel) {
          kernel.sendQueuedNow(newId);
        }
      }
      _cache.clear();
      notifyListeners();
      return;
    }
    if (isStreaming) _userStoppedTurnId = _transcript.activeTurn;
    if (_kernel case final QueuesMessages kernel) kernel.sendQueuedNow(id);
  }

  /// Puts the queued message [id] at [index] among those queued: the next
  /// first.
  void moveQueued(String id, int index) {
    id = _resolveQueuedId(id);
    _syncQueueOrder();
    final from = _queueOrder.indexOf(id);
    if (from >= 0) {
      final to = index.clamp(0, _queueOrder.length - 1);
      if (from != to) {
        _queueOrder.removeAt(from);
        _queueOrder.insert(to, id);
      }
      if (_heldQueued.containsKey(id)) {
        _cache.clear();
        notifyListeners();
        return;
      }
      final liveIds = {for (final (liveId, _) in _transcript.queued) liveId};
      final kernelIndex = _queueOrder.take(to).where(liveIds.contains).length;
      if (_kernel case final QueuesMessages kernel) {
        kernel.moveQueued(id, kernelIndex);
      }
      _cache.clear();
      notifyListeners();
      return;
    }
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
    if (message.isEmpty) return;
    // Sent once the agent has gone back: turned down, it would follow
    // all of the conversation.
    unawaited(
      _rewindTo(index, revertFiles: revertFiles).then((rewound) {
        if (rewound && !_disposed) send(message, from: from);
      }),
    );
  }

  /// Rewinds to before the user message at [index] without resending it,
  /// optionally undoing file changes ([rewindFiles]). Returns the original
  /// message for the composer, or null if the rewind did not happen.
  Future<ComposerMessage?> rewindToMessage(
    int index, {
    bool rewindFiles = false,
  }) async {
    if (!canEditMessages || index < 0 || index >= _transcript.length) {
      return null;
    }
    final item = _transcript.itemAt(index);
    if (item is! UserMessageItem || item.queued || item.fromAgent != null) {
      return null;
    }
    final message = ComposerMessage(text: item.text, images: item.images);
    return await _rewindTo(index, revertFiles: rewindFiles) ? message : null;
  }

  /// Rewinds the kernel to before the user message at [index] and drops
  /// the marks and review of the turns from it on; whether it went back.
  Future<bool> _rewindTo(int index, {required bool revertFiles}) async {
    if (!canEditMessages || index < 0 || index >= _transcript.length) {
      return false;
    }
    final item = _transcript.itemAt(index);
    if (item is! UserMessageItem || item.queued || item.fromAgent != null) {
      return false;
    }
    if (_kernel case final RewindsConversation kernel) {
      stop();
      var turns = 0;
      String? lastSeen;
      for (var i = index; i < _transcript.length; i++) {
        if (_transcript.itemAt(i) case UserMessageItem(:final queued)) {
          turns++;
          if (!queued) lastSeen = _transcript.idAt(i) ?? lastSeen;
        }
      }
      final dropped = _turnsFrom(index);
      final droppedMarks = ChatMessageMarks.keysFrom(
        index,
        _transcript.length,
        _transcript.itemAt,
        itemIdAt: _transcript.idAt,
      );
      final rewound = await kernel.rewind(
        itemId: _transcript.idAt(index) ?? '$index',
        index: index,
        turns: turns,
        lastSeen: lastSeen,
      );
      if (!rewound || _disposed) return false;
      if (sessionId case final id? when droppedMarks.isNotEmpty) {
        ChatMessageMarks.removeKeys(id, droppedMarks);
      }
      if (_activeReview case final review?) {
        if (revertFiles) {
          // What a turn stopped just now may still be writing.
          await review.look();
          await review.rewind(dropped);
        } else {
          await review.forgetTurns(dropped);
        }
      }
      return true;
    }
    return false;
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
    if (review == null ||
        !canEditMessages ||
        index < 0 ||
        index >= _transcript.length) {
      return const [];
    }
    final item = _transcript.itemAt(index);
    if (item is! UserMessageItem || item.queued || item.fromAgent != null) {
      return const [];
    }
    final turns = _turnsFrom(index);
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
    _userStoppedTurnId = _transcript.activeTurn;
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
    _disposed = true;
    _heldQueued.clear();
    _queuedMeta.clear();
    _queueOrder.clear();
    _pendingQueuedIds.clear();
    _holdingIds.clear();
    _queuedIdAliases.clear();
    draft.removeListener(_draftChanged);
    AutoKeepChangesSetting.changes?.removeListener(_autoKeepChanged);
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

class _QueuedSendMeta {
  const _QueuedSendMeta({
    required this.message,
    this.from,
    this.notes = const [],
  });

  final ComposerMessage message;
  final UserPlace? from;
  final List<String> notes;
}

class _HeldQueuedMessage {
  const _HeldQueuedMessage({
    required this.id,
    required this.item,
    required this.message,
    this.from,
    this.notes = const [],
  });

  final String id;
  final UserMessageItem item;
  final ComposerMessage message;
  final UserPlace? from;
  final List<String> notes;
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
