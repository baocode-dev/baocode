import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:bao_remote/claude.dart' show ClaudeHistoryPage, IndexedTurnHit;
import 'package:bao_remote/client.dart' show SshCore;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../channel/channel_setup.dart';
import '../../chat/chat_models.dart';
import '../../chat/composer/paste_store.dart';
import '../../chat/composer/remote_drops.dart';
import '../../models/codex/codex_service.dart';
import '../../icons/brand_logos.dart' show BrandLogo;
import '../../models/launch_environment.dart';
import '../../models/model_brand.dart';
import '../../models/model_display_name.dart'
    show
        ModelDisplayNamesSetting,
        resolveModelDisplayName,
        resolveModelOptionLabels,
        resolveProviderModelLabels;
import '../../models/model_icons.dart';
import '../../models/model_provider.dart';
import '../../models/model_providers.dart';
import '../../models/model_runtime.dart';
import '../../models/plugin_quota_windows.dart'
    show isPluginQuotaEmpty, maskPluginAccount, pluginQuotaToLimits;
import '../../platform/event_log.dart';
import '../../remote/port_forwards.dart';
import '../../remote/remote_claude.dart' show remoteCoreOf;
import '../../remote/remote_host_settings.dart';
import '../../remote/remote_location.dart';
import '../../settings/user_settings.dart';
import '../../swarm/swarm_model.dart';
import '../../usage/agy_usage_meter.dart';
import '../../usage/claude_usage_meter.dart';
import '../../usage/usage_capture.dart' show UsageHeaders, UsageScope;
import '../../usage/usage_ledger.dart';
import '../../workspace/editor_launcher.dart' show openExternal;
import '../../workspace/session_tools.dart' show SessionTools;
import '../agent_kernel.dart';
import '../commit_attribution.dart';
import '../extension_switches.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';
import '../plugins/kernel_plugin_manager.dart';
import '../plugins/plugin_icon.dart';
import '../transcript.dart';
import '../queued_messages.dart';
import 'claude_code_transport.dart';
import 'claude_code_translator.dart';
import 'claude_elicitation.dart';
import 'claude_goal.dart';
import 'claude_numbers.dart';
import 'claude_sdk_tools.dart';
import 'turn_stats.dart';
import 'control_channel.dart';
import 'forked_runs.dart';
import 'scheduled_jobs.dart';
import 'local_time_zone.dart';
import 'tool_result_tally.dart';
import 'usage_limit.dart';

/// Reads a kept session: its conversation lines, oldest first, along the
/// branch the session ended on.
typedef ClaudeHistoryReader = Future<List<Map<String, Object?>>> Function(
  SessionRecord session,
);

/// Reads some of a kept session: its last [turns], or the [turns] before
/// the line [before].
typedef ClaudeHistoryPager = Future<ClaudeHistoryPage> Function(
  SessionRecord session, {
  required int turns,
  String? before,
});

/// Reads earlier turns of a kept session back at least through [until].
typedef ClaudeHistoryUntilPager = Future<ClaudeHistoryPage> Function(
  SessionRecord session, {
  required int turns,
  String? before,
  required String until,
});

/// Searches unloaded earlier turns before [before] via the session index.
typedef ClaudeEarlierSearcher = Future<List<IndexedTurnHit>> Function(
  SessionRecord session,
  String patternSource, {
  required bool caseSensitive,
  String? before,
});

/// Copies the session [id], run in [cwd], into a new one, [into] (see
/// ClaudeSessions.fork): the new session's file.
typedef ClaudeSessionForker = Future<String> Function(
  String cwd,
  String id,
  String into, {
  String? before,
  String? title,
});

/// The setting Claude Code runs with that keeps it from asking for the
/// plan usage, if one does.
typedef ClaudeUsageSwitch = Future<String?> Function();

/// [executable], run in [cwd], refused an option BaoCode starts Claude
/// Code with: whether another, newer, may be started instead.
typedef ClaudeTooOldHandler = Future<bool> Function(
  String cwd,
  String executable,
);

/// The environment of a session on [provider] that asks for [model] (see
/// [providerLaunchEnvironment]).
typedef ProviderEnvironment = Future<Map<String, String>> Function(
  ModelProvider provider,
  String model,
);

