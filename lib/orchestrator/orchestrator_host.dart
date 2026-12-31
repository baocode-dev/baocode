import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bots/bot_tools.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../kernel/agent_kernel.dart'
    show KernelChoiceKind, KernelDescriptor, SessionRecord;
import '../kernel/claude_code/usage_limit.dart' show parseUsageLimitReset;
import '../kernel/kernel_types.dart'
    show
        ApprovalAnswer,
        ApprovalDecision,
        ApprovalRequest,
        KernelHealthStatus,
        KernelOption,
        QuestionAnswer,
        QuestionRequest;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../models/model_display_name.dart'
    show resolveModelOptionLabels, resolvedProviderModelLabel;
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../platform/event_log.dart';
import '../remote/remote_location.dart';
import '../workspace/orchestrator_session_bridge.dart'
    show OrchestratorAgentModels, OrchestratorModelEntry;
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'orchestrator_runtime.dart';

/// Selected replacement `(agentId, modelId)` chosen when a worker hits rate
/// limits / quota errors.
typedef AutoFallbackTarget = ({String agentId, String modelId});

/// Discovers real available agents/kernels, plugins, custom providers, models,
/// and effort levels across BaoCode's [Workspace], [KernelPluginManager], and
/// [ModelProviders].
abstract final class OrchestratorAgentCatalog {
  static List<OrchestratorAgentModels> discover({
    Workspace? workspace,
    KernelPluginManager? pluginManager,
    ModelProviders? modelProviders,
    String? selectedModelId,
  }) {
    final manager = pluginManager ?? KernelPluginManager.current;
    final providers = modelProviders ?? ModelProviders.current;
    final currentSession = workspace?.current?.isOpen == true
        ? workspace!.current!.session
        : null;
    final activeSelected =
        selectedModelId ?? currentSession?.models?.selected.id;
    final freshDefault = workspace?.newAgentModel;

    final byId = <String, _AgentBucket>{};

    _AgentBucket bucketFor(
      String rawId, {
      required String label,
      required String source,
      bool available = true,
    }) {
      final id = canonicalOrchestratorAgentId(rawId);
      return byId.putIfAbsent(
        id,
        () => _AgentBucket(
          id: id,
          label: label.trim().isEmpty
              ? defaultOrchestratorAgentLabel(id)
              : label.trim(),
          source: source,
          available: available,
        ),
      );
    }

    // 1. Registered workspace kernels (Claude Code + active plugin kernels).
    for (final kernel in workspace?.kernels ?? const <KernelDescriptor>[]) {
      final isBuiltin = kernel.id == 'claude-code';
      final bucket = bucketFor(
        kernel.id,
        label: kernel.label,
        source: isBuiltin ? 'builtin' : 'plugin',
      );
      if (isBuiltin) {
        final currentModels = currentSession?.kernel.id == 'claude-code'
            ? currentSession?.models?.options
            : null;
        if (currentModels != null) {
          for (final opt in currentModels) {
            final pluginRef = parsePluginModelRef(opt.id);
            final pluginId =
                parsePluginGroupId(opt.group?.id) ?? pluginRef?.pluginId;
            final effortSetting = currentSession
                ?.modelSettings(opt.id)
                .where((s) => s.kind == KernelChoiceKind.effort)
                .firstOrNull;
            final efforts = <String>[
              for (final e in effortSetting?.options ?? const []) e.id,
            ];
            if (pluginId != null) {
              final rawModelId = pluginRef?.modelId ?? opt.id;
              if (rawModelId == pluginDefaultModelId) continue;
              final pluginLabel =
                  manager?.installedById(pluginId)?.manifest.label ??
                  opt.group?.label ??
                  defaultOrchestratorAgentLabel(pluginId);
              final pluginBucket = bucketFor(
                pluginId,
                label: pluginLabel,
                source: 'plugin',
              );
              pluginBucket.addModel(
                OrchestratorModelEntry(
                  id: rawModelId,
                  label: opt.label,
                  efforts: efforts,
                  isSelected: activeSelected == opt.id,
                  isDefaultForNew: freshDefault == opt.id,
                ),
              );
              continue;
            }
            bucket.addModel(
              OrchestratorModelEntry(
                id: opt.id,
                label: opt.label,
                efforts: efforts,
                groupId: opt.group?.id ?? '',
                groupLabel: opt.group?.label ?? '',
                isSelected: activeSelected == opt.id,
                isDefaultForNew: freshDefault == opt.id,
              ),
            );
          }
        }
      } else if (manager != null) {
        final effortsMap = manager.cachedEffortsOf(kernel.id);
        final wildcardEfforts = effortsMap['*'] ?? const [];
        final cached = manager.cachedModelsOf(kernel.id);
        final labels = resolveModelOptionLabels([
          for (final opt in cached)
            (
              id: pluginModelRef(kernel.id, opt.id),
              rawId: opt.id,
              label: opt.label,
            ),
        ]);
        for (final opt in cached) {
          final modelEfforts = effortsMap[opt.id] ?? wildcardEfforts;
          final refId = pluginModelRef(kernel.id, opt.id);
          bucket.addModel(
            OrchestratorModelEntry(
              id: opt.id,
              label: labels[refId] ?? opt.label,
              efforts: [for (final e in modelEfforts) e.id],
              isSelected: activeSelected == opt.id || activeSelected == refId,
              isDefaultForNew: freshDefault == opt.id || freshDefault == refId,
            ),
          );
        }
      }
    }

    // 2. Enabled kernel plugins (Codex, Antigravity, custom ACP plugins).
    if (manager != null) {
      final probes = manager.cliProbes;
      for (final record in manager.enabledPlugins) {
        final probe = probes[record.id];
        final bucket = bucketFor(
          record.id,
          label: record.manifest.label,
          source: 'plugin',
          available: probe?.available ?? true,
        );
        final effortsMap = manager.cachedEffortsOf(record.id);
        final wildcardEfforts = effortsMap['*'] ?? const [];
        final cached = manager.cachedModelsOf(record.id);
        final labels = resolveModelOptionLabels([
          for (final opt in cached)
            (
              id: pluginModelRef(record.id, opt.id),
              rawId: opt.id,
              label: opt.label,
            ),
        ]);
        for (final opt in cached) {
          final modelEfforts = effortsMap[opt.id] ?? wildcardEfforts;
          final refId = pluginModelRef(record.id, opt.id);
          bucket.addModel(
            OrchestratorModelEntry(
              id: opt.id,
              label: labels[refId] ?? opt.label,
              efforts: [for (final e in modelEfforts) e.id],
              isSelected: activeSelected == opt.id || activeSelected == refId,
              isDefaultForNew: freshDefault == opt.id || freshDefault == refId,
            ),
          );
        }
      }
    }

    // 3. Enabled custom/OAuth model providers (Settings → Models).
    for (final provider in providers.enabled) {
      final targetId = switch (provider.protocol) {
        ProviderProtocol.codex => 'codex',
        ProviderProtocol.antigravity => 'antigravity',
        _ => 'claude-code',
      };
      final bucket = bucketFor(
        targetId,
        label: targetId == 'claude-code'
            ? 'Claude Code'
            : (provider.name.trim().isEmpty
                  ? defaultOrchestratorAgentLabel(targetId)
                  : provider.name),
        source: targetId == 'claude-code' ? 'builtin' : 'provider',
      );
      for (final model in provider.models) {
        if (!model.enabled || model.kind != ModelKind.chat) continue;
        final fullRef = modelRef(provider.id, model.id);
        if (targetId == 'claude-code' && bucket.hasModel(fullRef)) {
          continue;
        }
        final entryId = targetId == 'claude-code' ? fullRef : model.id;
        bucket.addModel(
          OrchestratorModelEntry(
            id: entryId,
            label: resolvedProviderModelLabel(provider, model),
            efforts: model.effortLevels,
            groupId: targetId == 'claude-code' ? provider.id : '',
            groupLabel: targetId == 'claude-code' ? provider.name : '',
            isSelected: activeSelected == entryId || activeSelected == model.id,
            isDefaultForNew:
                freshDefault == entryId || freshDefault == model.id,
          ),
        );
      }
    }

    // Ensure Claude Code is always represented.
    final claude = bucketFor(
      'claude-code',
      label: 'Claude Code',
      source: 'builtin',
    );
    if (claude.models.isEmpty) {
      claude
        ..addModel(
          const OrchestratorModelEntry(
            id: 'claude-opus-4-6',
            label: 'claude-opus-4-6',
          ),
        )
        ..addModel(
          const OrchestratorModelEntry(
            id: 'claude-sonnet-4-6',
            label: 'claude-sonnet-4-6',
          ),
        );
    }

    for (final entry in byId.values) {
      if (entry.models.isNotEmpty) continue;
      for (final fallback in _defaultModelsFor(entry.id)) {
        entry.addModel(fallback);
      }
    }

    return [
      for (final bucket in byId.values)
        OrchestratorAgentModels(
          agentId: bucket.id,
          agentLabel: bucket.label,
          available: bucket.available,
          source: bucket.source,
          models: List.unmodifiable(bucket.models),
        ),
    ];
  }

  static List<OrchestratorModelEntry> _defaultModelsFor(String agentId) {
    return switch (agentId) {
      'codex' => const [
        OrchestratorModelEntry(id: 'gpt-5.4-codex', label: 'gpt-5.4-codex'),
        OrchestratorModelEntry(id: 'gpt-5.4-mini', label: 'gpt-5.4-mini'),
      ],
      'antigravity' => const [
        OrchestratorModelEntry(id: 'gemini-4-neon', label: 'gemini-4-neon'),
        OrchestratorModelEntry(id: 'gemini-4-carbon', label: 'gemini-4-carbon'),
      ],
      _ => const [],
    };
  }
}

class _AgentBucket {
  _AgentBucket({
    required this.id,
    required this.label,
    required this.source,
    required this.available,
  });

  final String id;
  final String label;
  final String source;
  final bool available;
  final List<OrchestratorModelEntry> models = [];
  final Set<String> _seenModelIds = {};

  bool hasModel(String id) => _seenModelIds.contains(id.toLowerCase());

  void addModel(OrchestratorModelEntry option) {
    if (option.id.isEmpty) return;
    if (_seenModelIds.add(option.id.toLowerCase())) {
      models.add(option);
    }
  }
}

/// Summary of a worker's live probe + folded status used to diff and coalesce
/// streaming UI notifications in [WorkspaceOrchestratorHost].
typedef _WorkerLiveSummary = ({
  OrchestratorLiveStatus status,
  int stepsCount,
  String activityText,
  String? errorText,
  bool failureIsQuota,
  bool taskDone,
  bool paused,
  bool waitingOnUser,
});