/// Adapts Claude Code, run as `claude -p` over stream-json, to
/// [AgentKernel].
///
/// One process per session, started when first needed: the conversation
/// goes to its stdin as user messages, settings and questions as control
/// requests; its output is translated by [ClaudeTranslator]. Tool
/// permissions and questions come back as control requests of its own and
/// become [InteractionRequest]s; a plan is put to the user without waiting
/// (see [StartsPlans]).
class ClaudeCodeKernel
    with KernelEventSource
    implements
        AgentKernel,
        SelectsModel,
        SelectsMode,
        StartsPlans,
        SelectsPermission,
        SelectsEffort,
        SelectsContextSize,
        SelectsFast,
        ProvidesCommands,
        SuggestsFiles,
        ReportsContext,
        ReportsUsage,
        ReportsUsageLimit,
        RunsBackgroundTasks,
        QueuesMessages,
        RevertsChanges,
        RewindsConversation,
        ForksConversation,
        RenamesSession,
        AcceptsImages,
        ManagesMcpServers,
        ExposesSdkTools,
        ConfirmsModelSwitch,
        ReportsModelFallback,
        WatchesEdits,
        LoadsHistory {
  ClaudeCodeKernel(
    this.descriptor,
    this._context, {
    required this._start,
    ClaudeHistoryReader? readHistory,
    ClaudeHistoryPager? readHistoryPage,
    ClaudeHistoryUntilPager? readHistoryUntil,
    ClaudeEarlierSearcher? searchEarlierHistory,
    this._readGoal,
    this._forkSession,
    ClaudeUsageSwitch? usageOffBy,
    this._rejectTooOld,
    ModelProviders? providers,
    RemoteHostSettings? remoteHostSettings,
    this._codex,
    ProviderEnvironment? providerEnvironment,
    Future<bool> Function(String url)? openLink,
    this.interruptTimeout = const Duration(seconds: 8),
  }) : _openLink = openLink ?? openExternal,
       _usageOffBy = usageOffBy ?? _usageOn,
       _providers = providers ?? ModelProviders.current,
       _remoteHostSettings = remoteHostSettings ?? RemoteHostSettings.instance,
       _providerEnvironment = providerEnvironment ?? providerLaunchEnvironment,
       _untilPager = readHistoryUntil,
       _searchEarlier = searchEarlierHistory {
    _translator =
        ClaudeTranslator(
            emit: emit,
            nextSeq: () => nextSeq,
            goalSaid: _syncGoal,
            ownModel: _ownModel,
          )
          ..onForkedCommand = _followForked
          ..onForkedCommandEnded = _forkedEnded;
    _providers.addListener(_providersChanged);
    if (RemoteLocation.hostOf(_cwd) case final host?) {
      _lastRemoteBuiltinState = (
        _remoteHostSettings.showClaudeModels(host),
        _remoteHostSettings.core(host),
      );
      _remoteHostSettings.addListener(_remoteHostSettingsChanged);
    }
    _bindPluginManager();
    KernelPluginManager.currentChanges.addListener(_pluginManagerChanged);
    ExtensionSwitches.changes?.addListener(_applySwitches);
    _displayNamesChanges = ModelDisplayNamesSetting.changes;
    _lastDisplayNames = ModelDisplayNamesSetting.current();
    _displayNamesChanges?.addListener(_displayNamesChanged);
    _live.add(this);
    if (_modelRefreshWanted && _remoteHost == null && _builtinOffered) {
      scheduleMicrotask(() => unawaited(refreshBuiltinModels()));
    }
    _sessionId = _context.resume?.id;
    final settings = _context.settings;
    _work = _pick(settings[KernelChoiceKind.mode.name], _works, 'agent');
    _approval = _pick(
      settings[KernelChoiceKind.permission.name],
      _approvals,
      'default',
    );
    _model = _providers.remapLegacyModelRef(
      settings[KernelChoiceKind.model.name],
    );
    _effort = settings[KernelChoiceKind.effort.name];
    final rawContext = settings[KernelChoiceKind.context.name];
    _window = switch (parseTokens(rawContext ?? '')) {
      final tokens? when tokens > 0 => tokens,
      _ => null,
    };
    final efforts = '${KernelChoiceKind.effort.name}@';
    final contexts = '${KernelChoiceKind.context.name}@';
    final speeds = '${KernelChoiceKind.fast.name}@';
    for (final MapEntry(:key, :value) in settings.entries) {
      if (key.startsWith(efforts)) {
        final target =
            _providers.remapLegacyModelRef(key.substring(efforts.length)) ??
            key.substring(efforts.length);
        _pickedEfforts[target] = value;
      } else if (key.startsWith(contexts)) {
        final target =
            _providers.remapLegacyModelRef(key.substring(contexts.length)) ??
            key.substring(contexts.length);
        if (parsePluginModelRef(target) != null) {
          if (value.isNotEmpty) _pickedPluginContexts[target] = value;
        } else if (parseTokens(value) case final tokens? when tokens > 0) {
          _pickedWindows[target] = tokens;
        }
      } else if (key.startsWith(speeds)) {
        final target =
            _providers.remapLegacyModelRef(key.substring(speeds.length)) ??
            key.substring(speeds.length);
        if (parsePluginModelRef(target) != null) {
          if (value.isNotEmpty) _pickedPluginFast[target] = value;
        } else {
          _pickedFast[target] = value == 'fast';
        }
      }
    }
    if (_model case final model?) {
      if (parsePluginModelRef(model) != null) {
        if (!_pickedPluginFast.containsKey(model)) {
          if (settings[KernelChoiceKind.fast.name] case final value?
              when value.isNotEmpty) {
            _pickedPluginFast[model] = value;
          }
        }
      } else if (!_pickedFast.containsKey(model)) {
        _pickedFast[model] = settings[KernelChoiceKind.fast.name] == 'fast';
      }
    }
    if ((_context.resume, _model) case (null, final model?)) {
      if (_pickedWindows[_baseOf(model)] case final window?) {
        _window = window;
      }
    }
    // A provider's model goes by what was picked for it, else its own
    // (#914): a session resumed on one, on the context it had; a new one
    // not on the context another model was last on.
    if ((_context.resume, _model, _window) case (
      _?,
      final model?,
      final window?,
    )) {
      if (_providers.resolve(model) != null) {
        _pickedWindows[model] = window;
      }
    }
    if ((_context.resume, _model, rawContext)
        case (_?, final model?, final value?) when value.isNotEmpty) {
      if (parsePluginModelRef(model) != null) {
        _pickedPluginContexts[model] = value;
      }
    }
    Future<ClaudeHistoryPage> wholePage(
      SessionRecord session, {
      required int turns,
      String? before,
    }) async => ClaudeHistoryPage.whole(await readHistory!(session));
    _readHistory = readHistory;
    final pager = readHistoryPage ?? (readHistory == null ? null : wholePage);
    if ((_context.resume, pager) case (final session?, final read?)) {
      _pager = read;
      _history = _replay(read, session);
    }
  }

  /// How many turns of a long session are read at first, from its end, and
  /// then each time the user asks for the earlier ones.
  static const _firstTurns = 10;
  static const _earlierTurns = 20;

  @override
  final KernelDescriptor descriptor;
  final KernelContext _context;

  /// Opens a link an MCP server asks the user to visit.
  final Future<bool> Function(String url) _openLink;
  final ClaudeTransportFactory _start;
  final ClaudeGoalReader? _readGoal;
  final ClaudeSessionForker? _forkSession;
  final ClaudeUsageSwitch _usageOffBy;
  Listenable? _displayNamesChanges;
  Map<String, String> _lastDisplayNames = const {};

  /// A build that refused an option BaoCode starts it with, run in a
  /// folder: whether another, newer, may be started instead (see
  /// [_launch]). None: the user is told to update it.
  final ClaudeTooOldHandler? _rejectTooOld;
  late final ClaudeTranslator _translator;

  /// The providers of the user's (Settings → Models), whose models are
  /// offered beside Claude Code's own.
  final ModelProviders _providers;

  /// Per-host SSH settings (e.g. whether a host's Claude Code models are
  /// offered in the picker).
  final RemoteHostSettings _remoteHostSettings;
  (bool, SshCore)? _lastRemoteBuiltinState;

  /// The ChatGPT providers' accounts: the app's when null.
  final CodexService? _codex;
  final ProviderEnvironment _providerEnvironment;
  final Duration interruptTimeout;
  Timer? _cancelWatchdog;
  String? _cancelWatchdogTurnId;

  static Future<String?> _usageOn() async => null;

  ClaudeCodeTransport? _transport;
  ControlChannel? _control;
  StreamSubscription<Map<String, Object?>>? _subscription;

  /// Keeps the calls of a process on Claude Code's own models (Settings →
  /// Usage): those to a provider of the user's go through the model proxy,
  /// which keeps them.
  ClaudeUsageMeter? _usage;
  Future<void>? _starting;

  /// The build that exited too old as it started, and what it printed:
  /// another may be started in its place (see [_launch]).
  (String, String)? _tooOldExit;
  Future<void> _history = Future.value();

  @override
  bool get loadingHistory => _loadingHistory;
  bool _loadingHistory = false;

  @override
  bool get hasEarlierHistory => _earlier != null && !_loadingHistory;

  @override
  bool get loadingEarlier => _earlierLoad != null;
  ClaudeHistoryPager? _pager;
  final ClaudeHistoryUntilPager? _untilPager;
  final ClaudeEarlierSearcher? _searchEarlier;
  final Set<String> _loadedEntryIds = {};

  /// What to read the turns before those read by, if there are some.
  String? _earlier;
  Future<void>? _earlierLoad;

  /// How what was read begins, where that is within a turn (a long one is
  /// cut so; see [ClaudeTranslator.head]): the turn the page before it ends
  /// with goes on past it, and is timed to where it ends.
  ({DateTime? until, bool stopped})? _readHead;

  /// Restored Antigravity swarm snapshot for history pagination: cached on
  /// first discovery so [loadEarlier] interleaves earlier pages' board posts
  /// and populates earlier worker cards in place.
  SwarmSnapshot? _restoredSwarm;

  /// Whether at least one live `swarm_update` has already arrived in this
  /// kernel instance, so the resumed-session fallback only evaluates the first
  /// live snapshot.
  bool _liveSwarmSeen = false;

  /// UTC timestamp of the first user turn sent in this kernel instance, used
  /// to distinguish pre-existing swarm history from a swarm newly started
  /// after resuming a conversation.
  DateTime? _firstSentAt;

  /// Earliest entry UTC timestamp loaded so far, used as the upper bound when
  /// interleaving swarm board posts into an earlier page.
  DateTime? _replayedEarliestUtc;

  /// Swarm board post sequences and worker card ids already emitted across
  /// replayed history pages, preventing duplicates across page boundaries.
  final Set<int> _replayedSwarmSeqs = {};
  final Set<String> _replayedSwarmWorkers = {};

  /// Ordered `(promptId, kernelId)` history of turns observed (replayed or
  /// sent) in this conversation, oldest first: detects live kernel switches
  /// and restores the prior kernel on rewind.
  final List<({String promptId, String kernelId})> _turnKernels = [];

  /// Fallback kernel when a replayed page had assistant entries before any
  /// prompt (mid-turn page cut) and no prompt turns after them.
  String? _initialKernel;

  /// Earliest loaded prompt whose kernel is known (when that page began at a
  /// turn boundary), so [loadEarlier] emits a [KernelSwitchItem] across page
  /// boundaries.
  ({String promptId, String kernelId})? _headKernel;

  /// Writes wait on this: for the process to be ready, and for a rewind to
  /// land before the message that follows it.
  Future<void> _writes = Future.value();

  KernelHealth _health = KernelHealth.idle;
  String? _sessionId;
  bool _disposed = false;

  /// Whether the CLI says it is at work (`session_state_changed`): from a
  /// turn's start until, its `result` sent, nothing it queued follows.
  bool _cliWorking = false;

  /// Out of view, but busy when asked to free the process: freed once the
  /// CLI says it is idle.
  bool _releaseWanted = false;

  /// Idle auto-release timeout for a running CLI process with no active turn,
  /// pending permission, background task, or scheduled job (#1608).
  @visibleForTesting
  static Duration idleReleaseTimeout = const Duration(minutes: 5);

  /// Fires [release] once a running CLI process stays idle for
  /// [idleReleaseTimeout] even if no view called `detach()`.
  Timer? _idleReleaseTimer;

  /// What the session scheduled itself, which only a running process keeps.
  final _scheduled = ScheduledJobs();

  String? _turn;
  bool _turnUnprompted = false;
  bool _turnError = false;
  String? _turnContinuesId;
  String? _lastPromptTurnId;
  Duration? _lastPromptWorked;
  TurnUsage? _lastPromptUsage;
  bool _pendingTaskNotification = false;

  /// When [_turn] began, to time it if the CLI does not.
  DateTime? _turnStarted;
  final Map<String, KernelTurn> _sent = {};
  final Set<String> _queued = {};
  int _rewindingCount = 0;

  /// Turns stopped here: the CLI's word that it took one up (sent just
  /// before, it may not have yet) does not start it again.
  final Set<String> _stoppedTurns = {};
  final Map<String, _Permission> _permissions = {};
  String? _pendingTitle;

  /// The names sent, until the CLI tells them back: not renames of its
  /// own (see [SessionRenamed]).
  final List<String> _sentTitles = [];

  // What the CLI offers and has in effect. The catalog of the last session
  // to start stands in until this one's arrives; before any has this run,
  // Claude Code's own models as [modelCache] kept them.
  static _Catalog? _last;
  static _Catalog get _lastCatalog => _last ??= _Catalog(models: _keptModels());
  static set _lastCatalog(_Catalog catalog) => _last = catalog;
  _Catalog _catalog = _lastCatalog;

  /// Where Claude Code's own models are kept between runs (main.dart sets
  /// it), so the picker lists them while every session is on a provider's:
  /// as it last listed them, set up as the user has it.
  static GlobalStorage? get modelCache => _modelCache;
  static set modelCache(GlobalStorage? storage) {
    _modelCache = storage;
    _last = null;
    _modelCacheFingerprint = null;
    _modelsFreshThisRun = false;
    _modelRefreshWanted = false;
    _modelCacheEpoch++;
    _modelProbe = null;
  }

  static GlobalStorage? _modelCache;
  static const modelCacheKey = 'claudeCode.models';
  static const modelCacheFingerprintKey = 'claudeCode.modelsFingerprint';
  static String? _modelCacheFingerprint;
  static bool _modelsFreshThisRun = false;
  static bool _modelRefreshWanted = false;
  static int _modelCacheEpoch = 0;
  static Future<void>? _modelProbe;

  /// Where what each turn took and spent is kept (main.dart sets it), for
  /// its footer to show again when the session is opened later; none
  /// kept when null. This machine's sessions only.
  static TurnStats? turnStats;

  /// Where a skill run from a slash command is read as it goes (main.dart
  /// sets it); not read, shown once done, when null (see [ForkedRuns]).
  static ForkedRuns? forkedRuns;

  /// The runs read as they go, by their messages' parent.
  final Map<String, ForkedRun> _followedRuns = {};

  /// The environment the CLI last started with, besides the machine's:
  /// where it keeps its sessions may be in it.
  Map<String, String>? _launchEnv;

  /// Reads the run [command] as it goes: this machine's sessions only.
  void _followForked(String command) {
    final runs = forkedRuns;
    final session = _sessionId;
    if (runs == null || session == null || _remoteHost != null) return;
    _followedRuns.remove(command)?.cancel();
    _followedRuns[command] = runs.watch(
      cwd: _cwd,
      sessionId: session,
      env: _launchEnv,
      onLine: (line) {
        if (!_disposed) _translator.forkedLine(command, line);
      },
    );
  }

  void _forkedEnded(String command) => _followedRuns.remove(command)?.finish();

  void _stopFollowing() {
    for (final run in _followedRuns.values) {
      run.cancel();
    }
    _followedRuns.clear();
  }

  /// [turnStats] for this session's history: none for a remote one's.
  TurnStats? get _turnStats => _remoteHost == null ? turnStats : null;

  /// What the kept session's turns took and spent, by prompt.
  Future<Map<String, TurnRecord>> _keptTurns(SessionRecord session) async {
    try {
      return await _turnStats?.read(session.id) ?? const {};
    } on Object {
      return const {};
    }
  }

  /// The models [modelCache] kept, as the CLI listed them.
  static List<_ModelInfo> _keptModels() {
    final raw = [
      for (final entry
          in _modelCache?.get<List<Object?>>(modelCacheKey) ?? const [])
        if (entry is Map && entry['value'] is String)
          entry.cast<Object?, Object?>(),
    ];
    return [
      for (final entry in _withoutDuplicateCustomModels(raw))
        _ModelInfo.from(entry.cast<String, Object?>()),
    ];
  }

  static bool _isSyntheticCustom(Map<Object?, Object?> raw) =>
      raw['description'] == 'Custom model' &&
      raw['value'] is String &&
      !_isLong(raw['value'] as String);

  /// Drops synthetic `Custom model` fallback entries appended by the CLI for an
  /// unrecognized bare `--model` flag when a real entry (e.g. `[1m]`) with the
  /// same base ID is already present.
  static List<Map<Object?, Object?>> _withoutDuplicateCustomModels(
    List<Map<Object?, Object?>> models,
  ) {
    final realBases = {
      for (final raw in models)
        if (!_isSyntheticCustom(raw) && raw['value'] is String)
          _baseOf(raw['value'] as String),
    };
    return [
      for (final raw in models)
        if (!(_isSyntheticCustom(raw) &&
            raw['value'] is String &&
            realBases.contains(_baseOf(raw['value'] as String))))
          raw,
    ];
  }

  /// Keeps [models] (the CLI's own, as listed) in [modelCache], when they
  /// changed, recording the latest settings fingerprint alongside them.
  static Future<void> _keepModels(List<Map<Object?, Object?>> models) async {
    _modelsFreshThisRun = true;
    final storage = _modelCache;
    if (storage == null) return;
    final kept = storage.get<List<Object?>>(modelCacheKey);
    if (kept == null || jsonEncode(kept) != jsonEncode(models)) {
      try {
        await storage.set(modelCacheKey, models);
      } on Object catch (error) {
        debugPrint('$modelCacheKey not kept: $error');
      }
    }
    final fingerprint = _modelCacheFingerprint;
    if (fingerprint != null &&
        storage.get<String>(modelCacheFingerprintKey) != fingerprint) {
      try {
        await storage.set(modelCacheFingerprintKey, fingerprint);
      } on Object catch (error) {
        debugPrint('$modelCacheFingerprintKey not kept: $error');
      }
    }
  }

  /// Synchronizes the cached Claude Code model list with [fingerprint] (from
  /// `~/.claude/settings.json` and the process environment).
  ///
  /// When the fingerprint changed, or [forceInvalidate] is true (e.g. after
  /// Restore Defaults), drops the stale `claudeCode.models` cache, clears the
  /// in-memory catalog on local sessions, releases idle local builtin CLI
  /// processes so they pick up the updated settings, and optionally triggers a
  /// lightweight background `initialize` probe to repopulate the picker.
  static Future<void> syncModelCache({
    required String fingerprint,
    bool forceInvalidate = false,
    bool refresh = true,
  }) async {
    _modelCacheFingerprint = fingerprint;
    final storage = _modelCache;
    final keptFingerprint = storage?.get<String>(modelCacheFingerprintKey);
    final keptModels = storage?.get<List<Object?>>(modelCacheKey);
    final hasKeptModels = keptModels != null && keptModels.isNotEmpty;

    final mismatch = keptFingerprint != fingerprint;
    final legacyAlreadyFresh = keptFingerprint == null && _modelsFreshThisRun;
    final shouldInvalidate =
        forceInvalidate || (mismatch && !legacyAlreadyFresh);

    if (shouldInvalidate) {
      _modelCacheEpoch++;
      _modelsFreshThisRun = false;
      _last = null;
      if (storage != null) {
        try {
          await storage.set(modelCacheKey, null);
          await storage.set(modelCacheFingerprintKey, fingerprint);
        } on Object catch (error) {
          debugPrint('$modelCacheKey not cleared: $error');
        }
      }
      for (final kernel in List.of(_live)) {
        if (kernel._disposed || kernel._remoteHost != null) continue;
        kernel._catalog = kernel._catalog.copyWith(models: const []);
        kernel._fallback = null;
        if (kernel._transport != null && kernel._launchedProvider.isEmpty) {
          kernel.release();
        }
        kernel.emitInfoChanged();
      }
      if (refresh) {
        _modelRefreshWanted = true;
        unawaited(refreshBuiltinModels());
      }
      return;
    }

    if (storage != null && keptFingerprint != fingerprint) {
      try {
        await storage.set(modelCacheFingerprintKey, fingerprint);
      } on Object catch (error) {
        debugPrint('$modelCacheFingerprintKey not kept: $error');
      }
    }
    if (!hasKeptModels && !_modelsFreshThisRun && refresh) {
      _modelRefreshWanted = true;
      unawaited(refreshBuiltinModels());
    }
  }

  /// Probes Claude Code's `initialize` once with `persist: false` to refresh
  /// its own model catalog without starting a conversation or sending a model
  /// call. No-op when no local session offers the builtin Claude Code upstream.
  static Future<void> refreshBuiltinModels() {
    if (_modelProbe case final active?) return active;
    final host = _live
        .where(
          (kernel) =>
              !kernel._disposed &&
              kernel._remoteHost == null &&
              kernel._builtinOffered,
        )
        .firstOrNull;
    if (host == null) return Future<void>.value();
    _modelRefreshWanted = false;
    final epoch = _modelCacheEpoch;
    final probe = _probeBuiltinModels(host, epoch);
    _modelProbe = probe;
    return probe.whenComplete(() {
      if (identical(_modelProbe, probe)) _modelProbe = null;
    });
  }

  static Future<void> _probeBuiltinModels(
    ClaudeCodeKernel host,
    int epoch,
  ) async {
    ClaudeCodeTransport? transport;
    StreamSubscription<Map<String, Object?>>? subscription;
    try {
      transport = await host._start(
        ClaudeLaunch(cwd: host._cwd, permissionMode: 'default', persist: false),
      );
      final control = ControlChannel(transport.write);
      subscription = transport.messages.listen((message) {
        if (message['type'] == ClaudeExit.type) control.failAll('exited');
        control.receive(message);
      });
      final response = await control.request('initialize', {
        'promptSuggestions': false,
      }, const Duration(seconds: 30));
      if (epoch != _modelCacheEpoch) return;
      final listed = _withoutDuplicateCustomModels([
        for (final raw in response['models'] as List? ?? const [])
          if (raw is Map) raw.cast<Object?, Object?>(),
      ]);
      if (listed.isEmpty) return;
      await _keepModels(listed);
      final models = [
        for (final raw in listed) _ModelInfo.from(raw.cast<String, Object?>()),
      ];
      _lastCatalog = _lastCatalog.copyWith(models: models);
      for (final kernel in List.of(_live)) {
        if (kernel._disposed || kernel._remoteHost != null) continue;
        kernel._catalog = kernel._catalog.copyWith(models: models);
        kernel.emitInfoChanged();
      }
    } on Object {
      // Unreachable or unauthenticated CLI: leave the picker on its Default
      // fallback until a session starts on it.
    } finally {
      if (subscription != null) unawaited(subscription.cancel());
      transport?.close();
    }
  }

  /// The model asked for, as the CLI names it (e.g. `opus[1m]`), or a
  /// provider's ([modelRef]). When Claude Code as set up here is not offered
  /// (BaoCode's own core, or hidden in Settings → Models / Settings → SSH),
  /// anything not resolving to an offered upstream falls back as the picker
  /// shows it: to the first offered upstream's model.
  String? get _model {
    final picked = _pickedModel;
    if (_resolveCustom(picked) != null) return picked;
    if (_resolvePlugin(picked) != null) return picked;
    if (parsePluginModelRef(picked) != null) {
      return _builtinOffered ? null : _firstModel ?? _firstPluginModel;
    }
    if (_builtinOffered) return picked;
    return _firstModel ??
        _firstPluginModel ??
        (_builtinAvailable ? picked : null);
  }

  set _model(String? model) => _pickedModel = model;
  String? _pickedModel;

  /// The provider's model the process was started on, which its
  /// environment names for each of Claude Code's own (`ANTHROPIC_MODEL`,
  /// `ANTHROPIC_DEFAULT_OPUS_MODEL`): whatever it was switched to since,
  /// one removed leaves it no use (see [_providersChanged]).
  String? _launchedModel;

  /// What the process was started on: [_providerKey] then. A provider
  /// is taken up only at start, so another is by a restart (see
  /// [_applyWindow]).
  String _launchedProvider = '';
  String? _reportedModel;

  /// The model the CLI answers on in the picked one's place (its id, e.g.
  /// `claude-opus-4-8`), since the picked one's safeguards flagged a
  /// message: until a model is picked again.
  String? _fallback;

  /// Whether the CLI sends a queued message now on its own (an interrupt
  /// with `send_now`), sparing the tasks in the background, as its init
  /// says (`interrupt_send_now_v1`).
  bool _sendsNow = false;

  /// Whether a message marked `now` and typed by the user moves what the turn
  /// waits on to the background, as the version in its init says (2.1.287 on:
  /// no capability names it).
  bool _handsOver = false;

  static bool _versionHandsOver(String version) {
    final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version);
    if (match == null) return false;
    final major = int.tryParse(match[1]!);
    final minor = int.tryParse(match[2]!);
    final patch = int.tryParse(match[3]!);
    if (major == null || minor == null || patch == null) return false;
    if (major != 2) return major > 2;
    return minor != 1 ? minor > 1 : patch >= 287;
  }

  /// Whether a plain `interrupt` stops only the running turn and leaves
  /// background tasks running, as its init says
  /// (`interrupt_spares_background_v1`).
  bool _interruptSparesBackground = false;

  /// When the usage limit the last turn hit resets (see
  /// [ReportsUsageLimit]): the account's own plan's, or every ChatGPT
  /// account of a provider out of quota; another provider's limits are
  /// its own.
  DateTime? _limitResetsAt;

  /// Whose limit [_limitResetsAt] is: '' the plan's, else the provider's
  /// ([_providerKey]) whose accounts are out of quota.
  String _limitOn = '';
  // What the agent does (Agent, Ask, Plan) and how its actions are
  // approved, picked apart: the CLI runs the approvals as they are, but in
  // Plan, which is a permission mode of its own (see _cliMode). Ask is only
  // said to the model.
  String _work = 'agent';
  String _approval = 'default';

  /// The last message went out in Ask: the next one, out of it, says so.
  bool _inAsk = false;

  /// The permission mode the CLI was last told, or last reported.
  String _cliMode = 'default';

  /// Whether the CLI was last told to leave Plan's commands to the auto
  /// mode classifier (`useAutoModeDuringPlan`).
  bool? _planReviewed;

  /// The effort asked for, and the one the CLI has in effect (it may
  /// step down one the model does not take).
  String? _effort;
  String? _appliedEffort;

  /// The context the conversation may fill before it is compacted, as
  /// picked (the CLI's `autoCompactWindow`); null to leave the CLI's own.
  int? _window;

  /// Each model's last choices, restored when switching back to it.
  final Map<String, String> _pickedEfforts = {};
  final Map<String, int> _pickedWindows = {};
  final Map<String, String> _pickedPluginContexts = {};
  final Map<String, bool> _pickedFast = {};
  final Map<String, String> _pickedPluginFast = {};

  /// The [_window] the process was started with: the CLI takes it only
  /// at start, so another is taken up by a restart (see [_applyWindow]).
  int? _launchedWindow;

  /// The most output tokens the process was started with, as the model
  /// asked for them (null for the model's own default): the CLI takes it
  /// only at start, so another is taken up by a restart (see [_applyWindow]).
  int? _launchedMaxOutputTokens;

  /// The SDK MCP tool names offered to [_cwd] when the process was started:
  /// agents cache `tools/list` at launch, so drift restarts while idle.
  Set<String>? _launchedSdkTools;

  static const _maxSdkToolsLaunchRetries = 2;

  /// What the process was started with, its flag settings' permission
  /// rules sent again with the [ExtensionSwitches] as they change.
  ClaudeLaunch? _launched;

  /// The [ExtensionSwitches] the process has: at start, then each change
  /// sent ([_applySwitches]).
  ExtensionSwitches _appliedSwitches = ExtensionSwitches.none;

  /// The context window, as the CLI reports it: the smaller of the
  /// model's and [_window].
  int _contextWindow = 200000;
  bool _contextReported = false;

  /// The window last emitted in [UsageReported]; null before any.
  int? _reportedWindow;

  /// What filled the context as last counted (`get_context_usage`): the
  /// Claude plan's calls' makeup, which no proxy sees.
  ContextDetail? _contextDetail;

  /// What the CLI last counted in the context, by part: told again,
  /// scaled, as the model tells what its context comes to.
  ({int total, List<ContextSegment> segments})? _counted;

  /// What the context comes to as the model told it: its last request's
  /// input and output. The CLI's count is its own estimate for a model
  /// behind the proxy (images' base64 as text, once). Null with none
  /// since the context changed (compacted, rewound) or a result recalibrated it.
  int? _toldContext;

  /// The tool calls' results in the context, counted here: Claude Code's
  /// breakdown counts an image's base64 as text. Known ([_resultsKnown])
  /// for a new conversation, and for a resumed one once read from its
  /// start or its last compaction.
  var _results = ToolResultTally();
  late bool _resultsKnown = _context.resume == null;

  /// Reading the whole session for [_results]: the latest, given up on
  /// as another starts or the context changes under it.
  int _resultsReading = 0;
  ClaudeHistoryReader? _readHistory;

  /// [_contextDetail], its tool calls' results as counted here.
  ContextDetail? get _shownDetail => switch (_contextDetail) {
    final detail? when _resultsKnown => detail.withToolResults(_results.byTool),
    final detail => detail,
  };

  double? _cost;
  bool _resumedLaunch = false;

  /// The conversation's requests to the model, by their message's id, and
  /// how the cache took their input: from the session's file when resumed
  /// (turns in the terminal's CLI too), then as they come.
  final Map<String, CacheTokens> _requests = {};
  String? _lastRequest;

  /// The models whose replies said what the cache took: Claude's always,
  /// a provider's through the proxy only when it does (and then only when
  /// its cache was used). The cache is not shown for the others, as all
  /// uncached would be a guess.
  final Set<String?> _cachingModels = {};
  String? _lastModel;

  // The account's limits are the same in every session: the last any of
  // them was told, shown in all of them.
  static List<RateLimitWindow> _limits = const [];
  static final Set<ClaudeCodeKernel> _live = {};
  List<McpServer>? _servers;

  // --- Lifecycle ------------------------------------------------------------------

  @override
  bool get exposesSdkTools => true;

  @override
  KernelHealth get health => _health;

  @override
  String? get sessionId => _sessionId;

  @override
  Future<void> get stopped => _stopped;
  Future<void> _stopped = Future.value();

  void _setHealth(KernelHealth health) {
    _health = health;
    emitInfoChanged();
  }

  bool get _running =>
      _control != null && _health.status == KernelHealthStatus.ready;

  String get _cwd => _context.cwd ?? _context.resume?.cwd ?? '.';

  /// The workspace [_cwd] is the folder of, as it is at this launch.
  KernelWorkspace? get _workspace => _context.workspace?.call();

  /// When the messages sent while it works are taken up: as its workspace
  /// would have them, else as the user set.
  QueuedMessages get _queuedMessages =>
      _workspace?.queuedMessages ?? QueuedMessages.current();

  /// Monotonic generation incremented in [_teardown] so an in-flight [_launch]
  /// cancelled by `release(force: true)` or [dispose] closes its late transport
  /// and never attaches stale state or overwrites [KernelHealth.idle].
  int _launchGeneration = 0;

  /// Starts the process, if not yet, and waits until it is ready.
  Future<void> _ensureStarted() {
    if (_disposed) return Future.error(StateError('disposed'));
    if (_running) return Future.value();
    _cancelIdleReleaseTimer();
    if (_starting case final active?) return active;
    final launchGen = _launchGeneration;
    late final Future<void> run;
    run = _launch(launchGen: launchGen).whenComplete(() {
      if (identical(_starting, run)) _starting = null;
      // Out of view while it started: freed now, unless a message sent
      // meanwhile has it at work.
      if (_releaseWanted) {
        release();
      } else {
        _syncIdleReleaseTimer();
      }
    });
    return _starting = run;
  }

  /// What a process started now is on: the provider, the model as it is
  /// asked for, the effort, the context window, and any output cap. A model
  /// of a provider gone falls back to the CLI's.
  ({
    String provider,
    String? model,
    String? effort,
    int? window,
    int? maxOutput,
  })
  get _launchTarget {
    if (_plugin case (:final record, :final modelId)) {
      return (
        provider: _providerKey,
        model: modelId == pluginDefaultModelId ? null : modelId,
        effort: _pluginEffortFor(record.id, modelId),
        window: _pluginAutocompactFor(record.id, modelId),
        maxOutput: null,
      );
    }
    final custom = _custom;
    final effort = switch (custom) {
      (_, final info) => _effortFor(info),
      null => _effort,
    };
    return (
      provider: _providerKey,
      model: switch (custom) {
        (final provider, final info) => requestedModel(
          provider,
          info,
          effort: effort,
          fast: _pickedFast[_model] ?? false,
        ),
        null when parseModelRef(_model) != null => null,
        null => _launchModel,
      },
      effort: effort,
      window: _autocompact,
      maxOutput: _maxOutputTokens,
    );
  }

  Future<void> _launch({int sdkToolsRetries = 0, int? launchGen}) async {
    final gen = launchGen ?? _launchGeneration;
    bool stale() => _disposed || _launchGeneration != gen;
    await _history;
    if (stale()) return;
    // One process at a time on a session: the last one, if restarted.
    await _stopped;
    if (stale()) return;
    _setHealth(const KernelHealth(KernelHealthStatus.starting));
    try {
      final pluginManager = KernelPluginManager.current;
      if (pluginManager != null && !pluginManager.initialized) {
        final picked = _providers.remapLegacyModelRef(_pickedModel);
        final wantsPlugin =
            parsePluginModelRef(picked) != null ||
            (!_builtinOffered &&
                _firstModel == null &&
                _resolveCustom(picked) == null);
        if (wantsPlugin) {
          await pluginManager.ready;
          if (stale()) return;
        }
      }
      // On a provider of the user's: its model as it is asked for, the
      // environment that points Claude Code at it, and compaction within
      // the model's window.
      final custom = _custom;
      final plugin = _plugin;
      final target = _launchTarget;
      final (:model, :effort, provider: _, window: _, maxOutput: _) = target;
      // Through the proxy, the effort goes with the model's name; to
      // Anthropic's API, as Claude Code's own, if it is one of its.
      final direct =
          plugin == null &&
          (custom == null || !custom.$1.protocolOf(custom.$2).proxied);
      Map<String, String>? env;
      if ((custom, model) case ((final provider, _), final model?)
          when plugin == null) {
        try {
          env = {
            // The window picked, as the model's own: else the CLI holds
            // the conversation to 200K. The provider's env may say else.
            ClaudeModelVariables.maxContextTokens: '${_autocompact!}',
            ...await _providerEnvironment(provider, model),
          };
        } on Object catch (error) {
          throw ClaudeUnavailable(
            '${provider.name} could not be set up',
            detail: '$error',
          );
        }
        if (stale()) return;
      }
      final workspace = _workspace;
      final parentSessionId = workspace?.parentSessionId?.trim();
      final effectiveParentSessionId =
          (parentSessionId != null && parentSessionId.isNotEmpty)
          ? parentSessionId
          : null;
      final workerName = workspace?.workerName?.trim();
      final effectiveWorkerName = (workerName != null && workerName.isNotEmpty)
          ? workerName
          : null;
      final isResumed = _sessionId != null && _sessionId!.isNotEmpty;
      _resumedLaunch = isResumed;
      if (env != null && custom != null) {
        env = withUsageScopeHeaders(
          env,
          providerId: custom.$1.id,
          parentSessionId: effectiveParentSessionId,
          sessionId: _sessionId,
          workerName: effectiveWorkerName,
        );
      }
      _launchedProvider = target.provider;
      _launchedModel = custom != null ? _model : null;
      _modelRefused = false;
      _launchedWindow = _autocompact;
      _launchedMaxOutputTokens = target.maxOutput;
      // Counted again by the CLI it starts: until then, the window it has.
      _contextReported = false;
      _appliedSwitches = ExtensionSwitches.current();
      final launchedSdkTools = _launchedSdkTools =
          ClaudeSdkTools.offeredToolNamesFor(_cwd);
      final sdkServers = launchedSdkTools.isNotEmpty
          ? const [ClaudeSdkTools.server]
          : const <String>[];
      _launchEnv = env;
      final launchDirs = <String>[
        ...?workspace?.folders,
        ...?workspace?.reaches,
      ];
      final transport = await _start(
        _launched = ClaudeLaunch(
          cwd: _cwd,
          sdkServers: sdkServers,
          resume: _sessionId,
          model: model,
          // Plan is entered once started.
          permissionMode: _cliMode = _cliApproval,
          autoModeDuringPlan: _planReviewed = _reviewsPlan,
          effort:
              plugin != null ||
                  (direct && (custom == null || _cliEfforts.contains(effort)))
              ? effort
              : null,
          fast: plugin != null
              ? _pluginLaunchFastFor(plugin.record.id, plugin.modelId)
              : null,
          thinking:
              plugin == null && custom != null && direct && effort == 'none'
              ? false
              : null,
          autocompact: plugin != null
              ? _pluginAutocompactFor(plugin.record.id, plugin.modelId)
              : _autocompact,
          switches: _appliedSwitches,
          attribution: CommitAttribution.current(),
          env: plugin != null ? null : env,
          // Antigravity's models on BaoCode's own core alone: the session's,
          // or those its roles pick (a subagent's).
          builtinCore:
              plugin == null &&
              custom != null &&
              _providers.builtinCoreOnly(custom.$1),
          pluginId: plugin?.record.id,
          directories: launchDirs,
          folderInstructions: workspace?.folders.isNotEmpty ?? false,
          // Long pastes are kept on this machine: only its agent reads them.
          // A remote one's reads the files of this machine's copied there.
          readable: RemoteLocation.isRemote(_cwd)
              ? RemoteDrops.folders
              : [?PasteStore.directory],
          instructions: workspace?.instructions,
          ownPrompt: workspace?.ownPrompt ?? false,
          approvesAll: workspace?.approvesAll ?? false,
          noQuestions: workspace?.noQuestions ?? false,
          tools: workspace?.tools,
          userServers: workspace?.userServers ?? false,
          allowed: workspace?.allowedTools ?? const [],
          disallowedTools: workspace?.disallowedTools ?? const [],
          models: switch (custom) {
            (final provider, _) => _requestedModels(provider),
            null => const [],
          },
          additionalModels: switch (custom) {
            (final provider, _)
                when isModelProxyUrl(
                  env?[ClaudeModelVariables.baseUrl],
                  provider.id,
                ) =>
              _providers.proxyModelRefs,
            _ => const [],
          },
        ),
      );
      if (stale()) {
        transport.close();
        return;
      }
      _transport = transport;
      // Share the request merger; custom providers record their calls already.
      _usage = switch (plugin) {
        // Claude-stream plugins (such as Antigravity) bypass the local proxy:
        // record turn, subagent, and swarm worker calls directly.
        (:final record, modelId: final selectedModel)
            when record.id == 'antigravity' ||
                record.manifest.protocolMode ==
                    KernelPluginManifest.claudeStreamProtocolMode =>
          AgyUsageMeter(
            record: (call, {trace}) => UsageLedger.current.record(call),
            session: () => _sessionId,
            parentSessionId: effectiveParentSessionId,
            workerName: effectiveWorkerName,
            provider: record.id,
            providerName: record.manifest.label,
            protocol: record.id == 'antigravity' ? 'agy' : 'claude-stream',
            initialModel: selectedModel == pluginDefaultModelId
                ? null
                : selectedModel,
            fallbackModel: record.id == 'antigravity'
                ? 'antigravity'
                : record.id,
            recordEmptyFailures: record.id == 'antigravity',
            resumedSession: isResumed,
            effort: effort,
          ),
        // Events-mode plugins (native ACP and custom CLI plugins) also bypass
        // the local proxy: record one call per turn from `result` without
        // double-counting `assistant` / `stream_event` messages.
        (:final record, modelId: final selectedModel) => AgyUsageMeter(
          record: (call, {trace}) => UsageLedger.current.record(call),
          session: () => _sessionId,
          parentSessionId: effectiveParentSessionId,
          workerName: effectiveWorkerName,
          provider: record.id,
          providerName: record.manifest.label,
          protocol: 'plugin',
          initialModel: selectedModel == pluginDefaultModelId
              ? null
              : selectedModel,
          fallbackModel: record.id,
          recordEmptyFailures: false,
          resumedSession: isResumed,
          effort: effort,
        ),
        null when custom == null => ClaudeUsageMeter(
          record: (call, {trace}) =>
              UsageLedger.current.record(call, trace: trace),
          tracing: () => UsageLedger.current.trace,
          underway: (key, progress) => progress == null
              ? UsageLedger.current.end(key)
              : UsageLedger.current.begin(key, progress),
          makeup: () => _shownDetail,
          session: () => _sessionId,
          parentSessionId: effectiveParentSessionId,
          workerName: effectiveWorkerName,
          providerName: 'Claude Code',
          quota: () => _quota,
        ),
        // Its provider records its calls already, through the proxy.
        _ => ClaudeUsageMeter(
          record: (call, {trace}) {},
          session: () => _sessionId,
          parentSessionId: effectiveParentSessionId,
          workerName: effectiveWorkerName,
        ),
      };
      // If a turn already began before launch finished (cold start or switch),
      // arm the freshly created meter so the first turn's result is recorded.
      if (_turn != null) _usage?.requested();
      final control = _control = ControlChannel(transport.write);
      _subscription = transport.messages.listen(_receive);
      _applyInitialize(
        await control.request('initialize', {
          // The app's own, in the agent's replies (ReplySuggestions): none
          // of the CLI's, each a request of its own.
          'promptSuggestions': false,
          if (sdkServers.isNotEmpty) 'sdkMcpServers': sdkServers,
          if (_editWatch != null || SessionTools.orchestratorBridge != null)
            'hooks': _editHooks,
        }),
      );
      if (stale() || !identical(_control, control)) return;
      String? lastInitMode;
      while (_mode != _cliMode && _mode != lastInitMode) {
        final targetMode = _mode;
        final epoch = _modeEpoch;
        lastInitMode = targetMode;
        final previous = _cliMode;
        _cliMode = targetMode;
        try {
          final response = await control.request('set_permission_mode', {
            'mode': targetMode,
          });
          if (!identical(_control, control) || stale()) return;
          if (epoch == _modeEpoch) {
            if (response['mode'] case final String reported) {
              _reported(reported);
            }
          }
        } on Object {
          if (identical(_control, control) && _cliMode == targetMode) {
            _cliMode = previous;
          }
          rethrow;
        }
      }
      // Another model picked or SDK MCP tools changed as it started (back in
      // view, or entering Orchestrator mode during prepare): nothing was said
      // to it yet, so it starts again on the new setup.
      final sdkToolsChanged = !setEquals(
        ClaudeSdkTools.offeredToolNamesFor(_cwd),
        launchedSdkTools,
      );
      final sdkToolsDrifted =
          sdkToolsRetries < _maxSdkToolsLaunchRetries && sdkToolsChanged;
      if (_launchTarget != target || sdkToolsDrifted) {
        _teardown();
        return await _launch(
          sdkToolsRetries: sdkToolsDrifted
              ? sdkToolsRetries + 1
              : sdkToolsRetries,
          launchGen: _launchGeneration,
        );
      }
      _setHealth(KernelHealth.ready);
      _syncIdleReleaseTimer();
      // Re-sync any mode switch that happened while startup completed.
      if (_mode != _cliMode) {
        await _enqueueModeSync();
        if (!identical(_control, control) || stale()) return;
      }
      // Switched since it was started.
      _applySwitches();
      _syncGoal();
      final window = _window;
      _change([
        // A 1M variant, if its model has one, to fill past 200K.
        if ((window, custom == null && plugin == null ? _currentModel : null)
            case (final window?, final current?))
          ?_modelChange(
            (_models[_baseOf(current.value)] ?? const [])
                .where((v) => v.long == window > _windows['200k']!)
                .firstOrNull
                ?.value,
          ),
      ]);
      // The CLI builds its file index on the first lookup: start it now,
      // so `@` finds files by the time the user types it.
      if (plugin == null) _tell('file_suggestions', {'query': ''});
      if (_pendingTitle case final title?) {
        _pendingTitle = null;
        _sentTitles.add(title);
        // Waited on: a process freed as soon as it is ready (out of view
        // by then) would end before it took the title.
        await control
            .request('rename_session', {'title': title, 'source': 'host'})
            .catchError((_) => const <String, Object?>{});
        if (stale() || !identical(_control, control)) return;
      }
      _syncContextWindow();
    } on ClaudeUnavailable catch (error) {
      if (stale()) return;
      _fail(
        error.message,
        error.detail,
        missingFolder: switch (error) {
          ClaudeFolderGone(:final folder) => folder,
          _ => null,
        },
        noModel: error is ClaudeNoModel,
      );
      rethrow;
    } on ControlError catch (error) {
      if (stale()) return;
      // Too old: a newer one, if there is one, started in its place.
      if (_tooOldExit case (final executable, final stderr)?) {
        _tooOldExit = null;
        if (!stale() && await _rejectTooOld!(_cwd, executable)) {
          if (stale()) return;
          return _launch(launchGen: _launchGeneration);
        }
        _failExit(stderr, executable);
      }
      final pluginId = _launched?.pluginId;
      // Exited while starting: what it said is kept (see _exited).
      if (_health.status != KernelHealthStatus.failed) {
        final name = switch (pluginId) {
          final pid? => _pluginLabel(pid),
          null => 'Claude Code',
        };
        _fail('$name did not start', '$error');
      }
      rethrow;
    }
  }

  void _fail(
    String message,
    String? detail, {
    String? missingFolder,
    bool noModel = false,
  }) {
    _teardown();
    _setHealth(
      KernelHealth(
        KernelHealthStatus.failed,
        message: message,
        detail: detail,
        missingFolder: missingFolder,
        noModel: noModel,
      ),
    );
  }

  void _clearCancelWatchdog() {
    _cancelWatchdog?.cancel();
    _cancelWatchdog = null;
    _cancelWatchdogTurnId = null;
  }

  void _teardown({bool cancelLaunch = false}) {
    if (cancelLaunch) {
      _launchGeneration++;
      _starting = null;
    }
    _clearCancelWatchdog();
    _usage?.close();
    _usage = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _control?.failAll('Claude Code stopped');
    _control = null;
    if (_transport case final transport?) {
      // A process that will not end is not waited on for ever.
      _stopped = transport.exited.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      transport.close();
    }
    _transport = null;
    _modeSync = null;
    _launchedSdkTools = null;
    _sendsNow = false;
    _handsOver = false;
    _cuttingIn.clear();
    _interruptSparesBackground = false;
    _cliWorking = false;
    _releaseWanted = false;
    _cancelIdleReleaseTimer();
    _scheduled.clear();
  }

  /// Writes still waiting for the CLI. A provider switch can resubmit an id.
  final Map<String, Object> _pendingWrites = {};

  void _whenReady(String turn, void Function(ClaudeCodeTransport) write) {
    final token = Object();
    _pendingWrites[turn] = token;
    bool current() =>
        !_disposed &&
        _pendingWrites[turn] == token &&
        (_turn == turn || _queued.contains(turn));
    _writes = _writes
        .then((_) async {
          if (current()) await _ensureStarted();
          if (current() && _running) await _enqueueModeSync();
        })
        .then((_) {
          if (!current()) return;
          if (_transport case final transport?) write(transport);
        })
        .catchError((Object error) {
          if (!current()) return;
          if (_transport == null) _holdPendingQueue();
          if (_turn == turn) {
            if (_transport == null &&
                _turnKernels.isNotEmpty &&
                _turnKernels.last.promptId == turn) {
              _turnKernels.removeLast();
            }
            emit(
              ItemUpserted(
                nextSeq,
                'error:$turn',
                NoticeItem(NoticeKind.error, _health.message ?? '$error'),
              ),
            );
            _endTurn(interrupted: true);
          }
        })
        .whenComplete(() {
          if (_pendingWrites[turn] == token) _pendingWrites.remove(turn);
        });
  }

  /// Moves queued prompts into the composer's held state after a failed
  /// startup, explicit stop, or abnormal turn end (429/rate-limit, API error,
  /// execution failure, or unexpected exit) so they do not cut ahead of
  /// letting the user inspect or retry the interrupted turn (#1780, #1801).
  void _holdQueuedAfterError() {
    final inFlight = <String>[];
    for (final id in _queued.toList()) {
      if (_pendingWrites.containsKey(id) || _held.containsKey(id)) {
        _pendingWrites.remove(id);
        _held.remove(id);
        _queued.remove(id);
        emit(
          ItemRemoved(
            nextSeq,
            id,
            hold: switch (_sent[id]) {
              final turn? => _sentItem(turn),
              null => null,
            },
          ),
        );
      } else if (!_holdingOnError.containsKey(id)) {
        inFlight.add(id);
      }
    }
    if (inFlight.isEmpty || !_running) return;
    final control = _control;
    if (control == null) return;
    final cancellations = <Future<bool>>[];
    for (final id in inFlight) {
      final done = Completer<bool>();
      _holdingOnError[id] = done.future;
      cancellations.add(done.future);
      // Dispatch all cancel_async_message requests upfront so an immediate
      // retry cannot enqueue behind stale prompts in the backend queue.
      unawaited(
        control
            .request('cancel_async_message', {'message_uuid': id})
            .then<bool>(
              (response) => response['cancelled'] == true,
              onError: (Object _) => false,
            )
            .then((cancelled) {
              var held = cancelled;
              if (!_disposed && _queued.contains(id)) {
                if (cancelled || !_running) {
                  _queued.remove(id);
                  _held.remove(id);
                  emit(
                    ItemRemoved(
                      nextSeq,
                      id,
                      hold: switch (_sent[id]) {
                        final turn? => _sentItem(turn),
                        null => null,
                      },
                    ),
                  );
                  held = true;
                }
              }
              _holdingOnError.remove(id);
              if (!done.isCompleted) done.complete(held);
            }),
      );
    }
    // Serialize subsequent writes (e.g. immediate Retry) behind these
    // cancellations so stale backend queue entries are drained first.
    _writes = _writes.then((_) => Future.wait(cancellations).then((_) {}));
  }

  /// A failed launch will never report command_lifecycle for unsent prompts.
  /// Return them to the composer before later writes can start another CLI.
  void _holdPendingQueue() {
    for (final id in _queued.toList()) {
      if (_pendingWrites.containsKey(id) || _held.containsKey(id)) {
        _pendingWrites.remove(id);
        _held.remove(id);
        _queued.remove(id);
        emit(
          ItemRemoved(
            nextSeq,
            id,
            hold: switch (_sent[id]) {
              final turn? => _sentItem(turn),
              null => null,
            },
          ),
        );
      }
    }
  }

  Future<Map<String, Object?>> _request(
    String subtype, [
    Map<String, Object?> fields = const {},
    Duration timeout = const Duration(seconds: 60),
  ]) async {
    await _ensureStarted();
    return _control!.request(subtype, fields, timeout);
  }

  /// A request whose answer does not matter beyond its effect.
  void _tell(String subtype, [Map<String, Object?> fields = const {}]) {
    if (!_running) return;
    unawaited(
      _control!
          .request(subtype, fields)
          .catchError((_) => const <String, Object?>{}),
    );
  }

  @override
  void prepare() {
    _releaseWanted = false;
    if (!_running) _cancelIdleReleaseTimer();
    if (_health.status == KernelHealthStatus.failed) return;
    unawaited(_ensureStarted().catchError((_) {}));
  }

  @override
  void restart() {
    _teardown(cancelLaunch: true);
    _translator.endTasks();
    _setHealth(KernelHealth.idle);
    prepare();
  }

  /// Whether stopping the process would cut work short: [_working], or a
  /// task in the background whose notice the agent awaits.
  bool get _busy => _working || _translator.workingInBackground;

  /// A turn (or the CLI's work past one), one to come, or the start.
  bool get _working =>
      _turn != null ||
      _cliWorking ||
      _queued.isNotEmpty ||
      _permissions.isNotEmpty ||
      _starting != null;

  /// Frees the process now if idle, else once it has started or the CLI
  /// says it is idle (one that does not say keeps it until asked again).
  ///
  /// Not with jobs scheduled (CronCreate, ScheduleWakeup): they live in the
  /// process, and would not come (#994).
  ///
  /// When [force] is true, bypasses [_busy] and scheduled-job deferral to tear
  /// down the underlying transport/process tree immediately (used when a
  /// background worker is killed, paused, replaced, or its board closes).
  @override
  void release({bool force = false}) {
    if (_disposed) return;
    if (force) {
      _releaseWanted = false;
      _cancelIdleReleaseTimer();
      _pendingWrites.clear();
      _scheduled.clear();
      final hadRuntime = _transport != null || _starting != null;
      if (hadRuntime) {
        _teardown(cancelLaunch: true);
        _translator.endTasks();
        _setHealth(KernelHealth.idle);
      }
      if (_turn != null) {
        _stoppedTurns.add(_turn!);
        _endTurn(interrupted: true);
      }
      if (_permissions.isNotEmpty) {
        for (final MapEntry(key: id, value: permission) in [
          ..._permissions.entries,
        ]) {
          _permissions.remove(id);
          emit(InteractionResolved(nextSeq, id));
          if (permission.sdk case final sdk? when !sdk.isCompleted) {
            sdk.complete(null);
          }
        }
      }
      if (_queued.isNotEmpty) {
        // The underlying process is already gone; drain every queued prompt
        // directly instead of relying on `_holdQueuedAfterError()` (which
        // requires `_running == true` to cancel backend-queued entries).
        final dropped = _queued.toList();
        _queued.clear();
        _held.clear();
        _holdingOnError.clear();
        for (final id in dropped) {
          emit(
            ItemRemoved(
              nextSeq,
              id,
              hold: switch (_sent[id]) {
                final turn? => _sentItem(turn),
                null => null,
              },
            ),
          );
        }
      }
      return;
    }
    // Never retain deferred release flags when no process is alive or
    // starting: stale background/scheduled markers must not trap the session.
    if (_transport == null && _starting == null) {
      _releaseWanted = false;
      _cancelIdleReleaseTimer();
      _scheduled.clear();
      _translator.endTasks();
      return;
    }
    if (_busy || _scheduled.pending) {
      _releaseWanted = true;
      _cancelIdleReleaseTimer();
      return;
    }
    _releaseWanted = false;
    _cancelIdleReleaseTimer();
    _teardown();
    _setHealth(KernelHealth.idle);
  }

  void _cancelIdleReleaseTimer() {
    _idleReleaseTimer?.cancel();
    _idleReleaseTimer = null;
  }

  void _syncIdleReleaseTimer() {
    if (_disposed || !_running || _busy || _scheduled.pending) {
      _cancelIdleReleaseTimer();
      return;
    }
    if (_idleReleaseTimer != null) return;
    _idleReleaseTimer = Timer(idleReleaseTimeout, () {
      _idleReleaseTimer = null;
      if (_disposed || !_running || _busy || _scheduled.pending) return;
      EventLog.current?.record(
        'claude',
        'idle_release session=${_sessionId ?? '-'} '
            'after=${idleReleaseTimeout.inSeconds}s',
      );
      release();
    });
  }

  /// Stops the process if another [_window], provider, SDK MCP tool set, or
  /// setup was picked since it started, for the next message to start it again
  /// on the same session: the CLI compacts where it was told at start and
  /// caches SDK MCP `tools/list`, whatever changes after. Done only as a
  /// message is sent while idle, so a pick leaves the conversation be.
  ///
  /// That even with tasks at work in the background (a server it started),
  /// which end with the process, or the CLI still saying it is at work past
  /// its turn: the turn is done, and the message is for the provider and
  /// window picked now. So too a model the CLI refused ([_modelRefused]):
  /// the message is for the one picked.
  void _applyWindow() {
    if (!_running) return;
    final otherModel = _providerKey != _launchedProvider || _modelRefused;
    final otherSdkTools =
        _launchedSdkTools != null &&
        !setEquals(ClaudeSdkTools.offeredToolNamesFor(_cwd), _launchedSdkTools);
    final otherMaxOutput = _maxOutputTokens != _launchedMaxOutputTokens;
    if (!otherModel &&
        !otherSdkTools &&
        !otherMaxOutput &&
        _autocompact == _launchedWindow) {
      return;
    }
    _teardown();
    _translator.endTasks();
    _setHealth(KernelHealth.idle);
  }

  /// The skills, MCP servers and tools turned on or off since the process
  /// started, given it as flag settings: taken up at once, the next request
  /// to the model without them.
  void _applySwitches() {
    final launch = _launched;
    final switches = ExtensionSwitches.current();
    if (!_running || launch == null || switches == _appliedSwitches) return;
    _appliedSwitches = switches;
    _change([
      (
        'apply_flag_settings',
        {'settings': launch.switchSettings(switches, whole: true)},
      ),
    ]);
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelIdleReleaseTimer();
    _goalRetry?.cancel();
    _providers.removeListener(_providersChanged);
    if (_remoteHost != null) {
      _remoteHostSettings.removeListener(_remoteHostSettingsChanged);
    }
    KernelPluginManager.currentChanges.removeListener(_pluginManagerChanged);
    _pluginManager?.removeListener(_pluginsChanged);
    _pluginManager?.quotaChanges.removeListener(_pluginQuotaChanged);
    _pluginManager = null;
    ExtensionSwitches.changes?.removeListener(_applySwitches);
    _displayNamesChanges?.removeListener(_displayNamesChanged);
    _displayNamesChanges = null;
    _live.remove(this);
    _cancelSdkCalls();
    _stopFollowing();
    _teardown(cancelLaunch: true);
    closeEvents();
  }

  // --- The conversation -----------------------------------------------------------

  /// Set by [startBuilding]: the next message starts the plan awaiting.
  bool _startsPlan = false;

  @override
  void startBuilding() {
    _startsPlan = true;
    _work = 'agent';
    _applyMode();
  }

  static final _swarmSlashPattern = RegExp(r'^/swarm(?:\s|$)');

  @override
  void send(KernelTurn sent) {
    if (_sent.containsKey(sent.id)) return;
    if (_work == 'plan' && _swarmSlashPattern.hasMatch(sent.text.trimLeft())) {
      startBuilding();
    }
    var turn = sent;
    if (_startsPlan) {
      _startsPlan = false;
      // Told the model with it, so that it builds rather than plans on;
      // the note marks the plan started (see the translator).
      if (_translator.awaitingPlan case final plan?) {
        turn = KernelTurn(
          id: sent.id,
          text: sent.text,
          mentions: sent.mentions,
          images: sent.images,
          now: sent.now,
          cutsIn: sent.cutsIn,
          notes: [...sent.notes, ClaudeTranslator.planStartedNote(plan.path)],
        );
      }
    }
    _sent[turn.id] = turn;
    _firstSentAt ??= DateTime.now().toUtc();
    if (_turn != null && _running && _providerKey != _launchedProvider) {
      // Another upstream picked while a turn runs (one retrying a provider
      // out of its usage, say): the message is for it, not for the process
      // on the one before, behind that turn. The turn stops, and the process
      // with it (as the switch's confirmation says it restarts); the
      // messages queued go again after, on the new one.
      final queued = [..._queued];
      _cancelTurn();
      _queued.clear();
      _held.clear();
      _teardown();
      _translator.endTasks();
      _setHealth(KernelHealth.idle);
      for (final id in [...queued, turn.id]) {
        if (_sent[id] case final queuedTurn?) _submit(queuedTurn);
      }
      return;
    }
    try {
      _submit(turn);
    } catch (_) {
      if (_turn != turn.id && !_queued.contains(turn.id)) {
        _sent.remove(turn.id);
      }
      rethrow;
    }
  }

  /// Starts [turn] immediately as the active turn on the current session.
  void _startTurn(KernelTurn turn, {required bool ask}) {
    // A context picked since it started: taken up now, while idle.
    _applyWindow();
    final nextKernel = _activeKernelId;
    final prevKernel = _turnKernels.lastOrNull?.kernelId ?? _initialKernel;
    if (prevKernel != null &&
        !ClaudeTranslator.sameKernel(prevKernel, nextKernel)) {
      emit(
        ItemUpserted(
          nextSeq,
          ClaudeTranslator.kernelSwitchItemId(turn.id),
          KernelSwitchItem(fromKernel: prevKernel, toKernel: nextKernel),
        ),
      );
    }
    _turnKernels.add((promptId: turn.id, kernelId: nextKernel));
    var begun = false;
    try {
      _beginTurn(turn.id);
      begun = true;
      emit(ItemUpserted(nextSeq, turn.id, _sentItem(turn, queued: false)));
      _write(turn, ask: ask);
    } catch (_) {
      if (_turnKernels.isNotEmpty && _turnKernels.last.promptId == turn.id) {
        _turnKernels.removeLast();
      }
      if (begun && _turn == turn.id) {
        try {
          _endTurn(interrupted: true);
        } on Object {
          _turn = null;
          _turnUnprompted = false;
          _turnError = false;
          _turnContinuesId = null;
          _pendingTaskNotification = false;
          _turnStarted = null;
          _translator.turnId = null;
        }
      }
      rethrow;
    }
  }

  /// Starts a turn with [turn], or queues it behind the one running.
  void _submit(KernelTurn turn) {
    final busy = _turn != null;
    // Taken now, as the message was sent.
    final ask = _work == 'ask';
    if (!busy) {
      _startTurn(turn, ask: ask);
      return;
    }
    final hold = _shouldHold(now: turn.now);
    if (turn.now && !hold && _queued.isNotEmpty) {
      final order = [turn.id, ..._queued];
      _queued
        ..clear()
        ..addAll(order);
      emit(ItemUpserted(nextSeq, turn.id, _sentItem(turn, queued: true)));
      emit(QueueReordered(nextSeq, order));
    } else {
      _queued.add(turn.id);
      emit(ItemUpserted(nextSeq, turn.id, _sentItem(turn, queued: true)));
    }
    if (hold) {
      _held[turn.id] = ask;
    } else {
      _write(turn, ask: ask);
    }
  }

  /// Queued messages not given to the CLI yet, with whether each was sent
  /// to be answered only ([_askNote]). In [QueuedMessages.afterTurn] mode,
  /// queued prompts stay here until the running turn finishes cleanly so an
  /// error/429 interruption never lets the backend auto-start them ahead of
  /// retry (#1780).
  final Map<String, bool> _held = {};

  /// Reference count of queued ids currently being cancelled inside
  /// [_resendQueued]. Their [ItemRemoved] events are deferred until
  /// [QueuedReplaced] is emitted so listeners keep visual slots and metadata
  /// aligned with held items.
  final Map<String, int> _resending = {};

  /// Ids whose [ItemRemoved] event was deferred while in [_resending].
  final Set<String> _deferredRemovals = {};

  /// In-flight queued ids being cancelled to move into composer hold after an
  /// abnormal/error turn end or explicit stop, mapped to their pending cancel
  /// future so concurrent [cancelQueued] calls await rather than duplicate it.
  final Map<String, Future<bool>> _holdingOnError = {};

  void _emitRemovedOrDefer(String turnId) {
    if (_holdingOnError.containsKey(turnId)) {
      emit(
        ItemRemoved(
          nextSeq,
          turnId,
          hold: switch (_sent[turnId]) {
            final turn? => _sentItem(turn),
            null => null,
          },
        ),
      );
    } else if (_resending.containsKey(turnId)) {
      _deferredRemovals.add(turnId);
    } else {
      emit(ItemRemoved(nextSeq, turnId));
    }
  }

  /// Whether a message queued now waits in [_held]: in
  /// [QueuedMessages.afterTurn] mode, prompts stay here while a turn runs
  /// (unless sent [now] with nothing already waiting in the CLI); in
  /// [QueuedMessages.duringTurn] mode, all wait in the CLI unless one sent
  /// [now] is waiting to be taken up alone.
  bool _shouldHold({bool now = false}) {
    final waiting = _queued.where((id) => !_held.containsKey(id));
    if (waiting.any((id) => _sent[id]?.now ?? false)) return true;
    if (_queuedMessages == QueuedMessages.afterTurn) {
      return now ? waiting.isNotEmpty : (_turn != null || waiting.isNotEmpty);
    }
    return false;
  }

  /// Gives the CLI the messages held for it while a turn is running, as far as
  /// [_shouldHold] lets it (e.g. in [QueuedMessages.duringTurn] mode).
  void _release() {
    if (_turn == null || _rewindingCount > 0) return;
    while (_held.isNotEmpty && !_shouldHold()) {
      final MapEntry(key: id, value: ask) = _held.entries.first;
      _held.remove(id);
      if (_sent[id] case final turn?) _write(turn, ask: ask);
    }
  }

  /// The messages that had the turn running stopped for them.
  final Set<String> _cuttingIn = {};

  /// Whether [turn] stops the turn running as it is given the CLI (see
  /// [KernelTurn.cutsIn]). Not while the conversation is compacted, nor while
  /// another queued has asked already: the CLI takes them up together.
  bool _cutsIn(KernelTurn turn) =>
      turn.cutsIn &&
      _sendsNow &&
      !_translator.compacting &&
      _queued.contains(turn.id) &&
      !_queued.any((id) => id != turn.id && _cuttingIn.contains(id));

  /// Whether [turn], one that would cut in, is instead read at once with the
  /// calls under way moved to the background rather than stopped. Not while a
  /// question waits on the user (it would be withdrawn either way: cut in,
  /// with the note), nor while compacting, nor for a slash command.
  bool _handsOverTo(KernelTurn turn) =>
      turn.cutsIn &&
      _handsOver &&
      _permissions.isEmpty &&
      !_translator.compacting &&
      !turn.text.startsWith('/') &&
      _queued.contains(turn.id);

  /// Told the model with a message that stops its turn: the CLI alone says
  /// the user rejected the call under way, and to wait.
  static const _cutInNote =
      '<system-reminder>\n'
      'The user wrote this while you were at work, and the app stopped your '
      'turn so that you read it at once: they rejected and cancelled nothing. '
      'Answer it first, then carry on with whatever was left unfinished, '
      'earlier messages included, unless this one says otherwise. A call cut '
      'short may have done its work already: check before running it again.\n'
      '</system-reminder>';

  /// Told the model with a message handed over (see [_handsOverTo]): what it
  /// cut short, text it was writing say, is otherwise left at that (or only
  /// promised).
  static const _handOverNote =
      '<system-reminder>\n'
      'The user wrote this while you were at work. Answer it first, then, in '
      'this same reply, carry on with whatever was left unfinished, earlier '
      'messages included, unless this one says otherwise: do it rather than '
      'say you will. A call now in the background is still running, and one '
      'cut short may have done its work already: check before running either '
      'again.\n'
      '</system-reminder>';

  /// How many blocks each message was written as, and the text of its first
  /// and last (see [_ownBlocks]).
  final Map<String, ({int blocks, Object? first, Object? last})> _written = {};

  /// The CLI takes up all it queued as one turn, and reads the last back with
  /// the ones before it in front: without them, each being shown already.
  Map<String, Object?> _ownBlocks(Map<String, Object?> message) {
    if (message['isReplay'] != true) return message;
    final own = _written[message['uuid']];
    final body = message['message'];
    if (own == null || body is! Map) return message;
    final content = body['content'];
    if (content is! List || content.length <= own.blocks) return message;
    final start = content.length - own.blocks;
    Object? textOf(Object? block) => block is Map ? block['text'] : null;
    if (textOf(content[start]) != own.first ||
        textOf(content.last) != own.last) {
      return message;
    }
    return {
      ...message,
      'message': {...body, 'content': content.sublist(start)},
    };
  }

  /// Starts the next locally held queued message once the previous turn
  /// completes cleanly.
  void _startNextQueued() {
    if (_disposed || _turn != null || _rewindingCount > 0 || _queued.isEmpty) {
      return;
    }
    final nextId = _queued.first;
    final ask = _held.remove(nextId);
    if (ask == null) return;
    _queued.remove(nextId);
    if (_sent[nextId] case final turn?) {
      _startTurn(turn, ask: ask);
    }
  }

  void _write(KernelTurn turn, {required bool ask}) {
    _whenReady(turn.id, (transport) {
      final askEnded = _inAsk && !ask;
      _inAsk = ask;
      final handOver = _handsOverTo(turn);
      final cutIn = !handOver && _cutsIn(turn);
      // Queued to go now, with tasks in the background: the CLI's interrupt
      // ends those too, so the CLI stops the turn for it itself, once the
      // call under way is done.
      final spareBackground =
          !handOver &&
          !cutIn &&
          turn.now &&
          _queued.contains(turn.id) &&
          _translator.workingInBackground;
      _results.mark(turn.id);
      final content = [
        for (final image in turn.images) ...[
          // Its name, for the model to tell which the text means (and
          // this client, reading it back).
          if (image.number case final number?)
            {'type': 'text', 'text': imageReference(number)},
          {
            'type': 'image',
            'source': {
              'type': 'base64',
              'media_type': image.mediaType,
              'data': base64Encode(image.bytes),
            },
          },
        ],
        for (final note in turn.notes) {'type': 'text', 'text': note},
        if (cutIn) {'type': 'text', 'text': _cutInNote},
        if (handOver) {'type': 'text', 'text': _handOverNote},
        if (ask)
          {'type': 'text', 'text': _askNote}
        else if (askEnded)
          {'type': 'text', 'text': _askEndedNote},
        // Last: the CLI takes a message for a command (`/compact`)
        // only by its last block.
        if (turn.text.isNotEmpty) {'type': 'text', 'text': turn.text},
      ];
      _written[turn.id] = (
        blocks: content.length,
        first: content.firstOrNull?['text'],
        last: content.lastOrNull?['text'],
      );
      transport.write({
        'type': 'user',
        'uuid': turn.id,
        'session_id': _sessionId ?? '',
        'parent_tool_use_id': null,
        // Taken up once the turn before it ends, unless the user would have
        // it folded into the turn running, between its tool calls (the
        // CLI's own default).
        'priority': handOver || spareBackground
            ? 'now'
            : switch (_queuedMessages) {
                QueuedMessages.afterTurn => 'later',
                QueuedMessages.duringTurn => 'next',
              },
        // Without it, `now` stops the turn as an interrupt does.
        if (handOver) 'origin': {'kind': 'human'},
        'message': {'role': 'user', 'content': content},
      });
      if (cutIn) {
        // The CLI stops the turn itself and takes up all it queued, in the
        // order sent, the tasks in the background left at work.
        _cuttingIn.add(turn.id);
        unawaited(
          _control!
              .request('interrupt', {'send_now': true, 'message_uuid': turn.id})
              .then<void>(
                (_) {},
                // Left queued, the next one to ask again.
                onError: (Object _) {
                  _cuttingIn.remove(turn.id);
                },
              ),
        );
      } else if (turn.now &&
          _queued.contains(turn.id) &&
          !handOver &&
          !spareBackground) {
        // Queued behind the turn running: stopped once it is sent, so it is
        // taken up next, as when the user stops the turn.
        _cancelTurn();
      }
    });
  }

  /// [turn] as it shows once sent, until the CLI reads it back: a message
  /// another agent sent (`<agent-message>`), as its card, as read back.
  static UserMessageItem _sentItem(KernelTurn turn, {bool queued = false}) {
    final fromAgent = ClaudeTranslator.agentMessage(turn.text);
    return UserMessageItem(
      text: fromAgent?.text ?? turn.text,
      queued: queued,
      images: turn.images,
      sentAt: DateTime.now(),
      fromAgent: fromAgent?.from,
      fromSession: fromAgent?.session,
    );
  }

  void _beginTurn(
    String id, {
    bool unprompted = false,
    String? continuesTurnId,
  }) {
    final prevTurn = _turn;
    final prevTurnUnprompted = _turnUnprompted;
    final prevTurnError = _turnError;
    final prevTurnContinuesId = _turnContinuesId;
    final prevPendingTaskNotification = _pendingTaskNotification;
    final prevLastPromptTurnId = _lastPromptTurnId;
    final prevLastPromptWorked = _lastPromptWorked;
    final prevLastPromptUsage = _lastPromptUsage;
    final prevLimitResetsAt = _limitResetsAt;
    final prevLimitOn = _limitOn;
    final prevTurnStarted = _turnStarted;
    final prevTranslatorTurnId = _translator.turnId;

    void rollbackState() {
      _turn = prevTurn;
      _turnUnprompted = prevTurnUnprompted;
      _turnError = prevTurnError;
      _turnContinuesId = prevTurnContinuesId;
      _pendingTaskNotification = prevPendingTaskNotification;
      _lastPromptTurnId = prevLastPromptTurnId;
      _lastPromptWorked = prevLastPromptWorked;
      _lastPromptUsage = prevLastPromptUsage;
      _limitResetsAt = prevLimitResetsAt;
      _limitOn = prevLimitOn;
      _turnStarted = prevTurnStarted;
      _translator.turnId = prevTranslatorTurnId;
    }

    var startedEmitted = false;
    try {
      _turn = id;
      _turnUnprompted = unprompted;
      _turnError = false;
      _turnContinuesId = continuesTurnId;
      _pendingTaskNotification = false;
      if (!unprompted) {
        _lastPromptTurnId = id;
        _lastPromptWorked = null;
        _lastPromptUsage = null;
      }
      _limitHit(null);
      _turnStarted = DateTime.now();
      _usage?.requested();
      _translator.turnId = id;
      emit(
        TurnStarted(
          nextSeq,
          id,
          unprompted: unprompted,
          continuesTurnId: continuesTurnId,
        ),
      );
      startedEmitted = true;
      _translator.begin();
    } catch (_) {
      if (startedEmitted && _turn == id) {
        try {
          _endTurn(interrupted: true);
        } on Object {
          rollbackState();
        }
        if (_turn == id) rollbackState();
      } else if (_turn == id) {
        rollbackState();
      }
      rethrow;
    }
  }

  void _clearLastPrompt() {
    _lastPromptTurnId = null;
    _lastPromptWorked = null;
    _lastPromptUsage = null;
    _pendingTaskNotification = false;
  }

  void _endTurn({
    required bool interrupted,
    Duration? worked,
    TurnUsage? usage,
  }) {
    final turn = _turn;
    if (turn == null) return;
    final unprompted = _turnUnprompted;
    final continuesTurnId = _turnContinuesId;
    _turn = null;
    _turnUnprompted = false;
    _turnError = false;
    _turnContinuesId = null;
    _pendingTaskNotification = false;
    if (interrupted) _cancelSdkCalls();
    worked ??= switch (_turnStarted) {
      final started? => DateTime.now().difference(started),
      null => null,
    };
    _translator.settle();
    // Planning ended without ExitPlanMode (the model edited its plan and
    // stopped, or its plan was never put): put the draft to the user all
    // the same, so its card offers to start the plan. Only when the turn
    // ended itself (not interrupted), nothing is waiting on the user (no
    // permission request, no open question), and the CLI is still in plan
    // mode.
    if (!interrupted &&
        _work == 'plan' &&
        _cliMode == 'plan' &&
        _permissions.isEmpty &&
        _translator.hasDraftPlan) {
      _translator.putDraftPlan();
    }
    // As streamed, where it was: the agent's own requests, timed.
    // Note: ClaudeCodeTranslator.turnUsage.inputTokens already includes cache
    // read/write tokens (per existing TurnUsage contract), so preserve
    // reasoningTokens and model without adding cacheRead/cacheCreation again.
    if (_translator.turnUsage case final streamed?) {
      usage = TurnUsage(
        inputTokens: streamed.inputTokens,
        outputTokens: streamed.outputTokens,
        reasoningTokens: usage?.reasoningTokens ?? streamed.reasoningTokens,
        tokensPerSecond: streamed.tokensPerSecond,
        costUsd: usage?.costUsd,
        model: usage?.model ?? streamed.model,
      );
    } else if (usage != null && usage.tokensPerSecond == null) {
      // Counted by the result alone: timed as it streamed all the same.
      final hasBreakdown =
          usage.inputTokens != null ||
          usage.outputTokens != null ||
          usage.cacheReadTokens != null ||
          usage.cacheCreationTokens != null;
      usage = TurnUsage(
        inputTokens: usage.inputTokens,
        outputTokens: usage.outputTokens,
        cacheReadTokens: usage.cacheReadTokens,
        cacheCreationTokens: usage.cacheCreationTokens,
        reasoningTokens: usage.reasoningTokens,
        totalTokens: hasBreakdown ? null : usage.totalTokens,
        tokensPerSecond:
            _translator.averageSpeedFor(usage.outputTokens) ??
            _translator.estimatedSpeed,
        costUsd: usage.costUsd,
        model: usage.model,
      );
    }
    for (final MapEntry(key: id, value: permission) in [
      ..._permissions.entries,
    ]) {
      if (_interruptSparesBackground &&
          permission.request?['agent_id'] != null) {
        continue;
      }
      _permissions.remove(id);
      emit(InteractionResolved(nextSeq, id));
      if (permission.sdk case final sdk? when !sdk.isCompleted) {
        sdk.complete(null);
      }
    }
    // Stopped too: its work folds all the same (the session file tells it
    // was stopped). Unprompted turns have no prompt uuid in the session file,
    // so key them by the final assistant message's uuid instead — unless they
    // continue an earlier user prompt after a background task_notification.
    if (worked != null) {
      if (continuesTurnId != null) {
        final combinedWorked = (_lastPromptWorked ?? Duration.zero) + worked;
        final combinedUsage = TurnUsage.merge(_lastPromptUsage, usage);
        _lastPromptWorked = combinedWorked;
        _lastPromptUsage = combinedUsage;
        if ((_turnStats, _sessionId) case (final stats?, final session?)) {
          stats.write(session, continuesTurnId, (
            worked: combinedWorked,
            usage: combinedUsage,
          ));
        }
      } else {
        if (!unprompted) {
          _lastPromptWorked = worked;
          _lastPromptUsage = usage;
        }
        final statsKey = unprompted
            ? (_translator.lastReplyEventId ?? turn)
            : turn;
        if ((_turnStats, _sessionId) case (final stats?, final session?)) {
          stats.write(session, statsKey, (worked: worked, usage: usage));
        }
      }
    }
    if (interrupted && (!unprompted || continuesTurnId != null)) {
      _clearLastPrompt();
    }
    emit(
      TurnEnded(
        nextSeq,
        turn,
        interrupted: interrupted,
        worked: worked,
        usage: usage,
        finishedAt: DateTime.now(),
      ),
    );
    if (_releaseWanted && !_busy && !_scheduled.pending) {
      scheduleMicrotask(() {
        if (!_disposed && _releaseWanted && !_busy && !_scheduled.pending) {
          release();
        }
      });
    } else {
      // Reset the idle countdown on turn completion so a turn never inherits a
      // stale deadline from before it started.
      _cancelIdleReleaseTimer();
      _syncIdleReleaseTimer();
    }
  }

  void _cancelTurn() {
    final turn = _turn;
    if (turn == null) return;
    _stoppedTurns.add(turn);
    _endTurn(interrupted: true);
    _interruptAndRecover(turnId: turn);
  }

  @override
  void cancel() {
    if (_turn == null) return;
    _cancelTurn();
    // Explicit user stop: move any remaining queued prompts into composer hold
    // so they are neither auto-run nor stranded while idle (#1780).
    if (_queued.isNotEmpty) _holdQueuedAfterError();
  }

  /// Sends `interrupt` with a bounded timeout and tears down the underlying
  /// process if it fails to acknowledge or remains stuck in `running` state
  /// past [_interruptTimeout], re-dispatching any follow-up turn onto a fresh
  /// process.
  void _interruptAndRecover({String? turnId}) {
    final transport = _transport;
    final control = _control;
    if (!_running || transport == null || control == null) return;
    _clearCancelWatchdog();
    _cancelWatchdogTurnId = turnId;
    unawaited(
      control
          .request('interrupt', const {}, interruptTimeout)
          .then(
            (_) {
              if (_disposed ||
                  !identical(_transport, transport) ||
                  !_cliWorking ||
                  (turnId != null && _cancelWatchdogTurnId != turnId)) {
                return;
              }
              _cancelWatchdog?.cancel();
              _cancelWatchdog = Timer(interruptTimeout, () {
                if (_disposed ||
                    !identical(_transport, transport) ||
                    !_cliWorking ||
                    (turnId != null && _cancelWatchdogTurnId != turnId)) {
                  return;
                }
                _recoverFromStuckInterrupt(transport);
              });
            },
            onError: (Object _) {
              if (_disposed || !identical(_transport, transport)) return;
              _recoverFromStuckInterrupt(transport);
            },
          ),
    );
  }

  void _recoverFromStuckInterrupt(ClaudeCodeTransport stuck) {
    if (_disposed || !identical(_transport, stuck)) return;
    final activeTurn = _turn;
    final inFlightQueued = [
      for (final id in _queued)
        if (!_held.containsKey(id)) id,
    ];
    _teardown();
    _translator.endTasks();
    _setHealth(KernelHealth.idle);
    if (inFlightQueued.isNotEmpty) {
      final restoredHeld = <String, bool>{
        for (final id in inFlightQueued) id: _inAsk,
        ..._held,
      };
      _held
        ..clear()
        ..addAll(restoredHeld);
    }
    if (activeTurn != null) {
      if (_sent[activeTurn] case final turn?) {
        _write(turn, ask: _inAsk);
      }
      _release();
    } else if (inFlightQueued.isNotEmpty) {
      _startNextQueued();
    }
  }

  /// Completes as the turn's calls of the app's own tools are given up
  /// (see [ClaudeSdkCall.cancelled]): a turn stopped, the session ended.
  var _sdkCallsCancelled = Completer<void>();

  void _cancelSdkCalls() {
    final cancelled = _sdkCallsCancelled;
    _sdkCallsCancelled = Completer<void>();
    cancelled.complete();
  }

  @override
  bool get holdsQueuedOnError => true;

  @override
  Future<bool> cancelQueued(String turnId) async {
    if (_holdingOnError[turnId] case final pending?) {
      return pending;
    }
    if (!_queued.contains(turnId)) return false;
    if (_held.remove(turnId) != null || _pendingWrites.remove(turnId) != null) {
      _queued.remove(turnId);
      _emitRemovedOrDefer(turnId);
      _release();
      return true;
    }
    if (!_running) return false;
    try {
      final response = await _control!.request('cancel_async_message', {
        'message_uuid': turnId,
      });
      if (response['cancelled'] != true) return false;
    } on Object {
      return false;
    }
    // The CLI tells of it as cancelled before it answers: then already
    // taken out (see _lifecycle).
    if (_queued.remove(turnId)) _emitRemovedOrDefer(turnId);
    _release();
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {
    if (!_queued.contains(turnId)) return;
    if (!_running) {
      // The queue is shown before the process finishes starting. Keep the
      // request behind its pending writes, then check the queue again.
      _writes = _writes.then((_) {
        if (_running) sendQueuedNow(turnId);
      });
      return;
    }
    if (_turn == null) {
      if (_held.remove(turnId) case final ask?) {
        _queued.remove(turnId);
        if (_sent[turnId] case final turn?) {
          _startTurn(turn, ask: ask);
        }
      }
      return;
    }
    if (!_held.containsKey(turnId) &&
        (_sent[turnId]?.now ?? false) &&
        _pendingWrites.containsKey(turnId)) {
      return;
    }
    final others = [
      for (final id in _queued)
        if (id != turnId) id,
    ];
    if (_queued.every(_held.containsKey)) {
      if (_queued.first != turnId) {
        final order = [turnId, ...others];
        _queued
          ..clear()
          ..addAll(order);
        emit(QueueReordered(nextSeq, order));
      }
      final ask = _held.remove(turnId)!;
      if (_sent[turnId] case final turn?) {
        final nowTurn = KernelTurn(
          id: turn.id,
          text: turn.text,
          mentions: turn.mentions,
          images: turn.images,
          notes: turn.notes,
          now: true,
          cutsIn: turn.cutsIn,
        );
        _sent[turnId] = nowTurn;
        _write(nowTurn, ask: ask);
      }
      return;
    }
    // The only one in the CLI, the others held: next anyway, only the turn
    // running is in the way. Not with tasks in the background, which an
    // interrupt ends too: it is sent again to be taken up next (see
    // [_write]).
    if (!_translator.workingInBackground &&
        !_held.containsKey(turnId) &&
        others.every(_held.containsKey)) {
      _cancelTurn();
      return;
    }
    // Given the CLI, none before it there: the CLI makes way for it itself,
    // the tasks in the background left at work. Taking it back to send it
    // again could fail (the CLI keeping it), and then nothing was sent.
    final given = _queued.where((id) => !_held.containsKey(id));
    if (_sendsNow && given.firstOrNull == turnId) {
      unawaited(
        _control!
            .request('interrupt', {'send_now': true, 'message_uuid': turnId})
            .then<void>(
              (_) {},
              onError: (Object _) {
                if (_queued.contains(turnId)) {
                  _resendQueued([turnId, ...others], now: turnId);
                }
              },
            ),
      );
      return;
    }
    // The CLI takes up all it queued as one turn, in the order sent: the
    // others are taken back too, and sent again after it, held until it is
    // taken up. Those held first, for none to be given the CLI meanwhile.
    _resendQueued([turnId, ...others], now: turnId);
  }

  @override
  void moveQueued(String turnId, int index) {
    final order = [..._queued];
    if (!order.remove(turnId)) return;
    order.insert(index.clamp(0, order.length), turnId);
    if (_reorderHere(order)) return;
    if (!_running) {
      // The queue is shown before the process finishes starting. Keep the
      // request behind its pending writes, then check the queue again.
      _writes = _writes.then((_) {
        if (_running) moveQueued(turnId, index);
      });
      return;
    }
    // Those given the CLI go in the order sent: it takes them back, and is
    // sent all again in this one, none taken up at once.
    _resendQueued(order);
  }

  /// Puts the queued messages in [order] here, if the CLI's part is left as
  /// it is; returns whether it could.
  bool _reorderHere(List<String> order) {
    final given = [
      for (final id in _queued)
        if (!_held.containsKey(id)) id,
    ];
    final nowGiven = [
      for (final id in order)
        if (!_held.containsKey(id)) id,
    ];
    // The ones held here may go in any order among themselves, but none
    // may go before those given the CLI, which take their turn first.
    if (!listEquals(given, nowGiven)) return false;
    if (!order.take(nowGiven.length).every((id) => !_held.containsKey(id))) {
      return false;
    }
    _queued
      ..clear()
      ..addAll(order);
    final held = {
      for (final id in order)
        if (_held.containsKey(id)) id: _held[id]!,
    };
    _held
      ..clear()
      ..addAll(held);
    emit(QueueReordered(nextSeq, order));
    return true;
  }

  /// Takes back what is queued and sends it again in [order]: the one [now]
  /// (if any) to be taken up at once, the turn running stopped for it.
  /// Those held here first, for none to be given the CLI meanwhile.
  void _resendQueued(List<String> order, {String? now}) {
    unawaited(() async {
      final batch = order.toSet();
      for (final id in batch) {
        _resending[id] = (_resending[id] ?? 0) + 1;
      }
      try {
        final taken = {
          for (final id in [
            ...order.where(_held.containsKey),
            ...order.where((id) => !_held.containsKey(id)),
          ])
            if (await cancelQueued(id)) id,
        };
        final replacements = <String, String>{};
        final turns = <KernelTurn>[];
        for (final id in order.where(taken.contains)) {
          final turn = _sent[id]!;
          final newId = _newSessionId();
          replacements[id] = newId;
          turns.add(
            KernelTurn(
              id: newId,
              text: turn.text,
              mentions: turn.mentions,
              images: turn.images,
              notes: turn.notes,
              now: id == now,
              cutsIn: turn.cutsIn,
            ),
          );
        }
        if (replacements.isNotEmpty) {
          emit(QueuedReplaced(nextSeq, replacements));
        }
        for (final id in batch) {
          if ((_resending[id] == 1 || replacements.containsKey(id)) &&
              _deferredRemovals.remove(id)) {
            emit(ItemRemoved(nextSeq, id));
          }
        }
        for (final turn in turns) {
          send(turn);
        }
        if (turns.isNotEmpty) {
          emit(QueueReordered(nextSeq, [..._queued]));
        }
      } finally {
        for (final id in batch) {
          final next = (_resending[id] ?? 1) - 1;
          if (next <= 0) {
            _resending.remove(id);
            if (_deferredRemovals.remove(id)) {
              emit(ItemRemoved(nextSeq, id));
            }
          } else {
            _resending[id] = next;
          }
        }
      }
    }());
  }

  /// Dropped here only once the CLI has: turned down, it goes on with all
  /// of the conversation, and so does what is shown.
  @override
  Future<bool> rewind({
    required String itemId,
    required int index,
    required int turns,
    String? lastSeen,
  }) {
    final rewound = Completer<bool>();
    final queuedAtRequest = [..._queued];
    _rewindingCount++;
    _writes = _writes
        .then(
          (_) => _request('rewind_conversation', {
            'target_message_uuid': itemId,
            // The turn stopped may not have stopped yet: the CLI turns a
            // rewind down while one runs, unless it is to stop it.
            'interrupt_if_running': true,
            // Unsaid, a later message counts as unseen: turned down too.
            'last_seen_user_message_uuid': ?lastSeen,
          }),
        )
        .then((response) {
          // Turned down, it answers all the same.
          if (response['rewound'] == false) {
            throw ControlError(
              'rewind_conversation',
              '${response['error'] ?? response['reason'] ?? 'turned down'}',
            );
          }
          final qIdx = queuedAtRequest.indexOf(itemId);
          final dropped = qIdx >= 0
              ? queuedAtRequest.sublist(qIdx)
              : queuedAtRequest;
          for (final id in dropped) {
            _queued.remove(id);
            _held.remove(id);
          }
          final at = _turnKernels.indexWhere((t) => t.promptId == itemId);
          if (at >= 0) _turnKernels.removeRange(at, _turnKernels.length);
          _clearLastPrompt();
          emit(Rewound(nextSeq, itemId: itemId, index: index));
          emit(
            ItemRemoved(nextSeq, ClaudeTranslator.kernelSwitchItemId(itemId)),
          );
          // Its last request held what is rewound too.
          _usage?.clearContext();
          _toldContext = null;
          _resultsReading++;
          _resultsKnown = _resultsKnown && _results.rewind(itemId);
          unawaited(_refreshContext(completed: _onPlugin));
          rewound.complete(true);
        })
        .catchError((Object error) {
          emit(
            ItemUpserted(
              nextSeq,
              'rewind:$itemId',
              NoticeItem(NoticeKind.error, 'Could not rewind: $error'),
            ),
          );
          rewound.complete(false);
        })
        .whenComplete(() {
          if (_rewindingCount > 0) _rewindingCount--;
          if (!_disposed) _release();
        });
    return rewound.future;
  }

  @override
  bool get canFork => _forkSession != null && _sessionId != null;

  /// Copied where the session is kept, as Claude Code wrote it so far: a
  /// turn running goes on here alone.
  @override
  Future<SessionRecord?> fork({String? before, required String title}) async {
    final (forkSession, id) = (_forkSession, _sessionId);
    if (forkSession == null || id == null) return null;
    final into = _newSessionId();
    try {
      final path = await forkSession(
        _cwd,
        id,
        into,
        before: before,
        title: title,
      );
      return SessionRecord(
        id: into,
        title: title,
        updatedAt: DateTime.now(),
        cwd: _cwd,
        path: path,
      );
    } on Object catch (error) {
      emit(
        ItemUpserted(
          nextSeq,
          'fork:${before ?? id}',
          NoticeItem(NoticeKind.error, 'Could not fork: $error'),
        ),
      );
      return null;
    }
  }

  static final _random = math.Random.secure();

  /// A random UUID (v4), as Claude Code names its sessions.
  static String _newSessionId() {
    String hex(int length) =>
        [for (var i = 0; i < length; i++) _random.nextInt(16).toRadixString(16)]
            .join();
    final variant = (8 + _random.nextInt(4)).toRadixString(16);
    return '${hex(8)}-${hex(4)}-4${hex(3)}-$variant${hex(3)}-${hex(12)}';
  }

  @override
  void revertChanges({required String sinceTurn}) {
    unawaited(
      _request('rewind_files', {'user_message_id': sinceTurn})
          .then((response) {
            if (response['canRewind'] == false) {
              throw ControlError(
                'rewind_files',
                '${response['error'] ?? 'nothing to restore'}',
              );
            }
            emit(ChangesReverted(nextSeq));
          })
          .catchError((Object error) {
            emit(
              ItemUpserted(
                nextSeq,
                'revert:$sinceTurn',
                NoticeItem(
                  NoticeKind.error,
                  'Could not undo the changes: $error',
                ),
              ),
            );
          }),
    );
  }

  @override
  void rename(String title) {
    if (!_running) {
      _pendingTitle = title;
      return;
    }
    _sentTitles.add(title);
    _tell('rename_session', {'title': title, 'source': 'host'});
  }

  @override
  void stopTask(String taskId) => _tell('stop_task', {'task_id': taskId});

  @override
  void moveToBackground(String toolUseId) =>
      _tell('background_tasks', {'tool_use_id': toolUseId});

  @override
  bool get interruptStopsBackgroundTasks => !_interruptSparesBackground;

  // --- MCP servers ------------------------------------------------------------------

  @override
  List<McpServer>? get mcpServers => _servers;

  @override
  void refreshMcpServers() {
    unawaited(
      _request(
        'mcp_status',
        const {},
        const Duration(seconds: 20),
      ).then(_applyServers).catchError((_) {}),
    );
  }

  @override
  void setMcpServerEnabled(String name, bool enabled) {
    _setServerStatus(
      name,
      enabled ? McpServerStatus.pending : McpServerStatus.disabled,
    );
    _serverRequest('mcp_toggle', {'serverName': name, 'enabled': enabled});
  }

  @override
  void reconnectMcpServer(String name) {
    _setServerStatus(name, McpServerStatus.pending);
    _serverRequest('mcp_reconnect', {'serverName': name});
  }

  @override
  Future<Uri?> authenticateMcpServer(String name) async {
    final response = await _request('mcp_authenticate', {
      'serverName': name,
    }, const Duration(seconds: 60));
    final url = Uri.tryParse('${response['authUrl'] ?? ''}');
    if (url == null || !url.hasScheme) {
      refreshMcpServers();
      return null;
    }
    // The CLI takes the callback and reconnects: watch for it.
    unawaited(_awaitSignIn(name));
    return url;
  }

  Future<void> _awaitSignIn(String name) async {
    for (var i = 0; i < 60 && !_disposed && _running; i++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!_running) return;
      try {
        _applyServers(await _control!.request('mcp_status'));
      } on Object {
        return;
      }
      final server = _servers?.where((s) => s.name == name).firstOrNull;
      if (server == null || server.status != McpServerStatus.needsAuth) return;
    }
  }

  /// Runs [subtype] on a server, then reports where they all stand (a
  /// failure shows as the server's status).
  void _serverRequest(String subtype, Map<String, Object?> fields) {
    unawaited(
      _request(
        subtype,
        fields,
        const Duration(seconds: 60),
      ).then((_) {}).catchError((_) {}).whenComplete(refreshMcpServers),
    );
  }

  /// Shows [name] as [status] until the CLI reports it.
  void _setServerStatus(String name, McpServerStatus status) {
    final servers = _servers;
    if (servers == null) return;
    _servers = [
      for (final server in servers)
        server.name == name
            ? McpServer(
                name: server.name,
                status: status,
                scope: server.scope,
                version: server.version,
                tools: server.tools,
              )
            : server,
    ];
    emitInfoChanged();
  }

  void _applyServers(Map<String, Object?> status) {
    _servers = [
      for (final raw in status['mcpServers'] as List? ?? const [])
        if (raw is Map) _server(raw.cast<String, Object?>()),
    ];
    emitInfoChanged();
  }

  static McpServer _server(Map<String, Object?> raw) {
    final info = raw['serverInfo'];
    return McpServer(
      name: '${raw['name']}',
      status: switch (raw['status']) {
        'connected' => McpServerStatus.connected,
        'failed' => McpServerStatus.failed,
        'needs-auth' => McpServerStatus.needsAuth,
        'disabled' => McpServerStatus.disabled,
        _ => McpServerStatus.pending,
      },
      error: raw['error'] as String?,
      scope: (raw['scope'] ?? raw['source']) as String?,
      version: info is Map ? info['version'] as String? : null,
      tools: [
        for (final tool in raw['tools'] as List? ?? const [])
          if (tool is Map && tool['name'] is String) tool['name'] as String,
      ],
    );
  }

  @override
  Future<List<FileSuggestion>> suggestFiles(String query) async {
    try {
      final response = await _request('file_suggestions', {
        'query': query,
      }, const Duration(seconds: 5));
      return [
        for (final raw in response['suggestions'] as List? ?? const [])
          if (raw is Map && raw['path'] is String)
            FileSuggestion(raw['path'] as String),
      ];
    } on Object {
      return const [];
    }
  }

  // --- Questions ---------------------------------------------------------------------

  @override
  void answer(String requestId, InteractionAnswer answer) {
    final permission = _permissions.remove(requestId);
    if (permission?.sdk case final sdk?) {
      emit(InteractionResolved(nextSeq, requestId));
      if (!sdk.isCompleted) {
        sdk.complete(switch (answer) {
          ApprovalAnswer(:final decision) => decision,
          QuestionAnswer() => null,
        });
      }
      return;
    }
    final control = _control;
    if (permission == null || control == null) return;
    emit(InteractionResolved(nextSeq, requestId));
    if (permission.elicitation case (:final fields, :final url)?) {
      control.respond(requestId, switch (answer) {
        QuestionAnswer() => elicitationResult(fields, answer),
        ApprovalAnswer(decision: ApprovalDecision.deny) => {
          'action': 'decline',
        },
        ApprovalAnswer() => () {
          if (url != null && url.isNotEmpty) unawaited(_openLink(url));
          return {'action': 'accept'};
        }(),
      });
      return;
    }
    Map<String, Object?> allow({List<Object?>? rules}) => {
      'behavior': 'allow',
      'updatedInput': permission.input,
      'updatedPermissions': ?rules,
    };
    Map<String, Object?> deny(String message) => {
      'behavior': 'deny',
      'message': message,
    };
    control.respond(requestId, switch (answer) {
      QuestionAnswer(skipped: true) => deny(
        'The user dismissed the questions without answering.',
      ),
      QuestionAnswer(:final picks) => {
        'behavior': 'allow',
        'updatedInput': {
          ...permission.input,
          'answers': {
            for (final (i, question) in permission.questions.indexed)
              if (i < picks.length) question: picks[i].join(', '),
          },
        },
      },
      ApprovalAnswer(decision: ApprovalDecision.allowOnce) => allow(),
      ApprovalAnswer(decision: ApprovalDecision.allowAlways) => allow(
        rules: permission.suggestions,
      ),
      ApprovalAnswer(:final message) => deny(
        message == null || message.trim().isEmpty
            ? 'The user did not allow this.'
            : message,
      ),
    });
  }

  Future<void> _permission(
    String requestId,
    Map<String, Object?> request,
  ) async {
    final tool = request['tool_name'] as String? ?? 'Tool';
    final input = (request['input'] as Map?)?.cast<String, Object?>() ?? {};
    final suggestions = request['permission_suggestions'] as List? ?? const [];
    // Tools explicitly disallowed for this workspace (e.g. AskUserQuestion /
    // EnterPlanMode / ExitPlanMode in unattended Design Studio or orchestrator
    // workers) are denied immediately with actionable guidance.
    if (_workspace?.disallowedTools.contains(tool) ?? false) {
      _control!.respond(requestId, {
        'behavior': 'deny',
        'message':
            tool == 'AskUserQuestion' || (_workspace?.noQuestions ?? false)
            ? _noQuestions
            : _toolDisabled,
      });
      return;
    }
    // The plan is put to the user without waiting on them: its card
    // awaits, the turn ends, and their next message starts it (see
    // startBuilding) or says what should change. The CLI stays in Plan.
    if (tool == 'ExitPlanMode') {
      _control!.respond(requestId, {
        'behavior': 'deny',
        'message': ClaudeTranslator.planPresented,
      });
      return;
    }
    if (tool == 'AskUserQuestion' && (_workspace?.noQuestions ?? false)) {
      _control!.respond(requestId, {
        'behavior': 'deny',
        'message': _noQuestions,
      });
      return;
    }
    // Where no one is there to answer a question either (a bot's,
    // KernelWorkspace.approvesAll: the user reads its messages alone, on
    // their phone), it would wait for ever: asked in its words instead.
    if (tool == 'AskUserQuestion' && (_workspace?.approvesAll ?? false)) {
      _control!.respond(requestId, {
        'behavior': 'deny',
        'message': _askInWords,
      });
      return;
    }
    // The app's tools that ask the user themselves, in any mode (see
    // ClaudeSdkTool.asksItself): not asked twice.
    if (ClaudeSdkTools.called(tool)?.asksItself ?? false) {
      _control!.respond(requestId, {
        'behavior': 'allow',
        'updatedInput': input,
      });
      return;
    }
    // Answered here, with nothing shown: in Don't ask nothing that is not
    // pre-approved is asked about (the CLI asks in Plan all the same). A
    // question is always the user's to answer, in any mode: the approvals
    // are about what the agent does, not what it asks.
    if (_approval == 'dontAsk' && tool != 'AskUserQuestion') {
      _control!.respond(requestId, {'behavior': 'deny', 'message': _notAsked});
      return;
    }
    if (_fullAccessAllows(request)) {
      _control!.respond(requestId, {
        'behavior': 'allow',
        'updatedInput': input,
      });
      return;
    }
    final InteractionRequest interaction;
    var questions = const <String>[];
    switch (tool) {
      case 'AskUserQuestion':
        final raw = input['questions'] as List? ?? const [];
        questions = [
          for (final q in raw)
            if (q is Map) '${q['question']}',
        ];
        interaction = QuestionRequest(
          id: requestId,
          title: 'Claude has a question',
          questions: [
            for (final q in raw)
              if (q is Map)
                Question(
                  prompt: '${q['question']}',
                  header: '${q['header'] ?? ''}',
                  allowMultiple: q['multiSelect'] == true,
                  options: [
                    for (final option in q['options'] as List? ?? const [])
                      if (option is Map)
                        QuestionOption(
                          '${option['label']}',
                          description: '${option['description'] ?? ''}',
                          preview: option['preview'] as String?,
                        ),
                  ],
                ),
          ],
        );
      default:
        interaction = ApprovalRequest(
          id: requestId,
          title: _approvalTitle(tool, request),
          toolName: tool,
          reason: _clean(request['decision_reason'] as String?),
          preview: _preview(tool, input),
          alwaysAllowLabel: _describeRules(suggestions),
        );
    }
    _permissions[requestId] = _Permission(
      input,
      suggestions,
      questions,
      request: request,
    );
    emit(InteractionRequested(nextSeq, interaction));
  }

  /// Whether full access approves this request of the CLI's here (see
  /// _cliApproval): all but what is asked all the same (see
  /// _askedInFullAccess), and that too where no one is there to ask (a
  /// bot's, KernelWorkspace.approvesAll). A question is the user's in any
  /// mode, and so is what the classifier held back in Plan: what it never
  /// weighed (auto mode not there for the account, say, though the model
  /// has it) is approved, as it would be with no classifier.
  bool _fullAccessAllows(Map<String, Object?> request) =>
      _approval == 'bypassPermissions' &&
      request['tool_name'] != 'AskUserQuestion' &&
      request['decision_reason_type'] != 'classifier' &&
      ((_workspace?.approvesAll ?? false) || !_askedInFullAccess(request));

  /// Answers what is waiting on the user that the approvals now picked
  /// approve: switched to full access with a card up, it goes, as it would
  /// not have come.
  void _approveWaiting() {
    if (_approval != 'bypassPermissions') return;
    for (final MapEntry(key: id, value: permission) in [
      ..._permissions.entries,
    ]) {
      if (permission.sdk case final sdk?) {
        _permissions.remove(id);
        emit(InteractionResolved(nextSeq, id));
        if (!sdk.isCompleted) sdk.complete(ApprovalDecision.allowOnce);
      } else if (permission.request case final request?
          when _fullAccessAllows(request)) {
        _permissions.remove(id);
        emit(InteractionResolved(nextSeq, id));
        _control?.respond(id, {
          'behavior': 'allow',
          'updatedInput': permission.input,
        });
      }
    }
  }

  static String _approvalTitle(String tool, Map<String, Object?> request) {
    final name = request['display_name'] as String? ?? tool;
    final what = request['description'] as String?;
    return switch (tool) {
      'Bash' => 'Run this command?',
      'Edit' || 'MultiEdit' => 'Edit ${what ?? 'this file'}?',
      'Write' => 'Write ${what ?? 'this file'}?',
      'WebFetch' => 'Fetch ${what ?? 'this page'}?',
      _ => 'Use $name${what == null ? '' : ' · $what'}?',
    };
  }

  static ApprovalPreview? _preview(String tool, Map<String, Object?> input) {
    switch (tool) {
      case 'Bash':
        return CommandPreview(
          '${input['command'] ?? ''}',
          description: input['description'] as String?,
        );
      case 'Edit':
        return DiffPreview(
          '${input['file_path'] ?? ''}',
          _lines(
            '${input['old_string'] ?? ''}',
            '${input['new_string'] ?? ''}',
          ),
        );
      case 'MultiEdit':
        return DiffPreview('${input['file_path'] ?? ''}', [
          for (final edit in input['edits'] as List? ?? const [])
            if (edit is Map)
              ..._lines(
                '${edit['old_string'] ?? ''}',
                '${edit['new_string'] ?? ''}',
              ),
        ]);
      case 'Write':
        final content = '${input['content'] ?? ''}'.split('\n');
        return DiffPreview('${input['file_path'] ?? ''}', [
          for (final (i, line) in content.take(200).indexed)
            DiffLine(DiffLineType.added, i + 1, line),
        ]);
      default:
        if (input.isEmpty) return null;
        return TextPreview(const JsonEncoder.withIndent('  ').convert(input));
    }
  }

  static List<DiffLine> _lines(String before, String after) => [
    if (before.isNotEmpty)
      for (final (i, line) in before.split('\n').indexed)
        DiffLine(DiffLineType.removed, i + 1, line),
    if (after.isNotEmpty)
      for (final (i, line) in after.split('\n').indexed)
        DiffLine(DiffLineType.added, i + 1, line),
  ];

  /// What "always allow" would allow, in words; null when the CLI offers
  /// no rule.
  static String? _describeRules(List<Object?> suggestions) {
    final parts = <String>[];
    for (final raw in suggestions) {
      if (raw is! Map) continue;
      switch (raw['type']) {
        case 'setMode':
          parts.add(switch (raw['mode']) {
            'acceptEdits' => 'accept edits for this session',
            'bypassPermissions' => 'skip permissions for this session',
            final mode => 'switch to $mode',
          });
        case 'addRules' || 'replaceRules':
          for (final rule in raw['rules'] as List? ?? const []) {
            if (rule is! Map) continue;
            final content = rule['ruleContent'];
            parts.add(
              content == null
                  ? 'always allow ${rule['toolName']}'
                  : 'always allow ${rule['toolName']}($content)',
            );
          }
        case 'addDirectories':
          parts.add('allow ${(raw['directories'] as List?)?.join(', ')}');
      }
    }
    if (parts.isEmpty) return null;
    final text = parts.join(', ');
    return text[0].toUpperCase() + text.substring(1);
  }

  static String? _clean(String? text) =>
      text?.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '').trim();

  // --- Output -------------------------------------------------------------------------

  bool _isStaleResult(Map<String, Object?> message) {
    if (message['type'] != 'result') return false;
    final turnId = message['turn_id'];
    return turnId is String && turnId.isNotEmpty && turnId != _turn;
  }

  void _receive(Map<String, Object?> message) {
    if (_control?.receive(message) ?? false) return;
    if (!(_isStaleResult(message) && _turn != null)) {
      _usage?.receive(message);
    }
    if (message['type'] == 'stream_event') {
      final told = _toldContext;
      _toldContext = _usage?.mainContextTokens ?? _toldContext;
      if (_toldContext != told) _reportContext();
    }
    if (message['type'] case 'assistant' || 'user'
        when _results.add(message) && _resultsKnown) {
      _reportContext();
    }
    if (message['type'] case 'assistant' || 'user') _scheduled.receive(message);
    switch (message['type']) {
      case ClaudeExit.type:
        _exited(
          message['code'] as int? ?? 0,
          message['stderr'] as String? ?? '',
          executable: message['executable'] as String?,
        );
      case 'control_request':
        _controlRequest(message);
      case 'control_cancel_request':
        final id = message['request_id'] as String?;
        if (id != null && _permissions.remove(id) != null) {
          emit(InteractionResolved(nextSeq, id));
        }
      case 'system' when message['subtype'] == 'init':
        _sessionId = message['session_id'] as String? ?? _sessionId;
        _reportedModel = message['model'] as String?;
        // Started again on the model picked, not on the one in its place.
        if (_reportedModel != _fallback) _fallback = null;
        if (message['capabilities'] case final List<Object?> capabilities) {
          _sendsNow = capabilities.contains('interrupt_send_now_v1');
          _interruptSparesBackground = capabilities.contains(
            'interrupt_spares_background_v1',
          );
        }
        if (message['claude_code_version'] case final String version) {
          _handsOver = _versionHandsOver(version);
        }
        if (message.containsKey('effort')) {
          _appliedEffort = message['effort'] as String?;
        }
        if (message['permissionMode'] case final String mode) {
          _reported(mode);
        }
        // Only the servers up at start: the full list is asked for.
        if (message['mcp_servers'] case final List<Object?> servers
            when servers.isNotEmpty && _servers == null) {
          _servers = [
            for (final raw in servers)
              if (raw is Map) _server(raw.cast<String, Object?>()),
          ];
        }
        _catalog = _catalog.copyWith(
          terminalOnly: [
            for (final name
                in message['terminal_slash_commands'] as List? ?? const [])
              '$name',
          ],
        );
        emitInfoChanged();
      case 'system' when message['subtype'] == 'status':
        if (message['permissionMode'] case final String mode) {
          _reported(mode);
        }
        // The model asked with no turn under way here: the CLI took up a
        // prompt of its own (a background task's notice, a scheduled one).
        // It is at work all the same: shown, and stopped, as any turn.
        if (message['status'] == 'requesting' && _turn == null) {
          _scheduled.woke();
          final continues = _pendingTaskNotification ? _lastPromptTurnId : null;
          _beginTurn(
            '${message['uuid'] ?? 'own:$nextSeq'}',
            unprompted: true,
            continuesTurnId: continues,
          );
        }
        _translator.translate(message);
      case 'system' when message['subtype'] == 'compact_boundary':
        _translator.translate(message);
        _compacted(message);
      // The picked model's safeguards flagged a message: the session goes
      // on on another (a subagent's alone, 'local', leaves it as it is).
      case 'system' when message['subtype'] == 'model_refusal_fallback':
        if (message['fallback_model'] case final String model
            when model.isNotEmpty && message['scope'] != 'local') {
          _fallback = model;
          emitInfoChanged();
        }
        _translator.translate(message);
      case 'system' when message['subtype'] == 'session_state_changed':
        _cliWorking = message['state'] != 'idle';
        if (!_cliWorking) _clearCancelWatchdog();
        // A turn's checks of the goal are all kept by now.
        if (!_cliWorking) _syncGoal();
        if (!_cliWorking && _releaseWanted) release();
        _syncIdleReleaseTimer();
      // Its name as it stands, at start and on each change. The host's own
      // come back too, in the order sent: not told. Nor the old name, told
      // at start while the host's waits to be sent.
      case 'system' when message['subtype'] == 'session_title_changed':
        if (message['title'] case final String named
            when named.trim().isNotEmpty) {
          final title = named.trim();
          final sent = _sentTitles.indexOf(title);
          if (sent >= 0) {
            _sentTitles.removeRange(0, sent + 1);
          } else if (_pendingTitle == null) {
            emit(
              SessionRenamed(
                nextSeq,
                title,
                automatic: message['automatic'] == true,
              ),
            );
          }
        }
      case 'system' when message['subtype'] == 'commands_changed':
        _catalog = _catalog.copyWith(
          commands: _commandsFrom(message['commands']),
        );
        emitInfoChanged();
      case 'system' when message['subtype'] == 'swarm_update':
        if (message['swarm'] case final Map<Object?, Object?> raw) {
          final snapshot = SwarmSnapshot.fromJson(raw.cast<String, Object?>());
          if (!_liveSwarmSeen &&
              _context.resume != null &&
              _restoredSwarm == null) {
            if (_firstSentAt case final firstSentAt?) {
              final cutoff = firstSentAt.subtract(const Duration(seconds: 5));
              if (_translator.recordSwarmHistoryBefore(snapshot, cutoff)) {
                _restoredSwarm = snapshot;
              }
            } else {
              _restoredSwarm = snapshot;
              _translator.recordSwarmHistory(snapshot);
            }
          }
          _liveSwarmSeen = true;
          _translator.applySwarm(snapshot);
          emit(SwarmReported(nextSeq, snapshot));
        }
      case 'system' when message['subtype'] == 'subagent_transcript':
        if (message['tool_use_id'] case final String toolUseId
            when toolUseId.isNotEmpty) {
          final rawSteps = message['steps'] as List? ?? const [];
          final steps = [
            for (final raw in rawSteps)
              if (raw is Map)
                SwarmWorkerStep.fromJson(raw.cast<String, Object?>()),
          ];
          if (steps.isNotEmpty) {
            _translator.applySubagentTranscript(toolUseId, steps);
          }
        }
      case 'system' when message['subtype'] == 'context_usage':
        if (message['usage'] case final Map<Object?, Object?> usage) {
          _applyContextUsage(
            usage.cast<String, Object?>(),
            completed: true,
            contextRequest: _usage?.mainContextRequest,
          );
        }
      case 'system' when message['subtype'] == 'output_reported':
        _outputReported(message);
      case 'assistant':
        final told = _toldContext;
        if (_countRequest(message)) _reportStats();
        if (_usage case final usage?) {
          _toldContext = usage.mainContextTokens ?? told;
        }
        if (_toldContext != told) _reportContext();
        if (message['error'] == 'rate_limit') {
          _limitSaid(message['message']);
          _accountsLimited();
        }
        if (message['error'] case final String error when error.isNotEmpty) {
          _turnError = true;
        } else if (message['parent_tool_use_id'] == null) {
          _turnError = false;
        }
        _translator.translate(message);
      case 'result':
        _result(message);
      case 'rate_limit_event':
        _rateLimits(message['rate_limit_info']);
      case 'system' when message['subtype'] == 'task_notification':
        if (_turn == null) _pendingTaskNotification = true;
        _translator.translate(message);
      case 'command_lifecycle':
        _lifecycle(message);
      default:
        if (message['type'] == 'user' &&
            message['parent_tool_use_id'] == null) {
          if (_isUserTrigger(
            message,
            'task-notification',
            '<task-notification>',
          )) {
            if (_turn == null) _pendingTaskNotification = true;
          } else if (_isUserTrigger(
            message,
            'teammate-message',
            '<teammate-message',
          )) {
            _pendingTaskNotification = false;
          }
        }
        _translator.translate(_ownBlocks(message));
    }
    if (_releaseWanted && _running && !_busy && !_scheduled.pending) {
      release();
    } else {
      _syncIdleReleaseTimer();
    }
  }

  static bool _isUserTrigger(
    Map<String, Object?> message,
    String originKind,
    String prefix,
  ) {
    final origin = message['origin'];
    if (origin is Map && origin['kind'] == originKind) return true;
    final body = message['message'];
    if (body is! Map) return false;
    final content = body['content'];
    if (content is String) return content.trimLeft().startsWith(prefix);
    if (content is List) {
      for (final block in content) {
        if (block is Map &&
            block['type'] == 'text' &&
            block['text'] is String &&
            (block['text'] as String).trimLeft().startsWith(prefix)) {
          return true;
        }
      }
    }
    return false;
  }

  void _controlRequest(Map<String, Object?> message) {
    final id = message['request_id'] as String?;
    final request = (message['request'] as Map?)?.cast<String, Object?>();
    final control = _control;
    if (id == null || request == null || control == null) return;
    switch (request['subtype']) {
      case 'can_use_tool':
        unawaited(_permission(id, request));
      case 'elicitation':
        _elicitation(id, request);
      case 'mcp_message':
        unawaited(_mcpMessage(id, request));
      case 'hook_callback':
        unawaited(_hookCallback(id, request));
      default:
        control.refuse(id, 'Not supported by this client');
    }
  }

  // --- Edits, as they are made ------------------------------------------------

  @override
  set editWatch(EditWatch? watch) => _editWatch = watch;
  EditWatch? _editWatch;

  /// The hooks it has the CLI call back, around each edit of the agent's or
  /// a subagent's, for an [EditWatch].
  static const _beforeEdit = 'baocode-before-edit';
  static const _afterEdit = 'baocode-after-edit';
  static const _editTools = 'Edit|Write|MultiEdit|NotebookEdit';

  static final Map<String, Object?> _editHooks = {
    'PreToolUse': [
      {
        'matcher': _editTools,
        'hookCallbackIds': [_beforeEdit],
      },
    ],
    // Done, failed, or not let do.
    for (final event in const [
      'PostToolUse',
      'PostToolUseFailure',
      'PermissionDenied',
    ])
      event: [
        {
          'matcher': _editTools,
          'hookCallbackIds': [_afterEdit],
        },
      ],
  };

  /// How long an edit waits on the watch at most.
  static const _editWait = Duration(seconds: 10);

  /// One of [_editHooks] called back: the watch told of the edit, and the
  /// CLI answered once it is done with it (the edit waits on that).
  Future<void> _hookCallback(String id, Map<String, Object?> request) async {
    final input = (request['input'] as Map?)?.cast<String, Object?>();
    final tool = (input?['tool_input'] as Map?)?.cast<String, Object?>();
    final path = tool?['file_path'] ?? tool?['notebook_path'];
    final callbackId = request['callback_id'];
    if (callbackId == _beforeEdit &&
        path is String &&
        path.isNotEmpty &&
        !ClaudeTranslator.isPlanPath(path)) {
      final conflict = SessionTools.validateFileEdit(
        sessionId: _sessionId ?? '',
        filePath: path,
        cwd: _cwd,
      );
      if (conflict != null && conflict.trim().isNotEmpty) {
        _control?.respond(id, {
          'hookSpecificOutput': {
            'hookEventName': 'PreToolUse',
            'permissionDecision': 'deny',
            'permissionDecisionReason': conflict.trim(),
          },
        });
        return;
      }
    }
    final watch = _editWatch;
    // A plan file is not a change to review.
    if (watch != null &&
        path is String &&
        path.isNotEmpty &&
        !ClaudeTranslator.isPlanPath(path)) {
      final told = switch (callbackId) {
        _beforeEdit => watch.beforeEdit(path),
        _afterEdit => watch.afterEdit(path),
        _ => null,
      };
      try {
        await told?.timeout(_editWait);
      } on Object {
        // The edit goes on all the same.
      }
    }
    _control?.respond(id, const {});
  }

  /// What the agent says to one of the app's own MCP servers (see
  /// claude_sdk_tools.dart), answered.
  Future<void> _mcpMessage(String id, Map<String, Object?> request) async {
    final message = (request['message'] as Map?)?.cast<String, Object?>();
    if (request['server_name'] != ClaudeSdkTools.server || message == null) {
      _control?.refuse(id, 'No such server');
      return;
    }
    final response = await ClaudeSdkTools.handle(
      message,
      ClaudeSdkCall(
        cwd: _cwd,
        sessionId: _sessionId,
        cancelled: _sdkCallsCancelled.future,
        ask: _sdkAsk,
      ),
    );
    _control?.respond(id, {'mcp_response': response});
  }

  int _sdkAsks = 0;

  /// One of the app's own tools asks the user: on the conversation, as the
  /// CLI's requests are; but answered to the tool. Given up as the turn
  /// ends; null where no one is there to ask. In full access not asked:
  /// allowed, as the CLI's own actions are.
  Future<ApprovalDecision?> _sdkAsk(ApprovalRequest request) {
    if (_approval == 'bypassPermissions') {
      return Future.value(ApprovalDecision.allowOnce);
    }
    // No one there (a bot's), or Don't ask: not allowed.
    if ((_workspace?.approvesAll ?? false) || _approval == 'dontAsk') {
      return Future.value();
    }
    final id = 'baocode-${++_sdkAsks}';
    final answered = Completer<ApprovalDecision?>();
    _permissions[id] = _Permission(const {}, const [], const [], sdk: answered);
    emit(
      InteractionRequested(
        nextSeq,
        ApprovalRequest(
          id: id,
          title: request.title,
          toolName: request.toolName,
          reason: request.reason,
          preview: request.preview,
          alwaysAllowLabel: request.alwaysAllowLabel,
        ),
      ),
    );
    return answered.future;
  }

  /// An MCP server asks the user for input: its form as questions, or a
  /// link to visit as leave to open it. Asked in any mode, as a question
  /// of the agent's is: it is not an action the approvals cover.
  void _elicitation(String requestId, Map<String, Object?> request) {
    if (_workspace?.noQuestions ?? false) {
      _control!.respond(requestId, {'action': 'decline'});
      return;
    }
    final server =
        request['display_name'] as String? ??
        request['mcp_server_name'] as String? ??
        'MCP';
    final message = _clean(request['message'] as String?) ?? '';
    final InteractionRequest interaction;
    var fields = const <ElicitationField>[];
    if (request['mode'] == 'url') {
      final url = request['url'] as String? ?? '';
      interaction = ApprovalRequest(
        id: requestId,
        title:
            request['title'] as String? ?? '$server wants you to open a link',
        toolName: 'mcp__$server',
        reason: message.isEmpty ? null : message,
        preview: TextPreview(url),
      );
    } else {
      fields = elicitationFields(request['requested_schema']);
      interaction = QuestionRequest(
        id: requestId,
        title: request['title'] as String? ?? '$server asks for input',
        questions: elicitationQuestions(message, fields),
      );
    }
    _permissions[requestId] = _Permission(
      const {},
      const [],
      const [],
      elicitation: (fields: fields, url: request['url'] as String?),
    );
    emit(InteractionRequested(nextSeq, interaction));
  }

  void _lifecycle(Map<String, Object?> message) {
    final id = message['command_uuid'] as String?;
    if (id == null) return;
    _cuttingIn.remove(id);
    switch (message['state']) {
      case 'started':
        _clearCancelWatchdog();
        _held.remove(id);
        _holdingOnError.remove(id);
        if (_queued.remove(id)) {
          emit(
            ItemUpserted(nextSeq, id, switch (_sent[id]) {
              final turn? => _sentItem(turn),
              null => UserMessageItem(text: '', sentAt: DateTime.now()),
            }),
          );
        }
        if (_turn != id &&
            _sent.containsKey(id) &&
            !_stoppedTurns.contains(id)) {
          _beginTurn(id);
        }
        _release();
      case 'cancelled':
        final holdingOnError = _holdingOnError.containsKey(id);
        _held.remove(id);
        if (_queued.remove(id)) _emitRemovedOrDefer(id);
        if (!holdingOnError) _release();
    }
  }

  void _result(Map<String, Object?> message) {
    final stale = _isStaleResult(message);
    final resultTurnId = message['turn_id'];
    final matchesWatchdog =
        !stale ||
        (resultTurnId is String &&
            resultTurnId.isNotEmpty &&
            resultTurnId == _cancelWatchdogTurnId);
    if (matchesWatchdog) _clearCancelWatchdog();
    // The session's cost so far: the turn's is what it grew by (all of it
    // when it fell, the CLI having started over). On the first result of a
    // resumed session without an explicit turn_cost_usd, treat total_cost_usd
    // as the historical baseline so prior turns are not attributed to this one.
    double? turnCost;
    if (message['total_cost_usd'] case final num cost) {
      final hadBaseline = _cost != null;
      final before = _cost ?? 0;
      _cost = cost.toDouble();
      if (hadBaseline || !_resumedLaunch) {
        turnCost = _cost! >= before ? _cost! - before : _cost;
      }
      _reportStats();
    }
    if (stale) {
      if (_turn == null) {
        unawaited(_refreshContext(completed: _custom == null || _onPlugin));
      }
      return;
    }
    if (_onPlugin) {
      if (message['turn_cost_usd'] case final num cost
          when cost.isFinite && cost >= 0) {
        turnCost = cost.toDouble();
      }
    }
    var pluginSignInNeeded = false;
    if (message['is_error'] == true && message['result'] is String) {
      final error = message['result'] as String;
      if (_limitResetsAt == null) _limitSaid(error);
      _accountsLimited();
      if (error.isNotEmpty) {
        final host = _remoteHost;
        final pluginId = _launched?.pluginId;
        final builtinLogin = _launchedProvider.isEmpty;
        final String noticeText;
        if (pluginId != null) {
          if (_looksLikeSignInRequired(error)) {
            pluginSignInNeeded = true;
          }
          noticeText = error;
        } else if (builtinLogin &&
            host != null &&
            !_isPermissionError(message) &&
            _notLoggedIn(error)) {
          // On a host over SSH running Claude Code's built-in login: explain
          // why it may appear logged out (e.g. locked macOS keychain) and how
          // to fix it. Never attach this to plugins, custom upstreams, or
          // authenticated 403 permission denials (e.g. org-disabled OAuth).
          noticeText = '$error\n\n${remoteLoginHint(host)}';
        } else {
          noticeText = error;
        }
        emit(
          ItemUpserted(
            nextSeq,
            'error:${message['uuid'] ?? _turn}',
            NoticeItem(NoticeKind.error, noticeText),
          ),
        );
      }
    }
    final activeTurn = _turn;
    final isError = message['is_error'] == true || _turnError;
    final subtype = message['subtype'];
    final abnormalSubtype = subtype is String && subtype != 'success';
    final missingStatus = subtype == null && message['is_error'] != false;
    final interrupted = isError || abnormalSubtype || missingStatus;
    _endTurn(
      interrupted: interrupted,
      worked: switch (message['duration_ms']) {
        final num ms => Duration(milliseconds: ms.round()),
        _ => null,
      },
      // Its tokens as the result counts them, for when none streamed (its
      // API time is the session's, too coarse for a speed).
      usage: switch (message['usage']) {
        final Map<Object?, Object?> usage => _turnUsageFromResult(
          usage,
          costUsd: turnCost,
        ),
        _ => TurnUsage(costUsd: turnCost),
      },
    );
    if (activeTurn != null) {
      if (interrupted) {
        _holdQueuedAfterError();
      } else if (!pluginSignInNeeded) {
        _startNextQueued();
      }
    }
    if (pluginSignInNeeded) {
      // Drop the unauthenticated transport so the next turn after signing in
      // starts a fresh process that picks up the new credentials.
      release();
    } else {
      unawaited(_refreshContext(completed: _custom == null || _onPlugin));
    }
  }

  void _outputReported(Map<String, Object?> message) {
    final turn = _turn;
    if (turn == null) return;
    final turnId = message['turn_id'];
    if (turnId is String && turnId.isNotEmpty && turnId != turn) return;
    final raw = message['output'];
    if (raw is! Map) return;
    final tokens = claudeInt(raw['tokens']);
    if (tokens == null || tokens < 0) return;
    final tokensPerSecond = switch (raw['tokens_per_second']) {
      final num n when n.isFinite && n > 0 => n.toDouble(),
      _ => null,
    };
    final estimated = switch (raw['estimated_tokens_per_second']) {
      final num n when n.isFinite && n > 0 => n.toDouble(),
      _ => null,
    };
    _translator.reportOutput(
      TurnOutput(
        tokens: tokens,
        tokensPerSecond: tokensPerSecond,
        estimatedTokensPerSecond: estimated,
      ),
    );
  }

  TurnUsage _turnUsageFromResult(
    Map<Object?, Object?> usage, {
    double? costUsd,
  }) {
    final input = [
      'input_tokens',
      'cache_creation_input_tokens',
      'cache_read_input_tokens',
    ].fold<int>(0, (sum, key) => sum + (claudeInt(usage[key]) ?? 0));
    final output = claudeInt(usage['output_tokens']);
    // Preserve total-only plugin usage for turn display without mis-attributing
    // the count as input/output breakdown tokens.
    final totalOnly = switch (claudeInt(usage['total_tokens'])) {
      final int n when _onPlugin && n > 0 && input == 0 && (output ?? 0) == 0 =>
        n,
      _ => null,
    };
    final tokensPerSecond = switch (usage['tokens_per_second']) {
      final num n when n.isFinite && n > 0 => n.toDouble(),
      _ => null,
    };
    return TurnUsage(
      inputTokens: totalOnly != null ? null : input,
      outputTokens: totalOnly != null ? null : output,
      totalTokens: totalOnly,
      tokensPerSecond: tokensPerSecond,
      costUsd: costUsd,
    );
  }

  // --- Goal ------------------------------------------------------------------------

  /// A reading of the goal under way, and whether another is wanted once
  /// it is done.
  Future<void>? _goalReading;
  bool _goalAgain = false;

  /// The goal records there were at the first reading: a goal met or given
  /// up on before is not shown as just met.
  int? _goalSeen;

  /// The hooks and the records disagreed at the last reading: read again a
  /// moment later, once.
  Timer? _goalRetry;
  bool _goalRetried = false;

  /// Has the goal as Claude Code now has it (see claude_goal.dart): one
  /// reading at a time, the last asked for done after it.
  void _syncGoal() {
    if (_disposed) return;
    if (_goalReading != null) {
      _goalAgain = true;
      return;
    }
    _goalReading = _readGoalNow().whenComplete(() {
      _goalReading = null;
      if (_goalAgain) {
        _goalAgain = false;
        _syncGoal();
      }
    });
  }

  Future<void> _readGoalNow() async {
    final id = _sessionId;
    if (id == null) return;
    final control = _control;
    // Asked of both at once; either may not answer (an older CLI, a host
    // gone).
    final (hooks, records) = await (
      _orNull(
        control?.request('get_hooks_listing', {}, const Duration(seconds: 10)),
      ),
      _orNull(_readGoal?.call(_cwd, id)),
    ).wait;
    if (_disposed || (hooks == null && records == null)) return;
    if (records != null) {
      _goalSeen ??= _context.resume == null ? 0 : records.length;
    }
    final kept = keptGoal(records ?? const [], seen: _goalSeen ?? 0);
    final goal = hooks == null ? kept : goalInEffect(kept, hookedGoal(hooks));
    _translator.reportGoal(goal);
    // The file is written a moment after the hooks change.
    if (hooks != null && records != null && goal != kept) {
      if (!_goalRetried) {
        _goalRetried = true;
        _goalRetry?.cancel();
        _goalRetry = Timer(const Duration(seconds: 1), _syncGoal);
      }
    } else {
      _goalRetried = false;
    }
  }

  /// What [future] comes to; null when it fails, or there is none.
  static Future<T?> _orNull<T>(Future<T>? future) async {
    try {
      return await future;
    } on Object {
      return null;
    }
  }

  /// What the account it is logged in as is called, for its calls kept:
  /// its Claude plan's, else Anthropic's API.
  static String? _planName(Object? account) {
    if (account is! Map) return null;
    if (account['subscriptionType'] case final String plan
        when plan.trim().isNotEmpty) {
      final name = plan.trim();
      // Told as `max`, or already as `Claude Max`.
      if (name.toLowerCase().startsWith('claude')) return name;
      return 'Claude ${name[0].toUpperCase()}${name.substring(1)}';
    }
    return account['apiKeySource'] != null ? 'Anthropic API' : null;
  }

  /// The plan's limits as last told, by their type (`five_hour`…), for the
  /// calls kept.
  static ClaudeQuotaReading get _quota {
    final utilization = <String, double>{};
    final resetsAt = <String, DateTime>{};
    for (final limit in _limits) {
      final type = _limitTypes[limit.label] ?? limit.label;
      utilization[type] = limit.utilization;
      if (limit.resetsAt case final at?) resetsAt[type] = at;
    }
    return (utilization: utilization, resetsAt: resetsAt);
  }

  static final _limitTypes = {
    for (final type in const [
      'five_hour',
      'seven_day',
      'seven_day_opus',
      'seven_day_sonnet',
      'seven_day_overage_included',
    ])
      _limitLabel(type): type,
  };

  static String _limitLabel(Object? type) => switch (type) {
    'five_hour' => '5-hour limit',
    'seven_day' => 'Weekly limit',
    'seven_day_opus' => 'Weekly Opus limit',
    'seven_day_sonnet' => 'Weekly Sonnet limit',
    'seven_day_overage_included' => 'Weekly with extra usage',
    _ => '$type',
  };

  @override
  DateTime? get usageLimitResetsAt => usageLimitApplies ? _limitResetsAt : null;

  /// Another provider's model picked: the next message goes there, the
  /// limit hit no bar to it. None hit, whether the one picked has a limit
  /// known here.
  @override
  bool get usageLimitApplies =>
      _limitResetsAt == null ? _hasLimit(_model) : _limitOn == _providerKey;

  @override
  bool usageLimitAppliesTo(String model) => _hasLimit(model);

  /// Whether [model] is held to a limit known here: the plan's, or its
  /// ChatGPT accounts' quota; not another provider's.
  bool _hasLimit(String? model) {
    if (parsePluginModelRef(model) != null) return false;
    return switch (_providers.resolve(model)) {
      (final provider, _) => provider.protocol.usesAccounts,
      null => true,
    };
  }

  /// The usage limit is hit, to reset [at]; null, it no longer holds.
  /// [on] is whose: '' the plan's, else the provider's of [_accountsLimited].
  void _limitHit(DateTime? at, {String on = ''}) {
    // A provider's limits are its own, and so is what it says of them:
    // its accounts' quota is learned of them, not of the CLI.
    if (at != null && on != _launchedProvider) return;
    if (at == _limitResetsAt && on == _limitOn) return;
    _limitResetsAt = at;
    _limitOn = on;
    emitInfoChanged();
  }

  /// A turn failed on a provider of ChatGPT accounts: if each one is out
  /// of quota, its limit is hit, to reset as the first is back.
  void _accountsLimited() {
    if (_launchedProvider.isEmpty) return;
    if (_custom case (final provider, _) when provider.protocol.usesAccounts) {
      if ((_codex ?? codexService).backAt(provider) case final at?) {
        _limitHit(at, on: _launchedProvider);
      }
    }
  }

  /// When the limit hit resets, as [said] (an error's text, or the
  /// message it is in) says it; nothing where it does not.
  void _limitSaid(Object? said) {
    final text = switch (said) {
      final String text => text,
      {'content': final List<Object?> content} => [
        for (final block in content)
          if (block case {'type': 'text', 'text': final String text}) text,
      ].join('\n'),
      _ => '',
    };
    if (_limitResetsAt != null || text.isEmpty) return;
    // A remote project's agent says the time in its host's zone.
    final at = parseUsageLimitReset(
      text,
      now: DateTime.now(),
      localZone: _remoteHost == null ? localTimeZone() : null,
    );
    if (at != null && (_remoteHost == null || _zoneSaid(text) == null)) {
      _limitHit(at);
    }
  }

  /// The zone a reset time is said in, if it says one.
  static String? _zoneSaid(String text) =>
      RegExp(r'resets [^(\n]*\(([^)]+)\)').firstMatch(text)?[1];

  /// From a `rate_limit_event`, sent as a reply changes the usage: the
  /// windows, or near a limit just that one. Rejected, the limit is hit:
  /// it says when it resets.
  void _rateLimits(Object? info) {
    if (info is! Map) return;
    if (info['status'] == 'rejected') {
      final resets = [
        if (info['resetsAt'] case final int at) at,
        if (info['unifiedWindows'] case final Map<Object?, Object?> windows)
          for (final window in windows.values)
            // The windows used up: those that hold it back.
            if (window case {'resetsAt': final int at} && final Map used
                when used['status'] == 'rejected' ||
                    switch (used['utilization']) {
                      final num utilization => utilization >= 1,
                      _ => false,
                    })
              at,
      ];
      if (resets.isNotEmpty) {
        _limitResetsAt = null;
        _limitHit(
          DateTime.fromMillisecondsSinceEpoch(resets.reduce(math.max) * 1000),
        );
      }
    }
    RateLimitWindow window(Object? type, Object? utilization, Object? resets) =>
        RateLimitWindow(
          _limitLabel(type),
          (utilization! as num).toDouble(),
          resetsAt: resets is int
              ? DateTime.fromMillisecondsSinceEpoch(resets * 1000)
              : null,
        );
    if (info['unifiedWindows'] case final Map<Object?, Object?> windows) {
      _updateLimits([
        for (final MapEntry(:key, :value) in windows.entries)
          if (value is Map && value['utilization'] is num)
            window(key, value['utilization'], value['resetsAt']),
      ]);
    } else if (info['utilization'] is num && info['rateLimitType'] != null) {
      _updateLimits([
        window(info['rateLimitType'], info['utilization'], info['resetsAt']),
      ]);
    }
  }

  /// Takes [windows] in place of what was known of them, the others kept,
  /// and shows them in every session.
  static void _updateLimits(List<RateLimitWindow> windows) {
    if (windows.isEmpty) return;
    final fresh = {for (final window in windows) window.label: window};
    _limits = [
      for (final limit in _limits) fresh.remove(limit.label) ?? limit,
      ...fresh.values,
    ];
    _reportAll();
  }

  static void _reportAll() {
    for (final kernel in _live) {
      kernel._reportStats();
    }
  }

  PluginQuotaSnapshot? get _pluginQuotaSnapshot {
    final plugin = _plugin;
    if (plugin == null) return null;
    return KernelPluginManager.current?.quotaOf(plugin.record.id);
  }

  List<RateLimitWindow> get _currentPluginLimits {
    final snapshot = _pluginQuotaSnapshot;
    if (snapshot == null || isPluginQuotaEmpty(snapshot)) return const [];
    return pluginQuotaToLimits(snapshot);
  }

  LimitsState get _currentPluginLimitsState {
    final plugin = _plugin;
    final manager = KernelPluginManager.current;
    if (plugin == null || manager == null) return LimitsState.idle;
    if (manager.isLoadingQuota(plugin.record.id)) {
      return LimitsState.checking;
    }
    final snapshot = manager.quotaOf(plugin.record.id);
    if (snapshot != null && !isPluginQuotaEmpty(snapshot)) {
      return LimitsState.idle;
    }
    if (manager.quotaError(plugin.record.id) != null) {
      return LimitsState.unavailable;
    }
    return LimitsState.idle;
  }

  void _pluginQuotaChanged() {
    if (_disposed || !_onPlugin) return;
    _reportStats();
  }

  @override
  List<RateLimitWindow> get accountLimits =>
      _onPlugin ? _currentPluginLimits : _limits;

  @override
  String? get usageAccount {
    final raw = _pluginQuotaSnapshot?.account?.trim();
    if (raw == null || raw.isEmpty) return null;
    return maskPluginAccount(raw);
  }

  // The account's usage, asked for (as `/usage` does): no more than once in
  // [_usageFresh], and one request at a time for all sessions.
  static Future<void>? _fetchingUsage;
  static DateTime? _usageFetchedAt;
  static LimitsState _limitsState = LimitsState.idle;
  static String? _limitsOffBy;
  static const _usageFresh = Duration(seconds: 30);

  /// How often, and how far apart, the usage is asked for while Claude
  /// Code has none to give: its own fetch of it may still be under way.
  @visibleForTesting
  static int usageAttempts = 3;
  @visibleForTesting
  static Duration usageRetryDelay = const Duration(seconds: 3);

  /// Forgets what is known of the account, as a new start of the app.
  @visibleForTesting
  static void forgetAccount() {
    _limits = const [];
    _usageFetchedAt = null;
    _limitsState = LimitsState.idle;
    _limitsOffBy = null;
  }

  @override
  Future<void> refreshUsage({bool force = false}) {
    if (_plugin case final plugin?) {
      if (!plugin.record.manifest.capabilities.contains(
        KernelCapability.quota,
      )) {
        return Future.value();
      }
      final manager = KernelPluginManager.current;
      if (manager == null) return Future.value();
      return manager.refreshPluginQuota(plugin.record.id, force: force).then((
        _,
      ) {
        if (!_disposed) _reportStats();
      });
    }
    if (!force &&
        _usageFetchedAt != null &&
        DateTime.now().difference(_usageFetchedAt!) < _usageFresh) {
      return Future.value();
    }
    return _fetchingUsage ??= _fetchUsage().whenComplete(
      () => _fetchingUsage = null,
    );
  }

  Future<void> _fetchUsage() async {
    // Turned off, Claude Code would not send the request: not asked.
    if (await _usageOffBy() case final setting?) {
      _limitsOffBy = setting;
      return _setLimitsState(LimitsState.off);
    }
    _setLimitsState(LimitsState.checking);
    var state = LimitsState.unavailable;
    try {
      // A session's process, if one runs; else one of its own, briefly.
      final control = _live
          .where((k) => k._running && k._launched?.pluginId == null)
          .firstOrNull
          ?._control;
      final ask = control != null ? _askUsage : _probeUsage;
      state = await ask(control) ?? state;
    } on Exception {
      // Unanswered (an older CLI, offline): the limits stay as the replies
      // report them.
    }
    _setLimitsState(state);
  }

  /// Asks [control] until it tells the limits, or tells they do not apply;
  /// null when it never does.
  Future<LimitsState?> _askUsage(ControlChannel? control) async {
    for (var attempt = 1; attempt <= usageAttempts; attempt++) {
      final usage = await control!.request('get_usage', {
        'skip_behaviors': true,
      }, const Duration(seconds: 20));
      if (usage['rate_limits_available'] == false || _accountUsage(usage)) {
        _usageFetchedAt = DateTime.now();
        return LimitsState.idle;
      }
      if (attempt < usageAttempts) await Future.delayed(usageRetryDelay);
    }
    return null;
  }

  /// Starts Claude Code just to ask for the usage: no model call, and no
  /// session left behind.
  Future<LimitsState?> _probeUsage(ControlChannel? _) async {
    final transport = await _start(
      ClaudeLaunch(cwd: _cwd, permissionMode: 'default', persist: false),
    );
    final control = ControlChannel(transport.write);
    final subscription = transport.messages.listen((message) {
      if (message['type'] == ClaudeExit.type) control.failAll('exited');
      control.receive(message);
    });
    try {
      await control.request('initialize', {}, const Duration(seconds: 30));
      return await _askUsage(control);
    } finally {
      unawaited(subscription.cancel());
      transport.close();
    }
  }

  static void _setLimitsState(LimitsState state) {
    if (_limitsState == state) return;
    _limitsState = state;
    _reportAll();
  }

  /// From a `get_usage` response: percentages, and ISO reset times.
  /// Whether it had them.
  static bool _accountUsage(Map<String, Object?> usage) {
    final limits = usage['rate_limits'];
    if (limits is! Map) return false;
    RateLimitWindow? window(String label, Object? value) {
      if (value is! Map || value['utilization'] is! num) return null;
      return RateLimitWindow(
        label,
        (value['utilization'] as num) / 100,
        resetsAt: switch (value['resets_at']) {
          final String at => DateTime.tryParse(at)?.toLocal(),
          _ => null,
        },
      );
    }

    final models = limits['model_scoped'];
    _updateLimits([
      for (final type in const [
        'five_hour',
        'seven_day',
        'seven_day_opus',
        'seven_day_sonnet',
      ])
        ?window(_limitLabel(type), limits[type]),
      if (models is List)
        for (final model in models)
          if (model is Map && model['display_name'] is String)
            ?window('Weekly ${model['display_name']} limit', model),
    ]);
    return true;
  }

  void _reportStats() => emit(
    StatsReported(
      nextSeq,
      UsageStats(
        costUsd: _cost,
        limits: _onPlugin ? _currentPluginLimits : _limits,
        limitsState: _onPlugin ? _currentPluginLimitsState : _limitsState,
        limitsOffBy: _onPlugin ? null : _limitsOffBy,
        account: usageAccount,
        cache: switch (_requests[_lastRequest]) {
          final last? when _cachingModels.contains(_lastModel) => PromptCache(
            last: last,
            conversation: _requests.values.reduce((a, b) => a + b),
          ),
          _ => null,
        },
      ),
    ),
  );

  /// Counts the request to the model [message] answers, if it is the
  /// conversation's: once, as a message comes a content block at a time.
  /// Later lines update the fields they give. A subagent's is left out, as
  /// its transcript is apart. Whether it was added or its usage changed.
  /// One of an [earlier] page, read after the rest, is not the last.
  bool _countRequest(Map<String, Object?> message, {bool earlier = false}) {
    if (message['parent_tool_use_id'] != null ||
        message['isSidechain'] == true) {
      return false;
    }
    final body = message['message'];
    final (id, usage) = switch (body) {
      {'id': final String id, 'usage': final Map<Object?, Object?> usage} => (
        id,
        usage,
      ),
      _ => (null, null),
    };
    if (id == null || usage == null) return false;
    final model = (body as Map)['model'] as String?;
    final previous = _requests[id];
    int count(String key, int was) => claudeInt(usage[key]) ?? was;
    final tokens = CacheTokens(
      read: count('cache_read_input_tokens', previous?.read ?? 0),
      written: count('cache_creation_input_tokens', previous?.written ?? 0),
      uncached: count('input_tokens', previous?.uncached ?? 0),
    );
    // None at all: one of the CLI's own (an API error), not the model's.
    if (tokens.total == 0) return false;
    if (!earlier) {
      _lastRequest = id;
      _lastModel = model;
      _toldContext = tokens.total + (claudeInt(usage['output_tokens']) ?? 0);
    }
    if (usage.containsKey('cache_read_input_tokens') ||
        usage.containsKey('cache_creation_input_tokens')) {
      _cachingModels.add(model);
    }
    _requests[id] = tokens;
    return previous == null ||
        previous.read != tokens.read ||
        previous.written != tokens.written ||
        previous.uncached != tokens.uncached;
  }

  /// The conversation was compacted, maybe mid-turn: the context shown
  /// drops to what is left at once, then to what the CLI counts.
  void _compacted(Map<String, Object?> message) {
    _toldContext = null;
    // None of the results before it are left: known from here on.
    _results.clear();
    _resultsKnown = true;
    _resultsReading++;
    final meta = message['compact_metadata'];
    if (meta is Map && meta['post_tokens'] is int) {
      final window = contextWindow;
      _reportedWindow = window;
      emit(
        UsageReported(
          nextSeq,
          ContextUsage(window: window, used: meta['post_tokens'] as int),
        ),
      );
    }
    unawaited(_refreshContext());
  }

  Future<void> _refreshContext({bool completed = false}) async {
    final control = _control;
    if (control == null) return;
    final contextRequest = _usage?.mainContextRequest;
    try {
      // In full: each part's things too (the system prompt's sections,
      // the built-in tools, the messages by tool), counted where it runs.
      final usage = await control.request('get_context_usage', {
        'detail': 'full',
      }, const Duration(seconds: 60));
      if (!identical(control, _control)) return;
      _applyContextUsage(
        usage,
        completed: completed,
        contextRequest: contextRequest,
      );
    } on Object {
      // Context usage is a nicety: an older CLI may not answer.
    }
  }

  void _applyContextUsage(
    Map<String, Object?> usage, {
    bool completed = false,
    Object? contextRequest,
  }) {
    final max = usage['maxTokens'] as int? ?? _contextWindow;
    _contextWindow = max;
    _contextReported = true;
    emitInfoChanged();
    _contextDetail = ContextDetail.parse(usage);
    _counted = (
      total: usage['totalTokens'] as int? ?? 0,
      segments: [
        for (final raw in usage['categories'] as List? ?? const [])
          if (raw is Map && raw['tokens'] is int)
            ContextSegment(
              '${raw['name']}',
              raw['tokens'] as int,
              kind: switch (raw['kind']) {
                'free' => ContextKind.free,
                'buffer' => ContextKind.buffer,
                'deferred' => ContextKind.deferred,
                _ => ContextKind.used,
              },
            ),
      ],
    );
    // Only the same request's fresh count supersedes its final total.
    if (completed && identical(_usage?.mainContextRequest, contextRequest)) {
      _usage?.clearContext();
      _toldContext = null;
    }
    _reportContext();
  }

  /// What fills the context: as much as the model last told
  /// ([_toldContext]), else as the CLI counted it; its parts as the CLI
  /// counted them, scaled to that. Nothing before the CLI has counted.
  void _reportContext() {
    final counted = _counted;
    if (counted == null) return;
    final window = contextWindow;
    _reportedWindow = window;
    final used = _toldContext ?? counted.total;
    final scale = counted.total > 0 ? used / counted.total : 1.0;
    final kept = counted.segments
        .where((s) => s.kind == ContextKind.buffer)
        .fold(0, (sum, s) => sum + s.tokens);
    final windowChanged = window != _contextWindow;
    emit(
      UsageReported(
        nextSeq,
        ContextUsage(
          window: window,
          used: used,
          segments: scale == 1 && !windowChanged
              ? counted.segments
              : [
                  for (final s in counted.segments)
                    switch (s.kind) {
                      ContextKind.used when scale != 1 => ContextSegment(
                        s.label,
                        (s.tokens * scale).round(),
                      ),
                      ContextKind.free => ContextSegment(
                        s.label,
                        math.max(0, window - used - kept),
                        kind: ContextKind.free,
                      ),
                      _ => s,
                    },
                ],
          detail: _shownDetail,
        ),
      ),
    );
  }

  /// Re-emits context usage when the picked window changed since the last
  /// report, so switching models or context sizes updates the meter at once
  /// rather than leaving the previous process's window on screen.
  void _syncContextWindow() {
    if (_reportedWindow != null && _reportedWindow != contextWindow) {
      _reportContext();
    }
  }

  /// Counts [_results] from the whole of [session], for a resumed one
  /// whose first page did not reach back to its start or a compaction.
  Future<void> _readResults(SessionRecord session) async {
    final read = _readHistory;
    if (read == null) return;
    final reading = ++_resultsReading;
    try {
      final lines = await read(session);
      if (_disposed || reading != _resultsReading) return;
      final whole = ToolResultTally();
      for (final line in lines) {
        whole.add(line);
      }
      // And what came while it was read.
      _results = whole..takeNewer(_results);
      _resultsKnown = true;
      _reportContext();
    } on Object {
      // Claude Code's breakdown stays shown.
    }
  }

  void _exited(int code, String stderr, {String? executable}) {
    final wasReady = _health.status == KernelHealthStatus.ready;
    _teardown();
    if (!wasReady &&
        _starting != null &&
        _rejectTooOld != null &&
        executable != null &&
        _tooOld(stderr)) {
      // The launch under way starts a newer one, if there is one, the
      // turn going on there; else it says this and ends the turn.
      _tooOldExit = (executable, stderr);
      return;
    }
    final hadTurn = _turn != null;
    if (_turn != null) {
      emit(
        ItemUpserted(
          nextSeq,
          'exit:${_turn!}',
          NoticeItem(NoticeKind.error, switch (_launched?.pluginId) {
            final pid? => '${_pluginLabel(pid)} stopped unexpectedly',
            null => 'Claude Code stopped unexpectedly',
          }),
        ),
      );
      _endTurn(interrupted: true);
    }
    if (!wasReady || hadTurn || code != 0) {
      for (final id in _queued.toList()) {
        _pendingWrites.remove(id);
        _held.remove(id);
        _queued.remove(id);
        emit(
          ItemRemoved(
            nextSeq,
            id,
            hold: switch (_sent[id]) {
              final turn? => _sentItem(turn),
              null => null,
            },
          ),
        );
      }
    } else {
      for (final id in _queued) {
        emit(ItemRemoved(nextSeq, id));
      }
      _queued.clear();
      _held.clear();
    }
    _holdingOnError.clear();
    _translator.endTasks();
    if (_disposed) return;
    if (code == 0 && wasReady) {
      _setHealth(KernelHealth.idle);
    } else {
      _failExit(stderr, executable);
    }
  }

  void _failExit(String stderr, String? executable) {
    final lines = stderr.trim().split('\n');
    final printed = lines
        .skip(lines.length > 12 ? lines.length - 12 : 0)
        .join('\n');
    final pluginId = _launched?.pluginId;
    final host = _remoteHost;
    _setHealth(
      KernelHealth(
        KernelHealthStatus.failed,
        message: pluginId != null
            ? '${_pluginLabel(pluginId)} stopped'
            : _failureMessage(
                stderr,
                remote: host,
                builtinLogin: _launchedProvider.isEmpty,
              ),
        // Which one, when it is too old: another, newer, may be the
        // terminal's.
        detail: pluginId == null && _tooOld(stderr) && executable != null
            ? '$printed\n\nThe one run: $executable'
            : printed,
      ),
    );
  }

  /// Whether the CLI refused an option BaoCode starts it with: one from
  /// before the option was.
  static bool _tooOld(String stderr) => stderr.contains("unknown option '--");

  /// The SSH host the agent runs on; null for this machine.
  String? get _remoteHost => RemoteLocation.hostOf(_cwd);

  /// What the agent's commands on an SSH host print: a server's address
  /// forwarded here as it says it (see PortForwards.notice).
  @override
  void emit(KernelEvent event) {
    super.emit(event);
    if (event
        case ItemUpserted(
          item: ToolCallItem(kind: ToolKind.command, :final output?),
        )
        when output.isNotEmpty) {
      if (_remoteHost case final host? when !RemoteLocation.isWsl(host)) {
        PortForwards.instance.notice(host, output);
      }
    }
  }

  /// Whether a `result` error message is an authenticated permission denial
  /// (e.g. HTTP 403 `oauth_not_allowed_for_organization`), not a missing login.
  static bool _isPermissionError(Map<String, Object?> message) =>
      message['api_error_type'] == 'permission_error' ||
      message['api_error_code'] == 'oauth_not_allowed_for_organization';

  /// Whether [text] says Claude Code is not logged in (excluding authenticated
  /// organization-policy denials that mention "API key" as an alternative).
  static bool _notLoggedIn(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('disabled claude subscription access') ||
        lower.contains('oauth_not_allowed_for_organization')) {
      return false;
    }
    return lower.contains('login') ||
        lower.contains('api key') ||
        lower.contains('authenticat');
  }

  /// Why Claude Code on [host] may say it is not logged in when it is: on a
  /// Mac, its credentials are in the login keychain, which stays locked for
  /// a session over SSH; and what to do.
  static String remoteLoginHint(String host) =>
      'Claude Code on $host is not logged in for this SSH session. If '
      'it is logged in there, and $host is a Mac, its login keychain is '
      'locked over SSH: unlock it in a terminal of the project '
      '(`security unlock-keychain ~/Library/Keychains/login.keychain-db`), '
      'or run `claude setup-token` there and set the token it gives as '
      '`CLAUDE_CODE_OAUTH_TOKEN`. Otherwise, run `claude` there and log in.';

  static final _signInRequiredPattern = RegExp(
    r'auth(?:entication)?\s+required|not\s+(?:authenticated|logged\s+in|signed\s+in)|please\s+(?:sign|log)\s+in|sign\s+in\s+to\s+|logged\s+out',
    caseSensitive: false,
  );

  static bool _looksLikeSignInRequired(String text) =>
      _signInRequiredPattern.hasMatch(text);

  static String _failureMessage(
    String stderr, {
    String? remote,
    bool builtinLogin = true,
  }) {
    if (_tooOld(stderr)) {
      return 'Claude Code is older than BaoCode needs. Update it '
          '(`claude update`) and try again.';
    }
    final lower = stderr.toLowerCase();
    if (builtinLogin && _notLoggedIn(stderr)) {
      if (remote != null) return remoteLoginHint(remote);
      return 'Claude Code is not logged in. Run `claude` in a terminal and '
          'log in.';
    }
    if (lower.contains('no conversation found')) {
      return 'This session can no longer be resumed';
    }
    return 'Claude Code stopped';
  }

  // --- History ------------------------------------------------------------------------

  static final _subagentConvIdPattern = RegExp(
    r'conversation_?id["\s:=]+([0-9a-f-]{36})',
    caseSensitive: false,
  );

  static void _collectAgentToolUseIds(
    Map<String, Object?> line,
    Set<String> ids,
  ) {
    final content = (line['message'] as Map?)?['content'];
    if (content is! List) return;
    for (final block in content) {
      if (block
          case {
            'type': 'tool_use',
            'id': final String id,
            'name': 'Agent' || 'Task',
          }
          when id.isNotEmpty) {
        ids.add(id);
      }
    }
  }

  static void _collectSubagentConvIds(
    Map<String, Object?> line,
    Set<String> agentToolUseIds,
    Map<String, String> convIds,
  ) {
    final content = (line['message'] as Map?)?['content'];
    if (content is! List) return;
    for (final block in content) {
      if (block case {'type': 'tool_result', 'tool_use_id': final String id}
          when agentToolUseIds.contains(id)) {
        final text = switch (block['content']) {
          final String s => s,
          final List blocks => [
            for (final b in blocks)
              if (b case {'type': 'text', 'text': final String t}) t,
          ].join('\n'),
          _ => '',
        };
        if (_subagentConvIdPattern.firstMatch(text) case final m?) {
          convIds[id] = m[1]!;
        }
      }
    }
  }

  static ({String pluginId, String remoteSessionId})? _findSwarmSession(
    List<Map<String, Object?>> entries,
  ) {
    ({String pluginId, String remoteSessionId})? found;
    for (final line in entries) {
      if (line
          case {'type': 'antigravity-session', 'agySessionId': final String id}
          when id.isNotEmpty) {
        found = (pluginId: 'antigravity', remoteSessionId: id);
      } else if (line
          case {
            'type': 'kernel-session',
            'kernelId': final String kernelId,
            'remoteSessionId': final String id,
          }
          when kernelId.isNotEmpty && id.isNotEmpty) {
        final canonical = ClaudeTranslator.canonicalKernelId(kernelId);
        final record = KernelPluginManager.current?.findByKernelId(canonical);
        if (canonical == 'antigravity' ||
            (record != null &&
                record.manifest.capabilities.contains(
                  KernelCapability.swarm,
                ))) {
          found = (pluginId: record?.id ?? canonical, remoteSessionId: id);
        }
      }
    }
    return found;
  }

  Future<SwarmSnapshot?> _loadSwarmSnapshot(
    String pluginId,
    String remoteSessionId,
  ) async {
    final manager = KernelPluginManager.current;
    if (manager == null) return null;
    try {
      final raw = await manager.restoreSwarm(
        pluginId,
        sessionId: _sessionId ?? remoteSessionId,
        remoteSessionId: remoteSessionId,
        cwd: _cwd,
      );
      if (_disposed || raw == null) return null;
      return SwarmSnapshot.fromJson(raw);
    } on Object {
      // Plugin unavailable or remote host unreachable: do not block history.
      return null;
    }
  }

  Future<void> _replay(ClaudeHistoryPager read, SessionRecord session) async {
    // Read in the constructor, before anyone listens: seen when asked.
    _loadingHistory = true;
    try {
      // Read alongside; never fails.
      final keptTurns = _keptTurns(session);
      final page = await read(session, turns: _firstTurns);
      final kept = await keptTurns;
      if (_disposed) return;
      _earlier = page.earlier;
      final swarmSession = _findSwarmSession(page.entries);
      SwarmSnapshot? restoredSwarm;
      if (swarmSession != null) {
        restoredSwarm = await _loadSwarmSnapshot(
          swarmSession.pluginId,
          swarmSession.remoteSessionId,
        );
        if (_disposed) return;
        _restoredSwarm = restoredSwarm;
      }
      _translator
        ..replaying = true
        ..keptTurns = kept
        ..prepareReplayKernels(page.entries);
      var counted = false;
      final indexedResults = page.toolResultTokens;
      var whole = page.earlier == null || indexedResults != null;
      final agentToolUseIds = <String>{};
      final subagentConvIds = <String, String>{};
      _replayedEarliestUtc = _translator.replayEntriesWithSwarm(
        page.entries,
        swarm: restoredSwarm,
        hasEarlier: page.earlier != null,
        emittedSwarmSeqs: _replayedSwarmSeqs,
        seenSwarmWorkers: _replayedSwarmWorkers,
        onEntry: (line) {
          if (line['type'] == 'assistant') {
            counted |= _countRequest(line);
            _collectAgentToolUseIds(line, agentToolUseIds);
          } else if (line['type'] == 'user') {
            _collectSubagentConvIds(line, agentToolUseIds, subagentConvIds);
          }
          if (indexedResults == null) {
            _results.add(line);
          }
          // What the model told before it is no longer what it holds.
          if (line case {'type': 'system', 'subtype': 'compact_boundary'}) {
            _toldContext = null;
            whole = true;
          }
        },
      );
      if (indexedResults != null) {
        _results.seed(indexedResults);
      }
      if (restoredSwarm != null) {
        emit(SwarmReported(nextSeq, restoredSwarm));
      }
      if (swarmSession != null && subagentConvIds.isNotEmpty) {
        final manager = KernelPluginManager.current;
        if (manager != null) {
          const maxSteps = 120;
          try {
            for (final MapEntry(key: toolUseId, value: convId)
                in subagentConvIds.entries) {
              final rawSteps = await manager.readSwarmTranscript(
                swarmSession.pluginId,
                conversationId: convId,
                cwd: _cwd,
              );
              if (_disposed) return;
              if (rawSteps.isNotEmpty) {
                final steps = [
                  for (final step in rawSteps) SwarmWorkerStep.fromJson(step),
                ];
                final recent = steps.length > maxSteps
                    ? steps.sublist(steps.length - maxSteps)
                    : steps;
                _translator.applySubagentTranscript(toolUseId, recent);
              }
            }
          } on Object {
            // Plugin unavailable or remote host unreachable: do not block history.
          }
        }
      }
      if (whole) {
        _resultsKnown = true;
      } else {
        unawaited(_readResults(session));
      }
      _readHead = _translator.head;
      _translator.endReplay();
      if (_translator.replayedTurns.isNotEmpty) {
        _turnKernels.insertAll(0, _translator.replayedTurns);
      } else if (_translator.lastKernel case final kernel?) {
        _initialKernel = kernel;
      }
      _headKernel = _translator.hasHeadAssistant
          ? null
          : _translator.firstPromptKernel;
      if (counted) _reportStats();
      _reportContext();
    } on Object catch (error) {
      emit(
        ItemUpserted(
          nextSeq,
          'history-error',
          NoticeItem(NoticeKind.error, 'Could not read this session: $error'),
        ),
      );
    } finally {
      _translator
        ..replaying = false
        ..keptTurns = const {};
      _loadingHistory = false;
      if (!_disposed) emitInfoChanged();
    }
  }

  @override
  Future<void> loadEarlier() {
    if (_earlier == null || _disposed) return Future.value();
    return _earlierLoad ??= _readEarlier().whenComplete(() {
      _earlierLoad = null;
      if (!_disposed) emitInfoChanged();
    });
  }

  @override
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) async {
    final session = _context.resume;
    final before = _earlier;
    if (session == null || before == null || _disposed) return const [];
    final searcher = _searchEarlier;
    if (searcher == null) return const [];
    try {
      final hits = await searcher(
        session,
        pattern.pattern,
        caseSensitive: pattern.isCaseSensitive,
        before: before,
      );
      return [
        for (final hit in hits)
          (promptUuid: hit.promptUuid, occurrences: hit.occurrences),
      ];
    } on Object {
      return const [];
    }
  }

  @override
  Future<void> loadUntil(String promptUuid) async {
    while (_earlierLoad != null) {
      await _earlierLoad;
      if (_disposed) return;
    }
    if (_earlier == null || _disposed) return;
    if (_loadedEntryIds.contains(promptUuid)) return;
    if (_untilPager != null) {
      await (_earlierLoad ??= _readEarlier(until: promptUuid).whenComplete(() {
        _earlierLoad = null;
        if (!_disposed) emitInfoChanged();
      }));
      return;
    }
    // Fallback for custom pagers without `until`: page back until the prompt
    // arrives or history ends.
    while (_earlier != null && !_disposed) {
      final before = _earlier;
      await loadEarlier();
      if (_earlier == before || _loadedEntryIds.contains(promptUuid)) break;
    }
  }

  Future<void> _readEarlier({String? until}) async {
    emitInfoChanged();
    try {
      final keptTurns = _keptTurns(_context.resume!);
      final page = until != null && _untilPager != null
          ? await _untilPager(
              _context.resume!,
              turns: _earlierTurns,
              before: _earlier,
              until: until,
            )
          : await _pager!(
              _context.resume!,
              turns: _earlierTurns,
              before: _earlier,
            );
      final kept = await keptTurns;
      if (_disposed) return;
      var discoveredSwarm = false;
      if (_restoredSwarm == null) {
        if (_findSwarmSession(page.entries) case final swarmSession?) {
          final restored = await _loadSwarmSnapshot(
            swarmSession.pluginId,
            swarmSession.remoteSessionId,
          );
          if (_disposed) return;
          if (restored != null) {
            _restoredSwarm = restored;
            _translator.recordSwarmHistory(restored);
            discoveredSwarm = true;
          }
        }
      }
      // Told apart from the live one: it only gathers the items, and its
      // events never reach the stream.
      var seq = 0;
      final items = Transcript();
      final translator =
          ClaudeTranslator(
              emit: items.apply,
              nextSeq: () => ++seq,
              ownModel: _ownModel,
            )
            ..replaying = true
            ..keptTurns = kept
            ..prepareReplayKernels(page.entries);
      var counted = false;
      final pageStartUtc = translator.replayEntriesWithSwarm(
        page.entries,
        swarm: _restoredSwarm,
        pageEndUtc: _replayedEarliestUtc,
        hasEarlier: page.earlier != null,
        emittedSwarmSeqs: _replayedSwarmSeqs,
        seenSwarmWorkers: _replayedSwarmWorkers,
        onEntry: (line) {
          if (line['uuid'] case final String id) _loadedEntryIds.add(id);
          if (line['type'] == 'assistant') {
            counted |= _countRequest(line, earlier: true);
          }
        },
      );
      if (pageStartUtc != null) {
        _replayedEarliestUtc = pageStartUtc;
      }
      translator.endPage(after: _readHead);
      if (discoveredSwarm && _restoredSwarm != null) {
        emit(SwarmReported(nextSeq, _restoredSwarm!));
      }
      if (counted) _reportStats();
      _earlier = page.earlier;
      _readHead = translator.head;
      final prepended = [...items.liveItems];
      final head = _headKernel;
      final earlierLast = translator.lastKernel;
      if (earlierLast != null &&
          head != null &&
          !ClaudeTranslator.sameKernel(earlierLast, head.kernelId)) {
        prepended.add((
          ClaudeTranslator.kernelSwitchItemId(head.promptId),
          KernelSwitchItem(fromKernel: earlierLast, toKernel: head.kernelId),
        ));
      }
      if (translator.replayedTurns.isNotEmpty) {
        _turnKernels.insertAll(0, translator.replayedTurns);
      } else if (_initialKernel == null && earlierLast != null) {
        _initialKernel = earlierLast;
      }
      _headKernel = translator.hasHeadAssistant
          ? null
          : (translator.firstPromptKernel ?? _headKernel);
      emit(HistoryPrepended(nextSeq, prepended));
    } on Object catch (error) {
      if (_disposed) return;
      emit(
        ItemUpserted(
          nextSeq,
          'history-error',
          NoticeItem(NoticeKind.error, 'Could not read earlier: $error'),
        ),
      );
    }
  }

  // --- Options ------------------------------------------------------------------------

  void _applyInitialize(Map<String, Object?> response) {
    if (response['capabilities'] case final List<Object?> capabilities) {
      _sendsNow = capabilities.contains('interrupt_send_now_v1');
      _interruptSparesBackground = capabilities.contains(
        'interrupt_spares_background_v1',
      );
    }
    // Claude Code's own models are those it lists set up as the user has
    // it: one on a provider lists what the provider's names stand in for.
    final own = _launchedProvider.isEmpty;
    if (_planName(response['account']) case final plan?) {
      _usage?.providerName = plan;
    }
    final listed = _withoutDuplicateCustomModels([
      for (final raw in response['models'] as List? ?? const [])
        if (raw is Map) raw.cast<Object?, Object?>(),
    ]);
    if (own) unawaited(_keepModels(listed));
    _catalog = _lastCatalog = _catalog.copyWith(
      commands: _commandsFrom(response['commands']),
      models: own
          ? [
              for (final raw in listed)
                _ModelInfo.from(raw.cast<String, Object?>()),
            ]
          : _lastCatalog.models,
    );
    // Its mode is the one it was started in: what it changes later comes
    // in `init` and `status` messages.
    emitInfoChanged();
  }

  static List<KernelCommand> _commandsFrom(Object? raw) => [
    for (final command in raw as List? ?? const [])
      if (command is Map && command['name'] is String)
        KernelCommand(
          command['name'] as String,
          '${command['description'] ?? ''}',
          command['builtin'] == true
              ? Icons.keyboard_command_key_rounded
              : Icons.auto_awesome_outlined,
          argumentHint: '${command['argumentHint'] ?? ''}',
        ),
  ];

  @override
  List<KernelCommand> get commands => _commandCache ??= [
    for (final command in _catalog.commands)
      if (!_catalog.terminalOnly.contains(command.name)) command,
  ];
  List<KernelCommand>? _commandCache;

  /// What the CLI counted, once it runs with the window now picked; before
  /// that, the window it is to start with (200K when none is picked; 0 on
  /// plugins until the plugin reports the model's real window), so the
  /// context reads the same before the first message as after it.
  @override
  int get contextWindow {
    if (_onPlugin) {
      if (_contextReported) return _contextWindow;
      if (_plugin case (:final record, :final modelId)) {
        return _pluginAutocompactFor(record.id, modelId) ?? 0;
      }
      return 0;
    }
    return _contextReported && _launchedWindow == _autocompact
        ? _contextWindow
        : _autocompact ?? 200000;
  }

  /// Resolves `_model` to its `[1m]` CLI value when only long-context variants
  /// exist in the catalog, avoiding a bare-ID launch that causes the CLI to
  /// append a duplicate `Custom model` entry.
  String? get _launchModel {
    final model = _model;
    if (model == null) return null;
    final variants = _models[_baseOf(model)];
    if (variants == null || variants.any((v) => !v.long)) return model;
    return variants.first.value;
  }

  _ModelInfo? get _currentModel {
    final models = _catalog.models;
    final target = _model ?? 'default';
    return models.where((m) => m.value == target).firstOrNull ??
        _variantFor(
          _baseOf(target),
          long: (_window ?? 0) > _windows['200k']!,
        ) ??
        models.where((m) => m.resolved == _reportedModel).firstOrNull ??
        models.firstOrNull;
  }

  static const _long = '1m';

  /// A 1M-context variant, e.g. `opus[1m]`.
  static bool _isLong(String model) => model.toLowerCase().endsWith('[1m]');

  static String _baseOf(String model) =>
      _isLong(model) ? model.substring(0, model.length - 4) : model;

  /// The models as picked, by name: a model and its 1M-context variant,
  /// listed apart by the CLI, are one (as its own picker has them). The
  /// standard variant comes first.
  Map<String, List<_ModelInfo>> get _models {
    final models = <String, List<_ModelInfo>>{};
    for (final info in _catalog.models) {
      (models[_baseOf(info.value)] ??= []).add(info);
    }
    for (final variants in models.values) {
      variants.sort((a, b) => (a.long ? 1 : 0) - (b.long ? 1 : 0));
    }
    return models;
  }

  /// [model]'s variant with the context now in effect, if it has one.
  _ModelInfo? _variantOf(String model) {
    final variants = _models[model];
    if (variants == null) return null;
    final long = _currentModel?.long ?? false;
    return variants.where((v) => v.long == long).firstOrNull ?? variants.first;
  }

  /// A request to switch the CLI to [model], a value it listed: none if
  /// it is the one in use, unless [again] (another answers in its place).
  _Request? _modelChange(String? model, {bool again = false}) {
    if (model == null || (model == _currentModel?.value && !again)) {
      return null;
    }
    _model = model;
    _fallback = null;
    return ('set_model', {'model': model});
  }

  @override
  String? get fallbackModel => switch (_fallback) {
    final id? => claudeModelName(id),
    null => null,
  };

  @override
  void endFallback() {
    if (_fallback == null) return;
    if (model.selected case final picked?) {
      _selectModel(picked);
    } else {
      _fallback = null;
      emitInfoChanged();
    }
  }

  /// Sends [requests] in turn, each once the one before is done, then
  /// asks what is in effect: the model, effort and window may all differ.
  /// The CLI answers requests as they come, so a question sent right
  /// after a change could be answered from before it.
  void _change(List<_Request> requests) {
    emitInfoChanged();
    if (!_running) return;
    final control = _control!;
    _changes = _changes.then((_) async {
      for (final (subtype, fields) in requests) {
        try {
          await control.request(subtype, fields);
          if (subtype == 'set_model' && identical(control, _control)) {
            _modelRefused = false;
          }
        } on Object {
          // Refused: what is in effect, asked for next, says so. A model
          // refused (not in the `availableModels` it started with, or its
          // check request failed) stays the one before: the next message
          // starts it again on the one picked (see _applyWindow).
          if (subtype == 'set_model' && identical(control, _control)) {
            _modelRefused = true;
          }
        }
      }
      if (!identical(control, _control)) return;
      _refreshApplied();
      await _refreshContext(completed: _onPlugin);
    });
  }

  Future<void> _changes = Future.value();

  /// The CLI refused the model last picked (`set_model`): it is on the one
  /// before until started again.
  bool _modelRefused = false;

  /// Asks the CLI for the model and effort in effect.
  void _refreshApplied() {
    if (!_running) return;
    unawaited(
      _control!
          .request('get_settings')
          .then((response) {
            if (response['applied'] case final Map<Object?, Object?> applied) {
              if (applied['model'] case final String model) {
                _reportedModel = model;
              }
              _appliedEffort = applied['effort'] as String?;
              emitInfoChanged();
            }
          })
          .catchError((_) {}),
    );
  }

  // --- Providers --------------------------------------------------------------------

  /// Whether Claude Code as set up where this session runs (its login,
  /// models and settings) is available: on this machine, only on the CLI
  /// core; on an SSH host, whenever its core is not forced to BaoCode's own
  /// core (Automatic tries the host's CLI first).
  bool get _builtinAvailable {
    if (ChannelSetup.channelBuild) return false;
    if (RemoteLocation.hostOf(_cwd) case final host?) {
      return remoteCoreOf(host) != SshCore.builtin;
    }
    return _providers.builtinAvailable;
  }

  /// Whether Claude Code as set up where this session runs is in the picker:
  /// Settings → Models' built-in toggle hides this machine's setup; each SSH
  /// host's own [RemoteHostSettings.showClaudeModels] setting hides that
  /// host's Claude Code models while still allowing its Claude Code CLI core
  /// to run upstream models.
  bool get _builtinOffered {
    if (!_builtinAvailable) return false;
    if (RemoteLocation.hostOf(_cwd) case final host?) {
      return _remoteHostSettings.showClaudeModels(host);
    }
    return !_providers.builtinHidden;
  }

  /// The provider and model [ref] picks if offered in this session.
  (ModelProvider, ProviderModel)? _resolveCustom(String? ref) =>
      _providers.resolve(_providers.remapLegacyModelRef(ref));

  /// The first upstream model offered in this session; null without one.
  String? get _firstModel {
    for (final provider in _providers.enabled) {
      for (final info in provider.enabledModels) {
        return modelRef(provider.id, info.id);
      }
    }
    return null;
  }

  KernelPluginManager? _pluginManager;

  void _bindPluginManager() {
    final next = KernelPluginManager.current;
    if (identical(_pluginManager, next)) return;
    _pluginManager?.removeListener(_pluginsChanged);
    _pluginManager?.quotaChanges.removeListener(_pluginQuotaChanged);
    _pluginManager = next;
    _pluginManager?.addListener(_pluginsChanged);
    _pluginManager?.quotaChanges.addListener(_pluginQuotaChanged);
  }

  void _pluginManagerChanged() {
    if (_disposed) return;
    _bindPluginManager();
    _pluginsChanged();
  }

  void _pluginsChanged() {
    if (_disposed) return;
    emitInfoChanged();
    _syncContextWindow();
    if (_health.noModel && _model != null) restart();
    if (_transport != null && _launched?.pluginId != null) {
      final pid = _launched!.pluginId!;
      final record = KernelPluginManager.current?.installedById(pid);
      if (record == null || !record.enabled || !_pluginOffered(record)) {
        release();
      }
    }
  }

  /// Whether [plugin] is offered for this session (all enabled local plugins
  /// work on both local and remote SSH/WSL projects via the remote MCP bridge).
  bool _pluginOffered(InstalledPluginRecord plugin) => true;

  ({InstalledPluginRecord record, String modelId})? _resolvePlugin(
    String? ref,
  ) {
    final normalized = _providers.remapLegacyModelRef(ref);
    final parsed = parsePluginModelRef(normalized);
    if (parsed == null) return null;
    final record = KernelPluginManager.current?.installedById(parsed.pluginId);
    if (record == null || !record.enabled || !_pluginOffered(record)) {
      return null;
    }
    return (record: record, modelId: parsed.modelId);
  }

  ({InstalledPluginRecord record, String modelId})? get _plugin =>
      _resolvePlugin(_model);

  bool get _onPlugin => _plugin != null;

  String? get _firstPluginModel {
    final manager = KernelPluginManager.current;
    if (manager == null) return null;
    final first = manager.enabledPlugins.where(_pluginOffered).firstOrNull;
    if (first == null) return null;
    final cached = manager.cachedModelsOf(first.id);
    return cached.isEmpty
        ? pluginModelRef(first.id)
        : pluginModelRef(first.id, cached.first.id);
  }

  static String _pluginLabel(String pluginId) =>
      KernelPluginManager.current?.installedById(pluginId)?.manifest.label ??
      pluginId;

  List<KernelOption> _pluginEffortOptions(String pluginId, String modelId) {
    final efforts = KernelPluginManager.current?.cachedEffortsOf(pluginId);
    if (efforts == null || efforts.isEmpty) return const [];
    return efforts[modelId] ?? efforts['*'] ?? const [];
  }

  String? _pluginEffortFor(String pluginId, String modelId) {
    final options = _pluginEffortOptions(pluginId, modelId);
    if (options.isEmpty) return null;
    final level = _pickedEfforts[pluginModelRef(pluginId, modelId)] ?? _effort;
    if (level != null && options.any((o) => o.id == level)) return level;
    return null;
  }

  List<KernelOption> _pluginContextOptions(String pluginId, String modelId) {
    final contexts = KernelPluginManager.current?.cachedContextsOf(pluginId);
    if (contexts == null || contexts.isEmpty) return const [];
    return contexts[modelId] ?? contexts['*'] ?? const [];
  }

  String? _pluginContextFor(String pluginId, String modelId) {
    final options = _pluginContextOptions(pluginId, modelId);
    if (options.isEmpty) return null;
    final picked = _pickedPluginContexts[pluginModelRef(pluginId, modelId)];
    if (picked != null && options.any((o) => o.id == picked)) return picked;
    return options.first.id;
  }

  int? _pluginAutocompactFor(String pluginId, String modelId) {
    final plugin = KernelPluginManager.current?.installedById(pluginId);
    final supportsContext =
        plugin?.manifest.capabilities.contains(KernelCapability.contextSize) ??
        false;
    final selected =
        _pluginContextFor(pluginId, modelId) ??
        (supportsContext
            ? _pickedPluginContexts[pluginModelRef(pluginId, modelId)]
            : null);
    if (selected == null) return null;
    final tokens = parseTokens(selected);
    return tokens != null && tokens > 0 ? tokens : null;
  }

  List<KernelOption> _pluginFastOptions(String pluginId, String modelId) {
    final fast = KernelPluginManager.current?.cachedFastOf(pluginId);
    if (fast == null || fast.isEmpty) return const [];
    if (fast.containsKey(modelId)) return fast[modelId]!;
    return fast['*'] ?? const [];
  }

  String? _pluginFastFor(String pluginId, String modelId) {
    final options = _pluginFastOptions(pluginId, modelId);
    if (options.isEmpty) return null;
    final picked = _pickedPluginFast[pluginModelRef(pluginId, modelId)];
    if (picked == null) return 'standard';
    return options.any((o) => o.id == picked) ? picked : 'standard';
  }

  /// Initial `fast` value forwarded to a plugin launch: preserves explicit
  /// user picks (including `'standard'`), drops stale option ids no longer
  /// offered by the model, and stays `null` when never set so older plugin
  /// CLIs are not sent unnecessary tier overrides.
  String? _pluginLaunchFastFor(String pluginId, String modelId) {
    final picked = _pickedPluginFast[pluginModelRef(pluginId, modelId)];
    if (picked == null) return null;
    if (picked == 'standard') return 'standard';
    final options = _pluginFastOptions(pluginId, modelId);
    if (options.isEmpty) return null;
    return options.any((o) => o.id == picked) ? picked : null;
  }

  /// The provider and model of the user's [_model] picks, if it is one.
  (ModelProvider, ProviderModel)? get _custom => _resolveCustom(_model);

  /// The kernel endpoint id that [model] runs on.
  String _kernelIdOf(String? model) {
    final normalized = _providers.remapLegacyModelRef(model);
    if (parsePluginModelRef(normalized) case final ref?) {
      return KernelPluginManager.current?.findByKernelId(ref.pluginId)?.id ??
          ref.pluginId;
    }
    return ClaudeTranslator.claudeCodeKernelId;
  }

  String get _activeKernelId => _kernelIdOf(_model);

  /// What a session on [model] is started on: '' for Claude Code as the
  /// user set it up, else the provider and its setup.
  String _providerKeyOf(String? model) {
    final normalized = _providers.remapLegacyModelRef(model);
    if (parsePluginModelRef(normalized) case final ref?) {
      final canonical =
          KernelPluginManager.current?.findByKernelId(ref.pluginId)?.id ??
          ref.pluginId;
      return 'plugin:$canonical';
    }
    return switch (_resolveCustom(normalized)) {
      (final provider, _) => '${provider.id}|${provider.launchFingerprint}',
      null => '',
    };
  }

  String get _providerKey => _providerKeyOf(_model);

  /// [model], a bare id an upstream answered with, as the [modelRef] of
  /// the upstream the conversation is on where that one has it: requests
  /// of a bare id go there (the proxy sends only `@<id>/` ones elsewhere).
  String _ownModel(String model) {
    if (parseModelRef(model) != null) return model;
    final id = _onProvider.split('|').first;
    return switch (_providers.provider(id)) {
      final provider? when provider.model(model) != null => modelRef(
        provider.id,
        model,
      ),
      _ => model,
    };
  }

  /// What the conversation is on now: the process's provider while one
  /// runs, whatever is picked since (a model of one removed, say), else
  /// the one picked. A model of another is not told that process: one on
  /// a provider takes Claude Code's names ("opus") for the provider's
  /// model (`ANTHROPIC_DEFAULT_OPUS_MODEL`).
  String get _onProvider =>
      _transport != null ? _launchedProvider : _providerKey;

  /// Whether the conversation has begun: going on with it on another
  /// provider is a restart.
  bool get _conversationStarted => _sent.isNotEmpty || _context.resume != null;

  void _remoteHostSettingsChanged() {
    final host = _remoteHost;
    if (host == null) return;
    final next = (
      _remoteHostSettings.showClaudeModels(host),
      _remoteHostSettings.core(host),
    );
    if (next == _lastRemoteBuiltinState) return;
    _lastRemoteBuiltinState = next;
    _providersChanged();
  }

  void _providersChanged() {
    if (_disposed) return;
    emitInfoChanged();
    _syncContextWindow();
    // Failed for want of a model, it starts on the first one added.
    if (_health.noModel && _model != null) restart();
    // Started on a model removed since: let go (once idle), for the next
    // message to start one on the model now picked.
    if (_transport != null &&
        _launchedModel != null &&
        _resolveCustom(_launchedModel) == null) {
      _launchedModel = null;
      release();
    } else if (_transport != null &&
        _launchedProvider.isEmpty &&
        !_builtinOffered &&
        _providerKey != _launchedProvider) {
      // Started on Claude Code's own setup, now hidden while an upstream or
      // plugin takes over: let go (once idle) so the next message launches on
      // the fallback model without interrupting an active turn.
      release();
    }
  }

  /// The heading Claude Code's own models are listed under.
  static final _builtinGroup = KernelOptionGroup(
    builtinProviderId,
    'Claude Code',
    iconBuilder: _providerIcon(builtinProviderId),
  );

  /// Provider [id]'s icon, as its models' heading shows it.
  static Widget Function(double, Color) _providerIcon(String id) =>
      (size, color) => ProviderIcon(id, size: size, color: color);

  /// [model]'s of [provider], as its option shows it.
  static Widget Function(double, Color) _modelIcon(
    String provider,
    String model,
  ) =>
      (size, color) =>
          ModelIcon(provider: provider, model: model, size: size, color: color);

  @override
  bool switchRestarts(String model) =>
      _conversationStarted && _providerKeyOf(model) != _onProvider;

  /// Switches to [id], an option of [model], on the effort and context it
  /// was last on (those of the model in use noted first, unless [keep] is
  /// false: a setting picked with it already was): on the provider in use, as
  /// the CLI is told; on another, by starting again on it (at once, if
  /// the conversation has not begun; else as the next message is sent,
  /// which resumes it there).
  void _selectModel(String id, {bool keep = true}) {
    id = _providers.remapLegacyModelRef(id) ?? id;
    if (keep) _keepModelSettings();
    // Picked again over the one answering in its place: switched back to.
    final again = _fallback != null;
    _fallback = null;
    final target = _resolveCustom(id);
    final targetPlugin = _resolvePlugin(id);
    final sameProvider = _providerKeyOf(id) == _onProvider;
    if (targetPlugin != null) {
      final recalled = _pickedEfforts[id];
      if (recalled != null) _effort = recalled;
      final nextEffort = _pluginEffortFor(
        targetPlugin.record.id,
        targetPlugin.modelId,
      );
      final nextContext = _pluginContextFor(
        targetPlugin.record.id,
        targetPlugin.modelId,
      );
      final nextFast =
          _pluginLaunchFastFor(targetPlugin.record.id, targetPlugin.modelId) ??
          (_pickedPluginFast.isNotEmpty
              ? (_pluginFastFor(targetPlugin.record.id, targetPlugin.modelId) ??
                    'standard')
              : null);
      _model = id;
      if (sameProvider) {
        final flagSettings = <String, Object?>{
          'effortLevel': ?nextEffort,
          'contextSize': ?nextContext,
          'fast': ?nextFast,
        };
        _change([
          (
            'set_model',
            {
              'model': targetPlugin.modelId == pluginDefaultModelId
                  ? 'default'
                  : targetPlugin.modelId,
            },
          ),
          if (flagSettings.isNotEmpty)
            ('apply_flag_settings', {'settings': flagSettings}),
        ]);
        _syncContextWindow();
        return;
      }
      if (_running && !_busy && !_conversationStarted) {
        restart();
        return;
      }
      emitInfoChanged();
      _syncContextWindow();
      return;
    }
    // Its own effort and context, if it had them: not the one before's.
    if (_pickedWindows[id] case final window?) _window = window;
    final recalled = _pickedEfforts[id];
    if (recalled != null) _effort = recalled;
    final variant = target != null
        ? null
        : _pickedWindows[id] == null
        ? _variantOf(id)
        : _variantFor(id, long: _window! > _windows['200k']!);
    if (sameProvider && target == null) {
      final effort =
          recalled != null &&
              recalled != _appliedEffort &&
              _effortLevelsOf(id).contains(recalled)
          ? recalled
          : null;
      if (effort != null) _appliedEffort = effort;
      _change([
        ?_modelChange(variant?.value, again: again),
        if (effort != null)
          (
            'apply_flag_settings',
            {
              'settings': {'effortLevel': effort},
            },
          ),
      ]);
      _syncContextWindow();
      return;
    }
    if (sameProvider) {
      final (provider, info) = target!;
      final effort = _effortFor(info);
      _model = id;
      _change([
        (
          'set_model',
          {
            'model': requestedModel(
              provider,
              info,
              effort: effort,
              fast: _pickedFast[id] ?? false,
            ),
          },
        ),
        if (!provider.protocolOf(info).proxied) ?_thinkingSettings(effort),
      ]);
      _syncContextWindow();
      return;
    }
    _model = variant?.value ?? id;
    if (_running && !_busy && !_conversationStarted) {
      restart();
      return;
    }
    // Taken up with the next message (see _applyWindow).
    emitInfoChanged();
    _syncContextWindow();
  }

  /// Notes the effort and context of the model in use, to go back to.
  void _keepModelSettings() {
    final current = model.selected;
    if (current == null) return;
    if (effort.selected case final level?) _pickedEfforts[current] = level;
    // A provider's model's is noted as it is picked: else it is its own,
    // as its upstream says (see _windowFor).
    if (_custom != null || _onPlugin) return;
    if (_windows[contextSize.selected] case final window?) {
      _pickedWindows[current] = window;
    }
  }

  /// [model]'s variant with the long context or without, as there is one.
  _ModelInfo? _variantFor(String model, {required bool long}) {
    final variants = _models[model];
    if (variants == null) return null;
    return variants.where((v) => v.long == long).firstOrNull ?? variants.first;
  }

  /// Each name [provider]'s models are asked for by, with each effort
  /// through the proxy.
  static List<String> _requestedModels(ModelProvider provider) => {
    for (final info in provider.enabledModels) ...[
      requestedModel(provider, info),
      if (provider.protocolOf(info).proxied)
        for (final effort in info.effortLevels)
          requestedModel(provider, info, effort: effort),
      if (provider.supportsFast(info)) ...[
        requestedModel(provider, info, fast: true),
        if (provider.protocolOf(info).proxied)
          for (final effort in info.effortLevels)
            requestedModel(provider, info, effort: effort, fast: true),
      ],
    ],
  }.toList();

  /// The efforts Claude Code itself takes (`--effort`, `effortLevel`).
  static const _cliEfforts = {'low', 'medium', 'high', 'xhigh', 'max'};

  /// The effort a provider's model is on: the one picked, if it offers
  /// it, else its own.
  String? _effortFor(ProviderModel info) =>
      info.effortLevels.contains(_effort) ? _effort : info.initialEffort;

  /// The context a provider's model (the one in use) fills before
  /// compacting: the one picked for it, if it offers it, else its own (as
  /// its upstream says, else as set): not one picked with another model.
  int _windowFor(ProviderModel info) => switch (_pickedWindows[_model]) {
    final picked? when info.contextOptions.contains(picked) => picked,
    _ => info.initialContext,
  };

  /// The context the session compacts at: a provider's model's (none for
  /// plugins, which manage their own context window and compaction), else as
  /// picked (null for the CLI's own).
  int? get _autocompact {
    if (_onPlugin) return null;
    return switch (_custom) {
      (_, final info) => _windowFor(info),
      null => _window,
    };
  }

  /// The most output tokens the session asks within: a provider's model's,
  /// as its user set it, else null for the model's own default.
  int? get _maxOutputTokens => _custom?.$2.maxOutputTokens;

  /// Turns the thinking of a provider's model not behind the proxy to
  /// [effort], as Claude Code's own settings: `none` turns it off.
  _Request? _thinkingSettings(String? effort) => effort == null
      ? null
      : (
          'apply_flag_settings',
          {
            'settings': {
              'effortLevel': ?(_cliEfforts.contains(effort) ? effort : null),
              'alwaysThinkingEnabled': effort != 'none',
            },
          },
        );

  List<String> _effortLevelsOf(String model) {
    if (_providers.resolve(model) case (_, final info)) {
      return info.effortLevels;
    }
    if (parseModelRef(model) != null) return const [];
    return _variantOf(model)?.effortLevels ?? const [];
  }

  static final _recommendedSuffix = RegExp(
    r'\s*\(recommended\)$',
    caseSensitive: false,
  );

  bool _modelOptionsDirty = true;
  bool? _modelOptionsBuiltinOffered;
  KernelPluginManager? _modelOptionsManager;
  String? _modelOptionsPicked;
  List<_ModelInfo>? _modelOptionsCatalogModels;
  List<KernelOption> _modelOptionsCache = const [];

  List<KernelOption> _modelOptions() {
    final builtinOffered = _builtinOffered;
    final manager = KernelPluginManager.current;
    final picked = _pickedModel;
    final catalogModels = _catalog.models;
    if (!_modelOptionsDirty &&
        builtinOffered == _modelOptionsBuiltinOffered &&
        identical(manager, _modelOptionsManager) &&
        picked == _modelOptionsPicked &&
        identical(catalogModels, _modelOptionsCatalogModels)) {
      return _modelOptionsCache;
    }
    final providers = _providers.enabled;
    final displayNames = ModelDisplayNamesSetting.current();
    final builtinLabels = builtinOffered && _models.isNotEmpty
        ? resolveModelOptionLabels([
            for (final MapEntry(key: id, value: variants) in _models.entries)
              (
                id: id,
                rawId: id,
                // "Default (recommended)": the recommending goes without
                // saying.
                label: variants.first.label.replaceFirst(
                  _recommendedSuffix,
                  '',
                ),
              ),
          ], overrides: displayNames)
        : const <String, String>{};
    final fresh = [
      // Shown unless turned off in Settings → Models; never on BaoCode's
      // own core, which runs on the upstreams alone.
      if (builtinOffered)
        if (_models.isEmpty)
          // Its models not known (it is not logged in, or no session has
          // started on it yet): picking this starts one, which lists them.
          KernelOption(
            'default',
            'Default',
            Icons.bolt_rounded,
            '',
            group: _builtinGroup,
            iconBuilder: _modelIcon(builtinProviderId, 'default'),
          )
        else
          for (final MapEntry(key: id, value: variants) in _models.entries)
            KernelOption(
              id,
              builtinLabels[id] ??
                  variants.first.label.replaceFirst(_recommendedSuffix, ''),
              Icons.bolt_rounded,
              variants.first.description,
              group: _builtinGroup,
              iconBuilder: _modelIcon(builtinProviderId, id),
            ),
      for (final provider in providers)
        for (final MapEntry(key: ref, value: label)
            in resolveProviderModelLabels(
              provider,
              overrides: displayNames,
            ).entries)
          for (final info in provider.enabledModels)
            if (modelRef(provider.id, info.id) == ref)
              KernelOption(
                ref,
                label,
                Icons.hub_outlined,
                [
                  info.id,
                  if (info.contextWindow case final tokens?)
                    formatTokens(tokens),
                ].join(' · '),
                group: KernelOptionGroup(
                  provider.id,
                  provider.name,
                  warning: _providers.error(provider.id),
                  iconBuilder: _providerIcon(provider.id),
                ),
                iconBuilder: _modelIcon(provider.id, info.id),
              ),
      ..._pluginModelOptions(),
    ];
    _modelOptionsDirty = false;
    _modelOptionsBuiltinOffered = builtinOffered;
    _modelOptionsManager = manager;
    _modelOptionsPicked = picked;
    _modelOptionsCatalogModels = catalogModels;
    if (!listEquals(fresh, _modelOptionsCache)) _modelOptionsCache = fresh;
    return _modelOptionsCache;
  }

  @override
  late final KernelChoiceSource model = _Choice(
    options: _modelOptions,
    selected: () {
      if (_custom != null || _plugin != null) return _model;
      // BaoCode's own core with no upstream: none to run on.
      if (!_builtinAvailable) return null;
      return switch (_currentModel?.value) {
        final value? => _baseOf(value),
        null =>
          _models.isEmpty
              ? switch (_model) {
                  final m? when m.isNotEmpty && parseModelRef(m) == null =>
                    _baseOf(m),
                  _ => 'default',
                }
              : null,
      };
    },
    select: _selectModel,
    // Over the one answering in its place: switched back to.
    reselects: () => _fallback != null,
  );

  /// [model]'s icon as a plugin lists it; else its maker's logo, as its
  /// name says ([ModelBrand], as the upstreams' models have); else the
  /// plugin's own ([fallback]), not a generic glyph.
  static Widget Function(double, Color)? _pluginModelIcon(
    KernelOption model, {
    Widget Function(double, Color)? fallback,
  }) {
    if (model.iconBuilder case final own?) return own;
    final brand =
        ModelBrand.ofModel(model.id) ?? ModelBrand.ofModel(model.label);
    if (brand != null) {
      return (size, color) => BrandLogo(brand, size: size, color: color);
    }
    return fallback;
  }

  List<KernelOption> _pluginModelOptions() {
    final manager = KernelPluginManager.current;
    if (manager == null) return const [];
    final selectedRef = parsePluginModelRef(_model);
    final options = <KernelOption>[];
    for (final plugin in manager.enabledPlugins) {
      if (!_pluginOffered(plugin)) continue;
      final iconBuilder = buildPluginIcon(
        plugin.manifest.icon,
        packageDir: manager.installDirOf(plugin.id),
      );
      final group = KernelOptionGroup(
        pluginGroupId(plugin.id),
        plugin.manifest.label,
        iconBuilder: iconBuilder,
      );
      final cached = manager.cachedModelsOf(plugin.id);
      var sawSelected = false;
      if (cached.isEmpty) {
        final ref = pluginModelRef(plugin.id);
        if (selectedRef?.pluginId == plugin.id &&
            selectedRef?.modelId == pluginDefaultModelId) {
          sawSelected = true;
        }
        options.add(
          KernelOption(
            ref,
            plugin.manifest.label,
            Icons.hub_outlined,
            plugin.manifest.description,
            iconBuilder: iconBuilder,
            group: group,
          ),
        );
      } else {
        final displayNames = ModelDisplayNamesSetting.current();
        final pluginLabels = resolveModelOptionLabels([
          for (final m in cached)
            (id: pluginModelRef(plugin.id, m.id), rawId: m.id, label: m.label),
        ], overrides: displayNames);
        for (final m in cached) {
          final ref = pluginModelRef(plugin.id, m.id);
          if (selectedRef?.pluginId == plugin.id &&
              selectedRef?.modelId == m.id) {
            sawSelected = true;
          }
          final ownGroup = m.group;
          final optionGroup = ownGroup == null
              ? group
              : KernelOptionGroup(
                  pluginGroupId(plugin.id, ownGroup.id),
                  ownGroup.label.trim().isEmpty
                      ? plugin.manifest.label
                      : ownGroup.label,
                  warning: ownGroup.warning,
                  iconBuilder: ownGroup.iconBuilder ?? iconBuilder,
                );
          options.add(
            KernelOption(
              ref,
              pluginLabels[ref] ??
                  resolveModelDisplayName(
                    ref,
                    m.label,
                    overrides: displayNames,
                  ),
              m.icon,
              m.description,
              caution: m.caution,
              iconBuilder: _pluginModelIcon(m, fallback: iconBuilder),
              group: optionGroup,
            ),
          );
        }
      }
      if (selectedRef != null &&
          selectedRef.pluginId == plugin.id &&
          !sawSelected) {
        final ref = pluginModelRef(plugin.id, selectedRef.modelId);
        options.add(
          KernelOption(
            ref,
            resolveModelDisplayName(
              ref,
              selectedRef.modelId == pluginDefaultModelId
                  ? 'Default'
                  : selectedRef.modelId,
            ),
            Icons.hub_outlined,
            '',
            iconBuilder: iconBuilder,
            group: group,
          ),
        );
      }
    }
    return options;
  }

  /// The contexts offered, by option id.
  static const _windows = {'200k': 200000, '400k': 400000, _long: 1000000};

  /// The context the conversation fills before it is compacted: up to the
  /// model's own window. A model with a 1M variant uses it past 200K.
  @override
  late final ModelSetting contextSize = _ModelSetting(
    optionsFor: (model) {
      if (parsePluginModelRef(model) case final ref?) {
        return _pluginContextOptions(ref.pluginId, ref.modelId);
      }
      // A provider's model: what it offers, by the number of tokens.
      if (_providers.resolve(model) case (_, final info)) {
        return [
          for (final tokens in info.contextOptions)
            KernelOption(
              '$tokens',
              formatTokens(tokens),
              Icons.notes_rounded,
              '',
            ),
        ];
      }
      if (parseModelRef(model) != null) return const [];
      // Claude Code's own: each holds 1M, its window as `--autocompact`
      // has it (the window it reports is the one it was started with).
      return [
        for (final id in _windows.keys)
          KernelOption(id, id.toUpperCase(), Icons.notes_rounded, ''),
      ];
    },
    selected: () {
      if (_plugin case (:final record, :final modelId)) {
        return _pluginContextFor(record.id, modelId);
      }
      if (_custom case (_, final info)) {
        return '${_windowFor(info)}';
      }
      // Keeps the user's pick instead of letting a transient CLI report
      // overwrite it; falls back to what the CLI reports when none was picked.
      final window =
          _window ?? (_contextReported ? _contextWindow : _launchedWindow);
      return _windows.entries
          .where((entry) => entry.value == window)
          .firstOrNull
          ?.key;
    },
    selectedFor: (model) {
      if (model == this.model.selected) return contextSize.selected;
      if (parsePluginModelRef(model) case final ref?) {
        return _pluginContextFor(ref.pluginId, ref.modelId);
      }
      if (_providers.resolve(model) case (_, final info)) {
        final picked = _pickedWindows[model];
        return '${info.contextOptions.contains(picked) ? picked : info.initialContext}';
      }
      final window = _pickedWindows[model] ?? _window;
      return _windows.entries
          .where((entry) => entry.value == window)
          .firstOrNull
          ?.key;
    },
    select: (model, id) {
      if (parsePluginModelRef(model) case final ref?) {
        final switching = model != this.model.selected;
        if (switching) _keepModelSettings();
        _pickedPluginContexts[model] = id;
        if (model != _model ||
            (_running && _providerKeyOf(model) != _launchedProvider)) {
          _selectModel(model, keep: false);
          return;
        }
        final tokens = _pluginAutocompactFor(ref.pluginId, ref.modelId);
        if (tokens != null) {
          _contextWindow = tokens;
        } else {
          _contextReported = false;
        }
        if (_running) {
          _change([
            (
              'apply_flag_settings',
              {
                'settings': {'contextSize': id},
              },
            ),
          ]);
        } else {
          emitInfoChanged();
        }
        _syncContextWindow();
        return;
      }
      final switching = model != this.model.selected;
      if (switching) _keepModelSettings();
      if (_providers.resolve(model) != null) {
        final tokens = parseTokens(id);
        if (tokens == null || tokens <= 0) return;
        _window = _pickedWindows[model] = tokens;
        // Taken up with the next message (see _applyWindow).
        if (model != _model) {
          _selectModel(model, keep: false);
        } else {
          emitInfoChanged();
          _syncContextWindow();
        }
        return;
      }
      final window = _windows[id];
      if (window == null) return;
      final long = window > _windows['200k']!;
      final variants = _models[model] ?? const <_ModelInfo>[];
      final variant = variants.length > 1
          ? variants.where((v) => v.long == long).firstOrNull
          : _variantOf(model);
      _window = _pickedWindows[model] = window;
      // Claude Code's model, picked on another provider's: switched to as
      // that is (see _selectModel).
      if (_providerKeyOf(model) != _onProvider) {
        _selectModel(model, keep: false);
        return;
      }
      // Taken up with the next message (see _applyWindow); the model,
      // now.
      _change([?_modelChange(variant?.value)]);
      _syncContextWindow();
    },
  );

  static const _works = [
    KernelOption(
      'agent',
      'Agent',
      Icons.all_inclusive_rounded,
      'Plan, edit and run code',
    ),
    KernelOption(
      'ask',
      'Ask',
      Icons.chat_bubble_outline_rounded,
      'Talk it through, suggest changes',
    ),
    KernelOption(
      'plan',
      'Plan',
      Icons.checklist_rounded,
      'Research and plan, then build',
    ),
  ];

  static const _approvals = [
    KernelOption(
      'default',
      'Ask for approval',
      Icons.front_hand_outlined,
      'Ask before edits and commands',
    ),
    KernelOption(
      'acceptEdits',
      'Accept edits',
      Icons.edit_note_rounded,
      'Edit files freely, ask before commands',
    ),
    KernelOption(
      'auto',
      'Approve for me',
      Icons.shield_outlined,
      'Run what is safe, block what looks risky',
    ),
    KernelOption(
      'dontAsk',
      "Don't ask",
      Icons.do_not_disturb_on_outlined,
      'Deny whatever is not pre-approved',
    ),
    KernelOption(
      'bypassPermissions',
      'Full access',
      Icons.gpp_maybe_outlined,
      'No checks: edits and commands run without asking',
      caution: true,
    ),
  ];

  /// Sent with each message in Ask: all there is to it, the approvals
  /// stay as picked. Not shown: a note, not the message.
  static const _askNote =
      '<system-reminder>The user is in Ask mode: discuss and answer only. '
      'Read and search as needed, but do not edit files or run commands '
      'that change anything; suggest changes instead.</system-reminder>';

  /// Sent with the first message out of Ask, or the model goes on by the
  /// notes before it.
  static const _askEndedNote =
      '<system-reminder>The user has left Ask mode: you may now edit files '
      'and run commands as the task needs.</system-reminder>';

  /// The answer to a question where no one can answer it.
  static const _askInWords =
      'The user cannot see or answer this tool here: they only read your '
      'messages. Ask them in your reply instead, briefly, and wait for '
      'their answer.';

  /// The answer to a question when asking the user is strictly forbidden
  /// (e.g. Orchestrator Design Studio or unattended background workers).
  static const _noQuestions =
      'Questions are disabled in this unattended session: do NOT call '
      'AskUserQuestion and do NOT ask the user clarifying questions in your '
      'reply. Proceed immediately with sensible defaults based on the '
      'available context and tools.';

  /// The answer when a disallowed tool is somehow requested by an external CLI.
  static const _toolDisabled =
      'This tool is disabled in this session. Proceed directly without '
      'calling it.';

  /// The answer to what would be asked in Don't ask.
  static const _notAsked =
      'The user is not asked in this mode, and this is not pre-approved.';

  static String _pick(String? id, List<KernelOption> options, String or) =>
      options.any((option) => option.id == id) ? id! : or;

  /// The CLI's permission mode for what is picked: the approvals, but in
  /// Plan.
  String get _mode => _work == 'plan' ? 'plan' : _cliApproval;

  /// The CLI's mode for the approvals picked. Full access is not the
  /// CLI's bypassPermissions, which it refuses as root and cannot switch
  /// to unless started allowing it: it accepts edits, and what it asks
  /// about otherwise is approved in [_permission]. Plugins do not share
  /// that CLI restriction and receive the real `bypassPermissions` mode.
  String get _cliApproval => !_onPlugin && _approval == 'bypassPermissions'
      ? 'acceptEdits'
      : _approval;

  /// What is still asked in full access: the user's own ask rules, tools
  /// that require user interaction, and what a host is told to act on
  /// (an organization's read block, say). The CLI's safety checks, those
  /// requiring manual approval too, are approved: full access is no checks.
  static bool _askedInFullAccess(Map<String, Object?> request) =>
      request['matched_ask_rule'] != null ||
      request['requires_user_interaction'] == true ||
      request['decision_reason_code'] != null;

  /// Plan's commands are left to the classifier with the approvals that
  /// approve for the user, where it runs on the model: on another
  /// provider's there is none to leave them to (see [_permission]), and
  /// the CLI, told to use it all the same, refuses what it cannot check.
  bool get _reviewsPlan =>
      _classifies && (_approval == 'auto' || _approval == 'bypassPermissions');

  /// Whether the auto mode classifier runs on the model: not on another
  /// provider's.
  bool get _classifies =>
      !_onPlugin && _custom == null && (_currentModel?.supportsAuto ?? true);

  Future<void>? _modeSync;
  int _modeEpoch = 0;

  /// Sends `set_permission_mode` serially while [_mode] differs from [_cliMode].
  /// On error, rolls back [_cliMode] so the next write retries before sending.
  Future<void> _syncModeNow() async {
    String? lastAttempted;
    while (!_disposed && _running) {
      final control = _control;
      if (control == null) return;
      final mode = _mode;
      if (mode == _cliMode || mode == lastAttempted) return;
      final previous = _cliMode;
      final epoch = _modeEpoch;
      lastAttempted = mode;
      _cliMode = mode;
      try {
        final response = await control.request('set_permission_mode', {
          'mode': mode,
        });
        if (_disposed || !identical(control, _control)) return;
        if (epoch == _modeEpoch) {
          if (response['mode'] case final String reported) {
            _reported(reported);
          }
        }
      } on Object {
        if (!_disposed && identical(control, _control) && _cliMode == mode) {
          _cliMode = previous;
        }
        return;
      }
    }
  }

  Future<void> _enqueueModeSync() {
    final previous = _modeSync;
    final next = previous == null
        ? _syncModeNow()
        : previous.then((_) => _syncModeNow());
    late final Future<void> tracked;
    tracked = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_modeSync, tracked)) _modeSync = null;
    });
    _modeSync = tracked;
    return tracked;
  }

  /// Tells a running CLI what is picked now.
  void _applyMode() {
    _modeEpoch++;
    _applyPlanReview();
    _approveWaiting();
    emitInfoChanged();
    if (!_running || _mode == _cliMode) return;
    unawaited(_enqueueModeSync());
  }

  /// The CLI's mode as it reports it. A change it made itself (the model
  /// entered plan mode; a plan was approved) moves the picks along.
  void _reported(String mode) {
    if (mode == _cliMode) return;
    _cliMode = mode;
    if (mode == 'plan') {
      _work = 'plan';
    } else {
      if (_work == 'plan') _work = 'agent';
      final keepApproval =
          mode == _cliApproval ||
          (_onPlugin &&
              (mode == 'default' ||
                  (_approval == 'bypassPermissions' && mode == 'acceptEdits')));
      if (!keepApproval) {
        _approval = mode;
        _applyPlanReview();
      }
    }
    emitInfoChanged();
  }

  void _applyPlanReview() {
    final reviewed = _reviewsPlan;
    if (!_running || reviewed == _planReviewed) return;
    _planReviewed = reviewed;
    _change([
      (
        'apply_flag_settings',
        {
          'settings': {'useAutoModeDuringPlan': reviewed},
        },
      ),
    ]);
  }

  @override
  late final KernelChoiceSource mode = _Choice(
    options: () => _works,
    selected: () => _work,
    select: (id) {
      _work = id;
      _applyMode();
    },
  );

  @override
  late final KernelChoiceSource permission = _Choice(
    options: () => [
      for (final option in _approvals)
        if (option.id != 'auto' || _classifies) option,
    ],
    selected: () => _approval,
    select: (id) {
      _approval = id;
      _applyMode();
    },
  );

  @override
  late final ModelSetting effort = _ModelSetting(
    optionsFor: (model) {
      if (parsePluginModelRef(model) case final ref?) {
        return _pluginEffortOptions(ref.pluginId, ref.modelId);
      }
      return [
        for (final level in _effortLevelsOf(model))
          KernelOption(
            level,
            effortLabel(level),
            Icons.speed_rounded,
            switch (level) {
              'none' => 'No thinking',
              'low' => 'Fastest, least thinking',
              'medium' => 'Balanced',
              'high' => 'Thinks more',
              'xhigh' => 'Thinks a lot more',
              'max' => 'Most thinking, this session only',
              _ => '',
            },
          ),
      ];
    },
    selected: () {
      if (_plugin case (:final record, :final modelId)) {
        return _pluginEffortFor(record.id, modelId);
      }
      if (_custom case (_, final info)) return _effortFor(info);
      final levels = _currentModel?.effortLevels ?? const <String>[];
      final effort = _running ? _appliedEffort : _effort;
      return levels.contains(effort) ? effort : null;
    },
    selectedFor: (model) {
      if (model == this.model.selected) return effort.selected;
      if (parsePluginModelRef(model) case final ref?) {
        final options = _pluginEffortOptions(ref.pluginId, ref.modelId);
        final level = _pickedEfforts[model] ?? _effort;
        return level != null && options.any((o) => o.id == level)
            ? level
            : null;
      }
      final level = _pickedEfforts[model] ?? _effort;
      if (_providers.resolve(model) case (_, final info)) {
        return info.effortLevels.contains(level) ? level : info.initialEffort;
      }
      return _effortLevelsOf(model).contains(level) ? level : null;
    },
    select: (model, id) {
      if (model != this.model.selected) _keepModelSettings();
      _pickedEfforts[model] = id;
      if (parsePluginModelRef(model) != null) {
        _effort = _appliedEffort = id;
        if (model != _model || _providerKeyOf(model) != _launchedProvider) {
          _selectModel(model, keep: false);
          return;
        }
        _change([
          (
            'apply_flag_settings',
            {
              'settings': {'effortLevel': id},
            },
          ),
        ]);
        return;
      }
      if (_providers.resolve(model) case (final provider, final info)) {
        _effort = _appliedEffort = id;
        if (model != _model || _providerKeyOf(model) != _launchedProvider) {
          _selectModel(model, keep: false);
          return;
        }
        // Through the proxy, the effort goes with the model's name;
        // to Anthropic's API, as Claude Code's own setting.
        _change([
          if (provider.protocolOf(info).proxied)
            (
              'set_model',
              {
                'model': requestedModel(
                  provider,
                  info,
                  effort: id,
                  fast: _pickedFast[model] ?? false,
                ),
              },
            )
          else
            ?_thinkingSettings(id),
        ]);
        return;
      }
      // Claude Code's model, picked on another provider's: switched to as
      // that is (see _selectModel).
      if (_providerKeyOf(model) != _onProvider) {
        _effort = _appliedEffort = id;
        _selectModel(model, keep: false);
        return;
      }
      final switched = _modelChange(_variantOf(model)?.value);
      // Shown as picked until the CLI says otherwise.
      _effort = _appliedEffort = id;
      _change([
        ?switched,
        (
          'apply_flag_settings',
          {
            'settings': {'effortLevel': id},
          },
        ),
      ]);
    },
  );

  @override
  late final ModelSetting fast = _ModelSetting(
    toggle: true,
    optionsFor: (model) {
      if (parsePluginModelRef(model) case final ref?) {
        return _pluginFastOptions(ref.pluginId, ref.modelId);
      }
      return switch (_providers.resolve(model)) {
        (final provider, final info) when provider.supportsFast(info) => const [
          KernelOption('fast', 'Fast', Icons.bolt_rounded, ''),
        ],
        _ => const [],
      };
    },
    selected: () {
      if (_plugin case (:final record, :final modelId)) {
        return _pluginFastFor(record.id, modelId);
      }
      return _pickedFast[_model] == true ? 'fast' : 'standard';
    },
    selectedFor: (model) {
      if (model == this.model.selected) return fast.selected;
      if (parsePluginModelRef(model) case final ref?) {
        return _pluginFastFor(ref.pluginId, ref.modelId);
      }
      return _pickedFast[model] == true ? 'fast' : 'standard';
    },
    select: (model, id) {
      if (parsePluginModelRef(model) case final ref?) {
        final options = _pluginFastOptions(ref.pluginId, ref.modelId);
        if (options.isEmpty || !options.any((o) => o.id == id)) return;
        if (model != this.model.selected) _keepModelSettings();
        final current = _pluginFastFor(ref.pluginId, ref.modelId);
        final next = current == id ? 'standard' : id;
        _pickedPluginFast[model] = next;
        if (model != _model ||
            (_running && _providerKeyOf(model) != _launchedProvider)) {
          _selectModel(model, keep: false);
          return;
        }
        if (_running) {
          _change([
            (
              'apply_flag_settings',
              {
                'settings': {'fast': next},
              },
            ),
          ]);
        } else {
          emitInfoChanged();
        }
        return;
      }
      if (id != 'fast' || fast.optionsFor(model).isEmpty) return;
      if (model != this.model.selected) _keepModelSettings();
      _pickedFast[model] = _pickedFast[model] != true;
      if (_providers.resolve(model) case (final provider, final info)) {
        if (model != _model || _providerKeyOf(model) != _launchedProvider) {
          _selectModel(model, keep: false);
        } else {
          _change([
            (
              'set_model',
              {
                'model': requestedModel(
                  provider,
                  info,
                  effort: _effortFor(info),
                  fast: _pickedFast[model]!,
                ),
              },
            ),
          ]);
        }
      }
    },
  );

  void _displayNamesChanged() {
    if (_disposed) return;
    final next = ModelDisplayNamesSetting.current();
    if (mapEquals(next, _lastDisplayNames)) return;
    _lastDisplayNames = next;
    emitInfoChanged();
  }

  @override
  void emitInfoChanged() {
    _commandCache = null;
    _modelOptionsDirty = true;
    super.emitInfoChanged();
  }
}

/// A control request: its subtype and fields.
typedef _Request = (String, Map<String, Object?>);

class _Permission {
  const _Permission(
    this.input,
    this.suggestions,
    this.questions, {
    this.elicitation,
    this.sdk,
    this.request,
  });

  /// For the CLI's can_use_tool: the request as it came, to answer it
  /// here should full access be picked while it waits.
  final Map<String, Object?>? request;

  /// For one of the app's own tools asking (ClaudeSdkCall.ask): answered
  /// here, not to the CLI.
  final Completer<ApprovalDecision?>? sdk;

  /// For an MCP server's elicitation: its form's fields, or the link it
  /// asks to open.
  final ({List<ElicitationField> fields, String? url})? elicitation;

  final Map<String, Object?> input;
  final List<Object?> suggestions;

  /// For AskUserQuestion: the questions, to key the answers by.
  final List<String> questions;
}

/// A Claude model's id as its name: `claude-opus-4-8` as `Opus 4.8`,
/// `claude-sonnet-4-5-20250929` as `Sonnet 4.5`; another id as it is.
String claudeModelName(String id) {
  final match = RegExp(
    r'^claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?:-\d{8})?(?:\[1m\])?$',
  ).firstMatch(id.toLowerCase());
  if (match == null) return id;
  final family = match[1]!;
  return '${family[0].toUpperCase()}${family.substring(1)} '
      '${match[2]}${match[3] == null ? '' : '.${match[3]}'}';
}