/// Live BaoCode [OrchestratorHostDelegate] connecting the stateless
/// [OrchestratorRuntime] board to real sidebar-hidden [Workspace] worker
/// threads, live thread probing, exact plugin-scoped model selection,
/// wake delivery, in-place switching / rate-limit handover, and the 0-token
/// stall watchdog.
class WorkspaceOrchestratorHost implements OrchestratorHostDelegate {
  WorkspaceOrchestratorHost({
    required this.workspace,
    this.coordinatorSessionId,
    this.cwd,
    this.pluginManager,
    this.modelProviders,
    this.stallDelay = const Duration(seconds: 4),
    this.liveThrottleDuration = const Duration(milliseconds: 120),
    this.doneIdleReleaseDelay = const Duration(seconds: 15),
    this.idleReleaseDelay = const Duration(seconds: 60),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Workspace workspace;
  final String? coordinatorSessionId;
  final String? cwd;
  final KernelPluginManager? pluginManager;
  final ModelProviders? modelProviders;

  /// Debounce duration before the 0-token stall watchdog fires after all
  /// threads settle idle (injectable in tests).
  final Duration stallDelay;

  /// Coalescing window for non-structural streaming activity/step-count
  /// updates emitted while a worker is streaming (injectable in tests).
  final Duration liveThrottleDuration;

  /// Idle grace period after a worker posts `[done]` and settles before its
  /// underlying kernel process is released (injectable in tests).
  final Duration doneIdleReleaseDelay;

  /// Idle grace period after any non-`[done]` worker (waiting for `@mention`,
  /// halted after error, or spawned via implicit board) settles idle before
  /// its underlying kernel process is released while keeping full resumable
  /// history (injectable in tests).
  final Duration idleReleaseDelay;
  final DateTime Function() _clock;

  static const int maxStallAlertsPerHead = 3;
  static const int maxWorkerErrorSummaryLength = 300;

  static final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _whitespaceRunPattern = RegExp(r'\s+');

  /// Sanitizes untrusted external worker error text before posting it to the
  /// shared board or delivering it to the coordinator: collapses newlines and
  /// control characters, neutralizes `@` mentions, angle brackets, backticks,
  /// and tilde fences to prevent mention/prompt injection, and caps length to
  /// [maxLength] characters.
  static String sanitizeWorkerErrorText(
    String raw, {
    int maxLength = maxWorkerErrorSummaryLength,
  }) {
    final cleaned = raw
        .replaceAll(_controlCharsPattern, ' ')
        .replaceAll(_whitespaceRunPattern, ' ')
        .trim()
        .replaceAll('@', '＠')
        .replaceAll('<', '‹')
        .replaceAll('>', '›')
        .replaceAll('`', '｀')
        .replaceAll('~', '～');
    if (cleaned.isEmpty) return 'unknown error';
    if (maxLength <= 0) return '';
    if (cleaned.length <= maxLength) return cleaned;
    var cut = maxLength - 1;
    if (cut > 0 && cut < cleaned.length) {
      final lastUnit = cleaned.codeUnitAt(cut - 1);
      if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
        cut--;
      }
    }
    return '${cleaned.substring(0, cut).trimRight()}…';
  }

  static const List<String> _unattendedDisallowedTools = [
    'AskUserQuestion',
    'EnterPlanMode',
    'ExitPlanMode',
  ];

  /// Pattern matching rate-limit / quota / capacity error notices emitted by
  /// Claude Code, Codex, Antigravity, or custom providers.
  static final RegExp rateLimitPattern = orchestratorRateLimitPattern;

  /// Pattern matching authentication / login / credential failure notices
  /// emitted by Claude Code, Codex, Antigravity, or custom providers.
  static final RegExp authFailurePattern = RegExp(
    r'(?:\b401\b|unauthorized|unauthenticated|'
    r'auth(?:entication)?\s+required|authentication[\s_-]?fail(?:ed|ure)?|'
    r'auth[\s_-]?fail(?:ed|ure)?|invalid[\s_-]?api[\s_-]?key|api[\s_-]?key.*invalid|'
    r'token\s+expired|session\s+expired|oauth.*expired|credential(?:s)?\s+(?:expired|invalid|missing)|'
    r'not\s+(?:authenticated|logged\s+in|signed\s+in)|'
    r'login\s+required|sign[\s_-]?in\s+required|sign\s+in\s+to\s+|'
    r'please\s+(?:log|sign)\s*in|re-?authenticate|logged\s+out|signed\s+out|'
    r'未登录|登录已?过期|登录失效|请先登录|重新登录|认证失败|鉴权失败)',
    caseSensitive: false,
  );

  static final RegExp _relativeResetPattern = RegExp(
    r'(?:resets?\s+in|try\s+again\s+in|retry\s+(?:in|after)|available\s+in)\s+'
    r'((?:\d+\s*(?:d(?:ays?)?|h(?:r|rs|ours?)?|m(?:in|ins|inutes?)?|s(?:ec|ecs|econds?)?)\s*)+)',
    caseSensitive: false,
  );

  static final RegExp _durationUnitPattern = RegExp(
    r'(\d+)\s*(d(?:ays?)?|h(?:r|rs|ours?)?|m(?:in|ins|inutes?)?|s(?:ec|ecs|econds?)?)',
    caseSensitive: false,
  );

  static final RegExp _isoResetPattern = RegExp(
    r'(?:resets?\s+at|until)\s+(\d{4}-\d{2}-\d{2}T[\d:.]+(?:Z|[+-]\d{2}:?\d{2})?)',
    caseSensitive: false,
  );

  static final RegExp _clockResetPattern = RegExp(
    r'resets?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s*(UTC|Z))?\b',
    caseSensitive: false,
  );

  static const int _maxResetDays = 3650;

  /// Extracts a future UTC reset timestamp from a quota/rate-limit error text
  /// when present (supports relative durations like `Resets in 54m` or
  /// `Resets in 2h 15m`, ISO-8601 timestamps, Claude Code's
  /// `resets 11pm` / `limit reached|<epoch>` via [parseUsageLimitReset], and
  /// `Resets at HH:MM [AM|PM] [UTC|Z]`).
  static DateTime? parseResetTime(String text, {DateTime? now}) {
    final base = (now ?? DateTime.now()).toUtc();
    if (_relativeResetPattern.firstMatch(text) case final match?) {
      final raw = match.group(1) ?? '';
      var total = Duration.zero;
      for (final unit in _durationUnitPattern.allMatches(raw)) {
        final value = int.tryParse(unit.group(1) ?? '');
        final label = (unit.group(2) ?? '').toLowerCase();
        if (value == null) return null;
        if (value <= 0) continue;
        if (label.startsWith('d')) {
          if (value > _maxResetDays) return null;
          total += Duration(days: value);
        } else if (label.startsWith('h')) {
          if (value > _maxResetDays * 24) return null;
          total += Duration(hours: value);
        } else if (label.startsWith('m')) {
          if (value > _maxResetDays * 24 * 60) return null;
          total += Duration(minutes: value);
        } else if (label.startsWith('s')) {
          if (value > _maxResetDays * 24 * 3600) return null;
          total += Duration(seconds: value);
        }
        if (total.inDays > _maxResetDays) return null;
      }
      if (total > Duration.zero) {
        try {
          return base.add(total);
        } on ArgumentError {
          return null;
        }
      }
    }
    if (_isoResetPattern.firstMatch(text) case final match?) {
      final parsed = DateTime.tryParse(match.group(1) ?? '');
      if (parsed != null) return parsed.toUtc();
    }
    final clockMatch = _clockResetPattern.firstMatch(text);
    if (clockMatch != null && clockMatch.group(4) != null) {
      if (_parseClockReset(clockMatch, base) case final parsed?) {
        return parsed;
      }
    }
    if (parseUsageLimitReset(text, now: base.toLocal()) case final parsed?) {
      return parsed.toUtc();
    }
    if (clockMatch != null) {
      return _parseClockReset(clockMatch, base);
    }
    return null;
  }

  static DateTime? _parseClockReset(RegExpMatch match, DateTime base) {
    var hour = int.tryParse(match.group(1) ?? '');
    final minuteGroup = match.group(2);
    final amPm = match.group(3)?.toLowerCase();
    if (minuteGroup == null && amPm == null) return null;
    final minute = minuteGroup != null ? int.tryParse(minuteGroup) : 0;
    if (hour == null || minute == null || minute < 0 || minute >= 60) {
      return null;
    }
    if (amPm != null) {
      if (hour < 1 || hour > 12) return null;
      hour = hour % 12;
      if (amPm == 'pm') hour += 12;
    } else if (hour < 0 || hour >= 24) {
      return null;
    }
    final isUtc = match.group(4) != null;
    DateTime candidate;
    if (isUtc) {
      candidate = DateTime.utc(base.year, base.month, base.day, hour, minute);
      if (!candidate.isAfter(base)) {
        candidate = candidate.add(const Duration(days: 1));
      }
    } else {
      final localBase = base.toLocal();
      var localCandidate = DateTime(
        localBase.year,
        localBase.month,
        localBase.day,
        hour,
        minute,
      );
      if (!localCandidate.isAfter(localBase)) {
        localCandidate = localCandidate.add(const Duration(days: 1));
      }
      candidate = localCandidate.toUtc();
    }
    return candidate;
  }

  /// Inspects the tail of the coordinator's latest turn for a quota/rate-limit
  /// or authentication/login failure notice. Returns `null` when the latest
  /// turn succeeded, is not blocked, or matches [suppressedErrorId].
  static ({OrchestratorCoordinatorBlock block, String errorId})?
  detectCoordinatorBlock(
    ChatSession session, {
    required DateTime now,
    String? suppressedErrorId,
  }) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      final item = session.itemAt(i);
      if (item case NoticeItem(kind: NoticeKind.error, :final text)) {
        final isAuth = authFailurePattern.hasMatch(text);
        final isQuota = !isAuth && rateLimitPattern.hasMatch(text);
        if (!isQuota && !isAuth) continue;
        final errorId = session.itemIdAt(i) ?? 'idx:$i:${text.hashCode}';
        if (suppressedErrorId != null && errorId == suppressedErrorId) {
          return null;
        }
        final firstLine = text.split('\n').first.trim();
        final reason = firstLine.length > 240
            ? '${firstLine.substring(0, 240)}…'
            : firstLine;
        DateTime? resetsAt;
        if (isQuota) {
          final structured = session.usageLimitResetsAt?.toUtc();
          final parsed = parseResetTime(text, now: now);
          if (structured != null && structured.isAfter(now.toUtc())) {
            resetsAt = structured;
          } else {
            resetsAt = parsed ?? structured;
          }
        }
        return (
          block: OrchestratorCoordinatorBlock(
            kind: isQuota
                ? OrchestratorCoordinatorBlockKind.quota
                : OrchestratorCoordinatorBlockKind.auth,
            reason: reason,
            resetsAt: resetsAt,
            modelId: session.models?.selected.id,
            detectedAt: now,
          ),
          errorId: errorId,
        );
      }
      if (item is UserMessageItem || item is AssistantTextItem) {
        break;
      }
    }
    return null;
  }

  OrchestratorRuntime? _runtime;
  bool _disposed = false;

  /// Maximum number of `stopped` workers revived concurrently so even an
  /// explicit multi-mention burst cannot fork-bomb the host machine.
  static const int maxConcurrentRevives = 3;

  // Live worker thread bindings (non-authoritative; status is always probed).
  final Map<String, AgentThread> _workerThreads = {};
  final Map<String, VoidCallback> _workerListeners = {};
  final Map<String, Set<String>> _seenErrorIds = {};
  final Map<String, Set<String>> _notifiedWorkerErrorIds = {};
  final Map<String, Set<int>> _notifiedWorkerErrorTurnEndSeqs = {};
  final Map<String, bool> _workerWasLoadingHistory = {};
  final Set<String> _errorNoticeInFlight = {};
  final Set<String> _errorNoticeDirty = {};
  final Map<String, bool> _workerWasStreaming = {};
  final Map<String, _WorkerLiveSummary> _lastWorkerSummaries = {};
  final Map<String, Object> _rateLimitInFlight = {};
  final Map<String, Set<String>> _triedFallbackKeys = {};
  final Map<String, List<OrchestratorBoardMessage>> _deferredWorkerWakes = {};
  final Map<String, ({String? text})> _deferredWorkerResumes = {};
  final Set<String> _revivingWorkers = {};
  final Map<String, int> _reviveStartEndSeq = {};
  final Map<String, AgentThread> _activeReviveThread = {};
  final List<
    ({
      String name,
      OrchestratorMemberView member,
      OrchestratorBoardMessage? wakeMessage,
      String? resumeText,
      bool isResume,
    })
  >
  _pendingRevives = [];
  Timer? _liveNotifyTimer;
  final Map<String, ({Timer timer, bool fast})> _doneIdleReleaseTimers = {};
  final Set<String> _adoptingSessionIds = {};
  final Set<String> _adoptedMemberNames = {};
  final Set<AgentThread> _adoptedThreads = Set.identity();
  final Map<String, int> _adoptedAwaitingFirstTurnEndPosts = {};
  bool _closedWorkersReleased = false;

  // Coordinator wake queue & streaming tracker.
  AgentThread? _coordinatorBoundThread;
  VoidCallback? _coordinatorListener;
  bool _coordinatorWasStreaming = false;
  bool _inCoordinatorListener = false;
  bool _resumingCoordinator = false;
  String? _suppressedCoordinatorErrorId;
  final List<({String from, String message, int? seq})>
  _pendingCoordinatorWakes = [];
  bool _deliveringCoordinatorWake = false;
  int? _deliveringCoordinatorWakeEndSeq;

  bool _clearDeliveringWake() {
    if (!_deliveringCoordinatorWake &&
        _deliveringCoordinatorWakeEndSeq == null) {
      return false;
    }
    _deliveringCoordinatorWake = false;
    _deliveringCoordinatorWakeEndSeq = null;
    return true;
  }

  // 0-token stall watchdog state.
  Timer? _stallTimer;
  int _stallAlertHead = -1;
  int _stallAlertCountForHead = 0;
  final Set<String> _singleAlertSignatures = {};

  static bool _canDeliverNow(ChatSession session) =>
      !session.isDisposed &&
      !session.loadingHistory &&
      session.pendingInteraction == null &&
      !session.canStartPlan &&
      session.canSend;

  /// Resolves the exact [KernelOption] matching [agentId] + [modelId] inside
  /// [options].
  ///
  /// When targeting a non-`claude-code` agent (e.g. `codex`, `antigravity`),
  /// ALWAYS checks `@plugin:<agentId>/<modelId>` (or `@plugin:<agentId>/default`
  /// when [modelId] is empty) FIRST before any bare fallback — permanently
  /// preventing `@provider/<name>` vs `@plugin:<agent>/<name>` collisions.
  static KernelOption? resolveModelSelection(
    List<KernelOption> options, {
    required String agentId,
    String? modelId,
    String? sessionKernelId,
  }) {
    if (options.isEmpty) return null;
    final rawModel = modelId?.trim() ?? '';
    final explicitPlugin = parsePluginModelRef(rawModel);
    final canonicalAgent = explicitPlugin != null
        ? canonicalOrchestratorAgentId(explicitPlugin.pluginId)
        : (agentId.trim().isNotEmpty
              ? canonicalOrchestratorAgentId(agentId)
              : '');
    final effectiveModel = explicitPlugin?.modelId.trim() ?? rawModel;
    final wanted = effectiveModel.toLowerCase();
    final kernelId = (sessionKernelId == null || sessionKernelId.trim().isEmpty)
        ? ''
        : canonicalOrchestratorAgentId(sessionKernelId);

    if (canonicalAgent.isNotEmpty && canonicalAgent != 'claude-code') {
      final pluginOptions = [
        for (final o in options)
          if (parsePluginModelRef(o.id)?.pluginId.toLowerCase() ==
                  canonicalAgent ||
              parsePluginGroupId(o.group?.id)?.toLowerCase() == canonicalAgent)
            o,
      ];
      if (pluginOptions.isNotEmpty) {
        if (wanted.isNotEmpty) {
          final exactRef = pluginModelRef(
            canonicalAgent,
            effectiveModel,
          ).toLowerCase();
          final direct =
              pluginOptions
                  .where((o) => o.id.toLowerCase() == exactRef)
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
          if (direct != null) return direct;
        }
        final defaultRef = pluginModelRef(canonicalAgent).toLowerCase();
        return pluginOptions
                .where((o) => o.id.toLowerCase() == defaultRef)
                .firstOrNull ??
            pluginOptions
                .where(
                  (o) =>
                      parsePluginModelRef(o.id)?.modelId.toLowerCase() ==
                      pluginDefaultModelId,
                )
                .firstOrNull ??
            pluginOptions.first;
      }

      if (wanted.isNotEmpty) {
        final providerOptions = [
          for (final o in options)
            if (parsePluginModelRef(o.id) == null &&
                (parseModelRef(o.id)?.provider.toLowerCase() ==
                        canonicalAgent ||
                    o.group?.id.toLowerCase() == canonicalAgent ||
                    o.group?.label.toLowerCase() == canonicalAgent))
              o,
        ];
        if (providerOptions.isNotEmpty) {
          final rawLower = rawModel.toLowerCase();
          return providerOptions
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
        }
      }

      // No `@plugin:<agent>/*` options exist: only fall back to bare id/label
      // when running directly on that native plugin kernel or on a test/mock
      // kernel that exposes no `@plugin:` options at all.
      if (wanted.isNotEmpty &&
          (kernelId == canonicalAgent ||
              !options.any((o) => parsePluginModelRef(o.id) != null))) {
        return options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
            options.where((o) => o.label.toLowerCase() == wanted).firstOrNull;
      }
      return null;
    }

    if (wanted.isEmpty) return null;
    final pool = canonicalAgent == 'claude-code'
        ? [
            for (final o in options)
              if (parsePluginModelRef(o.id) == null) o,
          ]
        : options;
    final rawLower = rawModel.toLowerCase();
    return pool.where((o) => o.id.toLowerCase() == rawLower).firstOrNull ??
        pool.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        pool.where((o) => o.label.toLowerCase() == wanted).firstOrNull ??
        pool
            .where((o) => parseModelRef(o.id)?.model.toLowerCase() == wanted)
            .firstOrNull;
  }

  /// Applies [resolveModelSelection] and optional [effort] directly to
  /// [session].
  static KernelOption? applyModelSelection(
    ChatSession session, {
    required String agentId,
    String? modelId,
    String? effort,
  }) {
    final choice = session.models;
    KernelOption? matched;
    var modelChanged = false;
    if (choice != null) {
      matched = resolveModelSelection(
        choice.options,
        agentId: agentId,
        modelId: modelId,
        sessionKernelId: session.kernel.id,
      );
      if (matched != null && choice.selected.id != matched.id) {
        choice.onSelected(matched);
        modelChanged = true;
      }
    }

    final wantedEffort = effort?.trim().toLowerCase() ?? '';
    if (wantedEffort.isNotEmpty) {
      final activeModelId =
          matched?.id ?? choice?.selected.id ?? modelId?.trim() ?? '';
      if (activeModelId.isNotEmpty) {
        final setting = session
            .modelSettings(activeModelId)
            .where((s) => s.kind == KernelChoiceKind.effort)
            .firstOrNull;
        if (setting != null) {
          final opt =
              setting.options
                  .where((o) => o.id.toLowerCase() == wantedEffort)
                  .firstOrNull ??
              setting.options
                  .where((o) => o.label.toLowerCase() == wantedEffort)
                  .firstOrNull;
          if (opt != null && (modelChanged || setting.selected?.id != opt.id)) {
            setting.onSelected(opt);
          }
        }
      }
    }
    return matched;
  }

  /// Selects a fallback `(agentId, modelId)` on a distinct upstream when a
  /// worker encounters a 429 / quota failure.
  static AutoFallbackTarget? selectAutoFallbackTarget({
    required String failedAgentId,
    required String failedModel,
    required List<OrchestratorAgentModels> catalog,
    String? coordinatorAgentId,
    String? coordinatorModel,
    Set<String> triedKeys = const {},
  }) {
    String keyOf(String agentId, String model) =>
        '${canonicalOrchestratorAgentId(agentId)}::${model.trim().toLowerCase()}';

    String upstreamOf(String agentId, String model) {
      final ref = parseModelRef(model.trim());
      if (ref != null && ref.provider.isNotEmpty) {
        return 'provider:${ref.provider.toLowerCase()}';
      }
      final canon = canonicalOrchestratorAgentId(agentId);
      final lower = model.trim().toLowerCase();
      for (final agent in catalog) {
        if (canonicalOrchestratorAgentId(agent.agentId) != canon) continue;
        for (final m in agent.models) {
          if (m.id.toLowerCase() == lower && m.groupId.isNotEmpty) {
            return 'group:${m.groupId.toLowerCase()}';
          }
        }
      }
      return 'agent:$canon';
    }

    final failedUp = upstreamOf(failedAgentId, failedModel);
    final excluded = <String>{...triedKeys, keyOf(failedAgentId, failedModel)};

    if (coordinatorAgentId != null &&
        coordinatorAgentId.trim().isNotEmpty &&
        coordinatorModel != null &&
        coordinatorModel.trim().isNotEmpty) {
      final cAgent = canonicalOrchestratorAgentId(coordinatorAgentId);
      final cModel = coordinatorModel.trim();
      if (!excluded.contains(keyOf(cAgent, cModel)) &&
          upstreamOf(cAgent, cModel) != failedUp) {
        return (agentId: cAgent, modelId: cModel);
      }
    }

    for (final agent in catalog) {
      if (!agent.available) continue;
      for (final m in agent.models) {
        if (!excluded.contains(keyOf(agent.agentId, m.id)) &&
            upstreamOf(agent.agentId, m.id) != failedUp) {
          return (agentId: agent.agentId, modelId: m.id);
        }
      }
    }

    for (final agent in catalog) {
      if (!agent.available) continue;
      for (final m in agent.models) {
        if (!excluded.contains(keyOf(agent.agentId, m.id))) {
          return (agentId: agent.agentId, modelId: m.id);
        }
      }
    }

    return null;
  }

  /// Attaches live thread observation (auto-resolving unattended prompts,
  /// syncing async session UUIDs, detecting quota failures, and feeding live
  /// updates + the 0-token stall watchdog) for [memberName].
  void attachWorkerThread(
    String memberName,
    AgentThread thread, {
    String? worktreePath,
  }) {
    final prevThread = _workerThreads[memberName];
    if (!identical(prevThread, thread)) {
      _cancelDoneIdleTimer(memberName);
    }
    final prevListener = _workerListeners.remove(memberName);
    if (prevThread != null && prevListener != null && prevThread.isOpen) {
      prevThread.session.removeListener(prevListener);
    }
    if (_activeReviveThread[memberName] case final active?
        when !identical(active, thread)) {
      _releaseReviveSlot(memberName);
    }

    _workerThreads[memberName] = thread;
    final session = thread.session;
    _seenErrorIds[memberName] = <String>{};
    _notifiedWorkerErrorIds[memberName] = <String>{};
    _notifiedWorkerErrorTurnEndSeqs[memberName] = <int>{};
    _workerWasLoadingHistory[memberName] = session.loadingHistory;
    if (!session.loadingHistory) {
      _seedWorkerHistoryErrors(memberName, session);
    }
    _errorNoticeInFlight.remove(memberName);
    _errorNoticeDirty.remove(memberName);
    _workerWasStreaming[memberName] = session.isStreaming;

    _syncWorkerSessionId(memberName, thread, worktreePath: worktreePath);
    if (_runtime?.snapshot.memberByNameOrSession(memberName)?.adopted ??
        false) {
      _adoptedMemberNames.add(memberName);
      _adoptedThreads.add(thread);
    }
    if (_coordinatorThread() case final coord? when coord.isOpen) {
      _ensureCoordinatorListener(coord);
    }

    final prevSummary = _lastWorkerSummaries[memberName];
    final nextSummary = _sampleWorkerSummary(memberName, thread);
    _lastWorkerSummaries[memberName] = nextSummary;

    void listener() => _onWorkerSessionChanged(memberName, thread);
    _workerListeners[memberName] = listener;
    session.addListener(listener);

    if (!identical(prevThread, thread) || prevSummary != nextSummary) {
      _runtime?.notifyLiveChanged(structural: true);
    }
  }

  /// Returns the live [AgentThread] currently backing [memberName], if open.
  AgentThread? threadForMember(String memberName) => _workerThreads[memberName];

  @override
  void attachRuntime(OrchestratorRuntime runtime) {
    _runtime = runtime;
    _disposed = false;
    if (_coordinatorThread() case final coord? when coord.isOpen) {
      _ensureCoordinatorListener(coord);
    }
  }

  @override
  void detachRuntime() {
    _disposed = true;
    _stallTimer?.cancel();
    _stallTimer = null;
    _liveNotifyTimer?.cancel();
    _liveNotifyTimer = null;
    _cancelAllDoneIdleTimers();
    _adoptingSessionIds.clear();
    _adoptedAwaitingFirstTurnEndPosts.clear();
    _closedWorkersReleased = false;
    final releasedThreads = <AgentThread>{};
    for (final MapEntry(key: name, value: thread) in _workerThreads.entries) {
      final listener = _workerListeners.remove(name);
      final isAdopted =
          _adoptedMemberNames.contains(name) ||
          _adoptedThreads.contains(thread) ||
          (_runtime?.snapshot.memberByNameOrSession(name)?.adopted ?? false);
      if (thread.isOpen && !thread.session.isDisposed) {
        if (listener != null) thread.session.removeListener(listener);
        if (!isAdopted && releasedThreads.add(thread)) {
          _releaseWorkerThread(thread, force: true);
        }
      }
    }
    _adoptedMemberNames.clear();
    _adoptedThreads.clear();
    if (_coordinatorBoundThread case final coord? when coord.isOpen) {
      if (_coordinatorListener case final listener?) {
        coord.session.removeListener(listener);
      }
    }
    _workerThreads.clear();
    _workerListeners.clear();
    _seenErrorIds.clear();
    _notifiedWorkerErrorIds.clear();
    _notifiedWorkerErrorTurnEndSeqs.clear();
    _workerWasLoadingHistory.clear();
    _errorNoticeInFlight.clear();
    _errorNoticeDirty.clear();
    _workerWasStreaming.clear();
    _lastWorkerSummaries.clear();
    _rateLimitInFlight.clear();
    _triedFallbackKeys.clear();
    _deferredWorkerWakes.clear();
    _deferredWorkerResumes.clear();
    _revivingWorkers.clear();
    _reviveStartEndSeq.clear();
    _activeReviveThread.clear();
    _pendingRevives.clear();
    _pendingCoordinatorWakes.clear();
    _clearDeliveringWake();
    _coordinatorBoundThread = null;
    _coordinatorListener = null;
    _coordinatorWasStreaming = false;
    _inCoordinatorListener = false;
    _resumingCoordinator = false;
    _suppressedCoordinatorErrorId = null;
    _runtime = null;
  }

  @override
  bool isCoordinatorWorking() => _isCoordinatorStreaming();

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) {
    final thread = _resolveLiveWorkerThread(name, sessionId);
    if (thread == null || !thread.isOpen || thread.session.isDisposed) {
      return OrchestratorLiveProbe.empty;
    }
    final session = thread.session;
    var stepsCount = 0;
    var currentActivity = '';
    for (var i = 0; i < session.itemCount; i++) {
      final item = session.itemAt(i);
      if (item case final ToolCallItem call) {
        stepsCount++;
        final kind = switch (call.kind) {
          ToolKind.read || ToolKind.grep || ToolKind.listDir => 'read',
          ToolKind.edit => 'edit',
          ToolKind.command => 'run',
          _ => 'tool',
        };
        final detail = call.path?.isNotEmpty == true
            ? call.path!
            : (call.target.isNotEmpty ? call.target : (call.label ?? kind));
        currentActivity = '$kind: $detail';
      }
    }

    String? failure;
    var failureIsQuota = false;
    var retryActivity = '';
    var sawTailItem = false;
    for (var i = session.itemCount - 1; i >= 0; i--) {
      final item = session.itemAt(i);
      if (item is LiveStatusItem) continue;
      if (item case NoticeItem(kind: NoticeKind.error, :final text)) {
        final firstLine = text.split('\n').first.trim();
        failure = firstLine.length > 240
            ? '${firstLine.substring(0, 240)}…'
            : firstLine;
        failureIsQuota =
            !authFailurePattern.hasMatch(text) &&
            rateLimitPattern.hasMatch(text);
        break;
      }
      if (!sawTailItem &&
          session.isStreaming &&
          currentActivity.isEmpty &&
          item is NoticeItem &&
          item.kind == NoticeKind.retry) {
        final firstLine = item.text.split('\n').first.trim();
        retryActivity = firstLine.length > 240
            ? '${firstLine.substring(0, 240)}…'
            : firstLine;
      }
      sawTailItem = true;
      if (item is UserMessageItem || item is AssistantTextItem) {
        break;
      }
    }
    if (failure == null &&
        currentActivity.isEmpty &&
        retryActivity.isNotEmpty) {
      currentActivity = retryActivity;
    }

    return OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: session.isStreaming,
      waitingOnUser: session.pendingInteraction != null || session.canStartPlan,
      stepsCount: stepsCount,
      currentActivity: currentActivity,
      failure: failure,
      failureIsQuota: failureIsQuota,
    );
  }

  @override
  ({String agentId, String modelId, String effort})? coordinatorDefaults() {
    final coord = _coordinatorThread();
    if (coord == null || !coord.isOpen || coord.session.isDisposed) return null;
    final session = coord.session;
    final selectedId = session.models?.selected.id.trim() ?? '';
    final pluginRef = parsePluginModelRef(selectedId);
    final agentId = pluginRef != null
        ? canonicalOrchestratorAgentId(pluginRef.pluginId)
        : canonicalOrchestratorAgentId(session.kernel.id);
    final modelId = pluginRef != null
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
    return (agentId: agentId, modelId: modelId, effort: effort);
  }

  @override
  List<OrchestratorAgentModels> discoverModels() {
    final coord = _coordinatorThread();
    final selected = coord?.isOpen == true
        ? coord!.session.models?.selected.id
        : null;
    return OrchestratorAgentCatalog.discover(
      workspace: workspace,
      pluginManager: pluginManager,
      modelProviders: modelProviders,
      selectedModelId: selected,
    );
  }

  void _detachAdoptedMembers() {
    final runtime = _runtime;
    final members =
        runtime?.snapshot.members ?? const <OrchestratorMemberView>[];
    for (final MapEntry(key: name, value: thread) in List.of(
      _workerThreads.entries,
    )) {
      final isAdopted =
          _adoptedMemberNames.contains(name) ||
          _adoptedThreads.contains(thread) ||
          (runtime?.snapshot.memberByNameOrSession(name)?.adopted ?? false);
      if (!isAdopted) continue;
      final listener = _workerListeners.remove(name);
      _workerThreads.remove(name);
      _adoptedMemberNames.remove(name);
      _adoptedThreads.remove(thread);
      _adoptedAwaitingFirstTurnEndPosts.remove(name);
      _deferredWorkerWakes.remove(name);
      _deferredWorkerResumes.remove(name);
      _seenErrorIds.remove(name);
      _notifiedWorkerErrorIds.remove(name);
      _notifiedWorkerErrorTurnEndSeqs.remove(name);
      _workerWasLoadingHistory.remove(name);
      _errorNoticeInFlight.remove(name);
      _errorNoticeDirty.remove(name);
      _workerWasStreaming.remove(name);
      _lastWorkerSummaries.remove(name);
      _rateLimitInFlight.remove(name);
      _cancelReviveFor(name);
      _cancelDoneIdleTimer(name);
      _pendingCoordinatorWakes.removeWhere((w) => w.from == name);
      if (listener != null && thread.isOpen && !thread.session.isDisposed) {
        thread.session.removeListener(listener);
      }
    }
    for (final name in List.of(_adoptedMemberNames)) {
      _adoptedAwaitingFirstTurnEndPosts.remove(name);
      _deferredWorkerWakes.remove(name);
      _deferredWorkerResumes.remove(name);
      _rateLimitInFlight.remove(name);
      _cancelReviveFor(name);
      _cancelDoneIdleTimer(name);
      _pendingCoordinatorWakes.removeWhere((w) => w.from == name);
    }
    for (final member in members) {
      if (!member.adopted) continue;
      _adoptedAwaitingFirstTurnEndPosts.remove(member.name);
      _deferredWorkerWakes.remove(member.name);
      _deferredWorkerResumes.remove(member.name);
      _rateLimitInFlight.remove(member.name);
      _cancelReviveFor(member.name);
      _cancelDoneIdleTimer(member.name);
      _pendingCoordinatorWakes.removeWhere((w) => w.from == member.name);
    }
    _adoptedMemberNames.clear();
    _adoptedThreads.clear();
    _adoptedAwaitingFirstTurnEndPosts.clear();
    if (runtime != null && !runtime.isScopeActive) {
      _stallTimer?.cancel();
      _stallTimer = null;
    }
  }

  @override
  void onScopeExited() {
    final runtime = _runtime;
    if (_disposed || runtime == null) return;
    if (!runtime.isScopeActive) {
      _stallTimer?.cancel();
      _stallTimer = null;
      _detachAdoptedMembers();
    }
  }

  @override
  Future<void> wakeMember({
    required OrchestratorMemberView member,
    required OrchestratorBoardMessage message,
  }) async {
    final runtime = _runtime;
    if (_disposed ||
        runtime == null ||
        member.status == OrchestratorLiveStatus.killed ||
        member.paused ||
        (member.adopted && !runtime.isScopeActive)) {
      return;
    }
    _cancelDoneIdleTimer(member.name);
    final existing = _resolveLiveWorkerThread(member.name, member.sessionId);

    // Never interrupt a working target: defer the wake until its current turn
    // finishes (and skip it then if it already read past `message.seq`).
    if (existing != null &&
        existing.isOpen &&
        !existing.session.isDisposed &&
        existing.session.isStreaming) {
      (_deferredWorkerWakes[member.name] ??= []).add(message);
      return;
    }

    if (existing != null && existing.isOpen && !existing.session.isDisposed) {
      if (!identical(_workerThreads[member.name], existing)) {
        attachWorkerThread(
          member.name,
          existing,
          worktreePath: member.worktreePath,
        );
      }
      final session = existing.session;
      if (!_canDeliverNow(session)) {
        (_deferredWorkerWakes[member.name] ??= []).add(message);
        return;
      }
      SessionTools.evictIdleRuntimes(
        workspace,
        exclude: existing,
        reserveSlots: 1,
      );
      final sentTurnId = _deliverBoardWakeToWorker(session, member, message);
      if (sentTurnId != null && _revivingWorkers.contains(member.name)) {
        _reviveStartEndSeq[member.name] = session.lastTurnEndSeq;
      }
      return;
    }

    _scheduleRevive(member: member, wakeMessage: message);
  }

  @override
  bool get hasPendingCoordinatorWakes =>
      _pendingCoordinatorWakes.isNotEmpty || _deliveringCoordinatorWake;

  @override
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  }) async {
    if (_disposed || (_runtime?.snapshot.coordinatorPaused ?? false)) return;
    if (_runtime?.coordinatorBlock != null) {
      // Never wake a blocked coordinator from the stall watchdog; defer peer
      // wakes so they deliver cleanly after the user switches model / retries.
      if (from == 'watchdog') return;
    }
    final sender = isOrchestratorSystemName(from)
        ? null
        : _runtime?.snapshot.memberByNameOrSession(from);
    if (sender != null && sender.status == OrchestratorLiveStatus.killed) {
      return;
    }
    if (from != 'watchdog' &&
        seq != null &&
        _runtime != null &&
        seq <= _runtime!.lastReadSeqFor(orchestratorCoordinatorName)) {
      return;
    }
    final coord = _coordinatorThread();
    if (coord == null || coord.archived) return;
    _ensureCoordinatorListener(coord);
    final payload = (from: from, message: message, seq: seq);

    if (_runtime?.coordinatorBlock == null &&
        coord.isOpen &&
        !coord.session.isStreaming &&
        _pendingCoordinatorWakes.isEmpty &&
        _canDeliverNow(coord.session)) {
      final wasDelivering = _deliveringCoordinatorWake;
      final startEndSeq = coord.session.lastTurnEndSeq;
      _deliveringCoordinatorWake = true;
      _deliveringCoordinatorWakeEndSeq = startEndSeq;
      final sent = _deliverWakeToCoordinator(coord.session, payload);
      if (!sent ||
          coord.session.isStreaming ||
          coord.session.lastTurnEndSeq > startEndSeq) {
        final cleared = _clearDeliveringWake();
        if (!sent && cleared) _runtime?.notifyLiveChanged(structural: true);
      } else if (!wasDelivering) {
        _runtime?.notifyLiveChanged(structural: true);
      }
      return;
    }
    if (seq != null &&
        _pendingCoordinatorWakes.any((w) => w.from == from && w.seq == seq)) {
      return;
    }
    final wasEmpty = _pendingCoordinatorWakes.isEmpty;
    _pendingCoordinatorWakes.add(payload);
    if (wasEmpty) _runtime?.notifyLiveChanged(structural: true);
    if (_runtime?.coordinatorBlock == null &&
        coord.isOpen &&
        !coord.session.isStreaming &&
        _canDeliverNow(coord.session)) {
      scheduleMicrotask(_flushCoordinatorWakes);
    }
  }

  @override
  Future<
    ({String agentId, String modelId, String effort, String? newSessionId})
  >
  switchMemberModel({
    required OrchestratorMemberView member,
    String? agentId,
    String? modelId,
    String? effort,
    String? reason,
    bool forceRestart = false,
  }) async {
    final targetAgent = (agentId != null && agentId.trim().isNotEmpty)
        ? canonicalOrchestratorAgentId(agentId)
        : member.agent;
    final targetModel = (modelId != null && modelId.trim().isNotEmpty)
        ? modelId.trim()
        : member.model;
    final targetEffort = effort != null ? effort.trim() : member.effort;

    final existing = _resolveLiveWorkerThread(member.name, member.sessionId);
    final hasLiveThread =
        existing != null && existing.isOpen && !existing.session.isDisposed;

    var requiresRestart = forceRestart;
    if (!requiresRestart && hasLiveThread) {
      final session = existing.session;
      final targetKernel = _findKernel(targetAgent);
      final kernelDiffers =
          targetKernel != null && targetKernel.id != session.kernel.id;
      final matchedOpt = resolveModelSelection(
        session.models?.options ?? const [],
        agentId: targetAgent,
        modelId: targetModel,
        sessionKernelId: session.kernel.id,
      );
      if (kernelDiffers ||
          (matchedOpt != null && session.switchRestarts(matchedOpt.id))) {
        requiresRestart = true;
      }
    }

    // Path A: In-place switch preserving full conversation context.
    if (hasLiveThread && !requiresRestart) {
      final session = existing.session;
      final matched = applyModelSelection(
        session,
        agentId: targetAgent,
        modelId: targetModel,
        effort: targetEffort.isNotEmpty ? targetEffort : null,
      );
      final resolvedModel = _stripPluginPrefix(
        matched?.id ?? targetModel,
        targetAgent,
      );
      return (
        agentId: targetAgent,
        modelId: resolvedModel,
        effort: targetEffort,
        newSessionId: null,
      );
    }

    // Path B: Cross-kernel restart, switchRestarts, or explicit forceRestart handover.
    // Never replace an adopted pre-existing user conversation with a hidden
    // full-permission shadow worker.
    if (member.adopted) {
      throw OrchestratorGateException(
        code: 'adopted_member_no_replace',
        message:
            'Cannot restart/replace adopted conversation "${member.name}" '
            'with a new worker session.',
        nextAction:
            'Switch to a compatible in-place model, or spawn a dedicated '
            'worker via session_new instead.',
      );
    }

    // Throws OrchestratorGateException on precondition/spawn failure BEFORE
    // detaching the old worker so `runtime.switchMemberModel` never records a
    // bogus `model` switch event.
    final replacement = _spawnReplacementWorker(
      member: member,
      targetAgent: targetAgent,
      targetModel: targetModel,
      targetEffort: targetEffort,
      reason: reason,
    );

    final rawSid = replacement.session.sessionId ?? replacement.id;
    final newSid = (rawSid != null && rawSid.isNotEmpty)
        ? rawSid
        : SessionTools.idOf(replacement);
    final selectedId = replacement.session.models?.selected.id ?? targetModel;
    final resolvedModel = _stripPluginPrefix(selectedId, targetAgent);
    return (
      agentId: targetAgent,
      modelId: resolvedModel.isEmpty ? targetModel : resolvedModel,
      effort: targetEffort,
      newSessionId: newSid,
    );
  }

  /// Automatic 429 / quota handover: selects a distinct fallback upstream,
  /// replaces the worker in the same cwd/worktree keeping its short name, and
  /// appends a `model` event with `reason`.
  Future<AgentThread?> handoverOnRateLimit(
    String memberName, {
    required String reason,
    Object? inFlightToken,
  }) async {
    final token = inFlightToken ?? Object();
    if (inFlightToken == null) {
      _rateLimitInFlight[memberName] = token;
    } else if (!identical(_rateLimitInFlight[memberName], token)) {
      return null;
    }
    String? canonicalName;
    try {
      final runtime = _runtime;
      if (_disposed || runtime == null) return null;
      final member = runtime.snapshot.memberByNameOrSession(memberName);
      if (member == null ||
          member.status == OrchestratorLiveStatus.killed ||
          member.adopted) {
        return null;
      }
      canonicalName = member.name;
      if (canonicalName != memberName) {
        _rateLimitInFlight[canonicalName] = token;
      }

      final tried = _triedFallbackKeys.putIfAbsent(
        member.name,
        () => <String>{},
      );
      tried.add(
        '${canonicalOrchestratorAgentId(member.agent)}::${member.model.trim().toLowerCase()}',
      );

      final defaults = coordinatorDefaults();
      final target = selectAutoFallbackTarget(
        failedAgentId: member.agent,
        failedModel: member.model,
        catalog: discoverModels(),
        coordinatorAgentId: defaults?.agentId,
        coordinatorModel: defaults?.modelId,
        triedKeys: tried,
      );

      if (target == null) {
        runtime.notifyLiveChanged(structural: true);
        _scheduleStallCheck();
        return null;
      }

      tried.add(
        '${canonicalOrchestratorAgentId(target.agentId)}::${target.modelId.trim().toLowerCase()}',
      );

      final replacement = _spawnReplacementWorker(
        member: member,
        targetAgent: target.agentId,
        targetModel: target.modelId,
        targetEffort: member.effort,
        reason: 'rate_limit: $reason',
      );

      final rawSid = replacement.session.sessionId ?? replacement.id;
      final newSid = (rawSid != null && rawSid.isNotEmpty)
          ? rawSid
          : SessionTools.idOf(replacement);

      await runtime.recordModelSwitch(
        nameOrSession: member.name,
        agent: target.agentId,
        model: target.modelId,
        effort: member.effort,
        sessionId: newSid,
        reason: 'rate_limit: $reason',
      );

      return replacement;
    } finally {
      if (identical(_rateLimitInFlight[memberName], token)) {
        _rateLimitInFlight.remove(memberName);
      }
      if (canonicalName != null &&
          identical(_rateLimitInFlight[canonicalName], token)) {
        _rateLimitInFlight.remove(canonicalName);
      }
    }
  }

  /// Exposes whether [memberName] currently has an active rate-limit handover
  /// in flight (for unit tests verifying `try/finally` cleanup).
  @visibleForTesting
  bool isRateLimitInFlight(String memberName) =>
      _rateLimitInFlight.containsKey(memberName);

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    _cancelDoneIdleTimer(member.name);
    _cancelReviveFor(member.name);
    final thread = _resolveLiveWorkerThread(member.name, member.sessionId);
    if (thread == null || !thread.isOpen || thread.session.isDisposed) return;
    if (member.adopted) {
      _stopWithoutForceRelease(thread);
    } else {
      _releaseWorkerThread(thread, force: true);
    }
    _runtime?.notifyLiveChanged(structural: true);
  }

  @override
  Future<void> pauseCoordinator() async {
    final clearedDelivering = _clearDeliveringWake();
    final hadWakes = _pendingCoordinatorWakes.isNotEmpty || clearedDelivering;
    _pendingCoordinatorWakes.clear();
    _stallTimer?.cancel();
    _stallTimer = null;
    final coord = _coordinatorThread();
    if (coord == null || !coord.isOpen || coord.session.isDisposed) {
      if (hadWakes) _runtime?.notifyLiveChanged(structural: true);
      return;
    }
    final session = coord.session;
    for (final (turnId, item) in List.of(session.queued)) {
      if (!item.held) unawaited(session.cancelQueued(turnId));
    }
    if (session.isStreaming) {
      session.stop();
    }
    _runtime?.notifyLiveChanged(structural: true);
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    if (_disposed || member.status == OrchestratorLiveStatus.killed) return;
    _cancelDoneIdleTimer(member.name);
    final existing = _resolveLiveWorkerThread(member.name, member.sessionId);
    if (existing != null && existing.isOpen && !existing.session.isDisposed) {
      if (!identical(_workerThreads[member.name], existing)) {
        attachWorkerThread(
          member.name,
          existing,
          worktreePath: member.worktreePath,
        );
      }
      final session = existing.session;
      if (!_canDeliverNow(session)) {
        _deferredWorkerResumes[member.name] = (text: text);
        return;
      }
      final sentTurnId = _deliverResumeToWorker(session, member, text);
      if (sentTurnId != null && _revivingWorkers.contains(member.name)) {
        _reviveStartEndSeq[member.name] = session.lastTurnEndSeq;
      }
      return;
    }

    _scheduleRevive(member: member, resumeText: text, isResume: true);
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    if (_disposed) return;
    final coord = _coordinatorThread();
    if (coord == null ||
        coord.archived ||
        !coord.isOpen ||
        coord.session.isDisposed) {
      return;
    }
    _ensureCoordinatorListener(coord);
    final detected = detectCoordinatorBlock(coord.session, now: _clock());
    if (detected != null) {
      _suppressedCoordinatorErrorId = detected.errorId;
    }
    final prevResuming = _resumingCoordinator;
    _resumingCoordinator = true;
    try {
      _runtime?.clearCoordinatorBlock();
      final trimmed = text?.trim() ?? '';
      final head = _runtime?.snapshot.head ?? 0;
      final prompt = trimmed.isNotEmpty
          ? trimmed
          : 'Orchestration resumed (board head #$head). Continue coordinating '
                'or call `board_read(status: true)` to inspect team status.';
      final reminder = _runtime?.buildCoordinatorReminder();
      coord.session.send(
        ComposerMessage(text: prompt),
        now: true,
        notes: [?reminder],
      );
    } finally {
      _coordinatorWasStreaming =
          coord.isOpen &&
          !coord.session.isDisposed &&
          coord.session.isStreaming;
      if (_coordinatorWasStreaming) {
        if (_deliveringCoordinatorWake) {
          _clearDeliveringWake();
          _runtime?.notifyLiveChanged(structural: true);
        }
        _stallTimer?.cancel();
        _stallTimer = null;
        _suppressedCoordinatorErrorId = null;
      }
      _resumingCoordinator = prevResuming;
    }
  }

  @override
  Future<void> stopMember(OrchestratorMemberView member) async {
    _cancelDoneIdleTimer(member.name);
    final trackedThread = _workerThreads.remove(member.name);
    final thread =
        trackedThread ??
        _resolveLiveWorkerThread(member.name, member.sessionId);
    final listener = _workerListeners.remove(member.name);
    _seenErrorIds.remove(member.name);
    _notifiedWorkerErrorIds.remove(member.name);
    _notifiedWorkerErrorTurnEndSeqs.remove(member.name);
    _workerWasLoadingHistory.remove(member.name);
    _errorNoticeInFlight.remove(member.name);
    _errorNoticeDirty.remove(member.name);
    _workerWasStreaming.remove(member.name);
    _lastWorkerSummaries.remove(member.name);
    _rateLimitInFlight.remove(member.name);
    _adoptedAwaitingFirstTurnEndPosts.remove(member.name);
    _cancelReviveFor(member.name);
    final hadWakes = _pendingCoordinatorWakes.isNotEmpty;
    _pendingCoordinatorWakes.removeWhere((w) => w.from == member.name);
    final clearedWakes = hadWakes && _pendingCoordinatorWakes.isEmpty;
    if (thread != null) {
      SessionTools.unwatchReports(thread);
      if (thread.isOpen && !thread.session.isDisposed) {
        if (listener != null) thread.session.removeListener(listener);
        if (member.adopted) {
          _stopWithoutForceRelease(thread);
        } else {
          _releaseWorkerThread(thread, force: true);
        }
      }
    }
    if (clearedWakes) _runtime?.notifyLiveChanged(structural: true);
  }

  @override
  void stopAllMembers() {
    _stallTimer?.cancel();
    _stallTimer = null;
    _cancelAllDoneIdleTimers();
    _rateLimitInFlight.clear();
    _deferredWorkerWakes.clear();
    _deferredWorkerResumes.clear();
    _revivingWorkers.clear();
    _reviveStartEndSeq.clear();
    _activeReviveThread.clear();
    _pendingRevives.clear();
    _adoptedAwaitingFirstTurnEndPosts.clear();
    final clearedDelivering = _clearDeliveringWake();
    final hadWakes = _pendingCoordinatorWakes.isNotEmpty || clearedDelivering;
    _pendingCoordinatorWakes.clear();
    final releasedThreads = <AgentThread>{};
    final runtime = _runtime;
    for (final MapEntry(key: name, value: thread) in _workerThreads.entries) {
      final member = runtime?.snapshot.memberByNameOrSession(name);
      final isAdopted =
          _adoptedMemberNames.contains(name) ||
          _adoptedThreads.contains(thread) ||
          (member?.adopted ?? false);
      if (isAdopted) continue;
      if (releasedThreads.add(thread)) {
        _releaseWorkerThread(thread, force: true);
      }
    }
    for (final member in runtime?.snapshot.members ?? const []) {
      if (member.adopted) continue;
      final thread = _resolveLiveWorkerThread(member.name, member.sessionId);
      if (thread != null && releasedThreads.add(thread)) {
        _releaseWorkerThread(thread, force: true);
      }
    }
    if (hadWakes) _runtime?.notifyLiveChanged(structural: true);
  }

  void _reconcileAdoptedMember(
    OrchestratorRuntime runtime,
    OrchestratorMemberView member,
    AgentThread thread,
  ) {
    final needsAttach =
        !identical(_workerThreads[member.name], thread) ||
        !_workerListeners.containsKey(member.name) ||
        !_adoptedMemberNames.contains(member.name) ||
        !_adoptedThreads.contains(thread);
    if (!needsAttach) return;
    SessionTools.unwatchReports(thread);
    _adoptedMemberNames.add(member.name);
    _adoptedThreads.add(thread);
    final session = thread.session;
    if (session.isStreaming &&
        runtime.isScopeActive &&
        !runtime.snapshot.closed &&
        member.postsCount == 0 &&
        session.pendingInteraction == null &&
        !session.canStartPlan &&
        !session.lastTurnUserStopped &&
        _latestWorkerErrorNotice(session) == null &&
        _interruptedTurnError(session) == null) {
      _adoptedAwaitingFirstTurnEndPosts[member.name] = member.postsCount;
    }
    attachWorkerThread(member.name, thread, worktreePath: member.worktreePath);
  }

  @override
  Future<List<String>> adoptHandedMembers() async {
    final runtime = _runtime;
    if (_disposed || runtime == null || !runtime.isEnabled) return const [];
    final coord = _coordinatorThread();
    if (coord == null || !coord.isOpen || coord.session.isDisposed) {
      return const [];
    }

    final adoptedNames = <String>[];
    final handed = SessionTools.handedFrom(coord.session, workspace);
    final handedByAlias = <String, AgentThread>{};
    for (final thread in handed) {
      if (identical(thread, coord) ||
          thread.archived ||
          workspace.isAppFolder(thread.project.path)) {
        continue;
      }
      for (final alias in <String>{
        if (thread.id case final id? when id.trim().isNotEmpty) id.trim(),
        if (thread.record?.id case final rid? when rid.trim().isNotEmpty)
          rid.trim(),
        if (BotTools.idOf(thread) case final bid when bid.trim().isNotEmpty)
          bid.trim(),
        if (BotTools.syntheticAliasOf(thread) case final alias?
            when alias.trim().isNotEmpty)
          alias.trim(),
      }) {
        handedByAlias.putIfAbsent(alias, () => thread);
      }
    }

    // Reconcile any active adopted members already on the board whose live
    // thread was detached on exit() or left unattached after a mid-spawn exit().
    for (final member in runtime.snapshot.members) {
      if (_disposed || !runtime.isEnabled) break;
      if (!member.adopted || member.status == OrchestratorLiveStatus.killed) {
        continue;
      }
      final sid = member.sessionId?.trim();
      final thread =
          _workerThreads[member.name] ??
          (sid != null && sid.isNotEmpty ? handedByAlias[sid] : null) ??
          _findExistingThreadBySessionId(sid);
      if (thread == null || !thread.isOpen || thread.session.isDisposed) {
        continue;
      }
      _reconcileAdoptedMember(runtime, member, thread);
    }

    if (handed.isEmpty) return adoptedNames;

    for (final thread in handed) {
      if (_disposed || !runtime.isEnabled) break;
      if (identical(thread, coord) ||
          thread.archived ||
          workspace.isAppFolder(thread.project.path)) {
        continue;
      }

      final aliases = <String>{
        if (thread.id case final id? when id.trim().isNotEmpty) id.trim(),
        if (thread.record?.id case final rid? when rid.trim().isNotEmpty)
          rid.trim(),
        if (BotTools.idOf(thread) case final bid when bid.trim().isNotEmpty)
          bid.trim(),
        if (BotTools.syntheticAliasOf(thread) case final alias?
            when alias.trim().isNotEmpty)
          alias.trim(),
      };
      if (aliases.isEmpty) continue;

      if (aliases.any(_adoptingSessionIds.contains)) continue;
      OrchestratorMemberView? existingMatch;
      for (final m in runtime.snapshot.members) {
        final mSid = m.sessionId?.trim();
        if (mSid != null && mSid.isNotEmpty && aliases.contains(mSid)) {
          existingMatch = m;
          break;
        }
      }
      if (existingMatch != null) {
        if (existingMatch.adopted &&
            existingMatch.status != OrchestratorLiveStatus.killed &&
            thread.isOpen &&
            !thread.session.isDisposed) {
          _reconcileAdoptedMember(runtime, existingMatch, thread);
        }
        continue;
      }
      final ownedByOtherRuntime = aliases.any((id) {
        final owner = OrchestratorRuntimeRegistry.resolveBySession(id);
        if (owner == null || identical(owner, runtime)) return false;
        return owner.isScopeActive ||
            OrchestratorRuntimeRegistry.isHiddenWorkerSession(id);
      });
      if (ownedByOtherRuntime) continue;
      if (workspace.isOrchestratorWorkerThread(thread)) continue;

      final primarySid = SessionTools.idOf(thread).trim();
      if (primarySid.isEmpty) continue;

      // Only adopt currently ACTIVE handed conversations (streaming or waiting
      // on the user) — never sweep historical finished/closed chats into the
      // board and expose them to teammates.
      if (!thread.isOpen || thread.session.isDisposed) continue;
      final session = thread.session;
      final isWaitingOnUser =
          thread.status == ThreadStatus.needsInput ||
          session.pendingInteraction != null ||
          session.canStartPlan;
      final isStreamingNow = session.isStreaming;
      if (!isStreamingNow && !isWaitingOnUser) continue;

      final baseName = OrchestratorRuntime.sanitizeAdoptedName(thread.title);
      OrchestratorSpawnReservation? reservation;
      _adoptingSessionIds.addAll(aliases);
      try {
        reservation = runtime.reserveSpawn(requestedName: baseName);
        final selectedId = session.models?.selected.id.trim() ?? '';
        final pluginRef = parsePluginModelRef(selectedId);
        final kernelId = session.kernel.id;
        final agentId = pluginRef != null
            ? canonicalOrchestratorAgentId(pluginRef.pluginId)
            : canonicalOrchestratorAgentId(kernelId);
        final modelId = pluginRef != null
            ? (pluginRef.modelId == pluginDefaultModelId
                  ? ''
                  : pluginRef.modelId)
            : selectedId;
        final effort = session.selected(KernelChoiceKind.effort)?.trim() ?? '';

        // Record `worktreePath` only for genuine worktrees recorded by
        // `SessionTools` (never treat arbitrary subdirs/other projects as
        // worktrees in `_byCwd`). Keep `projectPath` separately for cold-start
        // thread lookup fallback.
        final recordedWorktree = SessionTools.worktreeOf(thread)?.path.trim();
        final worktreePath =
            (recordedWorktree != null && recordedWorktree.isNotEmpty)
            ? recordedWorktree
            : null;
        final projectPath = thread.project.path.trim().isNotEmpty
            ? thread.project.path.trim()
            : null;

        final cleanTitle = OrchestratorRuntime.sanitizeAdoptedTitle(
          thread.title,
          maxLength: 120,
        );
        final brief = cleanTitle.isEmpty
            ? 'Adopted active conversation'
            : 'Adopted active conversation "$cleanTitle"';

        if (_disposed || !runtime.isEnabled) break;

        await runtime.recordSpawn(
          name: reservation.assignedName,
          sessionId: primarySid,
          agent: agentId,
          model: modelId,
          effort: effort,
          worktreePath: worktreePath,
          projectPath: projectPath,
          brief: brief,
          adopted: true,
          reservation: reservation,
        );
        if (_disposed || !runtime.isEnabled) {
          if (!runtime.isScopeActive) {
            _detachAdoptedMembers();
          }
          break;
        }

        // Stop legacy `_Reports` follow-up echoes now that this conversation
        // is tracked on the shared board.
        SessionTools.unwatchReports(thread);

        _adoptedMemberNames.add(reservation.assignedName);
        _adoptedThreads.add(thread);

        if (isStreamingNow && thread.isOpen && !thread.session.isDisposed) {
          if (thread.session.isStreaming) {
            _adoptedAwaitingFirstTurnEndPosts[reservation.assignedName] = 0;
          } else if (runtime.isScopeActive &&
              !runtime.snapshot.closed &&
              thread.session.pendingInteraction == null &&
              !thread.session.canStartPlan &&
              !thread.session.lastTurnUserStopped &&
              _latestWorkerErrorNotice(thread.session) == null &&
              _interruptedTurnError(thread.session) == null) {
            final reply = thread.session.lastTurnReply?.trim() ?? '';
            final summary = reply.isEmpty
                ? 'turn ended without a reply'
                : sanitizeWorkerErrorText(reply, maxLength: 240);
            final memberName = reservation.assignedName;
            scheduleMicrotask(() {
              if (_disposed ||
                  !runtime.isScopeActive ||
                  runtime.snapshot.closed ||
                  !thread.isOpen ||
                  thread.session.isDisposed ||
                  thread.session.lastTurnUserStopped ||
                  _latestWorkerErrorNotice(thread.session) != null ||
                  _interruptedTurnError(thread.session) != null) {
                return;
              }
              unawaited(
                runtime.postMessage(
                  from: orchestratorSystemName,
                  text:
                      '@$orchestratorCoordinatorName Adopted session '
                      '"$memberName" finished its in-flight turn: $summary',
                ),
              );
            });
          }
        }

        // Attach live observation without waking, messaging, or interrupting
        // any in-flight turn.
        if (thread.isOpen && !thread.session.isDisposed) {
          attachWorkerThread(
            reservation.assignedName,
            thread,
            worktreePath: worktreePath,
          );
        }
        adoptedNames.add(reservation.assignedName);
      } on Object catch (error) {
        debugPrint(
          'Orchestrator adoptHandedMembers($primarySid) skipped: $error',
        );
      } finally {
        reservation?.release();
        _adoptingSessionIds.removeAll(aliases);
      }
    }
    return adoptedNames;
  }

  @override
  void notifyBoardChanged() {
    if (_disposed) return;
    final runtime = _runtime;
    if (runtime == null) return;
    if (!runtime.isScopeActive) {
      _detachAdoptedMembers();
    }
    final snap = runtime.snapshot;
    if (snap.closed) {
      _pendingRevives.clear();
      _cancelAllDoneIdleTimers();
      if (!_closedWorkersReleased) {
        _closedWorkersReleased = true;
        _detachAdoptedMembers();
        final releasedThreads = <AgentThread>{};
        for (final MapEntry(key: name, value: thread) in List.of(
          _workerThreads.entries,
        )) {
          final member = snap.memberByNameOrSession(name);
          final isAdopted =
              _adoptedMemberNames.contains(name) ||
              _adoptedThreads.contains(thread) ||
              (member?.adopted ?? false);
          if (isAdopted) continue;
          if (releasedThreads.add(thread)) {
            _releaseWorkerThread(thread, force: true);
          }
        }
        for (final member in snap.members) {
          if (member.adopted) continue;
          final thread = _resolveLiveWorkerThread(
            member.name,
            member.sessionId,
          );
          if (thread != null && releasedThreads.add(thread)) {
            _releaseWorkerThread(thread, force: true);
          }
        }
      }
    } else {
      _closedWorkersReleased = false;
      _syncDoneIdleReleaseTimers(snap);
    }
    final head = snap.head;
    if (head != _stallAlertHead) {
      _stallAlertHead = head;
      _stallAlertCountForHead = 0;
      _singleAlertSignatures.clear();
    }
    _scheduleStallCheck();
  }

  void _stopWithoutForceRelease(AgentThread thread) {
    if (!thread.isOpen || thread.session.isDisposed) return;
    final session = thread.session;
    for (final (turnId, item) in List.of(session.queued)) {
      if (!item.held) unawaited(session.cancelQueued(turnId));
    }
    if (session.isStreaming) {
      session.stop();
    }
  }

  void _releaseWorkerThread(AgentThread thread, {required bool force}) {
    _stopWithoutForceRelease(thread);
    if (!thread.isOpen || thread.session.isDisposed) return;
    thread.session.release(force: force);
  }

  void _cancelDoneIdleTimer(String memberName) {
    _doneIdleReleaseTimers.remove(memberName)?.timer.cancel();
  }

  void _cancelAllDoneIdleTimers() {
    for (final entry in _doneIdleReleaseTimers.values) {
      entry.timer.cancel();
    }
    _doneIdleReleaseTimers.clear();
  }

  void _syncDoneIdleReleaseTimers(OrchestratorSnapshot snap) {
    final activeMembers = <String>{};
    for (final member in snap.members) {
      activeMembers.add(member.name);
      final thread = _workerThreads[member.name];
      if (thread == null || !thread.isOpen || thread.session.isDisposed) {
        _cancelDoneIdleTimer(member.name);
        continue;
      }
      _syncDoneIdleReleaseForMember(member.name, thread, member: member);
    }
    for (final name in List.of(_doneIdleReleaseTimers.keys)) {
      if (!activeMembers.contains(name)) {
        _cancelDoneIdleTimer(name);
      }
    }
  }

  void _syncDoneIdleReleaseForMember(
    String memberName,
    AgentThread thread, {
    OrchestratorMemberView? member,
  }) {
    if (_disposed || !thread.isOpen || thread.session.isDisposed) {
      _cancelDoneIdleTimer(memberName);
      return;
    }
    final runtime = _runtime;
    if (runtime == null) {
      _cancelDoneIdleTimer(memberName);
      return;
    }
    final snap = runtime.snapshot;
    if (snap.closed) {
      _cancelDoneIdleTimer(memberName);
      return;
    }
    final resolved = member ?? snap.memberByNameOrSession(memberName);
    final session = thread.session;
    final health = session.health.status;
    final hasPendingWork =
        session.isStreaming ||
        session.hasView ||
        session.loadingHistory ||
        health == KernelHealthStatus.starting ||
        session.pendingInteraction != null ||
        session.queued.any((entry) => !entry.$2.held) ||
        _revivingWorkers.contains(memberName) ||
        _deferredWorkerResumes.containsKey(memberName) ||
        (_deferredWorkerWakes[memberName]?.isNotEmpty ?? false);
    final alreadyReleased =
        health == KernelHealthStatus.idle ||
        health == KernelHealthStatus.failed;
    final eligible =
        resolved != null &&
        !resolved.adopted &&
        resolved.status != OrchestratorLiveStatus.killed &&
        !resolved.paused &&
        !alreadyReleased &&
        !hasPendingWork;
    if (!eligible) {
      _cancelDoneIdleTimer(memberName);
      return;
    }
    final fast = resolved.taskDone;
    final existing = _doneIdleReleaseTimers[memberName];
    if (existing != null) {
      // Upgrade a 60s generic idle timer to the 15s fast timer once `[done]`
      // arrives; otherwise keep the existing countdown undisturbed.
      if (existing.fast || !fast) return;
      _cancelDoneIdleTimer(memberName);
    }
    final delay = fast ? doneIdleReleaseDelay : idleReleaseDelay;
    _doneIdleReleaseTimers[memberName] = (
      fast: fast,
      timer: Timer(delay, () {
        _doneIdleReleaseTimers.remove(memberName);
        if (_disposed) return;
        if (!identical(_workerThreads[memberName], thread)) return;
        if (!thread.isOpen || thread.session.isDisposed) return;
        final currentRuntime = _runtime;
        if (currentRuntime == null) return;
        final latest = currentRuntime.snapshot.memberByNameOrSession(
          memberName,
        );
        if (latest == null ||
            latest.adopted ||
            latest.status == OrchestratorLiveStatus.killed ||
            latest.paused) {
          return;
        }
        final currentSession = thread.session;
        final currentHealth = currentSession.health.status;
        if (currentHealth == KernelHealthStatus.idle ||
            currentHealth == KernelHealthStatus.failed ||
            currentHealth == KernelHealthStatus.starting ||
            currentSession.isStreaming ||
            currentSession.hasView ||
            currentSession.loadingHistory ||
            currentSession.pendingInteraction != null ||
            currentSession.queued.any((entry) => !entry.$2.held) ||
            _revivingWorkers.contains(memberName) ||
            _deferredWorkerResumes.containsKey(memberName) ||
            (_deferredWorkerWakes[memberName]?.isNotEmpty ?? false)) {
          return;
        }
        EventLog.current?.record(
          'orch',
          'idle_release member=$memberName done=${latest.taskDone} '
              'after=${delay.inSeconds}s',
        );
        currentSession.release();
      }),
    );
  }

  // --- Internal worker observation, wake, replacement, and watchdog ---------

  void _onWorkerSessionChanged(String memberName, AgentThread thread) {
    final runtime = _runtime;
    final isCurrent = identical(_workerThreads[memberName], thread);
    final deadOrDisposed = !thread.isOpen || thread.session.isDisposed;
    if (_disposed || runtime == null || deadOrDisposed || !isCurrent) {
      if (_revivingWorkers.contains(memberName) &&
          identical(_activeReviveThread[memberName], thread)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }
    final session = thread.session;

    final currentMember = runtime.snapshot.memberByNameOrSession(memberName);
    final isAdopted =
        _adoptedMemberNames.contains(memberName) ||
        _adoptedThreads.contains(thread) ||
        (currentMember?.adopted ?? false);
    if (isAdopted && !runtime.isScopeActive) {
      _detachAdoptedMembers();
      return;
    }

    // Auto-resolve stray interactive prompts ONLY in unattended internal
    // background workers — NEVER auto-approve or auto-skip adopted user
    // conversations.
    if (currentMember != null && !currentMember.adopted) {
      if (session.pendingInteraction case final pending?) {
        final requestId = pending.id;
        scheduleMicrotask(() {
          if (session.isDisposed ||
              session.pendingInteraction?.id != requestId) {
            return;
          }
          switch (pending) {
            case QuestionRequest():
              session.answer(const QuestionAnswer([], skipped: true));
            case ApprovalRequest():
              session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
          }
        });
      }
    }

    _syncWorkerSessionId(memberName, thread);

    if (session.loadingHistory) {
      _workerWasLoadingHistory[memberName] = true;
      return;
    }
    final justFinishedHistory = _workerWasLoadingHistory[memberName] == true;
    if (justFinishedHistory) {
      _workerWasLoadingHistory[memberName] = false;
      _seedWorkerHistoryErrors(memberName, session);
      _workerWasStreaming[memberName] = session.isStreaming;
    }

    var sawNewError = false;
    var scheduledRateLimitHandover = false;
    if (!justFinishedHistory) {
      // Watch for newly emitted rate-limit / quota errors.
      final seenErrors = _seenErrorIds.putIfAbsent(
        memberName,
        () => <String>{},
      );
      for (var i = 0; i < session.itemCount; i++) {
        final item = session.itemAt(i);
        if (item case NoticeItem(kind: NoticeKind.error, :final text)) {
          final itemId = session.itemIdAt(i) ?? 'err-$i';
          if (seenErrors.add(itemId)) {
            sawNewError = true;
            if (!authFailurePattern.hasMatch(text) &&
                rateLimitPattern.hasMatch(text) &&
                !_rateLimitInFlight.containsKey(memberName)) {
              final token = Object();
              _rateLimitInFlight[memberName] = token;
              scheduledRateLimitHandover = true;
              final firstLine = text.split('\n').first.trim();
              // Defer outside the synchronous ChatSession/KernelEvent broadcast
              // callback so `_spawnReplacementWorker` -> `_releaseWorkerThread`
              // never re-enters an actively emitting kernel stream or mutates
              // listeners mid-notification.
              scheduleMicrotask(() {
                final liveRuntime = _runtime;
                final snap = liveRuntime?.snapshot;
                final member = snap?.memberByNameOrSession(memberName);
                final staleOrBlocked =
                    _disposed ||
                    liveRuntime == null ||
                    snap == null ||
                    snap.closed ||
                    !identical(_workerThreads[memberName], thread) ||
                    !identical(_rateLimitInFlight[memberName], token) ||
                    !thread.isOpen ||
                    thread.session.isDisposed ||
                    member == null ||
                    member.status == OrchestratorLiveStatus.killed ||
                    member.paused ||
                    (member.adopted && !liveRuntime.isScopeActive);
                if (staleOrBlocked) {
                  if (identical(_rateLimitInFlight[memberName], token)) {
                    _rateLimitInFlight.remove(memberName);
                  }
                  return;
                }
                unawaited(
                  handoverOnRateLimit(
                    memberName,
                    reason: firstLine,
                    inFlightToken: token,
                  ).then(
                    (replacement) {
                      if (replacement == null) {
                        scheduleMicrotask(
                          () => _maybeNotifyWorkerTurnError(memberName, thread),
                        );
                      }
                    },
                    onError: (Object error, StackTrace _) {
                      debugPrint(
                        'Orchestrator rate-limit handover failed for $memberName: $error',
                      );
                      scheduleMicrotask(
                        () => _maybeNotifyWorkerTurnError(memberName, thread),
                      );
                    },
                  ),
                );
              });
            }
          }
        }
      }
    }

    if (!identical(_workerThreads[memberName], thread)) {
      if (_revivingWorkers.contains(memberName) &&
          identical(_activeReviveThread[memberName], thread)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }

    final wasStreaming = _workerWasStreaming[memberName] ?? false;
    final isStreaming = session.isStreaming;
    _workerWasStreaming[memberName] = isStreaming;

    // Diff the worker's live probe summary against the last notified state so
    // pure streamed text deltas cause zero notifications, activity/step bursts
    // coalesce over `liveThrottleDuration`, and status/error transitions notify
    // immediately as structural changes.
    final current = _sampleWorkerSummary(memberName, thread);
    final prev = _lastWorkerSummaries[memberName];
    if (prev != current) {
      _lastWorkerSummaries[memberName] = current;
      final isStructuralTransition =
          prev == null ||
          prev.status != current.status ||
          prev.errorText != current.errorText ||
          prev.failureIsQuota != current.failureIsQuota ||
          prev.taskDone != current.taskDone ||
          prev.paused != current.paused ||
          prev.waitingOnUser != current.waitingOnUser;
      if (isStructuralTransition) {
        _liveNotifyTimer?.cancel();
        _liveNotifyTimer = null;
        runtime.notifyLiveChanged(structural: true);
      } else {
        // Pure activityText / stepsCount tick: keep synchronous snapshot reads
        // fresh while coalescing listener rebuilds.
        runtime.invalidateLiveSnapshot();
        _scheduleCoalescedLiveNotify();
      }
    }

    final rateLimitPending =
        scheduledRateLimitHandover ||
        _rateLimitInFlight.containsKey(memberName);
    if (!isStreaming) {
      if (!runtime.isScopeActive) {
        _detachAdoptedMembers();
      }
      if (wasStreaming && !justFinishedHistory) {
        final startPosts = _adoptedAwaitingFirstTurnEndPosts.remove(memberName);
        if (startPosts != null &&
            currentMember != null &&
            currentMember.adopted &&
            currentMember.postsCount <= startPosts &&
            runtime.isScopeActive &&
            !runtime.snapshot.closed &&
            session.pendingInteraction == null &&
            !session.canStartPlan &&
            !session.lastTurnUserStopped &&
            _latestWorkerErrorNotice(session) == null &&
            _interruptedTurnError(session) == null) {
          final reply = session.lastTurnReply?.trim() ?? '';
          final summary = reply.isEmpty
              ? 'turn ended without a reply'
              : sanitizeWorkerErrorText(reply, maxLength: 240);
          scheduleMicrotask(() {
            if (_disposed ||
                !runtime.isScopeActive ||
                runtime.snapshot.closed ||
                !thread.isOpen ||
                thread.session.isDisposed ||
                session.lastTurnUserStopped ||
                _latestWorkerErrorNotice(session) != null ||
                _interruptedTurnError(session) != null) {
              return;
            }
            unawaited(
              runtime.postMessage(
                from: orchestratorSystemName,
                text:
                    '@$orchestratorCoordinatorName Adopted session '
                    '"${currentMember.name}" finished its in-flight turn: '
                    '$summary',
              ),
            );
          });
        }
      }
      if (!justFinishedHistory) {
        if (session.lastTurnUserStopped) {
          _consumeWorkerTurnError(memberName, session);
        } else if (!rateLimitPending &&
            (_latestWorkerErrorNotice(session) != null ||
                _interruptedTurnError(session) != null)) {
          scheduleMicrotask(
            () => _maybeNotifyWorkerTurnError(memberName, thread),
          );
        }
      }
      final hasDeferredResume = _deferredWorkerResumes.containsKey(memberName);
      final hasDeferredWake =
          _deferredWorkerWakes[memberName]?.isNotEmpty ?? false;
      if (!rateLimitPending && (hasDeferredResume || hasDeferredWake)) {
        // Defer outside the synchronous ChatSession/KernelEvent broadcast
        // callback so `session.send` never re-enters an emitting controller.
        scheduleMicrotask(() => _flushDeferredWorkerWakes(memberName, thread));
      } else if (!rateLimitPending &&
          _revivingWorkers.contains(memberName) &&
          !session.loadingHistory) {
        final startEndSeq = _reviveStartEndSeq[memberName];
        if (startEndSeq != null &&
            (session.lastTurnEndSeq > startEndSeq ||
                wasStreaming ||
                sawNewError)) {
          _releaseReviveSlot(memberName);
        }
      }
      if (wasStreaming || _stallTimer == null) {
        _scheduleStallCheck();
      }
      if (!rateLimitPending) {
        _syncDoneIdleReleaseForMember(memberName, thread);
      }
    } else {
      _cancelDoneIdleTimer(memberName);
      _stallTimer?.cancel();
      _stallTimer = null;
    }
  }

  void _seedWorkerHistoryErrors(String memberName, ChatSession session) {
    final seenErrors = _seenErrorIds.putIfAbsent(memberName, () => <String>{});
    final notifiedErrors = _notifiedWorkerErrorIds.putIfAbsent(
      memberName,
      () => <String>{},
    );
    final notifiedTurnEndSeqs = _notifiedWorkerErrorTurnEndSeqs.putIfAbsent(
      memberName,
      () => <int>{},
    );
    for (var i = 0; i < session.itemCount; i++) {
      final item = session.itemAt(i);
      if (item is NoticeItem) {
        final id = session.itemIdAt(i);
        if (id != null && id.isNotEmpty) {
          seenErrors.add(id);
          notifiedErrors.add(id);
        } else if (item.kind == NoticeKind.error) {
          notifiedErrors.add('idx:$i:${item.text.hashCode}');
        }
      }
    }
    if (!session.isStreaming &&
        session.lastTurnInterrupted &&
        session.lastTurnEndSeq > 0) {
      notifiedErrors.add('interrupted:${session.lastTurnEndSeq}');
      notifiedTurnEndSeqs.add(session.lastTurnEndSeq);
    }
  }

  void _consumeWorkerTurnError(String memberName, ChatSession session) {
    final notice = _latestWorkerErrorNotice(session);
    if (notice != null) {
      _notifiedWorkerErrorIds
          .putIfAbsent(memberName, () => <String>{})
          .add(notice.errorId);
    }
    if (session.lastTurnEndSeq > 0) {
      _notifiedWorkerErrorTurnEndSeqs
          .putIfAbsent(memberName, () => <int>{})
          .add(session.lastTurnEndSeq);
      _notifiedWorkerErrorIds
          .putIfAbsent(memberName, () => <String>{})
          .add('interrupted:${session.lastTurnEndSeq}');
    }
  }

  static ({String errorId, String text})? _latestWorkerErrorNotice(
    ChatSession session,
  ) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      final item = session.itemAt(i);
      if (item case NoticeItem(kind: NoticeKind.error, :final text)) {
        final errorId = session.itemIdAt(i) ?? 'idx:$i:${text.hashCode}';
        return (errorId: errorId, text: text);
      }
      if (item is UserMessageItem || item is AssistantTextItem) {
        break;
      }
    }
    return null;
  }

  static ({String errorId, String text})? _interruptedTurnError(
    ChatSession session,
  ) {
    if (!session.lastTurnInterrupted ||
        session.lastTurnUserStopped ||
        session.lastTurnEndSeq <= 0) {
      return null;
    }
    final health = session.health;
    final msg = health.message?.trim() ?? '';
    final detail = health.detail?.trim() ?? '';
    final summary = msg.isNotEmpty
        ? (detail.isNotEmpty ? '$msg ($detail)' : msg)
        : (detail.isNotEmpty ? detail : 'Turn interrupted unexpectedly');
    return (errorId: 'interrupted:${session.lastTurnEndSeq}', text: summary);
  }

  void _maybeNotifyWorkerTurnError(String memberName, AgentThread thread) {
    final runtime = _runtime;
    if (_disposed || runtime == null || !thread.isOpen) return;
    if (!identical(_workerThreads[memberName], thread)) return;
    final session = thread.session;
    if (session.isDisposed || session.isStreaming) return;
    if (session.loadingHistory ||
        _workerWasLoadingHistory[memberName] == true) {
      return;
    }
    if (session.lastTurnUserStopped) {
      _consumeWorkerTurnError(memberName, session);
      return;
    }
    if (_rateLimitInFlight.containsKey(memberName)) return;
    if (_errorNoticeInFlight.contains(memberName)) {
      _errorNoticeDirty.add(memberName);
      return;
    }

    final snap = runtime.snapshot;
    if (snap.closed || snap.coordinatorPaused) {
      _consumeWorkerTurnError(memberName, session);
      return;
    }
    final member = snap.memberByNameOrSession(memberName);
    if (member == null ||
        member.status == OrchestratorLiveStatus.killed ||
        member.paused ||
        member.taskDone ||
        (member.adopted && !runtime.isScopeActive)) {
      _consumeWorkerTurnError(memberName, session);
      return;
    }

    final notified = _notifiedWorkerErrorIds.putIfAbsent(
      memberName,
      () => <String>{},
    );
    final notifiedTurnEndSeqs = _notifiedWorkerErrorTurnEndSeqs.putIfAbsent(
      memberName,
      () => <int>{},
    );

    final notice = _latestWorkerErrorNotice(session);
    final interrupted = _interruptedTurnError(session);

    ({String errorId, String text})? error;
    if (notice != null && !notified.contains(notice.errorId)) {
      error = notice;
    } else if (interrupted != null &&
        !notified.contains(interrupted.errorId) &&
        !notifiedTurnEndSeqs.contains(session.lastTurnEndSeq)) {
      error = interrupted;
    }
    if (error == null) return;

    // Record before awaiting so concurrent microtasks never double-wake.
    notified.add(error.errorId);
    if (session.lastTurnEndSeq > 0) {
      notifiedTurnEndSeqs.add(session.lastTurnEndSeq);
    }
    _errorNoticeInFlight.add(memberName);

    final modelLabel = formatOrchestratorModelAndEffort(
      member.model,
      member.effort,
    );
    final agentModel = sanitizeWorkerErrorText(
      modelLabel.isEmpty ? member.agent : '${member.agent}/$modelLabel',
    );
    final safeError = sanitizeWorkerErrorText(error.text);
    final safeName = sanitizeWorkerErrorText(member.name);
    final postText =
        '@$orchestratorCoordinatorName [error] Worker "$safeName" '
        '($agentModel) failed: $safeError. '
        'Use `orchestrator_control(action: "model", session: "$safeName", ...)` '
        'to switch model in place (preserving context; then `resume` or '
        'mention "$safeName" via `board_post` to continue if same-kernel), or '
        '`orchestrator_control(action: "kill", session: "$safeName")` to reassign.';

    unawaited(() async {
      try {
        await runtime.postMessageWithDelivery(
          from: orchestratorSystemName,
          text: postText,
        );
      } on Object catch (err) {
        debugPrint(
          'Orchestrator worker error wakeup failed for $memberName: $err',
        );
      } finally {
        _errorNoticeInFlight.remove(memberName);
        if (_errorNoticeDirty.remove(memberName) && !_disposed) {
          scheduleMicrotask(
            () => _maybeNotifyWorkerTurnError(memberName, thread),
          );
        }
      }
    }());
  }

  _WorkerLiveSummary _sampleWorkerSummary(
    String memberName,
    AgentThread thread,
  ) {
    final runtime = _runtime;
    final member = runtime?.snapshot.memberByNameOrSession(memberName);
    final sid = thread.isOpen
        ? (thread.session.sessionId ?? thread.id)
        : thread.id;
    final probe = probeMember(memberName, sid);
    final status = (member?.status == OrchestratorLiveStatus.killed)
        ? OrchestratorLiveStatus.killed
        : (!probe.isOpen
              ? OrchestratorLiveStatus.stopped
              : (probe.isStreaming
                    ? OrchestratorLiveStatus.working
                    : OrchestratorLiveStatus.waiting));
    return (
      status: status,
      stepsCount: probe.stepsCount,
      activityText: probe.currentActivity,
      errorText: probe.failure,
      failureIsQuota: probe.failureIsQuota,
      taskDone: member?.taskDone ?? false,
      paused: member?.paused ?? false,
      waitingOnUser: probe.waitingOnUser,
    );
  }

  void _scheduleCoalescedLiveNotify() {
    if (_disposed) return;
    if (liveThrottleDuration <= Duration.zero) {
      _runtime?.notifyLiveChanged(structural: false);
      return;
    }
    if (_liveNotifyTimer != null) return;
    _liveNotifyTimer = Timer(liveThrottleDuration, () {
      _liveNotifyTimer = null;
      if (_disposed) return;
      _runtime?.notifyLiveChanged(structural: false);
    });
  }

  void _flushDeferredWorkerWakes(String memberName, AgentThread thread) {
    if (_disposed ||
        !identical(_workerThreads[memberName], thread) ||
        _rateLimitInFlight.containsKey(memberName)) {
      return;
    }
    final pendingResume = _deferredWorkerResumes[memberName];
    final queue = _deferredWorkerWakes[memberName];
    if (pendingResume == null && (queue == null || queue.isEmpty)) return;
    if (!thread.isOpen || thread.session.isDisposed) {
      _deferredWorkerResumes.remove(memberName);
      _deferredWorkerWakes.remove(memberName);
      if (_revivingWorkers.contains(memberName)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }
    final session = thread.session;
    if (session.isStreaming || !_canDeliverNow(session)) return;
    final runtime = _runtime;
    if (runtime == null) {
      _deferredWorkerResumes.remove(memberName);
      _deferredWorkerWakes.remove(memberName);
      if (_revivingWorkers.contains(memberName)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }
    final member = runtime.snapshot.memberByNameOrSession(memberName);
    if (member == null ||
        member.status == OrchestratorLiveStatus.killed ||
        (member.adopted && !runtime.isScopeActive) ||
        (pendingResume == null && member.paused)) {
      _deferredWorkerResumes.remove(memberName);
      _deferredWorkerWakes.remove(memberName);
      if (_revivingWorkers.contains(memberName)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }

    if (pendingResume != null) {
      _deferredWorkerResumes.remove(memberName);
      final startEndSeq = session.lastTurnEndSeq;
      if (_revivingWorkers.contains(memberName)) {
        _reviveStartEndSeq[memberName] = startEndSeq;
      }
      final sentTurnId = _deliverResumeToWorker(
        session,
        member,
        pendingResume.text,
      );
      if (sentTurnId == null && _revivingWorkers.contains(memberName)) {
        _releaseReviveSlot(memberName);
      } else if (_revivingWorkers.contains(memberName) &&
          !session.isStreaming &&
          session.lastTurnEndSeq > startEndSeq) {
        _releaseReviveSlot(memberName);
      }
      return;
    }

    final readSeq = runtime.lastReadSeqFor(member.name);
    final unread = [
      for (final msg in queue!)
        if (msg.seq > readSeq) msg,
    ];
    _deferredWorkerWakes.remove(memberName);
    if (unread.isEmpty) {
      if (_revivingWorkers.contains(memberName)) {
        _releaseReviveSlot(memberName);
      }
      return;
    }
    final startEndSeq = session.lastTurnEndSeq;
    if (_revivingWorkers.contains(memberName)) {
      _reviveStartEndSeq[memberName] = startEndSeq;
    }
    final sentTurnId = _deliverBoardWakeToWorker(session, member, unread.last);
    if (sentTurnId == null && _revivingWorkers.contains(memberName)) {
      _releaseReviveSlot(memberName);
    } else if (_revivingWorkers.contains(memberName) &&
        !session.isStreaming &&
        session.lastTurnEndSeq > startEndSeq) {
      _releaseReviveSlot(memberName);
    }
  }

  String? _deliverBoardWakeToWorker(
    ChatSession session,
    OrchestratorMemberView member,
    OrchestratorBoardMessage message,
  ) {
    final safeFrom = message.from.replaceAll('"', "'");
    final note = member.adopted
        ? '<system-reminder>'
              'You are "${member.name}" participating in the shared BaoCode '
              'orchestration board. Use `board_read(since: ${member.lastReadSeq})` '
              'for context, and share updates via `board_post` (mention '
              '`@${message.from}` or `@$orchestratorCoordinatorName`; prefix '
              '`[done]` when your slice is complete). Keep normal user '
              'approvals and questions intact.'
              '</system-reminder>'
        : '<system-reminder>$orchestratorInternalSessionMarker'
              'You are "${member.name}" on the shared BaoCode orchestration board. '
              'Use `board_read(since: ${member.lastReadSeq})` if you need full context, '
              'and reply via `board_post` (mention `@${message.from}` or `@指挥官`; '
              'prefix `[done]` once your task is complete). Do NOT ask the user questions.'
              '</system-reminder>';
    return session.send(
      ComposerMessage(
        text:
            '<agent-message from="$safeFrom">'
            'Board #${message.seq}: ${message.text}</agent-message>',
      ),
      now: true,
      notes: [note],
    );
  }

  String? _deliverResumeToWorker(
    ChatSession session,
    OrchestratorMemberView member,
    String? text,
  ) {
    final trimmed = text?.trim() ?? '';
    final prompt = trimmed.isNotEmpty
        ? trimmed
        : 'Resume your task for "${member.name}" from where you left off. '
              'Call `board_read(since: ${member.lastReadSeq})` if needed and '
              'post `@$orchestratorCoordinatorName [done] <summary>` when finished.';
    final note = member.adopted
        ? '<system-reminder>'
              'Your conversation "${member.name}" has been resumed on the '
              'orchestration board. Continue without repeating completed work; '
              'coordinate via `board_post` / `board_read`.'
              '</system-reminder>'
        : '<system-reminder>$orchestratorInternalSessionMarker'
              'Your worker session "${member.name}" has been resumed. Continue '
              'directly without repeating completed work; coordinate via '
              '`board_post` / `board_read` and never ask the user questions.'
              '</system-reminder>';
    return session.send(
      ComposerMessage(
        text:
            '<agent-message from="$orchestratorCoordinatorName">$prompt</agent-message>',
      ),
      now: true,
      notes: [note],
    );
  }

  /// Single funnel for scheduling cold-start revives from both `wakeMember`
  /// and `resumeMember`, preventing duplicate revives and preserving FIFO order.
  void _scheduleRevive({
    required OrchestratorMemberView member,
    OrchestratorBoardMessage? wakeMessage,
    String? resumeText,
    bool isResume = false,
  }) {
    if (_disposed) return;
    final runtime = _runtime;
    if (runtime == null || runtime.snapshot.closed) return;

    _pruneDeadReviveSlots();
    if (_revivingWorkers.contains(member.name)) {
      if (isResume) {
        _deferredWorkerResumes[member.name] = (text: resumeText);
      }
      if (wakeMessage != null) {
        (_deferredWorkerWakes[member.name] ??= []).add(wakeMessage);
      }
      return;
    }

    final existingIdx = _pendingRevives.indexWhere(
      (e) => e.name == member.name,
    );
    if (existingIdx >= 0) {
      _enqueueRevive(
        member: member,
        wakeMessage: wakeMessage,
        resumeText: resumeText,
        isResume: isResume,
      );
      if (_revivingWorkers.length < maxConcurrentRevives) {
        scheduleMicrotask(_drainPendingRevives);
      }
      return;
    }

    if (_revivingWorkers.length >= maxConcurrentRevives ||
        _pendingRevives.isNotEmpty) {
      _enqueueRevive(
        member: member,
        wakeMessage: wakeMessage,
        resumeText: resumeText,
        isResume: isResume,
      );
      if (_revivingWorkers.length < maxConcurrentRevives) {
        scheduleMicrotask(_drainPendingRevives);
      }
      return;
    }

    _revivingWorkers.add(member.name);
    _startAndDeliverRevivedWorker(
      member: member,
      wakeMessage: wakeMessage,
      resumeText: resumeText,
      isResume: isResume,
    );
  }

  void _enqueueRevive({
    required OrchestratorMemberView member,
    OrchestratorBoardMessage? wakeMessage,
    String? resumeText,
    bool isResume = false,
  }) {
    final idx = _pendingRevives.indexWhere((e) => e.name == member.name);
    if (idx >= 0) {
      final prev = _pendingRevives[idx];
      _pendingRevives[idx] = (
        name: member.name,
        member: member,
        wakeMessage: wakeMessage ?? prev.wakeMessage,
        resumeText: isResume ? resumeText : prev.resumeText,
        isResume: isResume || prev.isResume,
      );
      return;
    }
    _pendingRevives.add((
      name: member.name,
      member: member,
      wakeMessage: wakeMessage,
      resumeText: resumeText,
      isResume: isResume,
    ));
  }

  void _startAndDeliverRevivedWorker({
    required OrchestratorMemberView member,
    OrchestratorBoardMessage? wakeMessage,
    String? resumeText,
    bool isResume = false,
  }) {
    AgentThread? thread;
    var startEndSeq = 0;
    String? sentTurnId;
    var deferredForLoad = false;
    try {
      SessionTools.evictIdleRuntimes(workspace, reserveSlots: 1);
      thread = _reviveWorkerThread(member);
      if (thread == null || !thread.isOpen || thread.session.isDisposed) {
        _releaseReviveSlot(member.name);
        return;
      }
      _activeReviveThread[member.name] = thread;
      final session = thread.session;
      if (isResume) {
        if (!_canDeliverNow(session)) {
          _deferredWorkerResumes[member.name] = (text: resumeText);
          if (wakeMessage != null) {
            (_deferredWorkerWakes[member.name] ??= []).add(wakeMessage);
          }
          deferredForLoad =
              session.loadingHistory || session.pendingInteraction != null;
        } else {
          startEndSeq = session.lastTurnEndSeq;
          _reviveStartEndSeq[member.name] = startEndSeq;
          sentTurnId = _deliverResumeToWorker(session, member, resumeText);
          if (wakeMessage != null) {
            (_deferredWorkerWakes[member.name] ??= []).add(wakeMessage);
          }
        }
      } else if (wakeMessage != null) {
        if (!_canDeliverNow(session)) {
          (_deferredWorkerWakes[member.name] ??= []).add(wakeMessage);
          deferredForLoad =
              session.loadingHistory || session.pendingInteraction != null;
        } else {
          startEndSeq = session.lastTurnEndSeq;
          _reviveStartEndSeq[member.name] = startEndSeq;
          sentTurnId = _deliverBoardWakeToWorker(session, member, wakeMessage);
        }
      }
    } on Object {
      _releaseReviveSlot(member.name);
      rethrow;
    }

    if (!thread.isOpen || thread.session.isDisposed) {
      _releaseReviveSlot(member.name);
      return;
    }
    final session = thread.session;
    final turnCompletedSync =
        !deferredForLoad &&
        !session.isStreaming &&
        session.lastTurnEndSeq > startEndSeq;
    final sendRejected = sentTurnId == null && !deferredForLoad;
    if (turnCompletedSync || sendRejected) {
      _releaseReviveSlot(member.name);
    }
  }

  void _cancelReviveFor(String memberName) {
    _deferredWorkerWakes.remove(memberName);
    _deferredWorkerResumes.remove(memberName);
    _pendingRevives.removeWhere((e) => e.name == memberName);
    _releaseReviveSlot(memberName);
  }

  void _pruneDeadReviveSlots() {
    for (final activeName in List.of(_revivingWorkers)) {
      final activeThread =
          _activeReviveThread[activeName] ?? _workerThreads[activeName];
      if (activeThread == null ||
          !activeThread.isOpen ||
          activeThread.session.isDisposed) {
        _revivingWorkers.remove(activeName);
        _reviveStartEndSeq.remove(activeName);
        _activeReviveThread.remove(activeName);
      }
    }
  }

  void _releaseReviveSlot(String memberName) {
    final removed = _revivingWorkers.remove(memberName);
    _reviveStartEndSeq.remove(memberName);
    _activeReviveThread.remove(memberName);
    if (!removed && _pendingRevives.isEmpty) return;
    if (!_disposed && _pendingRevives.isNotEmpty) {
      scheduleMicrotask(_drainPendingRevives);
    } else if (!_disposed && _revivingWorkers.isEmpty) {
      _scheduleStallCheck();
    }
  }

  void _drainPendingRevives() {
    if (_disposed || _pendingRevives.isEmpty) return;
    final runtime = _runtime;
    if (runtime == null || runtime.snapshot.closed) {
      _pendingRevives.clear();
      return;
    }
    _pruneDeadReviveSlots();
    while (_pendingRevives.isNotEmpty &&
        _revivingWorkers.length < maxConcurrentRevives) {
      final entry = _pendingRevives.removeAt(0);
      if (_revivingWorkers.contains(entry.name)) {
        if (entry.isResume) {
          _deferredWorkerResumes[entry.name] = (text: entry.resumeText);
        }
        if (entry.wakeMessage case final msg?) {
          (_deferredWorkerWakes[entry.name] ??= []).add(msg);
        }
        continue;
      }
      final current =
          runtime.snapshot.memberByNameOrSession(entry.name) ?? entry.member;
      if (current.status == OrchestratorLiveStatus.killed) continue;
      if (!entry.isResume && current.paused) continue;
      final existing = _resolveLiveWorkerThread(
        current.name,
        current.sessionId,
      );
      if (existing != null && existing.isOpen && !existing.session.isDisposed) {
        if (entry.isResume) {
          if (!_canDeliverNow(existing.session)) {
            _deferredWorkerResumes[current.name] = (text: entry.resumeText);
          } else {
            _deliverResumeToWorker(existing.session, current, entry.resumeText);
          }
          if (entry.wakeMessage case final msg?) {
            (_deferredWorkerWakes[current.name] ??= []).add(msg);
          }
        } else if (entry.wakeMessage case final msg?) {
          if (existing.session.isStreaming ||
              !_canDeliverNow(existing.session)) {
            (_deferredWorkerWakes[current.name] ??= []).add(msg);
          } else {
            _deliverBoardWakeToWorker(existing.session, current, msg);
          }
        }
        continue;
      }
      _revivingWorkers.add(current.name);
      try {
        _startAndDeliverRevivedWorker(
          member: current,
          wakeMessage: entry.wakeMessage,
          resumeText: entry.resumeText,
          isResume: entry.isResume,
        );
      } on Object catch (error) {
        debugPrint(
          'Orchestrator queued revive(${current.name}) failed: $error',
        );
      }
    }
  }

  AgentThread? _findExistingThreadBySessionId(String? sessionId) {
    final sid = sessionId?.trim();
    if (sid == null || sid.isEmpty) return null;
    for (final thread in workspace.threads) {
      if (thread.id == sid ||
          thread.record?.id == sid ||
          (thread.isOpen && thread.session.sessionId == sid) ||
          SessionTools.idOf(thread) == sid) {
        return thread;
      }
    }
    return null;
  }

  AgentThread? _reviveWorkerThread(OrchestratorMemberView member) {
    if (member.adopted) {
      // Reuse the user's real existing conversation thread directly without
      // escalating permissions, hiding it from the sidebar, or spawning a
      // shadow worker.
      final existing = _findExistingThreadBySessionId(member.sessionId);
      if (existing != null) {
        final _ = existing.session;
        attachWorkerThread(
          member.name,
          existing,
          worktreePath: member.worktreePath,
        );
        return existing;
      }
      final project = _resolveProjectForMember(member);
      final resumableId = _isResumableSessionId(member.sessionId)
          ? member.sessionId!.trim()
          : null;
      if (project == null || resumableId == null) return null;
      final workerCwd =
          resolveOrchestratorMemberCwd(member, fallbackCwd: project.path) ??
          project.path;
      final restored = workspace.ensureOrchestratorWorkerThread(
        project,
        sessionId: resumableId,
        title: member.name,
        kernel: _findKernel(member.agent),
        model: member.model.isNotEmpty ? member.model : null,
        effort: member.effort.isNotEmpty ? member.effort : null,
        cwd: workerCwd,
        parentSessionId: _runtime?.sessionId ?? coordinatorSessionId,
        hideFromSidebar: false,
      );
      if (restored == null) return null;
      final _ = restored.session;
      attachWorkerThread(
        member.name,
        restored,
        worktreePath: member.worktreePath,
      );
      return restored;
    }

    final project = _resolveProjectForMember(member);
    if (project == null) return null;
    final workerCwd =
        resolveOrchestratorMemberCwd(member, fallbackCwd: project.path) ??
        project.path;
    final parentSid = _runtime?.sessionId ?? coordinatorSessionId;
    final resumableId = _isResumableSessionId(member.sessionId)
        ? member.sessionId!.trim()
        : null;

    final thread = workspace.startAgent(
      project,
      kernel: _findKernel(member.agent),
      cwd: workerCwd,
      resume: resumableId == null
          ? null
          : SessionRecord(
              id: resumableId,
              title: member.name,
              updatedAt: _clock(),
              cwd: workerCwd,
            ),
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
      workerName: member.name,
    );
    workspace.rename(thread, member.name);
    applyModelSelection(
      thread.session,
      agentId: member.agent,
      modelId: member.model.isNotEmpty ? member.model : null,
      effort: member.effort.isNotEmpty ? member.effort : null,
    );
    attachWorkerThread(member.name, thread, worktreePath: member.worktreePath);
    return thread;
  }

  AgentThread _spawnReplacementWorker({
    required OrchestratorMemberView member,
    required String targetAgent,
    required String targetModel,
    required String targetEffort,
    String? reason,
  }) {
    // Validate ALL preconditions BEFORE detaching or stopping the old worker
    // session so a missing project or startup error never orphans the live
    // worker or records a bogus model switch event.
    if (_disposed) {
      throw OrchestratorGateException(
        code: 'host_disposed',
        message:
            'Cannot replace worker "${member.name}": orchestrator host is '
            'disposed.',
      );
    }
    if (member.adopted) {
      throw OrchestratorGateException(
        code: 'adopted_member_no_replace',
        message:
            'Cannot replace adopted conversation "${member.name}" with a '
            'hidden worker session.',
      );
    }
    final project = _resolveProjectForMember(member);
    if (project == null) {
      throw OrchestratorGateException(
        code: 'no_project',
        message:
            'Cannot replace worker "${member.name}": no project is bound to '
            'this orchestration.',
        nextAction: 'Bind a project directory before switching worker models.',
      );
    }
    final workerCwd =
        resolveOrchestratorMemberCwd(member, fallbackCwd: project.path) ??
        project.path;
    final parentSid = _runtime?.sessionId ?? coordinatorSessionId;

    // Capture uncommitted diff summary read-only before starting replacement.
    final oldThread = _workerThreads[member.name];
    String? diffSummary;
    if (oldThread != null &&
        oldThread.isOpen &&
        !oldThread.session.isDisposed &&
        oldThread.session.fileChanges.isNotEmpty) {
      diffSummary = oldThread.session.fileChanges
          .map((c) => '${c.path} (+${c.added} -${c.removed})')
          .join('\n');
    }

    // Start the replacement worker BEFORE detaching/stopping `oldThread` so
    // any spawn exception leaves the existing worker intact.
    final replacement = workspace.startAgent(
      project,
      kernel: _findKernel(targetAgent),
      cwd: workerCwd,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
      workerName: member.name,
    );

    _cancelDoneIdleTimer(member.name);
    final detachedOld = _workerThreads.remove(member.name);
    final oldListener = _workerListeners.remove(member.name);
    _lastWorkerSummaries.remove(member.name);
    if (detachedOld != null) {
      // Unwatch `_Reports` BEFORE stopping oldThread so no duplicate failure
      // report races back to the coordinator.
      SessionTools.unwatchReports(detachedOld);
      if (detachedOld.isOpen && !detachedOld.session.isDisposed) {
        if (oldListener != null) {
          detachedOld.session.removeListener(oldListener);
        }
        _releaseWorkerThread(detachedOld, force: true);
      }
    }

    workspace.rename(replacement, member.name);
    applyModelSelection(
      replacement.session,
      agentId: targetAgent,
      modelId: targetModel.isNotEmpty ? targetModel : null,
      effort: targetEffort.isNotEmpty ? targetEffort : null,
    );
    attachWorkerThread(
      member.name,
      replacement,
      worktreePath: member.worktreePath,
    );

    final displayCwd = RemoteLocation.pathOf(workerCwd);
    final headSeq = _runtime?.snapshot.head ?? 0;
    final buf = StringBuffer()
      ..writeln(
        reason != null && reason.isNotEmpty
            ? 'Handover for "${member.name}" ($reason). Continue unfinished work in $displayCwd without repeating completed edits.'
            : 'Model switched for "${member.name}". Continue your work in $displayCwd without repeating completed edits.',
      );
    if (member.brief.isNotEmpty) {
      buf.writeln('Original task: ${member.brief}');
    }
    if (headSeq > 0) {
      buf.writeln(
        'Board head is #$headSeq — call `board_read()` for shared context.',
      );
    }
    if (diffSummary != null && diffSummary.isNotEmpty) {
      buf
        ..writeln('Existing uncommitted edits:')
        ..writeln(diffSummary);
    }

    final safeParent = parentSid?.replaceAll('"', "'");
    replacement.session.send(
      ComposerMessage(
        text:
            '<agent-message from="$orchestratorCoordinatorName"'
            '${safeParent == null || safeParent.isEmpty ? '' : ' session="$safeParent"'}>'
            '${buf.toString().trim()}</agent-message>',
      ),
      now: true,
      notes: [
        '<system-reminder>$orchestratorInternalSessionMarker'
            'You are "${member.name}" continuing after a model switch/handover. '
            '${member.filesOwned.isNotEmpty ? 'Owned files: ${member.filesOwned.join(', ')}. ' : ''}'
            'Coordinate via `board_post` (`@指挥官 [done] <summary>` when finished) and `board_read`. '
            'You are in an unattended full-permission background session; never ask the user questions.'
            '</system-reminder>',
      ],
    );

    return replacement;
  }

  void _syncWorkerSessionId(
    String memberName,
    AgentThread thread, {
    String? worktreePath,
  }) {
    final runtime = _runtime;
    if (runtime == null) return;
    final rawSid = thread.session.sessionId ?? thread.id;
    final sid = (rawSid != null && rawSid.isNotEmpty)
        ? rawSid
        : SessionTools.idOf(thread);
    final member = runtime.snapshot.memberByNameOrSession(memberName);
    final isAdopted =
        _adoptedMemberNames.contains(memberName) ||
        _adoptedThreads.contains(thread) ||
        (member?.adopted ?? false);
    if (isAdopted && !runtime.isScopeActive) {
      return;
    }
    if (!isAdopted) {
      workspace.markOrchestratorWorkerSession(sid);
    }
    final parentSid = runtime.sessionId ?? coordinatorSessionId;
    if (parentSid != null && parentSid.isNotEmpty) {
      workspace.recordOrchestratorParentSession(sid, parentSid);
    }
    runtime.updateMemberSessionId(memberName, sid, worktreePath: worktreePath);
  }

  void _ensureCoordinatorListener(AgentThread coordinator) {
    if (identical(_coordinatorBoundThread, coordinator) &&
        _coordinatorListener != null) {
      return;
    }
    if (_coordinatorBoundThread case final old? when old.isOpen) {
      if (_coordinatorListener case final listener?) {
        old.session.removeListener(listener);
      }
    }
    _coordinatorBoundThread = coordinator;
    _coordinatorWasStreaming =
        coordinator.isOpen && coordinator.session.isStreaming;

    if (coordinator.isOpen &&
        !coordinator.session.isDisposed &&
        !_coordinatorWasStreaming) {
      final detected = detectCoordinatorBlock(
        coordinator.session,
        now: _clock(),
        suppressedErrorId: _suppressedCoordinatorErrorId,
      );
      if (detected != null) {
        _runtime?.setCoordinatorBlock(detected.block);
        _stallTimer?.cancel();
        _stallTimer = null;
      }
    }

    void listener() {
      if (_disposed ||
          _inCoordinatorListener ||
          _resumingCoordinator ||
          !coordinator.isOpen ||
          coordinator.session.isDisposed) {
        return;
      }
      _inCoordinatorListener = true;
      try {
        final session = coordinator.session;
        final isStreaming = session.isStreaming;
        final wasStreaming = _coordinatorWasStreaming;
        _coordinatorWasStreaming = isStreaming;

        if (isStreaming) {
          if (_clearDeliveringWake()) {
            _runtime?.notifyLiveChanged(structural: true);
          }
          _stallTimer?.cancel();
          _stallTimer = null;
          if (!wasStreaming) {
            _suppressedCoordinatorErrorId = null;
            _runtime?.clearCoordinatorBlock();
          }
          return;
        }

        if (_deliveringCoordinatorWake &&
            session.lastTurnEndSeq > (_deliveringCoordinatorWakeEndSeq ?? -1)) {
          _clearDeliveringWake();
          _runtime?.notifyLiveChanged(structural: true);
        }

        var clearedOnModelSwitch = false;
        if (wasStreaming) {
          final detected = detectCoordinatorBlock(session, now: _clock());
          if (detected != null) {
            _runtime?.setCoordinatorBlock(detected.block);
            _stallTimer?.cancel();
            _stallTimer = null;
            return;
          }
          _suppressedCoordinatorErrorId = null;
          _runtime?.clearCoordinatorBlock();
        } else {
          final existingBlock = _runtime?.coordinatorBlock;
          if (existingBlock != null) {
            final currentModel = session.models?.selected.id;
            final modelSwitched =
                currentModel != null &&
                existingBlock.modelId != null &&
                currentModel != existingBlock.modelId;
            final userSentMessage =
                session.itemCount > 0 &&
                session.itemAt(session.itemCount - 1) is UserMessageItem;
            if (modelSwitched || userSentMessage) {
              final detected = detectCoordinatorBlock(session, now: _clock());
              if (detected != null) {
                _suppressedCoordinatorErrorId = detected.errorId;
              }
              _runtime?.clearCoordinatorBlock();
              clearedOnModelSwitch = modelSwitched;
            } else {
              _stallTimer?.cancel();
              _stallTimer = null;
              return;
            }
          } else {
            final detected = detectCoordinatorBlock(
              session,
              now: _clock(),
              suppressedErrorId: _suppressedCoordinatorErrorId,
            );
            if (detected != null) {
              _runtime?.setCoordinatorBlock(detected.block);
              _stallTimer?.cancel();
              _stallTimer = null;
              return;
            }
          }
        }

        if (_pendingCoordinatorWakes.isNotEmpty) {
          scheduleMicrotask(_flushCoordinatorWakes);
        }
        if (wasStreaming || clearedOnModelSwitch || _stallTimer == null) {
          _scheduleStallCheck();
        }
      } finally {
        _inCoordinatorListener = false;
      }
    }

    _coordinatorListener = listener;
    if (coordinator.isOpen) {
      coordinator.session.addListener(listener);
    }
  }

  bool _deliverWakeToCoordinator(
    ChatSession session,
    ({String from, String message, int? seq}) payload,
  ) {
    final safeFrom = payload.from.replaceAll('"', "'");
    final prefix = payload.seq != null ? 'Board #${payload.seq}: ' : '';
    final reminder = _runtime?.buildCoordinatorReminder();
    final turnId = session.send(
      ComposerMessage(
        text:
            '<agent-message from="$safeFrom">$prefix${payload.message}</agent-message>',
      ),
      now: true,
      notes: [?reminder],
    );
    if (turnId != null) {
      if (payload.from != 'watchdog' && payload.seq != null) {
        _runtime?.markCoordinatorDelivered([payload.seq!]);
      }
      return true;
    }
    return false;
  }

  bool _deliverCoordinatorBatch(
    ChatSession session,
    List<({String from, String message, int? seq})> payloads,
  ) {
    if (payloads.isEmpty) return false;
    if (payloads.length == 1) {
      return _deliverWakeToCoordinator(session, payloads.single);
    }
    final uniqueSenders = <String>[];
    for (final item in payloads) {
      if (!uniqueSenders.contains(item.from)) {
        uniqueSenders.add(item.from);
      }
    }
    final singleSender = uniqueSenders.length == 1;
    final fromLabel = singleSender
        ? uniqueSenders.single
        : uniqueSenders.join(', ');
    final safeFrom = fromLabel.replaceAll('"', "'");
    final body = [
      for (final item in payloads)
        if (singleSender)
          '${item.seq != null ? 'Board #${item.seq}: ' : ''}${item.message}'
        else
          '${item.seq != null ? 'Board #${item.seq} (${item.from}): ' : '${item.from}: '}${item.message}',
    ].join('\n\n');
    final reminder = _runtime?.buildCoordinatorReminder();
    final turnId = session.send(
      ComposerMessage(
        text: '<agent-message from="$safeFrom">$body</agent-message>',
      ),
      now: true,
      notes: [?reminder],
    );
    if (turnId != null) {
      final deliveredSeqs = [
        for (final item in payloads)
          if (item.from != 'watchdog' && item.seq != null) item.seq!,
      ];
      if (deliveredSeqs.isNotEmpty) {
        _runtime?.markCoordinatorDelivered(deliveredSeqs);
      }
      return true;
    }
    return false;
  }

  void _flushCoordinatorWakes() {
    if (_disposed || _pendingCoordinatorWakes.isEmpty) return;
    if (_runtime?.snapshot.coordinatorPaused ?? false) {
      _pendingCoordinatorWakes.clear();
      _clearDeliveringWake();
      _runtime?.notifyLiveChanged(structural: true);
      return;
    }
    if (_runtime?.coordinatorBlock != null) return;
    final coord = _coordinatorBoundThread ?? _coordinatorThread();
    if (coord == null || coord.archived) {
      _pendingCoordinatorWakes.clear();
      _clearDeliveringWake();
      _runtime?.notifyLiveChanged(structural: true);
      return;
    }
    if (!coord.isOpen || coord.session.isDisposed) return;
    final session = coord.session;
    if (session.isStreaming || !_canDeliverNow(session)) return;
    final snap = _runtime?.snapshot;
    final coordRead =
        _runtime?.lastReadSeqFor(orchestratorCoordinatorName) ?? 0;
    final ready = <({String from, String message, int? seq})>[];
    final seen = <(String, int)>{};
    while (_pendingCoordinatorWakes.isNotEmpty) {
      final next = _pendingCoordinatorWakes.removeAt(0);
      final sender = isOrchestratorSystemName(next.from)
          ? null
          : snap?.memberByNameOrSession(next.from);
      if (sender != null && sender.status == OrchestratorLiveStatus.killed) {
        continue;
      }
      if (next.from != 'watchdog' && next.seq != null) {
        if (next.seq! <= coordRead) continue;
        if (!seen.add((next.from, next.seq!))) continue;
      }
      ready.add(next);
    }
    if (ready.isEmpty) {
      _clearDeliveringWake();
      _runtime?.notifyLiveChanged(structural: true);
      return;
    }
    final startEndSeq = session.lastTurnEndSeq;
    _deliveringCoordinatorWake = true;
    _deliveringCoordinatorWakeEndSeq = startEndSeq;
    final sent = _deliverCoordinatorBatch(session, ready);
    if (!sent || session.isStreaming || session.lastTurnEndSeq > startEndSeq) {
      _clearDeliveringWake();
      if (!sent) _runtime?.notifyLiveChanged(structural: true);
    }
  }

  bool _isCoordinatorStreaming() {
    final coord = _coordinatorThread();
    if (coord == null || !coord.isOpen || coord.session.isDisposed) {
      return false;
    }
    return coord.session.isStreaming;
  }

  void _scheduleStallCheck() {
    _stallTimer?.cancel();
    _stallTimer = null;
    if (_disposed || _pendingCoordinatorWakes.isNotEmpty) return;
    final runtime = _runtime;
    if (runtime == null || !runtime.isScopeActive) return;
    final snap = runtime.snapshot;
    if (snap.closed ||
        snap.coordinatorPaused ||
        snap.coordinatorBlock != null ||
        snap.members.isEmpty ||
        snap.activeMemberCount == 0) {
      return;
    }
    if (snap.runningCount > 0 ||
        _isCoordinatorStreaming() ||
        _revivingWorkers.isNotEmpty ||
        _pendingRevives.isNotEmpty) {
      return;
    }
    if (_stallAlertHead == snap.head &&
        _stallAlertCountForHead >= maxStallAlertsPerHead) {
      return;
    }
    _stallTimer = Timer(stallDelay, _evaluateStall);
  }

  void _evaluateStall() {
    _stallTimer = null;
    if (_disposed || _pendingCoordinatorWakes.isNotEmpty) return;
    final runtime = _runtime;
    if (runtime == null || !runtime.isScopeActive) return;
    final snap = runtime.snapshot;
    if (snap.closed ||
        snap.coordinatorPaused ||
        snap.coordinatorBlock != null ||
        snap.members.isEmpty ||
        snap.activeMemberCount == 0) {
      return;
    }
    if (snap.runningCount > 0 ||
        _isCoordinatorStreaming() ||
        _revivingWorkers.isNotEmpty ||
        _pendingRevives.isNotEmpty) {
      return;
    }
    if (_stallAlertHead != snap.head) {
      _stallAlertHead = snap.head;
      _stallAlertCountForHead = 0;
      _singleAlertSignatures.clear();
    }
    if (_stallAlertCountForHead >= maxStallAlertsPerHead) {
      return;
    }

    final diagnosis = _diagnoseStall(runtime, snap);
    if (diagnosis == null) {
      // Every active worker posted `[done]`, there are no unread messages or
      // errors, and the coordinator already finished its review turn — close
      // the board silently instead of appending a noisy watchdog turn.
      if (_allActiveWorkersDone(snap)) {
        unawaited(runtime.closeCompletedBoardSilently());
      }
      return;
    }
    if (diagnosis.singleAlertKey case final key?
        when !_singleAlertSignatures.add(key)) {
      return;
    }

    _stallAlertCountForHead++;
    final alert = OrchestratorStallAlert(
      seq: snap.head,
      reason: diagnosis.reason,
      targetName: diagnosis.targetName,
      createdAt: _clock(),
    );
    runtime.recordStallAlert(alert);

    unawaited(
      wakeCoordinator(
        from: 'watchdog',
        message:
            '[Stall Watchdog #${snap.head}] ${diagnosis.reason}. '
            'Inspect via `board_read(status: true)`, nudge/switch/kill stuck '
            'workers, or post `[done]` to close.',
        seq: snap.head,
      ),
    );
  }

  static bool _allActiveWorkersDone(OrchestratorSnapshot snap) {
    var hasActive = false;
    for (final m in snap.members) {
      if (m.status == OrchestratorLiveStatus.killed) continue;
      hasActive = true;
      if (!m.taskDone) return false;
    }
    return hasActive;
  }

  static ({String reason, String? targetName, String? singleAlertKey})?
  _diagnoseStall(OrchestratorRuntime runtime, OrchestratorSnapshot snap) {
    // (a) Unread posts for coordinator.
    final coordRead = runtime.lastReadSeqFor(orchestratorCoordinatorName);
    final killedNames = {
      for (final m in snap.members)
        if (m.status == OrchestratorLiveStatus.killed) m.name,
    };
    OrchestratorBoardMessage? latestUnreadForCoord;
    for (final msg in snap.messages) {
      if (msg.seq > coordRead &&
          isOrchestratorMessageUnreadFor(
            msg,
            orchestratorCoordinatorName,
            killedMembers: killedNames,
          )) {
        latestUnreadForCoord = msg;
      }
    }
    if (latestUnreadForCoord != null) {
      return (
        reason:
            'Unread board post #${latestUnreadForCoord.seq} from '
            '"${latestUnreadForCoord.from}" awaiting coordinator review',
        targetName: latestUnreadForCoord.from,
        singleAlertKey: null,
      );
    }

    // (b) Member error / quota failure or unanswered @mention (ignoring paused
    // and members currently waiting on the user).
    for (final m in snap.members) {
      if (m.status == OrchestratorLiveStatus.killed ||
          m.paused ||
          m.waitingOnUser) {
        continue;
      }
      final failure = m.failure;
      if (failure != null && failure.isNotEmpty) {
        final isAuth = authFailurePattern.hasMatch(failure);
        final isQuota = !isAuth && m.failureIsQuota;
        return (
          reason: isAuth
              ? 'Worker "${m.name}" requires manual sign-in: $failure'
              : isQuota
              ? 'Worker "${m.name}" hit quota/rate limit: $failure'
              : 'Worker "${m.name}" stopped with error: $failure',
          targetName: m.name,
          singleAlertKey: (isAuth || isQuota)
              ? '${isAuth ? 'auth' : 'quota'}:${m.name}:$failure'
              : null,
        );
      }
    }

    for (var i = snap.messages.length - 1; i >= 0; i--) {
      final msg = snap.messages[i];
      final broadcastNames = (msg.isAll && !msg.isDone)
          ? (msg.broadcastTargets ??
                [
                  for (final m in snap.members)
                    if (m.status != OrchestratorLiveStatus.killed &&
                        m.status != OrchestratorLiveStatus.stopped &&
                        !m.paused &&
                        !m.taskDone &&
                        m.name != msg.from)
                      m.name,
                ])
          : const <String>[];
      final targetSet = <String>{
        for (final name in msg.mentions)
          if (name != orchestratorCoordinatorName && name != msg.from) name,
        for (final name in broadcastNames)
          if (name != orchestratorCoordinatorName && name != msg.from) name,
      };
      for (final target in targetSet) {
        final member = snap.memberByNameOrSession(target);
        if (member != null &&
            !(msg.isBrief && member.adopted) &&
            member.status != OrchestratorLiveStatus.killed &&
            !member.paused &&
            !member.waitingOnUser &&
            !member.taskDone &&
            member.lastPostSeq < msg.seq) {
          return (
            reason:
                'Unanswered @${member.name} from "${msg.from}" (#${msg.seq}); '
                'worker is ${member.status.name}',
            targetName: member.name,
            singleAlertKey: null,
          );
        }
      }
    }

    // (c) All threads idle with unpaused unfinished tasks (excluding members
    // waiting on the user and adopted conversations that have not received any
    // non-brief board mention/broadcast assignment yet).
    bool hasAdoptedTaskAssignment(String memberName) {
      final lower = memberName.toLowerCase();
      for (final msg in snap.messages) {
        if (msg.isBrief || msg.isClose || msg.isDone) continue;
        if (msg.mentions.any((n) => n.toLowerCase() == lower)) return true;
        if (msg.isAll &&
            (msg.broadcastTargets?.any((n) => n.toLowerCase() == lower) ??
                false)) {
          return true;
        }
      }
      return false;
    }

    final unfinishedUnpaused = [
      for (final m in snap.members)
        if (m.status != OrchestratorLiveStatus.killed &&
            !m.paused &&
            !m.waitingOnUser &&
            !m.taskDone &&
            (!m.adopted || hasAdoptedTaskAssignment(m.name)))
          m.name,
    ];
    if (unfinishedUnpaused.isNotEmpty) {
      return (
        reason:
            'All threads idle while ${unfinishedUnpaused.length} worker(s) have not '
            'posted [done]: ${unfinishedUnpaused.join(', ')}',
        targetName: unfinishedUnpaused.first,
        singleAlertKey: null,
      );
    }

    // All active workers are either intentionally paused or already `[done]`
    // and reviewed by the coordinator — do not emit a stall watchdog wake.
    return null;
  }

  AgentThread? _resolveLiveWorkerThread(String name, String? sessionId) {
    if (_workerThreads[name] case final t? when t.isOpen) return t;
    final sid = sessionId?.trim();
    if (sid != null && sid.isNotEmpty) {
      for (final thread in workspace.threads) {
        if (!thread.isOpen) continue;
        if (thread.id == sid ||
            thread.session.sessionId == sid ||
            SessionTools.idOf(thread) == sid) {
          return thread;
        }
      }
    }
    return null;
  }

  AgentThread? _coordinatorThread() {
    final runtime = _runtime;
    if (runtime != null) {
      for (final thread in workspace.threads) {
        if (thread.isOpen &&
            identical(thread.session.orchestratorOrNull, runtime)) {
          return thread;
        }
      }
    }
    final liveSid = runtime?.sessionId;
    final targetId = (liveSid != null && liveSid.isNotEmpty)
        ? liveSid
        : coordinatorSessionId;
    if (targetId != null && targetId.isNotEmpty) {
      for (final thread in workspace.threads) {
        if (thread.id == targetId ||
            (thread.isOpen && thread.session.sessionId == targetId) ||
            SessionTools.idOf(thread) == targetId) {
          return thread;
        }
      }
    }
    final dir = _runtime?.cwd ?? cwd;
    if (dir != null && dir.trim().isNotEmpty) {
      final current = workspace.current;
      if (current != null && current.project.path == dir && !current.archived) {
        return current;
      }
      for (final thread in workspace.threads) {
        if (thread.project.path == dir &&
            !thread.archived &&
            !workspace.isOrchestratorWorkerThread(thread)) {
          return thread;
        }
      }
    }
    return workspace.current;
  }

  Project? _resolveProjectForMember(OrchestratorMemberView member) {
    final memberProjectPath = member.projectPath?.trim();
    if (memberProjectPath != null && memberProjectPath.isNotEmpty) {
      return workspace.projectAt(memberProjectPath);
    }
    return _resolveProject();
  }

  Project? _resolveProject() {
    final coord = _coordinatorThread();
    if (coord != null) return coord.project;
    final dir = _runtime?.cwd ?? cwd;
    if (dir != null && dir.trim().isNotEmpty) {
      return workspace.projectAt(dir);
    }
    return workspace.current?.project;
  }

  KernelDescriptor? _findKernel(String agentId) {
    final canonical = canonicalOrchestratorAgentId(agentId);
    for (final kernel in workspace.kernels) {
      if (canonicalOrchestratorAgentId(kernel.id) == canonical ||
          kernel.id.toLowerCase() == agentId.toLowerCase()) {
        return kernel;
      }
    }
    final manager = pluginManager ?? KernelPluginManager.current;
    if (manager?.findByKernelId(agentId) case final plugin?) {
      for (final kernel in workspace.kernels) {
        if (kernel.id == plugin.id) return kernel;
      }
    }
    return null;
  }

  static bool _isResumableSessionId(String? sessionId) {
    final id = sessionId?.trim() ?? '';
    if (id.isEmpty) return false;
    return !id.startsWith('new-') &&
        !id.startsWith('orch-worker-') &&
        !id.startsWith('detached-') &&
        !id.startsWith('sim-') &&
        !RegExp(r'^t\d+$').hasMatch(id);
  }

  static String _stripPluginPrefix(String rawModel, String agentId) {
    final ref = parsePluginModelRef(rawModel.trim());
    if (ref != null &&
        canonicalOrchestratorAgentId(ref.pluginId) ==
            canonicalOrchestratorAgentId(agentId)) {
      return ref.modelId == pluginDefaultModelId ? '' : ref.modelId;
    }
    return rawModel.trim();
  }
}