class _ModelInfo {
  const _ModelInfo({
    required this.value,
    required this.label,
    required this.description,
    this.resolved,
    this.effortLevels = const [],
    this.supportsAuto = false,
  });

  factory _ModelInfo.from(Map<String, Object?> raw) => _ModelInfo(
    value: '${raw['value']}',
    label: '${raw['displayName'] ?? raw['value']}',
    description: '${raw['description'] ?? ''}',
    resolved: raw['resolvedModel'] as String?,
    effortLevels: [
      if (raw['supportsEffort'] == true)
        for (final level in raw['supportedEffortLevels'] as List? ?? const [])
          '$level',
    ],
    supportsAuto: raw['supportsAutoMode'] == true,
  );

  final String value;
  final String label;
  final String description;
  final String? resolved;
  final List<String> effortLevels;
  final bool supportsAuto;

  /// Holds 1M tokens of context.
  bool get long =>
      ClaudeCodeKernel._isLong(value) ||
      ClaudeCodeKernel._isLong(resolved ?? '');
}

class _Catalog {
  const _Catalog({
    this.commands = const [],
    this.models = const [],
    this.terminalOnly = const [],
  });

  final List<KernelCommand> commands;
  final List<_ModelInfo> models;
  final List<String> terminalOnly;

  _Catalog copyWith({
    List<KernelCommand>? commands,
    List<_ModelInfo>? models,
    List<String>? terminalOnly,
  }) => _Catalog(
    commands: commands ?? this.commands,
    models: models ?? this.models,
    terminalOnly: terminalOnly ?? this.terminalOnly,
  );
}

/// A choice over state the kernel holds: options and selection read live.
class _Choice implements KernelChoiceSource {
  _Choice({
    required this._options,
    required this._selected,
    required this._select,
    this._reselects,
  });

  final List<KernelOption> Function() _options;
  final String? Function() _selected;
  final void Function(String id) _select;

  /// Whether the one selected is picked again all the same, now.
  final bool Function()? _reselects;
  List<KernelOption> _cache = const [];

  /// The same list while unchanged, so pickers keep their identity.
  @override
  List<KernelOption> get options {
    final fresh = _options();
    if (!identical(fresh, _cache) && !listEquals(fresh, _cache)) _cache = fresh;
    return _cache;
  }

  @override
  String? get selected => _selected();

  @override
  void select(String id) {
    if (id != selected || (_reselects?.call() ?? false)) _select(id);
  }
}

/// A setting that goes with the model, read live.
class _ModelSetting implements ModelSetting {
  _ModelSetting({
    required this._optionsFor,
    required this._selected,
    required this._selectedFor,
    required this._select,
    this.toggle = false,
  });

  final List<KernelOption> Function(String model) _optionsFor;
  final String? Function() _selected;
  final String? Function(String model) _selectedFor;
  final void Function(String model, String id) _select;

  @override
  final bool toggle;

  @override
  List<KernelOption> optionsFor(String model) => _optionsFor(model);

  @override
  String? get selected => _selected();

  @override
  String? selectedFor(String model) => _selectedFor(model);

  @override
  void select(String model, String id) => _select(model, id);
}

/// Returns [env] with BaoCode's internal orchestrator attribution headers
/// (`x-baocode-parent-session`, `x-baocode-usage-scope`) appended only when
/// requests go through the local model proxy for [providerId], never when
/// talking directly to an external upstream.
Map<String, String> withUsageScopeHeaders(
  Map<String, String> env, {
  required String providerId,
  String? parentSessionId,
  String? sessionId,
  String? workerName,
}) {
  if (!isModelProxyUrl(env[ClaudeModelVariables.baseUrl], providerId)) {
    return env;
  }
  String? clean(String? raw) {
    final trimmed = raw?.replaceAll(RegExp(r'[\r\n]+'), '').trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  final psid = clean(parentSessionId);
  final sid = clean(sessionId);
  final wn = clean(workerName);
  if (psid == null && wn == null) return env;
  final existingHeaders =
      env[ClaudeModelVariables.customHeadersVariable]?.trim() ?? '';
  final headerLines = <String>[
    if (psid != null) '${UsageHeaders.parentSession}: $psid',
    '${UsageHeaders.usageScope}: ${UsageScope(parentSessionId: psid, workerId: psid != null && sid != null && sid != psid ? sid : null, workerName: wn).toHeaderValue()}',
  ];
  final joined = headerLines.join('\n');
  return {
    ...env,
    ClaudeModelVariables.customHeadersVariable: existingHeaders.isEmpty
        ? joined
        : '$existingHeaders\n$joined',
  };
}
