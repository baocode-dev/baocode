import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../bots/bot_tools.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/composer/composer_embeds.dart'
    show sessionReferenceText, sessionReferencesIn;
import '../ide/git/git_checkout.dart' show ideSanitizeBranchName;
import '../ide/git/git_model.dart' show ideWorktreeOf;
import '../ide/git/git_service.dart';
import '../kernel/agent_kernel.dart'
    show KernelChoiceKind, KernelDescriptor, SessionRecord;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/kernel_types.dart';
import '../kernel/plugins/plugin_model_ref.dart'
    show parsePluginGroupId, parsePluginModelRef;
import '../models/model_provider.dart' show parseModelRef;
import '../orchestrator/orchestrator_board.dart'
    show
        canonicalOrchestratorAgentId,
        formatOrchestratorShortModel,
        orchestratorRateLimitPattern;
import '../platform/event_log.dart';
import '../platform/memory_pressure.dart';
import '../remote/project_host.dart';
import '../remote/remote_location.dart';
import '../remote/remote_services.dart' show remoteGitService;
import '../remote/ssh_host.dart' show SshHost;
import '../usage/usage_ledger.dart';
import 'agent_work_path.dart';
import 'chat_branch_bar.dart' show ideNewWorktreePath;
import 'orchestrator_session_bridge.dart';
import 'session_file_locks.dart';
import 'workspace.dart';

/// Whether a project's agents may see the user's other conversations and
/// write to them (#934): the `chat.sessionTools` setting, off unless set.
/// Read as an agent starts: one started before has the tools as it had.
abstract final class SessionToolsSetting {
  static const settingKey = 'chat.sessionTools';

  /// Written when off; on, the setting is left out.
  static const off = false;

  /// On unless set to false.
  static bool enabled(Object? setting) => setting != false;

  /// The setting as it is now; main() points it at settings.json.
  static bool Function() current = () => true;
}

/// The bots, as the session tools see them: a bot looking after the user's
/// agents has the tools as a project's agent does, but for what it is told
/// of those it hands work to, which its own rules decide.
abstract interface class SessionToolsBots {
  /// The name of the bot working in [cwd]; null for none.
  String? botNameAt(String cwd);

  /// The bot in [cwd] handed [thread] work: told of it as its rules say.
  void handed(String cwd, AgentThread thread);

  /// Those the bot in [cwd] handed work to.
  Set<AgentThread> handedBy(String cwd);

  /// What the bot in [cwd] is told of one it handed work to, for the
  /// tools' answers.
  String toldOf(String cwd);
}

/// The tools an agent coordinating others has (`mcp__baocode__session_*`),
/// with [SessionToolsSetting] on: the user's conversations listed, read
/// (without waking them), started, written to (one with no process
/// resumed as it was, one at work given it in its queue), stopped and
/// waited on, and the files each edited listed. Each the agent started or
/// wrote to reports back to it by itself ([_Reports]). The bots that look
/// after the user's agents have them too ([SessionToolsBots]).
abstract final class SessionTools {
  static const names = [
    'session_list',
    'session_read',
    'session_new',
    'session_send',
    'session_models',
    'session_wait',
    'session_stop',
    'session_rename',
    'session_changes',
    'session_merge',
  ];

  /// What the agent is told of them, as the server's instructions.
  static const _feature = 'sessions';

  static const _instructions =
      "Coordinating the user's other agent conversations, when they ask "
      'you to (session_* tools): session_new (coordinator-only) starts a '
      'temporary collaborated sub-conversation; for non-bot main sessions '
      'with the orchestrator bridge wired (unless Orchestrator Mode was '
      'explicitly exited), it activates a shared board (board_post / '
      'board_read / orchestrator_control / files_owned; end your turn after '
      'spawning and wait for @指挥官 wakeups). In regular mode, use '
      'session_new when the user asks for delegation or parallel work '
      'genuinely helps; in Orchestrator/Swarm Mode, delegate substantive '
      'tasks (even a single task) to workers by default — spawning via '
      'session_new or continuing an existing worker via board_post — unless '
      'the user asks you to handle it directly. session_list, session_read, '
      'session_stop, session_rename, and session_changes also inspect and '
      'coordinate existing sidebar conversations directly (those report back '
      'automatically once done, failed, or waiting on the user). Only the '
      'user answers what a sidebar conversation waits on them for. '
      'session_merge (coordinator-only) merges a finished worktree branch '
      'back into the current branch. session_models lists available agents, '
      'models, and efforts.';

  static const _botInstructions =
      "Coordinating the user's other agent conversations, when they ask "
      'you to (session_* tools): session_new starts one on a task, in a '
      'project of theirs (worktree: on a branch of its own, for work beside '
      'others in one repository); session_send hands one more work; '
      'session_merge merges a finished worktree branch back into the current '
      'branch. Each you start or write to reports back by itself, in a '
      'message to you, once it is done, fails or waits on the user, with its '
      'whole reply: hand out the work, go on with your own, and take up each '
      'report as it comes rather than waiting (session_wait only when there '
      'is nothing else to do). Only the user answers what one waits on them '
      'for: tell them. session_read inspects another conversation (including '
      '[Session <id>: ...] references in user messages) without waking it; '
      'session_changes lists the files one edited, to check its work; '
      "session_rename updates a conversation's title without waking or "
      'interrupting it; session_models, the models one can be on, as the user '
      'picks them.';

  static const _orchestratorInstructions =
      'BaoCode Orchestrator Mode (Swarm) is active for this workspace: act as '
      'coordinator and hand substantive tasks (even a single task) to workers '
      'by default — spawning new workers via session_new (coordinator-only; '
      'use worktree when branch isolation helps, optional, and clean up '
      'temporary worktrees after merging) or waking existing '
      'workers via board_post — so the main chat stays '
      'unblocked; handle directly for quick Q&A, tiny edits, or when the user '
      'asks you to do it yourself. Use '
      'session_models to inspect available agents/models/efforts, '
      'session_merge (coordinator-only) to merge finished worktree branches, '
      'and session_read/session_changes to inspect workers passively. '
      'In Orchestrator Mode, workers do NOT send automatic full-reply '
      'completion reports — coordination flows exclusively through the shared '
      'board via board_post (@指挥官 / @name / @all, prefixing [done] when '
      'finished). After spawning workers via session_new, end your turn and '
      'wait for automatic @指挥官 board wakeups rather than polling '
      'board_read or calling session_wait in a loop.';

  /// What was sent lately, by whom to whom: the same task not sent twice.
  static final Map<(String?, String), (String, DateTime)> _sent = {};

  /// Delay before an idle background `session_new` conversation with no
  /// attached UI view (`hasView == false`) automatically releases its kernel
  /// runtime to reclaim memory and MCP child processes (overridable in tests).
  @visibleForTesting
  static Duration backgroundIdleReleaseDelay = const Duration(seconds: 60);

  /// Soft cap on live (non-idle, non-failed) background kernel runtimes
  /// before spawning/waking another session triggers LRU eviction of the
  /// oldest idle background runtimes.
  @visibleForTesting
  static int maxLiveBackgroundSessions = 12;

  /// Releases the least-recently-used idle background runtimes when the live
  /// background runtime count would exceed [maxLiveBackgroundSessions] or the
  /// system reports memory/commit pressure via [MemoryPressure.read].
  ///
  /// Never evicts sessions that have an attached UI view (`hasView`), are
  /// actively streaming, wait on user interaction, or have unheld queued turns.
  static int evictIdleRuntimes(
    Workspace workspace, {
    AgentThread? exclude,
    int reserveSlots = 1,
  }) {
    final pressure = MemoryPressure.read();
    final underPressure = pressure?.isUnderPressure() ?? false;
    final liveBackground = <AgentThread>[];
    final idleCandidates = <AgentThread>[];
    for (final thread in workspace.threads) {
      if (identical(thread, exclude) ||
          thread.archived ||
          !thread.isOpen ||
          thread.session.isDisposed) {
        continue;
      }
      final session = thread.session;
      if (session.hasView) continue;
      final health = session.health.status;
      if (health == KernelHealthStatus.idle ||
          health == KernelHealthStatus.failed) {
        continue;
      }
      liveBackground.add(thread);
      final state = _stateOf(thread);
      final busyOrBlocked =
          health == KernelHealthStatus.starting ||
          session.loadingHistory ||
          session.isStreaming ||
          session.pendingInteraction != null ||
          session.queued.any((entry) => !entry.$2.held) ||
          state == _State.running ||
          state == _State.sent ||
          state == _State.waiting;
      if (!busyOrBlocked) {
        idleCandidates.add(thread);
      }
    }
    final targetCap = underPressure
        ? math.max(1, maxLiveBackgroundSessions ~/ 2)
        : maxLiveBackgroundSessions;
    final excess = liveBackground.length + reserveSlots - targetCap;
    if (excess <= 0 && !underPressure) return 0;
    final toEvictCount = underPressure
        ? idleCandidates.length
        : math.min(excess, idleCandidates.length);
    if (toEvictCount <= 0) return 0;
    final reports = _reports;
    idleCandidates.sort((a, b) {
      final ta = reports?.lastActiveAtOf(a) ?? _epoch;
      final tb = reports?.lastActiveAtOf(b) ?? _epoch;
      return ta.compareTo(tb);
    });
    var evicted = 0;
    var skipped = 0;
    for (var i = 0; i < toEvictCount; i++) {
      final target = idleCandidates[i];
      final targetSession = target.session;
      final targetHealth = targetSession.health.status;
      if (targetSession.isDisposed ||
          targetSession.hasView ||
          targetSession.isStreaming ||
          targetSession.loadingHistory ||
          targetSession.pendingInteraction != null ||
          targetHealth == KernelHealthStatus.idle ||
          targetHealth == KernelHealthStatus.failed ||
          targetHealth == KernelHealthStatus.starting) {
        skipped++;
        continue;
      }
      targetSession.release();
      evicted++;
    }
    if (evicted > 0 || skipped > 0) {
      EventLog.current?.record(
        underPressure ? 'mem' : 'session',
        underPressure
            ? 'pressure_evict evicted=$evicted skipped=$skipped '
                  'live=${liveBackground.length} cap=$targetCap $pressure'
            : 'lru_evict evicted=$evicted skipped=$skipped '
                  'live=${liveBackground.length} cap=$targetCap',
      );
    }
    return evicted;
  }

  static final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(0);

  /// Worktrees created via `session_new`, by thread, for `session_merge`.
  static final Map<AgentThread, ({String path, String branch})> _worktrees =
      Map.identity();

  /// Returns the recorded git worktree `(path, branch)` created for [thread],
  /// or `null` if [thread] was not spawned in a worktree.
  static ({String path, String branch})? worktreeOf(AgentThread thread) =>
      _worktrees[thread];

  /// Plain-mode `files_owned` write locks held by non-orchestrator sessions
  /// started via `session_new`.
  static final SessionFileLocks _fileLocks = SessionFileLocks();

  /// Queued message ids frozen specifically by `session_stop(pause: true)` so
  /// a subsequent `session_send` resumes only those without hijacking manual
  /// user-held prompts.
  static final Map<AgentThread, Set<String>> _pausedHeldIds = Map.identity();

  /// Monotonic counter incremented on every `session_stop(pause: true)` so an
  /// overlapping `session_send` aborts unfreezing instead of clobbering a newer
  /// pause.
  static final Map<AgentThread, int> _pauseEpoch = Map.identity();

  /// Unified pre-edit ownership check called from `ClaudeCodeKernel._hookCallback`.
  ///
  /// Checks active orchestrator `files_owned` locks first (preserving board
  /// guidance for orchestrator workers), cross-boundary active orchestrator
  /// locks for plain sessions in the same working root, and finally plain-mode
  /// locks in [_fileLocks].
  static String? validateFileEdit({
    required String sessionId,
    required String filePath,
    String? cwd,
  }) {
    final bridge = orchestratorBridge;
    final orchConflict = bridge?.validateFileEdit(
      workerSessionId: sessionId,
      filePath: filePath,
    );
    if (orchConflict != null && orchConflict.trim().isNotEmpty) {
      return orchConflict.trim();
    }
    if (bridge != null &&
        cwd != null &&
        cwd.trim().isNotEmpty &&
        !bridge.isOrchestratorMember(sessionId)) {
      final crossOrchConflict = bridge.validateOwnershipClaim(
        cwd: cwd,
        filesOwned: [filePath],
        isEditCheck: true,
      );
      if (crossOrchConflict != null && crossOrchConflict.trim().isNotEmpty) {
        return crossOrchConflict.trim();
      }
    }
    final plainConflict = _fileLocks.validateEdit(
      sessionId: sessionId,
      filePath: filePath,
      cwd: cwd,
    );
    if (plainConflict != null && plainConflict.trim().isNotEmpty) {
      return plainConflict.trim();
    }
    return null;
  }

  /// Checks whether [filesOwned] under [rootPath] conflicts with any active
  /// plain-mode lock or in-flight reservation (used by orchestrator spawn
  /// paths for bidirectional write-lock enforcement).
  static String? checkPlainLockConflict({
    required Iterable<String> filesOwned,
    required String rootPath,
  }) => _fileLocks.checkConflict(filesOwned: filesOwned, rootPath: rootPath);

  /// Shared fail-fast validation for `session_new` `agent` / `model` /
  /// `@plugin:<id>/<model>` inputs before activating an implicit board,
  /// reserving locks, or creating a worktree.
  static void validateRequestedModelForSpawn({
    String? requestedAgent,
    String? requestedModel,
    required List<OrchestratorAgentModels> catalog,
    required Iterable<String> availableKernelIds,
    List<KernelOption> callerOptions = const [],
  }) {
    final trimmedAgent = requestedAgent?.trim() ?? '';
    final trimmedModel = requestedModel?.trim() ?? '';
    final explicitPlugin = trimmedModel.isEmpty
        ? null
        : parsePluginModelRef(trimmedModel);

    bool isAgentAvailable(String canonAgentId) {
      for (final kid in availableKernelIds) {
        if (canonicalOrchestratorAgentId(kid) == canonAgentId) return true;
      }
      return catalog.any(
        (a) =>
            a.available &&
            canonicalOrchestratorAgentId(a.agentId) == canonAgentId,
      );
    }

    if (trimmedAgent.isNotEmpty) {
      final canon = canonicalOrchestratorAgentId(trimmedAgent);
      if ((catalog.isNotEmpty || availableKernelIds.isNotEmpty) &&
          !isAgentAvailable(canon)) {
        throw ArgumentError('Unknown or unavailable agent "$trimmedAgent".');
      }
      if (trimmedModel.isNotEmpty) {
        if (explicitPlugin != null &&
            canonicalOrchestratorAgentId(explicitPlugin.pluginId) != canon) {
          throw ArgumentError(
            'Model "$trimmedModel" belongs to plugin '
            '"${explicitPlugin.pluginId}", not agent "$trimmedAgent".',
          );
        }
        final agentCatalog = catalog
            .where((a) => canonicalOrchestratorAgentId(a.agentId) == canon)
            .firstOrNull;
        if (agentCatalog != null &&
            agentCatalog.available &&
            agentCatalog.models.isNotEmpty) {
          if (!_catalogGroupHasModel(agentCatalog, trimmedModel)) {
            throw ArgumentError(
              'No model "$trimmedModel" for agent "$canon". '
              'The models: ${_formatCatalogGroupModels(agentCatalog)}',
            );
          }
        } else if (catalog.isEmpty && callerOptions.isNotEmpty) {
          _modelNamed(callerOptions, trimmedModel);
        }
      }
    } else if (explicitPlugin != null) {
      final pluginAgent = canonicalOrchestratorAgentId(explicitPlugin.pluginId);
      if (catalog.isNotEmpty && !isAgentAvailable(pluginAgent)) {
        throw ArgumentError(
          'Unknown or unavailable plugin agent '
          '"${explicitPlugin.pluginId}" for model "$trimmedModel".',
        );
      }
      final pluginCatalog = catalog
          .where((a) => canonicalOrchestratorAgentId(a.agentId) == pluginAgent)
          .firstOrNull;
      if (pluginCatalog != null &&
          pluginCatalog.available &&
          pluginCatalog.models.isNotEmpty &&
          !_catalogGroupHasModel(pluginCatalog, trimmedModel)) {
        throw ArgumentError(
          'No model "$trimmedModel" for agent "$pluginAgent". '
          'The models: ${_formatCatalogGroupModels(pluginCatalog)}',
        );
      }
    } else if (trimmedModel.isNotEmpty) {
      if (catalog.isNotEmpty) {
        if (!_catalogHasModel(catalog, trimmedModel) &&
            _optionNamedOrNull(callerOptions, trimmedModel) == null) {
          throw ArgumentError(
            'No model "$trimmedModel". The models: '
            '${_formatAvailableModels(catalog, callerOptions)}',
          );
        }
      } else if (callerOptions.isNotEmpty) {
        _modelNamed(callerOptions, trimmedModel);
      }
    }
  }

  /// Releases any plain-mode write lock held by [thread].
  static bool releaseFileLock(AgentThread thread) => _fileLocks.release(thread);

  /// Active plain-mode file lock table (exposed for unit tests).
  @visibleForTesting
  static SessionFileLocks get fileLocksForTesting => _fileLocks;

  /// Per-plan abort cleanups registered by the orchestrator bridge so failed
  /// `session_new` calls release in-flight name/`files_owned` reservations.
  static final Map<OrchestratorSpawnPlan, void Function()> _spawnCleanups =
      Map.identity();

  /// Registers a cleanup callback invoked if `session_new` fails before
  /// [OrchestratorSessionBridge.onWorkerSpawned] completes.
  static void registerSpawnCleanup(
    OrchestratorSpawnPlan plan,
    void Function() cleanup,
  ) {
    _spawnCleanups[plan] = cleanup;
  }

  /// Removes (and optionally invokes when [run] is `true`) any abort cleanup
  /// registered for [plan].
  static void releaseSpawnCleanup(
    OrchestratorSpawnPlan plan, {
    bool run = false,
  }) {
    final cleanup = _spawnCleanups.remove(plan);
    if (run) cleanup?.call();
  }

  static const _resendAfter = Duration(minutes: 10);

  /// Minimum length required to resolve a session by a unique ID prefix.
  static const minShortPrefixLength = 8;

  /// A reply read whole: long enough for an agent's report.
  static const _whole = 20000;

  static Workspace? _workspace;

  static _Reports? _reports;

  static SessionToolsBots? _bots;

  /// Decoupled orchestrator runtime bridge wired by `OrchestratorTools`.
  static OrchestratorSessionBridge? orchestratorBridge;

  static void _onWorkerDirectMessage(String workerSessionId, String text) {
    orchestratorBridge?.onUserDirectMessageInWorker(
      workerSessionId: workerSessionId,
      text: text,
    );
  }

  static List<String> _referenceNotesOf(AgentThread sender, String text) {
    final workspace = _workspace;
    if (workspace == null) return const [];
    return referenceNotes(workspace, sender, text);
  }

  static bool _isSameOrchestrationThread(String? callerId, AgentThread thread) {
    final bridge = orchestratorBridge;
    if (bridge == null || callerId == null) return false;
    final tid = thread.id;
    if (tid != null && bridge.isSameOrchestration(callerId, tid)) {
      return true;
    }
    final fallbackId = BotTools.idOf(thread);
    if (fallbackId != tid && bridge.isSameOrchestration(callerId, fallbackId)) {
      return true;
    }
    return false;
  }

  static final _reminderTagPattern = RegExp(
    r'<\s*/?\s*system-reminder\b(?:[^>]*>)?',
    caseSensitive: false,
  );

  // C0 control characters (excluding \n and \t for multiline text) + DEL +
  // Unicode Bidi control characters (U+202A–U+202E, U+2066–U+2069).
  static final _unsafeControls = RegExp(
    r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]',
  );

  static final _singleLineWhitespace = RegExp(r'[\r\n\t]+');

  /// Neutralizes `<system-reminder>` / `</system-reminder >` tags, C0 control
  /// characters, and Unicode Bidi controls for multiline excerpt lines.
  /// Controls are stripped first so split tags (e.g. `</system-\u0000reminder>`)
  /// cannot evade tag neutralization.
  static String _escapeReminderMultiline(String value) => value
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_unsafeControls, '')
      .replaceAllMapped(
        _reminderTagPattern,
        (m) => m[0]!.replaceFirst('<', '&lt;'),
      );

  /// Same as [_escapeReminderMultiline], plus flattens line breaks and tabs so
  /// single-line fields cannot forge system lines inside `<system-reminder>`.
  static String _escapeReminderSingleLine(String value) => value
      .replaceAll(_singleLineWhitespace, ' ')
      .replaceAll(_unsafeControls, '')
      .replaceAllMapped(
        _reminderTagPattern,
        (m) => m[0]!.replaceFirst('<', '&lt;'),
      )
      .trim();

  static String _quoteSessionId(String id) {
    final clean = _escapeReminderSingleLine(id);
    return '"${clean.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
  }

  static String _truncateText(String value, int maxChars) {
    if (value.length <= maxChars) return value;
    var end = maxChars;
    if (end > 0 && (value.codeUnitAt(end - 1) & 0xFC00) == 0xD800) {
      end--;
    }
    return '${value.substring(0, end)}…';
  }

  /// Builds `<system-reminder>` notes for any `[Session <id>: <title>]`
  /// references in [text] sent from [sender].
  ///
  /// - When [sender] has `session_read` access to the target conversation, the
  ///   note directs it to call `session_read` / `session_changes` on demand.
  /// - Otherwise (e.g. `chat.sessionTools` off, a non-SDK kernel like Codex,
  ///   or a coordinator session referencing a conversation outside its
  ///   orchestration), the note attaches a bounded read-only excerpt from any
  ///   in-memory transcript and/or the same-host transcript file path (never a
  ///   cross-host or broken path).
  /// - Background orchestrator workers never receive fallback excerpts or
  ///   transcript paths for conversations outside their orchestration.
  static List<String> referenceNotes(
    Workspace workspace,
    AgentThread sender,
    String text,
  ) {
    if (!text.contains('[Session ')) return const [];
    final refs = <String, String>{};
    for (final ref in sessionReferencesIn(text)) {
      refs.putIfAbsent(ref.id, () => ref.title);
    }
    if (refs.isEmpty) return const [];

    final senderCwd =
        (sender.isOpen ? sender.session.kernelContext.cwd : null) ??
        sender.project.path;
    final senderHost = RemoteLocation.hostOf(senderCwd);
    final senderId = idOf(sender);
    final bridge = orchestratorBridge;
    final inOrchestration =
        bridge != null && bridge.isOrchestratorMember(senderId);
    final senderIsWorker =
        workspace.isOrchestratorWorkerThread(sender) ||
        (inOrchestration && !bridge.isOrchestratorCoordinator(senderId));
    final offersSessionRead =
        sender.isOpen &&
        sender.session.exposesSdkTools &&
        ClaudeSdkTools.offeredToolNamesFor(senderCwd).contains('session_read');

    const maxRefs = 12;
    const maxTotalChars = 6000;
    const maxPreviewChars = 500;
    const maxExcerptItems = 10;
    const maxExcerptChars = 3000;
    const maxItemChars = 500;
    const omittedLine = '- … (additional referenced conversations omitted)';
    const sectionBudget = maxTotalChars - omittedLine.length - 1;

    final sections = <String>[];
    var totalChars = 0;
    var omitted = false;

    for (final MapEntry(key: refId, value: refTitle) in refs.entries) {
      AgentThread? target;
      for (final thread in workspace.threads) {
        if (_threadMatchesId(thread, refId)) {
          target = thread;
          break;
        }
      }
      if (target == null ||
          identical(target, sender) ||
          workspace.isAppFolder(target.project.path)) {
        continue;
      }
      final sameOrch = _isSameOrchestrationThread(senderId, target);
      if (workspace.isOrchestratorWorkerThread(target) && !sameOrch) {
        continue;
      }
      if (senderIsWorker && !sameOrch) {
        continue;
      }
      final canonicalId = _escapeReminderSingleLine(target.id ?? '');
      if (canonicalId.isEmpty) continue;

      if (sections.length >= maxRefs) {
        omitted = true;
        break;
      }
      final sep = sections.isEmpty ? 0 : 1;
      final remaining = sectionBudget - totalChars - sep;
      if (remaining <= 0) {
        omitted = true;
        break;
      }

      final label = _escapeReminderSingleLine(
        sessionReferenceText(
          canonicalId,
          refTitle.isNotEmpty ? refTitle : target.title,
        ),
      );
      final projectInfo = _escapeReminderSingleLine(
        '${target.project.name} (${target.project.path})',
      );
      final isImplicitCoord =
          bridge != null && bridge.isImplicitCoordinator(senderId);
      final targetIsOtherWorker =
          workspace.isOrchestratorWorkerThread(target) ||
          (bridge != null &&
              _idsOf(target).any(
                (id) =>
                    bridge.isOrchestratorMember(id) &&
                    !bridge.isOrchestratorCoordinator(id) &&
                    !bridge.isSameOrchestration(senderId, id),
              ));
      final canReadViaTool =
          offersSessionRead &&
          (!inOrchestration ||
              sameOrch ||
              (isImplicitCoord && !targetIsOtherWorker));
      String section;
      if (canReadViaTool) {
        final quotedId = _quoteSessionId(canonicalId);
        section =
            '- $label in $projectInfo: call `session_read` with '
            '`session: $quotedId` to inspect its messages '
            '(or `session_changes` for files it edited).';
      } else {
        final sameHost =
            RemoteLocation.hostOf(target.project.path) == senderHost;
        final rawPath = target.record?.path;
        final cleanPath = rawPath == null
            ? ''
            : _escapeReminderSingleLine(rawPath);
        final usablePath = sameHost && cleanPath.isNotEmpty ? cleanPath : null;
        final buffer = StringBuffer('- $label in $projectInfo');
        var wroteDetail = false;
        var truncated = false;
        if (target.isOpen && target.session.itemCount > 0) {
          final session = target.session;
          final excerptBudget = math.min(
            maxExcerptChars,
            math.max(0, remaining - buffer.length - 64),
          );
          final lines = <String>[];
          var chars = 0;
          for (var i = session.itemCount - 1; i >= 0; i--) {
            final rawLine = BotTools.lineOf(
              session.itemAt(i),
              max: maxItemChars,
            );
            if (rawLine == null) continue;
            final line = _escapeReminderMultiline(rawLine)
                .replaceAll('\n', '\n  ');
            final lineCost = line.length + 3;
            if (lines.length >= maxExcerptItems ||
                (lines.isNotEmpty && chars + lineCost > excerptBudget) ||
                (lines.isEmpty && lineCost > excerptBudget)) {
              truncated = true;
              break;
            }
            lines.add(line);
            chars += lineCost;
          }
          if (lines.isNotEmpty) {
            wroteDetail = true;
            buffer.write(
              ':\n  Recent messages${truncated ? ' (latest excerpt)' : ''}:\n',
            );
            for (final line in lines.reversed) {
              buffer
                ..write('  ')
                ..writeln(line);
            }
          }
        }
        if (usablePath != null && (!wroteDetail || truncated)) {
          buffer.write(
            wroteDetail
                ? '  Transcript file: $usablePath'
                : ': transcript file at $usablePath.',
          );
          wroteDetail = true;
        }
        if (!wroteDetail) {
          final rawPreview = target.record?.lastUserMessage;
          final lastPreview = rawPreview == null
              ? ''
              : _truncateText(
                  _escapeReminderSingleLine(rawPreview),
                  maxPreviewChars,
                );
          if (lastPreview.isNotEmpty) {
            buffer.write(': latest user message: "$lastPreview"');
          } else {
            buffer.write(': no local transcript excerpt is available');
          }
          if (!SessionToolsSetting.current()) {
            buffer.write(' (session tools are turned off in Settings).');
          } else {
            buffer.write('.');
          }
        }
        section = buffer.toString().trimRight();
      }

      if (section.length > remaining) {
        if (sections.isNotEmpty) {
          omitted = true;
          break;
        }
        section = _truncateText(section, math.max(1, remaining - 1));
      }
      sections.add(section);
      totalChars += sep + section.length;
    }
    if (sections.isEmpty) return const [];
    if (omitted) sections.add(omittedLine);
    return [
      '<system-reminder>The user referenced other BaoCode '
          '${sections.length == 1 ? 'conversation' : 'conversations'}:\n'
          '${sections.join('\n')}\n'
          '</system-reminder>',
    ];
  }

  static String? _resolveParentForUsage(String session) =>
      orchestratorBridge?.parentSessionIdOf(session) ??
      _workspace?.orchestratorParentSessionIdOf(session) ??
      _workspace?.childParentSessionIdOf(session);

  static Set<String> _resolveChildrenForUsage(String parentSession) => {
    ...?orchestratorBridge?.childSessionIdsOf(parentSession),
    ...?_workspace?.orchestratorChildSessionIdsOf(parentSession),
    ...?_workspace?.attachedChildSessionIdsOf(parentSession),
  };

  static void register(Workspace workspace, {SessionToolsBots? bots}) {
    final sameWorkspace = identical(_workspace, workspace) && _reports != null;
    if (!sameWorkspace) {
      if (_workspace?.onOrchestratorWorkerUserMessage ==
          _onWorkerDirectMessage) {
        _workspace!.onOrchestratorWorkerUserMessage = null;
      }
      if (_workspace?.sessionReferenceNotes == _referenceNotesOf) {
        _workspace!.sessionReferenceNotes = null;
      }
      _workspace = workspace;
      workspace.onOrchestratorWorkerUserMessage = _onWorkerDirectMessage;
      workspace.sessionReferenceNotes = _referenceNotesOf;
      UsageLedger.parentSessionOf ??= _resolveParentForUsage;
      UsageLedger.childSessionsOf ??= _resolveChildrenForUsage;
      _reports?.dispose();
      _reports = _Reports(workspace);
    }
    if (bots != null || !sameWorkspace) {
      _bots = bots;
    }
    for (final tool in _tools(workspace)) {
      ClaudeSdkTools.register(tool);
    }
    ClaudeSdkTools.instructFor(_feature, (cwd) {
      if (!_offeredIn(workspace, cwd)) return null;
      if (_botAt(cwd) != null) return _botInstructions;
      if (orchestratorBridge?.isOrchestratorActiveInCwd(cwd) ?? false) {
        return _orchestratorInstructions;
      }
      return _instructions;
    });
  }

  /// Stops automatic `_Reports` completion/failure delivery for [thread]
  /// (used before retiring a rate-limited worker during automatic handover so
  /// the retired thread does not race a duplicate failure report back to the
  /// coordinator).
  static void unwatchReports(AgentThread thread) {
    _reports?.unwatch(thread);
  }

  /// Stops pending automatic reports from [thread] without releasing its
  /// background idle-release ownership (used when the user stops a handed
  /// conversation from the strip so its idle kernel process is still reclaimed).
  static void suppressReports(AgentThread thread) {
    _reports?.suppressReports(thread);
  }

  static SessionStartLimiter _startLimiter = SessionStartLimiter();

  /// Replaces the `session_new` cold-start concurrency/stagger limiter for
  /// tests; passing `null` restores defaults.
  @visibleForTesting
  static void setStartLimiterForTesting(SessionStartLimiter? limiter) {
    _startLimiter.dispose();
    _startLimiter = limiter ?? SessionStartLimiter();
  }

  static void unregister() {
    for (final name in names) {
      ClaudeSdkTools.unregister(name);
    }
    ClaudeSdkTools.instruct(_feature, null);
    if (_workspace?.onOrchestratorWorkerUserMessage == _onWorkerDirectMessage) {
      _workspace!.onOrchestratorWorkerUserMessage = null;
    }
    if (_workspace?.sessionReferenceNotes == _referenceNotesOf) {
      _workspace!.sessionReferenceNotes = null;
    }
    if (identical(UsageLedger.parentSessionOf, _resolveParentForUsage)) {
      UsageLedger.parentSessionOf = null;
    }
    if (identical(UsageLedger.childSessionsOf, _resolveChildrenForUsage)) {
      UsageLedger.childSessionsOf = null;
    }
    _workspace = null;
    _reports?.dispose();
    _reports = null;
    _bots = null;
    _sent.clear();
    _worktrees.clear();
    _fileLocks.clear();
    _pausedHeldIds.clear();
    _pauseEpoch.clear();
    _startLimiter.dispose();
    _startLimiter = SessionStartLimiter();
    for (final plan in List.of(_spawnCleanups.keys)) {
      try {
        releaseSpawnCleanup(plan, run: true);
      } on Object {
        // Keep draining remaining spawn cleanups during teardown.
      }
    }
  }

  /// A project's agent's with the setting on (or while in Orchestrator Mode);
  /// a bot's whatever it says (its abilities decide, [ClaudeSdkTools.gate]).
  static bool _offeredIn(Workspace workspace, String cwd) =>
      _botAt(cwd) != null ||
      (!workspace.isAppFolder(cwd) &&
          (SessionToolsSetting.current() ||
              (orchestratorBridge?.isOrchestratorActiveInCwd(cwd) ?? false)));

  static String? _botAt(String cwd) => _bots?.botNameAt(cwd);

  /// What the agent in [cwd] is told of one it handed work to.
  static String _toldOf(String cwd) => _botAt(cwd) == null
      ? 'It reports back to you by itself: go on meanwhile.'
      : _bots!.toldOf(cwd);

  static List<ClaudeSdkTool> _tools(Workspace workspace) {
    bool offeredIn(String cwd) => _offeredIn(workspace, cwd);

    bool isSameOrchestrationThread(String? callerId, AgentThread thread) =>
        _isSameOrchestrationThread(callerId, thread);

    bool isCoordinatorCaller(ClaudeSdkCall call) {
      final bridge = orchestratorBridge;
      final callerId = call.sessionId;
      return bridge != null &&
          callerId != null &&
          bridge.isOrchestratorCoordinator(callerId);
    }

    bool isWorkerCaller(ClaudeSdkCall call) {
      final bridge = orchestratorBridge;
      final callerId = call.sessionId;
      if (bridge == null || callerId == null) return false;
      return bridge.isOrchestratorMember(callerId) &&
          !bridge.isOrchestratorCoordinator(callerId);
    }

    bool isInAnyOtherOrchestration(String? callerId, AgentThread thread) {
      final bridge = orchestratorBridge;
      if (bridge == null) return false;
      for (final id in _idsOf(thread)) {
        if (bridge.isOrchestratorMember(id) ||
            bridge.isOrchestratorCoordinator(id)) {
          if (callerId == null || !bridge.isSameOrchestration(callerId, id)) {
            return true;
          }
        }
      }
      return false;
    }

    bool isExternalReadable(ClaudeSdkCall call, AgentThread thread) =>
        !thread.archived &&
        workspace.listsHost(thread.project.host) &&
        !workspace.isHidden(thread.project) &&
        !workspace.isAppFolder(thread.project.path) &&
        !workspace.isOrchestratorWorkerThread(thread) &&
        workspace.listsInSidebar(thread) &&
        !isSameOrchestrationThread(call.sessionId, thread) &&
        !isInAnyOtherOrchestration(call.sessionId, thread) &&
        !_isCaller(thread, call);

    bool isOwnDelegatedChild(ClaudeSdkCall call, AgentThread thread) {
      if (!workspace.isDelegatedSubConversation(thread)) return false;
      final caller = _callerOf(workspace, call);
      if (caller != null) {
        final parent = workspace.parentOf(thread);
        if (identical(parent, caller)) return true;
        return false;
      }
      final yours = _botAt(call.cwd) == null
          ? _reports?.mine[call.sessionId] ?? const <AgentThread>{}
          : _bots!.handedBy(call.cwd);
      return yours.contains(thread);
    }

    bool isOtherOrchestrationWorker(String? callerId, AgentThread thread) {
      final bridge = orchestratorBridge;
      if (bridge == null) return false;
      if (isSameOrchestrationThread(callerId, thread)) return false;
      if (workspace.isOrchestratorWorkerThread(thread)) return true;
      final tid = thread.id;
      final fallbackId = BotTools.idOf(thread);
      final tidWorker =
          tid != null &&
          bridge.isOrchestratorMember(tid) &&
          !bridge.isOrchestratorCoordinator(tid);
      final fallbackWorker =
          fallbackId != tid &&
          bridge.isOrchestratorMember(fallbackId) &&
          !bridge.isOrchestratorCoordinator(fallbackId);
      return tidWorker || fallbackWorker;
    }

    /// The conversations listed, but the one asking.
    List<AgentThread> chats(
      ClaudeSdkCall call, {
      bool includeExternal = false,
    }) {
      final bridge = orchestratorBridge;
      final callerId = call.sessionId;
      final inOrchestration =
          bridge != null && bridge.isOrchestratorMember(callerId);
      final isImplicitCoord =
          bridge != null && bridge.isImplicitCoordinator(callerId);
      final allowExternal =
          includeExternal && inOrchestration && isCoordinatorCaller(call);
      return [
        for (final thread in workspace.threads)
          if (!thread.archived &&
              !workspace.isAppFolder(thread.project.path) &&
              !_isCaller(thread, call) &&
              (inOrchestration && !isImplicitCoord
                  ? (isSameOrchestrationThread(callerId, thread) ||
                        (allowExternal && isExternalReadable(call, thread)))
                  : (isImplicitCoord &&
                            isSameOrchestrationThread(callerId, thread)) ||
                        ((workspace.listsInSidebar(thread) ||
                                isOwnDelegatedChild(call, thread)) &&
                            !isOtherOrchestrationWorker(callerId, thread))))
            thread,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }

    AgentThread? findThreadById(String candidate) {
      for (final thread in workspace.threads) {
        if (_threadMatchesId(thread, candidate)) {
          return thread;
        }
      }
      return null;
    }

    AgentThread chat(
      Object? id,
      ClaudeSdkCall call, {
      bool allowExternalReadOnly = false,
    }) {
      final bridge = orchestratorBridge;
      final callerId = call.sessionId;
      final inOrchestration =
          bridge != null && bridge.isOrchestratorMember(callerId);
      final isImplicitCoord =
          bridge != null && bridge.isImplicitCoordinator(callerId);
      final allowExternal = allowExternalReadOnly && isCoordinatorCaller(call);
      final raw = id is String ? id.trim() : null;
      final resolved =
          (bridge != null && inOrchestration && raw != null && raw.isNotEmpty)
          ? bridge.resolveMemberSessionId(callerId, raw)
          : null;

      AgentThread? found;
      if (resolved != null) {
        found = findThreadById(resolved);
        if (found == null) {
          final desc =
              bridge?.workerDescriptor(resolved) ??
              (raw != null ? bridge?.workerDescriptor(raw) : null);
          if (desc != null) {
            final projectPath = desc.projectPath ?? desc.cwd;
            final project = (projectPath != null && projectPath.isNotEmpty)
                ? workspace.projectAt(projectPath)
                : (_callerOf(workspace, call)?.project ??
                      workspace.projectAt(call.cwd));
            final targetKernel = desc.agentId == null
                ? null
                : kernelNamed(workspace, desc.agentId!);
            found = workspace.ensureOrchestratorWorkerThread(
              project,
              sessionId: desc.sessionId,
              title: desc.title,
              kernel: targetKernel,
              model: desc.model,
              effort: desc.effort,
              cwd: desc.cwd,
              parentSessionId: desc.parentSessionId,
              hideFromSidebar: !desc.adopted,
            );
          }
        }
      }
      if (found == null && raw != null && raw.isNotEmpty) {
        found = findThreadById(raw);
      }
      if (found == null && raw != null && raw.isNotEmpty) {
        final callerMatch = _matchesCallerQuery(workspace, call, raw);
        if (callerMatch == _CallerMatch.exact) {
          throw ArgumentError('That is this conversation.');
        }
        if (callerMatch == _CallerMatch.prefix) {
          final prefixMatches = _prefixMatches(
            chats(call, includeExternal: allowExternal),
            raw,
          );
          if (prefixMatches.isNotEmpty) {
            final caller = _callerOf(workspace, call);
            throw StateError(
              _formatAmbiguous(raw, [
                ?caller,
                ...prefixMatches,
              ], extraId: caller == null ? call.sessionId : null),
            );
          }
          throw ArgumentError('That is this conversation.');
        }
        return resolveThread(chats(call, includeExternal: allowExternal), raw);
      }
      if (found == null) {
        throw StateError('No session $id. List them with session_list.');
      }
      if (_isCaller(found, call)) {
        throw ArgumentError('That is this conversation.');
      }
      if (workspace.isAppFolder(found.project.path)) {
        throw StateError('No session $id. List them with session_list.');
      }
      if (inOrchestration && !isImplicitCoord) {
        if (!isSameOrchestrationThread(callerId, found)) {
          if (allowExternal && isExternalReadable(call, found)) {
            return found;
          }
          if (isCoordinatorCaller(call) && isExternalReadable(call, found)) {
            throw StateError(
              'Session $id is outside this orchestration and is read-only in '
              'Orchestrator Mode (only session_read and session_changes are '
              'allowed for external conversations).',
            );
          }
          throw StateError('Session $id is outside this orchestration.');
        }
      } else if (isImplicitCoord) {
        final sameOrch = isSameOrchestrationThread(callerId, found);
        if (!sameOrch) {
          if (workspace.isOrchestratorWorkerThread(found) ||
              isOtherOrchestrationWorker(callerId, found)) {
            throw StateError('Session $id is outside this orchestration.');
          }
          if (workspace.isDelegatedSubConversation(found) &&
              !isOwnDelegatedChild(call, found)) {
            throw StateError('No session $id. List them with session_list.');
          }
        }
      } else if (workspace.isOrchestratorWorkerThread(found)) {
        throw StateError('No session $id. List them with session_list.');
      } else if (workspace.isDelegatedSubConversation(found) &&
          !isOwnDelegatedChild(call, found)) {
        throw StateError('No session $id. List them with session_list.');
      }
      return found;
    }

    /// Those the agent asking started or wrote to.
    Set<AgentThread> mine(ClaudeSdkCall call) => _botAt(call.cwd) == null
        ? _reports?.mine[call.sessionId] ?? const {}
        : _bots!.handedBy(call.cwd);

    /// The project [name] names (its name or folder); the asking agent's
    /// own for none, a project's agent's.
    Project projectNamed(Object? name, ClaudeSdkCall call) {
      final listed = _dedupeProjects([
        for (final project in workspace.sidebarProjects)
          if (!workspace.isAppFolder(project.path)) project,
      ]);
      String theirs() =>
          'Theirs: ${listed.map((project) => '${project.name} (${project.path})').join(', ')}';
      if (name is! String || name.trim().isEmpty) {
        final own =
            _callerOf(workspace, call)?.project ??
            workspace.projectAt(call.cwd);
        if (workspace.isAppFolder(own.path)) {
          throw ArgumentError('Name its project. ${theirs()}');
        }
        return own;
      }
      final named = name.trim();
      final resolved = _matchProject(listed, named, callerCwd: call.cwd);
      if (resolved.match case final project?) return project;
      if (resolved.ambiguous.isNotEmpty) {
        final matches = resolved.ambiguous
            .map((project) => '${project.name} (${project.path})')
            .join(', ');
        throw ArgumentError(
          'Ambiguous project "$named" matches: $matches. ${theirs()}',
        );
      }
      throw ArgumentError('No project "$named". ${theirs()}');
    }

    String titled(Map<String, Object?> input, String? _) =>
        '${input['session'] ?? ''}';

    ClaudeSdkTool tool(
      String name,
      String description,
      Map<String, Object?> properties,
      Future<Object> Function(Map<String, Object?> input, ClaudeSdkCall call)
      run, {
      List<String> required = const [],
      String Function(Map<String, Object?> input, String? output)? summary,
    }) => ClaudeSdkTool(
      name: name,
      description: description,
      inputSchema: {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      },
      run: run,
      kind: ToolKind.other,
      summary: summary,
      offeredIn: offeredIn,
    );

    const sessionId = {
      'type': 'string',
      'description': "The conversation's id, as session_list gives it.",
    };

    return [
      tool(
        'session_list',
        "Lists the user's other agent conversations in BaoCode, latest "
            'first: id | project | title | status (waiting = on the user; '
            'running; failed; idle) | when it last moved | its model, and '
            '"yours" for one you started or wrote to. Those with no process now are '
            'listed too. Only for when the user has you coordinate other '
            'conversations: do not look through them unasked.',
        {
          'project': {
            'type': 'string',
            'description': "Only this project's (its name or folder).",
          },
          'status': {
            'type': 'string',
            'enum': ['all', 'waiting', 'running', 'failed', 'idle'],
          },
          'query': {
            'type': 'string',
            'description': 'Only those whose title has this in it.',
          },
          'mine': {
            'type': 'boolean',
            'description': 'Only those you started or wrote to.',
          },
          'include_external': {
            'type': 'boolean',
            'description':
                'Coordinator-only in Orchestrator Mode: also list unarchived '
                'external sidebar conversations across projects as read-only '
                '(marked "| external (read-only)"). Rejected for workers.',
          },
          'limit': {'type': 'integer', 'description': 'At most; 20 if none.'},
        },
        (input, call) async {
          final includeExternal = input['include_external'] == true;
          if (includeExternal && isWorkerCaller(call)) {
            throw StateError(
              'Orchestrator workers cannot list external conversations. Call '
              'session_list without include_external to list team members.',
            );
          }
          final bridge = orchestratorBridge;
          final inOrchestration =
              bridge != null && bridge.isOrchestratorMember(call.sessionId);
          final project = (input['project'] as String?)?.trim();
          final status = input['status'] as String? ?? 'all';
          final query = (input['query'] as String?)?.toLowerCase();
          final yours = mine(call);
          final onlyMine = input['mine'] == true;
          final limit = ((input['limit'] as num?)?.toInt() ?? 20).clamp(1, 100);
          final listedChats = chats(call, includeExternal: includeExternal);
          Project? matchedProject;
          if (project != null && project.isNotEmpty) {
            final candidates = _dedupeProjects([
              for (final p in workspace.sidebarProjects)
                if (!workspace.isAppFolder(p.path)) p,
              for (final thread in listedChats) thread.project,
            ]);
            final resolved = _matchProject(
              candidates,
              project,
              callerCwd: call.cwd,
            );
            if (resolved.ambiguous.isNotEmpty) {
              final matches = resolved.ambiguous
                  .map((p) => '${p.name} (${p.path})')
                  .join(', ');
              final theirs = candidates
                  .map((p) => '${p.name} (${p.path})')
                  .join(', ');
              throw ArgumentError(
                'Ambiguous project "$project" matches: $matches. '
                'Theirs: $theirs',
              );
            }
            matchedProject = resolved.match;
            if (matchedProject == null) return 'None.';
          }
          final lines = [
            for (final thread in listedChats)
              if ((matchedProject == null ||
                      _sameNormalizedLocation(
                        thread.project.path,
                        matchedProject.path,
                      )) &&
                  (status == 'all' || BotTools.statusOf(thread) == status) &&
                  (query == null ||
                      thread.title.toLowerCase().contains(query)) &&
                  (!onlyMine || yours.contains(thread)))
                '${_displayIdOf(call.sessionId, thread)} | ${thread.project.name} | '
                    '${thread.title} | ${BotTools.statusOf(thread)} | '
                    '${BotTools.ago(thread.updatedAt)}'
                    '${switch (_modelOf(thread)) {
                      final model? => ' | $model',
                      null => '',
                    }}'
                    '${switch (thread.isOpen ? thread.session.queued.where((e) => e.$2.held).length : 0) {
                      > 0 && final held => ' | $held held (not auto-sent)',
                      _ => '',
                    }}'
                    '${yours.contains(thread) ? ' | yours' : ''}'
                    '${inOrchestration && !isSameOrchestrationThread(call.sessionId, thread) ? ' | external (read-only)' : ''}',
          ];
          return lines.isEmpty ? 'None.' : lines.take(limit).join('\n');
        },
      ),
      tool(
        'session_read',
        "Where another conversation stands: its status, what waits in its "
            'queue, what it waits on the user for, and its last items (the '
            "user's messages, its replies, its steps in short). Reading does "
            'not wake it.',
        {
          'session': sessionId,
          'count': {
            'type': 'integer',
            'description': 'How many of its last items; 12 if none.',
          },
          'skip': {
            'type': 'integer',
            'description':
                'How many of its last items to pass over first: to read '
                'further back.',
          },
          'full': {
            'type': 'boolean',
            'description':
                'Messages and replies whole, not clipped at 600 characters.',
          },
        },
        (input, call) async {
          final thread = chat(
            input['session'],
            call,
            allowExternalReadOnly: true,
          );
          final session = await _opened(thread);
          final count = ((input['count'] as num?)?.toInt() ?? 12).clamp(1, 60);
          var skip = ((input['skip'] as num?)?.toInt() ?? 0).clamp(0, 100000);
          final max = input['full'] == true ? _whole : 600;
          final lines = <String>[];
          for (
            var i = session.itemCount - 1;
            i >= 0 && lines.length < count;
            i--
          ) {
            if (BotTools.lineOf(session.itemAt(i), max: max) case final line?) {
              if (skip > 0) {
                skip--;
              } else {
                lines.add(line);
              }
            }
          }
          return [
            '"${thread.title}" in ${thread.project.name} '
                '(${thread.project.path}): ${BotTools.statusOf(thread)}, '
                'last moved ${BotTools.ago(thread.updatedAt)}'
                '${switch (_modelOf(thread)) {
                  final model? => ', on $model',
                  null => '',
                }}.',
            if (session.goal case final goal?)
              'Goal (${goal.state.name}): ${goal.condition}',
            if (_waitsFor(session) case final asked?)
              '$asked Only the user can answer it.',
            if (BotTools.heldQueueNote(session) case final held
                when held.isNotEmpty)
              held,
            for (final (_, message) in session.queued)
              message.held
                  ? 'Held (not auto-sent): ${message.text.trim()}'
                  : 'Queued: ${message.text.trim()}',
            ...lines.reversed,
          ].join('\n');
        },
        required: ['session'],
        summary: titled,
      ),
      tool(
        'session_new',
        'Starts a temporary collaborated sub-conversation on a task '
            '(coordinator-only), in a project of the user\'s (this one\'s if '
            'none), on the model given (session_models lists them) or else '
            "the user's default / coordinator model. For non-bot main sessions "
            'with the orchestrator bridge wired (unless Orchestrator Mode was '
            'explicitly exited), this activates a shared board (board_post / '
            'board_read / orchestrator_control / files_owned) so updates '
            'arrive via @mentions rather than auto-reports; bots retain '
            'automatic completion reports. In Orchestrator/Swarm Mode, '
            'delegate substantive work (even a single task) to workers by '
            'default (using session_new for a new worker, or board_post to '
            'continue an existing one) unless the user asks you to handle it '
            'yourself; in regular mode, use when the user asks for delegation '
            'or parallel work genuinely helps.',
        {
          'text': {'type': 'string', 'description': 'The task, in full.'},
          'project': {
            'type': 'string',
            'description': 'Its project: its name or folder.',
          },
          'name': {
            'type': 'string',
            'description':
                'Short readable name for this worker in Orchestrator Mode '
                '(e.g. "后端", "frontend", "verifier").',
          },
          'title': {
            'type': 'string',
            'description': 'Its title in the list; made from the task if none.',
          },
          'model': {
            'type': 'string',
            'description':
                "Its model's id, as session_models lists them; in Orchestrator "
                'Mode inherits the coordinator model when omitted, otherwise '
                "the user's default for new conversations.",
          },
          'worktree': {
            'type': 'string',
            'description':
                'Optional new git branch to work on in an isolated worktree '
                "beside the repository's folder (default: inherit working "
                'directory).',
          },
          'role': {'type': 'string', 'description': 'Optional alias for name.'},
          'agent': {
            'type': 'string',
            'description':
                'Optional kernel/agent id override (e.g. claude-code, codex, '
                'antigravity).',
          },
          'effort': {
            'type': 'string',
            'description': 'Optional reasoning effort level id.',
          },
          'files_owned': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                'Exclusive files or directory globs owned by this worker so '
                'parallel workers do not edit overlapping paths.',
          },
          'fork': {
            'type': 'boolean',
            'description':
                'When true and supported by the caller conversation, forks '
                'the current conversation context into the new worker instead '
                'of starting fresh (default: false).',
          },
        },
        (input, call) async {
          final text = (input['text'] as String? ?? '').trim();
          if (text.isEmpty) throw ArgumentError('text is empty');
          final project = projectNamed(input['project'], call);
          final caller = _callerOf(workspace, call);
          final requestedName = switch (input['name'] ??
              input['role'] ??
              input['title']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedAgent = switch (input['agent']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedModel = switch (input['model']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedEffort = switch (input['effort']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedWorktree = switch (input['worktree']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedFork = input['fork'] == true;
          final filesOwned = switch (input['files_owned']) {
            final List<Object?> items => [
              for (final item in items)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ],
            _ => const <String>[],
          };

          final bridge = orchestratorBridge;
          final isBotCaller = _botAt(call.cwd) != null;
          final plan =
              (bridge != null &&
                  !isBotCaller &&
                  (call.sessionId != null ||
                      bridge.isOrchestratorActiveInCwd(call.cwd)))
              ? await bridge.prepareSpawn(
                  callerSessionId: call.sessionId ?? '',
                  callerCwd: call.cwd,
                  requestedName: requestedName,
                  brief: text,
                  filesOwned: filesOwned,
                  requestedAgent: requestedAgent,
                  requestedModel: requestedModel,
                  requestedEffort: requestedEffort,
                  requestedWorktree: requestedWorktree,
                  fork: requestedFork,
                  activateImplicit:
                      !workspace.isAppFolder(call.cwd) &&
                      (call.sessionId?.isNotEmpty ?? false),
                )
              : null;

          if (plan != null) {
            SessionFileLockReservation? tempPlainReservation;
            var spawned = false;
            try {
              if (plan.filesOwned.isNotEmpty &&
                  (plan.worktreeBranch == null ||
                      plan.worktreeBranch!.trim().isEmpty)) {
                tempPlainReservation = _fileLocks.reserve(
                  rootPath: project.path,
                  filesOwned: plan.filesOwned,
                  ownerLabel: plan.assignedName,
                );
              }
              return await _startLimiter.run(() async {
                final worktree = switch (plan.worktreeBranch) {
                  final String branch when branch.trim().isNotEmpty =>
                    await _newWorktree(workspace, project, branch.trim()),
                  _ => null,
                };
                final targetKernel = kernelNamed(workspace, plan.agentId);
                SessionRecord? forkedRecord;
                final sameKernel =
                    targetKernel == null ||
                    caller == null ||
                    targetKernel.id == caller.kernel.id;
                if (plan.fork &&
                    caller != null &&
                    sameKernel &&
                    caller.session.canFork) {
                  try {
                    forkedRecord = await caller.session.fork(
                      title: plan.assignedName,
                    );
                  } on Object {
                    forkedRecord = null;
                  }
                }
                final effectiveRoot =
                    worktree?.path ?? forkedRecord?.cwd ?? project.path;
                if (plan.filesOwned.isNotEmpty) {
                  if (tempPlainReservation != null &&
                      SessionFileLocks.normalizeRoot(effectiveRoot) !=
                          tempPlainReservation!.rootPath) {
                    _fileLocks.releaseReservation(tempPlainReservation!);
                    tempPlainReservation = null;
                  }
                  tempPlainReservation ??= _fileLocks.reserve(
                    rootPath: effectiveRoot,
                    filesOwned: plan.filesOwned,
                    ownerLabel: plan.assignedName,
                  );
                }
                AgentThread? createdThread;
                try {
                  evictIdleRuntimes(
                    workspace,
                    exclude: caller,
                    reserveSlots: 1,
                  );
                  final thread = workspace.startAgent(
                    project,
                    kernel:
                        targetKernel ??
                        (forkedRecord != null ? caller?.kernel : null),
                    cwd: worktree?.path ?? forkedRecord?.cwd,
                    resume: forkedRecord,
                    approvesAll: true,
                    noQuestions: true,
                    disallowedTools: const [
                      'AskUserQuestion',
                      'EnterPlanMode',
                      'ExitPlanMode',
                    ],
                    hideFromSidebar: true,
                    parentSessionId: plan.parentSessionId,
                    workerName: plan.assignedName,
                  );
                  createdThread = thread;
                  if (worktree != null) _worktrees[thread] = worktree;
                  if (forkedRecord != null) {
                    await _opened(thread);
                  }
                  final session = thread.session;
                  bridge!.selectModelForAgent(
                    session,
                    plan.agentId,
                    plan.model,
                    effort: plan.effort,
                  );
                  workspace.rename(thread, plan.assignedName);
                  await bridge.onWorkerSpawned(
                    callerSessionId: call.sessionId ?? plan.parentSessionId,
                    plan: plan,
                    thread: thread,
                    worktreePath: worktree?.path,
                  );
                  if (tempPlainReservation != null) {
                    _fileLocks.releaseReservation(tempPlainReservation!);
                    tempPlainReservation = null;
                  }
                  spawned = true;
                  SessionTools.releaseSpawnCleanup(plan, run: false);
                  final suppressAutoReport = _suppressAutoReport(call, thread);
                  final handAsGoal = _isGoalCommand(text);
                  final worktreeNote = switch (worktree) {
                    (:final path, :final branch) =>
                      'Work in ${RemoteLocation.pathOf(path)} (branch $branch, '
                          'a worktree made for this task): read and edit the '
                          'files and run the commands there.',
                    null => null,
                  };
                  _hand(
                    workspace,
                    call,
                    thread,
                    handAsGoal || worktreeNote == null
                        ? text
                        : '$worktreeNote\n\n$text',
                    replaceSystemNote: plan.workerSystemNote,
                    extraNote: handAsGoal ? worktreeNote : null,
                  );
                  return [
                    'Started: ${plan.assignedName} in ${project.name}'
                        '${switch (_modelOf(thread)) {
                          final model? => ', on $model',
                          null => '',
                        }}.',
                    if (worktree case (:final path, :final branch))
                      'It works in ${RemoteLocation.pathOf(path)}, on the new '
                          'branch $branch.',
                    if (forkedRecord != null)
                      'Forked context from caller conversation.',
                    if (handAsGoal)
                      'Forwarded /goal directly (check session_read for goal '
                          'activation).',
                    if (suppressAutoReport)
                      'Updates arrive on the shared board via board_post (@mentions); '
                          'end your turn once all workers are spawned and wait for '
                          'automatic @指挥官 wakeups.'
                    else
                      _toldOf(call.cwd),
                  ].join(' ');
                } on Object {
                  if (!spawned && createdThread != null) {
                    _worktrees.remove(createdThread);
                    workspace.delete(createdThread);
                  }
                  rethrow;
                }
              });
            } finally {
              if (tempPlainReservation != null) {
                _fileLocks.releaseReservation(tempPlainReservation!);
              }
              if (!spawned) {
                SessionTools.releaseSpawnCleanup(plan, run: true);
              }
            }
          }

          // Checked before anything is made (fallback path for Bots or when
          // `orchestratorBridge` is not wired).
          final catalog = bridge != null
              ? bridge.discoverModels(
                  callerSessionId: call.sessionId,
                  callerCwd: call.cwd,
                )
              : const <OrchestratorAgentModels>[];
          final explicitPlugin = requestedModel == null
              ? null
              : parsePluginModelRef(requestedModel);
          final callerOptions = caller?.session.models?.options ?? const [];

          validateRequestedModelForSpawn(
            requestedAgent: requestedAgent,
            requestedModel: requestedModel,
            catalog: catalog,
            availableKernelIds: [for (final k in workspace.kernels) k.id],
            callerOptions: callerOptions,
          );

          String? resolvedAgentId;
          KernelOption? fallbackCallerModel;
          String? effectiveModelId = requestedModel;
          if (requestedAgent != null) {
            resolvedAgentId = canonicalOrchestratorAgentId(requestedAgent);
            if (requestedModel != null) {
              if (explicitPlugin != null) {
                effectiveModelId = explicitPlugin.modelId;
              }
              final agentCatalog = catalog
                  .where(
                    (a) =>
                        canonicalOrchestratorAgentId(a.agentId) ==
                        resolvedAgentId,
                  )
                  .firstOrNull;
              if ((agentCatalog == null ||
                      !agentCatalog.available ||
                      agentCatalog.models.isEmpty) &&
                  catalog.isEmpty &&
                  callerOptions.isNotEmpty) {
                fallbackCallerModel = _modelNamed(
                  callerOptions,
                  requestedModel,
                );
                effectiveModelId = fallbackCallerModel.id;
              }
            }
          } else if (requestedModel != null) {
            if (explicitPlugin != null) {
              resolvedAgentId = canonicalOrchestratorAgentId(
                explicitPlugin.pluginId,
              );
              effectiveModelId = explicitPlugin.modelId;
            } else if (bridge != null && catalog.isNotEmpty) {
              final hasInCatalog = _catalogHasModel(catalog, requestedModel);
              final hasInCaller = _optionNamedOrNull(
                callerOptions,
                requestedModel,
              );
              if (hasInCatalog) {
                resolvedAgentId = bridge.inferAgentIdForModel(
                  requestedModel,
                  catalog: catalog,
                  preferredAgentId: caller?.kernel.id,
                );
              } else if (hasInCaller != null) {
                fallbackCallerModel = hasInCaller;
                effectiveModelId = hasInCaller.id;
                resolvedAgentId = caller?.kernel.id;
              } else {
                throw ArgumentError(
                  'No model "$requestedModel". The models: '
                  '${_formatAvailableModels(catalog, callerOptions)}',
                );
              }
            } else {
              fallbackCallerModel = _modelNamed(callerOptions, requestedModel);
              effectiveModelId = fallbackCallerModel.id;
            }
          }

          SessionFileLockReservation? reservation;
          if (filesOwned.isNotEmpty && requestedWorktree == null) {
            final preCheckRoot = project.path;
            final orchConflict = bridge?.validateOwnershipClaim(
              cwd: preCheckRoot,
              filesOwned: filesOwned,
            );
            if (orchConflict != null && orchConflict.trim().isNotEmpty) {
              throw StateError(orchConflict.trim());
            }
            reservation = _fileLocks.reserve(
              rootPath: preCheckRoot,
              filesOwned: filesOwned,
              ownerLabel: requestedName,
            );
          }

          final targetKernel = resolvedAgentId == null
              ? null
              : kernelNamed(workspace, resolvedAgentId);

          var lockCommitted = false;
          try {
            return await _startLimiter.run(() async {
              final worktree = switch (requestedWorktree) {
                final String branch => await _newWorktree(
                  workspace,
                  project,
                  branch,
                ),
                null => null,
              };
              SessionRecord? forkedRecord;
              final sameKernel =
                  targetKernel == null ||
                  caller == null ||
                  targetKernel.id == caller.kernel.id;
              if (requestedFork &&
                  caller != null &&
                  sameKernel &&
                  caller.session.canFork) {
                try {
                  forkedRecord = await caller.session.fork(
                    title: requestedName ?? '${caller.title} (fork)',
                  );
                } on Object {
                  forkedRecord = null;
                }
              }
              final effectiveRoot =
                  worktree?.path ?? forkedRecord?.cwd ?? project.path;
              if (filesOwned.isNotEmpty &&
                  reservation != null &&
                  SessionFileLocks.normalizeRoot(effectiveRoot) !=
                      reservation!.rootPath) {
                _fileLocks.releaseReservation(reservation!);
                reservation = null;
              }
              if (filesOwned.isNotEmpty && reservation == null) {
                final orchConflict = bridge?.validateOwnershipClaim(
                  cwd: effectiveRoot,
                  filesOwned: filesOwned,
                );
                if (orchConflict != null && orchConflict.trim().isNotEmpty) {
                  throw StateError(orchConflict.trim());
                }
                reservation = _fileLocks.reserve(
                  rootPath: effectiveRoot,
                  filesOwned: filesOwned,
                  ownerLabel: requestedName,
                );
              }
              AgentThread? createdThread;
              try {
                evictIdleRuntimes(workspace, exclude: caller, reserveSlots: 1);
                final thread =
                    targetKernel != null ||
                        worktree != null ||
                        forkedRecord != null
                    ? workspace.startAgent(
                        project,
                        kernel:
                            targetKernel ??
                            (forkedRecord != null ? caller?.kernel : null),
                        cwd: worktree?.path ?? forkedRecord?.cwd,
                        resume: forkedRecord,
                      )
                    : workspace.startAgent(project);
                createdThread = thread;
                if (reservation != null) {
                  _fileLocks.commit(
                    reservation!,
                    thread: thread,
                    ownerLabel: requestedName,
                    fallbackId: idOf(thread),
                  );
                  lockCommitted = true;
                }
                if (worktree != null) _worktrees[thread] = worktree;
                if (forkedRecord != null) {
                  await _opened(thread);
                }
                final session = thread.session;
                if (bridge != null && resolvedAgentId != null) {
                  bridge.selectModelForAgent(
                    session,
                    resolvedAgentId,
                    effectiveModelId,
                    effort: requestedEffort,
                  );
                } else {
                  if (fallbackCallerModel != null) {
                    _select(session.models, fallbackCallerModel.id);
                  }
                  if (requestedEffort != null) {
                    _selectEffortIfPresent(
                      session,
                      fallbackCallerModel?.id ?? effectiveModelId ?? '',
                      requestedEffort,
                    );
                  }
                }
                // A bot's leave (all, with no one at the computer) not passed on:
                // the user's default for new conversations.
                if (!isBotCaller) {
                  if (caller?.session.selected(KernelChoiceKind.permission)
                      case final permission?) {
                    _select(session.permissions, permission);
                  }
                  if (caller != null &&
                      !workspace.isAppFolder(caller.project.path)) {
                    workspace.attachChild(thread, caller);
                  }
                }
                if (requestedName != null) {
                  workspace.rename(thread, requestedName);
                }
                final handAsGoal = _isGoalCommand(text);
                final worktreeNote = switch (worktree) {
                  (:final path, :final branch) =>
                    'Work in ${RemoteLocation.pathOf(path)} (branch $branch, '
                        'a worktree made for this task): read and edit the '
                        'files and run the commands there.',
                  null => null,
                };
                if (lockCommitted) {
                  // Track BEFORE `_hand` so a synchronous TurnStarted is not
                  // overwritten back to `_State.sent`.
                  _reports?.trackLockedSession(thread);
                }
                _hand(
                  workspace,
                  call,
                  thread,
                  handAsGoal || worktreeNote == null
                      ? text
                      : '$worktreeNote\n\n$text',
                  extraNote: handAsGoal ? worktreeNote : null,
                );
                _reports?.trackBackgroundSession(thread);
                return [
                  'Started: ${idOf(thread)} in ${project.name}'
                      '${switch (_modelOf(thread)) {
                        final model? => ', on $model',
                        null => '',
                      }}.',
                  if (worktree case (:final path, :final branch))
                    'It works in ${RemoteLocation.pathOf(path)}, on the new '
                        'branch $branch.',
                  if (forkedRecord != null)
                    'Forked context from caller conversation.',
                  if (handAsGoal)
                    'Forwarded /goal directly (check session_read for goal '
                        'activation).',
                  _toldOf(call.cwd),
                ].join(' ');
              } on Object {
                if (createdThread != null) {
                  if (lockCommitted) _fileLocks.release(createdThread);
                  _worktrees.remove(createdThread);
                  workspace.delete(createdThread);
                }
                rethrow;
              }
            });
          } finally {
            if (!lockCommitted && reservation != null) {
              _fileLocks.releaseReservation(reservation!);
            }
          }
        },
        required: ['text'],
        summary: (input, _) =>
            '${input['name'] ?? input['role'] ?? input['title'] ?? input['project'] ?? ''}',
      ),
      tool(
        'session_send',
        'Gives another conversation a message, as from the user: it goes '
            'on in its own folder, context and permissions. One with no '
            'process now is resumed; one at work gets it in its queue, its '
            'turn not cut short. Outside Orchestrator Mode it reports back by '
            'itself once done, failed, or waiting on the user; in Orchestrator '
            'Mode prefer board_post (@name) for coordination. Not given while '
            'it waits on the user (they decide that), nor the same message '
            'twice. With [model] and/or [effort], it goes on on that model '
            'and reasoning effort level (as the user would pick them). A '
            'message starting with /goal is forwarded unwrapped so the target '
            'session can handle it as a command. Only what the user has you '
            'hand on.',
        {
          'session': sessionId,
          'text': {'type': 'string'},
          'agent': {
            'type': 'string',
            'description':
                'Optional kernel/agent id override (e.g. claude-code, codex, '
                'antigravity). Used when selecting a plugin model on a host '
                'session that supports it; switching to a different native '
                'kernel requires session_new.',
          },
          'model': {
            'type': 'string',
            'description':
                'The model it goes on on, its id as session_models lists '
                'them; the one it is on if none.',
          },
          'effort': {
            'type': 'string',
            'description':
                'Optional reasoning effort level id (as session_models lists '
                'them).',
          },
        },
        (input, call) async {
          final thread = chat(input['session'], call);
          final text = (input['text'] as String? ?? '').trim();
          if (text.isEmpty) throw ArgumentError('text is empty');
          final target = idOf(thread);
          final session = await _opened(thread);
          if (_waitsFor(session) case final asked?) {
            return 'Not delivered: it waits on the user. $asked Only they '
                'can answer it: tell them.';
          }
          final key = (call.sessionId, target);
          final now = DateTime.now();
          if (_sent[key] case (final last, final at)
              when last == text && now.difference(at) < _resendAfter) {
            return 'Not delivered: the same message was sent to it '
                '${BotTools.ago(at)}.';
          }
          if (!session.canSend) {
            return 'Not delivered: it is at work and takes no message '
                'until its turn ends. Try again then (session_wait).';
          }
          final working = session.isStreaming;
          final bridge = orchestratorBridge;
          final requestedAgent = switch (input['agent']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedModel = switch (input['model']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final requestedEffort = switch (input['effort']) {
            final String value when value.trim().isNotEmpty => value.trim(),
            _ => null,
          };
          final targetOptions = session.models?.options ?? const [];
          final sessionAgent = canonicalOrchestratorAgentId(session.kernel.id);
          final explicitPlugin = requestedModel == null
              ? null
              : parsePluginModelRef(requestedModel);

          String? selectedModelId;
          if (requestedAgent != null || requestedModel != null) {
            String? targetAgent;
            String? effectiveModel = requestedModel;
            bool hasPluginSupport(String agent) =>
                agent != 'claude-code' &&
                targetOptions.any(
                  (o) =>
                      parsePluginModelRef(o.id)?.pluginId.toLowerCase() ==
                          agent ||
                      parsePluginGroupId(o.group?.id)?.toLowerCase() == agent,
                );
            Never rejectKernelSwitch(String agent, {String? model}) {
              final args = [
                'agent: "$agent"',
                if (model != null && model.isNotEmpty) 'model: "$model"',
              ].join(', ');
              throw StateError(
                'Cannot switch live session from "${session.kernel.id}" to '
                'agent "$agent" in place (no @plugin:$agent/* model available '
                'on this kernel). Start a new conversation with '
                'session_new($args).',
              );
            }

            if (requestedAgent != null) {
              targetAgent = canonicalOrchestratorAgentId(requestedAgent);
              if (explicitPlugin != null &&
                  canonicalOrchestratorAgentId(explicitPlugin.pluginId) !=
                      targetAgent) {
                throw ArgumentError(
                  'Model "$requestedModel" belongs to plugin '
                  '"${explicitPlugin.pluginId}", not agent "$requestedAgent".',
                );
              }
              if (targetAgent != sessionAgent &&
                  !hasPluginSupport(targetAgent)) {
                rejectKernelSwitch(targetAgent, model: requestedModel);
              }
              if (explicitPlugin != null) {
                effectiveModel = explicitPlugin.modelId;
              }
            } else if (explicitPlugin != null) {
              targetAgent = canonicalOrchestratorAgentId(
                explicitPlugin.pluginId,
              );
              if (targetAgent != sessionAgent &&
                  !hasPluginSupport(targetAgent)) {
                rejectKernelSwitch(targetAgent, model: explicitPlugin.modelId);
              }
              effectiveModel = explicitPlugin.modelId;
            } else if (requestedModel != null && bridge != null) {
              final directMatch = _optionNamedOrNull(
                targetOptions,
                requestedModel,
              );
              if (directMatch != null) {
                final matchPlugin = parsePluginModelRef(directMatch.id);
                targetAgent = matchPlugin != null
                    ? canonicalOrchestratorAgentId(matchPlugin.pluginId)
                    : sessionAgent;
                effectiveModel = matchPlugin?.modelId ?? directMatch.id;
              } else {
                final catalog = bridge.discoverModels(
                  callerSessionId: call.sessionId,
                  callerCwd: call.cwd,
                );
                if (_catalogHasModel(catalog, requestedModel)) {
                  targetAgent = bridge.inferAgentIdForModel(
                    requestedModel,
                    catalog: catalog,
                    preferredAgentId: sessionAgent,
                  );
                  if (targetAgent != sessionAgent &&
                      !hasPluginSupport(targetAgent)) {
                    rejectKernelSwitch(targetAgent, model: requestedModel);
                  }
                } else {
                  throw ArgumentError(
                    'No model "$requestedModel". The models: '
                    '${_formatAvailableModels(catalog, targetOptions)}',
                  );
                }
              }
            }

            if (targetAgent != null && bridge != null) {
              final candidate = bridge.resolveModelOption(
                targetOptions,
                agentId: targetAgent,
                modelId: effectiveModel,
                sessionKernelId: session.kernel.id,
              );
              if (effectiveModel != null &&
                  candidate == null &&
                  targetOptions.isNotEmpty) {
                throw ArgumentError(
                  'No model "${requestedModel ?? effectiveModel}" for agent '
                  '"$targetAgent" on this session (${session.kernel.id}). The '
                  'models: ${targetOptions.map((o) => '${o.id} (${o.label})').join(', ')}',
                );
              }
              final checkId = candidate?.id ?? effectiveModel;
              if (checkId != null &&
                  working &&
                  session.switchRestarts(checkId)) {
                return 'Not delivered: it is at work, and $checkId would '
                    'restart it on another upstream. Try again once its turn '
                    'ends (session_wait).';
              }
              selectedModelId = candidate?.id ?? effectiveModel;
              bridge.selectModelForAgent(
                session,
                targetAgent,
                candidate?.id ?? effectiveModel,
                effort: requestedEffort,
              );
            } else if (requestedModel != null) {
              final model = _modelNamed(targetOptions, requestedModel);
              if (working && session.switchRestarts(model.id)) {
                return 'Not delivered: it is at work, and ${model.id} would '
                    'restart it on another upstream. Try again once its turn '
                    'ends (session_wait).';
              }
              selectedModelId = model.id;
              _select(session.models, model.id);
              if (requestedEffort != null) {
                _selectEffortIfPresent(
                  session,
                  selectedModelId,
                  requestedEffort,
                );
              }
            }
          } else if (requestedEffort != null) {
            _selectEffortIfPresent(session, '', requestedEffort);
          }

          final handAsGoal = _isGoalCommand(text);
          final suppressAutoReport = _suppressAutoReport(call, thread);
          final pauseEpochBefore = _pauseEpoch[thread] ?? 0;
          final frozenIds = _pausedHeldIds[thread] == null
              ? const <String>[]
              : List<String>.of(_pausedHeldIds[thread]!);
          _hand(workspace, call, thread, text);
          _sent[key] = (text, now);

          var resumedHeld = 0;
          var stillPausedNote = '';
          if (frozenIds.isNotEmpty) {
            var abortedByNewPause = false;
            var enteredStreaming = working || session.isStreaming;
            if (!enteredStreaming) {
              final started = Completer<void>();
              void onSession() {
                if (!started.isCompleted &&
                    (session.isStreaming ||
                        (_pauseEpoch[thread] ?? 0) != pauseEpochBefore)) {
                  started.complete();
                }
              }

              session.addListener(onSession);
              try {
                if (session.isStreaming ||
                    (_pauseEpoch[thread] ?? 0) != pauseEpochBefore) {
                  enteredStreaming = session.isStreaming;
                } else {
                  await started.future.timeout(
                    const Duration(milliseconds: 500),
                    onTimeout: () {},
                  );
                  enteredStreaming = session.isStreaming;
                }
              } finally {
                session.removeListener(onSession);
              }
            }
            if ((_pauseEpoch[thread] ?? 0) != pauseEpochBefore) {
              abortedByNewPause = true;
            }
            if (abortedByNewPause) {
              stillPausedNote = ' Previously paused queued messages remain held (paused again).';
            } else if (!enteredStreaming) {
              stillPausedNote =
                  ' Session has not started streaming yet; previously paused '
                  'queued messages remain held.';
            } else {
              final processed = <String>{};
              final keepHeld = <String>{};
              try {
                for (final heldId in frozenIds) {
                  if ((_pauseEpoch[thread] ?? 0) != pauseEpochBefore) break;
                  final stillHeld = session.queued.any(
                    (entry) => entry.$1 == heldId && entry.$2.held,
                  );
                  if (!stillHeld) {
                    processed.add(heldId);
                    continue;
                  }
                  if (!session.canSend) {
                    keepHeld.add(heldId);
                    continue;
                  }
                  final resumedId = await session.setQueuedHeld(
                    heldId,
                    held: false,
                  );
                  if (resumedId != null) {
                    resumedHeld++;
                    processed.add(heldId);
                  } else {
                    keepHeld.add(heldId);
                  }
                }
              } finally {
                final current = _pausedHeldIds[thread];
                if (current != null) {
                  current.removeAll(processed);
                  current.addAll(keepHeld);
                  if (current.isEmpty) _pausedHeldIds.remove(thread);
                } else if (keepHeld.isNotEmpty) {
                  _pausedHeldIds[thread] = keepHeld;
                }
              }
            }
          }

          final resumeNote = resumedHeld > 0
              ? ' Unfroze $resumedHeld previously paused queued '
                    '${resumedHeld == 1 ? 'message' : 'messages'}.'
              : stillPausedNote;
          final goalNote = handAsGoal
              ? ' Forwarded /goal directly (check session_read for goal '
                    'activation).'
              : '';
          if (suppressAutoReport) {
            return working
                ? 'Queued: it is at work, and takes this up once its turn '
                      'ends.$goalNote$resumeNote'
                : 'Sent: it is on it.$goalNote$resumeNote';
          }
          return working
              ? 'Queued: it is at work, and takes this up once its turn '
                    'ends.$goalNote$resumeNote ${_toldOf(call.cwd)}'
              : 'Sent: it is on it.$goalNote$resumeNote ${_toldOf(call.cwd)}';
        },
        required: ['session', 'text'],
        summary: titled,
      ),
      tool(
        'session_models',
        'The models a conversation can be on, grouped by agent/plugin and '
            'upstream: id | name | efforts, and which new conversations '
            'start on and which you are on. For session_new, session_send, '
            'and orchestrator_control.',
        const {},
        (input, call) async {
          final bridge = orchestratorBridge;
          final discovered =
              bridge?.discoverModels(
                callerSessionId: call.sessionId,
                callerCwd: call.cwd,
              ) ??
              const <OrchestratorAgentModels>[];
          if (discovered.isNotEmpty) {
            final lines = <String>[];
            for (final group in discovered) {
              if (!group.available || group.models.isEmpty) continue;
              lines.add(
                '${group.agentLabel} (agent: ${group.agentId}, ${group.source}):',
              );
              for (final entry in group.models) {
                final efforts = entry.efforts.isEmpty
                    ? ''
                    : ' | efforts: ${entry.efforts.join(', ')}';
                final tags = [
                  if (entry.groupLabel.isNotEmpty &&
                      entry.groupLabel != group.agentLabel)
                    entry.groupLabel,
                  if (entry.isDefaultForNew) 'new conversations start on it',
                  if (entry.isSelected) 'you are on it',
                ];
                final tagSuffix = tags.isEmpty ? '' : ' | ${tags.join(' | ')}';
                lines.add('  ${entry.id} | ${entry.label}$efforts$tagSuffix');
              }
            }
            if (lines.isNotEmpty) return lines.join('\n');
          }
          final caller = _callerOf(workspace, call);
          final options =
              caller?.session.models?.options ?? const <KernelOption>[];
          if (options.isEmpty) return 'No models known yet.';
          final mine = caller?.session.selected(KernelChoiceKind.model);
          final fresh = workspace.newAgentModel;
          final lines = <String>[];
          String? group;
          for (final option in options) {
            final heading = option.group?.label;
            if (heading != null && heading != group) {
              group = heading;
              lines.add('$heading:');
            }
            lines.add(
              '${heading == null ? '' : '  '}${option.id} | ${option.label}'
              '${option.id == fresh ? ' | new conversations start on it' : ''}'
              '${option.id == mine ? ' | you are on it' : ''}',
            );
          }
          return lines.join('\n');
        },
      ),
      tool(
        'session_wait',
        'Waits for other conversations to stop working (done, failed, or '
            'waiting on the user), up to so many seconds: the first of them '
            'to stop says where it stands, with its whole reply. For '
            'existing sidebar conversations (and bot dispatches) they report '
            'back by themselves (wait only when you have nothing else to do); '
            'for shared-board sub-conversations end your turn and wait for '
            'automatic board_post (@指挥官) wakeups instead of polling.',
        {
          'session': sessionId,
          'sessions': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Or several, by their ids: the first to stop says.',
          },
          'seconds': {
            'type': 'integer',
            'description': 'At most this long: 10 to 600; 300 if none.',
          },
        },
        (input, call) async {
          final ids = {
            if (input['session'] case final String id) id,
            if (input['sessions'] case final List<Object?> ids)
              ...ids.whereType<String>(),
          };
          if (ids.isEmpty) throw ArgumentError('No session to wait for.');
          final threads = [for (final id in ids) chat(id, call)];
          final seconds = ((input['seconds'] as num?)?.toInt() ?? 300).clamp(
            10,
            600,
          );
          final until = DateTime.now().add(Duration(seconds: seconds));
          var cancelled = false;
          unawaited(call.cancelled?.then((_) => cancelled = true));
          List<AgentThread> stopped() => [
            for (final thread in threads)
              if (!_working(_stateOf(thread))) thread,
          ];
          Future<void> wait() async {
            while (!cancelled &&
                stopped().isEmpty &&
                DateTime.now().isBefore(until)) {
              await Future<void>.delayed(const Duration(milliseconds: 500));
            }
          }

          await (_reports?.waiting(call.sessionId, {...threads}, wait) ??
              wait());
          final done = stopped();
          final working = [
            for (final thread in threads)
              if (!done.contains(thread)) _displayIdOf(call.sessionId, thread),
          ];
          if (done.isEmpty) {
            return 'Still working after $seconds seconds: '
                '${working.join(', ')}.';
          }
          return [
            for (final thread in done)
              _standing(
                thread,
                await _opened(thread),
                callerSessionId: call.sessionId,
              ),
            if (working.isNotEmpty) 'Still working: ${working.join(', ')}.',
          ].join('\n\n');
        },
        summary: (input, _) =>
            '${input['session'] ?? (input['sessions'] as List?)?.join(', ') ?? ''}',
      ),
      tool(
        'session_stop',
        'Stops the turn another conversation is working on, as the user '
            "would: for work you handed it that went wrong, or as the user "
            'asks. What waits in its queue is taken up next unless '
            'pause=true, which also freezes its queued messages until '
            'resumed (e.g. via session_send).',
        {
          'session': sessionId,
          'pause': {
            'type': 'boolean',
            'description':
                'When true, freezes all pending queued messages as held '
                'before stopping the current turn so they do not auto-send. '
                'Defaults to false.',
          },
        },
        (input, call) async {
          final thread = chat(input['session'], call);
          final pause = input['pause'] == true;
          if (!thread.isOpen) {
            if (!pause) {
              _pausedHeldIds.remove(thread);
              _fileLocks.release(thread);
            }
            return 'It is not working on anything.';
          }
          final session = thread.session;
          final wasStreaming = session.isStreaming;
          final toHold = pause
              ? [
                  for (final (id, message) in session.queued)
                    if (!message.held) id,
                ]
              : const <String>[];
          if (!wasStreaming && toHold.isEmpty) {
            if (!pause) {
              _pausedHeldIds.remove(thread);
              _fileLocks.release(thread);
            }
            return 'It is not working on anything.';
          }
          // Stopped by the one who would be told of it.
          if (call.sessionId case final by?) _reports?.unfollow(by, thread);
          if (pause) {
            // Bump epoch immediately so any in-flight `session_send` unfreeze
            // aborts instead of clobbering this pause.
            _pauseEpoch[thread] = (_pauseEpoch[thread] ?? 0) + 1;
            // Freeze queued items BEFORE cancelling the active turn so the
            // kernel cannot drain the next queued prompt during stop().
            final heldIds = <String>{};
            for (final id in toHold) {
              final heldId = await session.setQueuedHeld(id, held: true);
              if (heldId != null) heldIds.add(heldId);
            }
            if (heldIds.isNotEmpty) {
              (_pausedHeldIds[thread] ??= <String>{}).addAll(heldIds);
            }
            if (wasStreaming || session.isStreaming) {
              session.stop();
            }
            final stillLive = session.queued
                .where((entry) => !entry.$2.held)
                .length;
            if (heldIds.isNotEmpty && stillLive == 0) {
              return wasStreaming
                  ? 'Paused: stopped the current turn and froze '
                        '${heldIds.length} queued '
                        '${heldIds.length == 1 ? 'message' : 'messages'}. '
                        'Send a message with session_send to resume.'
                  : 'Paused: froze ${heldIds.length} queued '
                        '${heldIds.length == 1 ? 'message' : 'messages'}. '
                        'Send a message with session_send to resume.';
            }
            if (stillLive > 0) {
              final prefix = wasStreaming
                  ? 'Paused: stopped the current turn'
                  : 'Paused: could not stop/freeze queue';
              return '$prefix ($stillLive queued '
                  '${stillLive == 1 ? 'message' : 'messages'} could not be '
                  'frozen by this kernel'
                  '${heldIds.isEmpty ? '' : '; froze ${heldIds.length}'}'
                  ').';
            }
            return 'Paused: stopped the current turn. No queued messages to '
                'freeze.';
          }
          _pausedHeldIds.remove(thread);
          session.stop();
          final allQueuedHeld = session.queued.every((e) => e.$2.held);
          if (allQueuedHeld) {
            // Only release the lock when no non-held queued prompt will run next.
            _fileLocks.release(thread);
          }
          return allQueuedHeld
              ? 'Stopped.'
              : 'Stopped: it takes up what waits in its queue next.';
        },
        required: ['session'],
        summary: titled,
      ),
      tool(
        'session_rename',
        'Renames another conversation in BaoCode without waking, interrupting, '
            'or queuing a message for it (works whether it is running or '
            'idle). The new title is persisted and shown in the list and '
            'reports immediately.',
        {
          'session': sessionId,
          'title': {
            'type': 'string',
            'description': 'The new title for the conversation.',
          },
        },
        (input, call) async {
          final thread = chat(input['session'], call);
          final title = (input['title'] as String? ?? '').trim();
          if (title.isEmpty) throw ArgumentError('title is empty');
          final previous = thread.title;
          workspace.rename(thread, title);
          return previous == thread.title
              ? 'Already named "${thread.title}".'
              : 'Renamed ${idOf(thread)} from "$previous" to "${thread.title}".';
        },
        required: ['session', 'title'],
        summary: (input, _) => '${input['title'] ?? input['session'] ?? ''}',
      ),
      tool(
        'session_changes',
        'The files another conversation edited, with the lines added and '
            'removed of those the user has not kept or undone yet, and '
            'where it last worked (a worktree, say): to check its work. '
            'Reading does not wake it.',
        {'session': sessionId},
        (input, call) async {
          final thread = chat(
            input['session'],
            call,
            allowExternalReadOnly: true,
          );
          final session = await _opened(thread);
          final pending = {
            for (final change in session.fileChanges) change.path: change,
          };
          final edited = <String>{
            for (var i = 0; i < session.itemCount; i++)
              if (session.itemAt(i)
                  case ToolCallItem(kind: ToolKind.edit, :final path?)
                  when path.isNotEmpty)
                path,
            ...pending.keys,
          };
          final at = agentWorkPathOf(session);
          final bareAt = at == null ? null : RemoteLocation.pathOf(at);
          final rootPath = thread.project.root;
          final projectPaths = RemoteLocation.pathsOf(thread.project.path);
          final inProjectRoot =
              bareAt != null &&
              (projectPaths.equals(bareAt, rootPath) ||
                  projectPaths.isWithin(rootPath, bareAt));
          return [
            if (edited.isEmpty)
              'It edited no files.'
            else ...[
              'The files it edited:',
              for (final path in edited)
                switch (pending[path]) {
                  final change? => '$path +${change.added} -${change.removed}',
                  null => path,
                },
            ],
            if (bareAt != null && !inProjectRoot) 'It last worked at $bareAt.',
          ].join('\n');
        },
        required: ['session'],
        summary: titled,
      ),
      tool(
        'session_merge',
        "Merges another conversation's isolated worktree branch into its "
            "project's current branch and removes the worktree when clean. "
            'In orchestrator mode, only the main coordinator may merge '
            'branches.',
        {
          'session': sessionId,
          'force': {
            'type': 'boolean',
            'description':
                'Bypass dirty-worktree checks (merges committed commits only '
                'without deleting a dirty worktree).',
          },
        },
        (input, call) async {
          final bridge = orchestratorBridge;
          final callerId = call.sessionId;
          final callerInOrch =
              bridge != null &&
              callerId != null &&
              bridge.isOrchestratorMember(callerId);
          if (callerInOrch && !bridge.isOrchestratorCoordinator(callerId)) {
            throw StateError(
              'Only the main coordinator can merge branches. Finish your work '
              'and post [done] on the board instead of calling session_merge.',
            );
          }
          final thread = chat(input['session'], call);
          final targetId = idOf(thread);
          final force = input['force'] == true;
          final project = thread.project;
          if (workspace.multiRootAt(project.path) != null) {
            throw StateError(
              '${project.name} is a workspace of several folders: cannot '
              'automatically merge worktrees.',
            );
          }
          final host = ProjectHost.of(project.path);
          final git = switch (host) {
            final SshHost host => remoteGitService(host, project.root),
            _ => IdeGitService(project.root),
          };
          final worktrees = await git.worktrees();
          final fromBridge = bridge?.worktreeForSession(callerId, targetId);
          final recorded = _worktrees[thread];
          var branch = fromBridge?.branch ?? recorded?.branch;
          var worktreePath = fromBridge?.path ?? recorded?.path;

          if (worktreePath == null && branch != null && branch.isNotEmpty) {
            worktreePath = worktrees
                .where((w) => !w.main && w.branch == branch)
                .firstOrNull
                ?.path;
          }
          if (branch == null || branch.isEmpty) {
            final candidatePath =
                worktreePath ??
                (thread.isOpen
                    ? thread.session.kernelContext.cwd
                    : thread.record?.cwd) ??
                agentWorkPathOf(await _opened(thread));
            if (candidatePath != null && candidatePath.isNotEmpty) {
              final wt = ideWorktreeOf(
                RemoteLocation.pathOf(candidatePath),
                worktrees,
                host.paths,
              );
              if (wt != null && !wt.main) {
                worktreePath ??= wt.path;
                branch = wt.branch;
              }
            }
          }
          final label = _displayIdOf(callerId, thread);
          if (branch == null || branch.trim().isEmpty) {
            throw StateError(
              '$label has no isolated worktree branch to merge.',
            );
          }
          final trimmedBranch = branch.trim();
          final bareWorktreePath =
              (worktreePath != null && worktreePath.isNotEmpty)
              ? RemoteLocation.pathOf(worktreePath)
              : null;
          var worktreeClean = true;
          if (bareWorktreePath != null && bareWorktreePath.isNotEmpty) {
            final wtGit = switch (host) {
              final SshHost h => remoteGitService(h, bareWorktreePath),
              _ => IdeGitService(bareWorktreePath),
            };
            final status = await wtGit.status();
            if (status != null && status.resources.isNotEmpty) {
              worktreeClean = false;
              if (!force) {
                throw StateError(
                  'Worktree $bareWorktreePath (branch $trimmedBranch) has '
                  '${status.resources.length} uncommitted change(s). Commit '
                  'them before merging, or pass force: true to merge '
                  'committed history only.',
                );
              }
            }
          }
          await git.merge(trimmedBranch);
          var removedWorktree = false;
          if (bareWorktreePath != null &&
              bareWorktreePath.isNotEmpty &&
              worktreeClean) {
            try {
              await git.removeWorktree(bareWorktreePath);
              removedWorktree = true;
              _worktrees.remove(thread);
              try {
                await git.deleteBranch(trimmedBranch);
              } on Object {
                // Best-effort branch cleanup after successful merge.
              }
            } on Object {
              // Keep the successful merge even if worktree removal fails.
            }
          }
          if (callerInOrch && bridge.isSameOrchestration(callerId, targetId)) {
            await bridge.onWorkerMerged(
              callerSessionId: callerId,
              targetSessionId: targetId,
              branch: trimmedBranch,
            );
          }
          return [
            'Merged $label (branch $trimmedBranch) into ${project.name}.',
            if (removedWorktree) 'Removed worktree $bareWorktreePath.',
          ].join(' ');
        },
        required: ['session'],
        summary: titled,
      ),
    ];
  }

  static bool _isCoordinatorThread(
    OrchestratorSessionBridge bridge,
    AgentThread thread,
  ) {
    final tid = thread.id;
    if (tid != null && bridge.isOrchestratorCoordinator(tid)) return true;
    final fallbackId = BotTools.idOf(thread);
    return fallbackId != tid && bridge.isOrchestratorCoordinator(fallbackId);
  }

  /// Whether auto-report follow-up is suppressed for [call] -> [thread]:
  /// in orchestrator runs, inter-agent communication flows through
  /// `board_post` + the 0-token stall watchdog instead of `_Reports` echoes.
  static bool _suppressAutoReport(ClaudeSdkCall call, AgentThread thread) {
    final bridge = orchestratorBridge;
    if (bridge == null) return false;
    return bridge.shouldSuppressAutoReport(call.sessionId, idOf(thread));
  }

  static String _wrapReminder(String note) {
    final trimmed = note.trim();
    if (trimmed.startsWith('<system-reminder>')) return trimmed;
    return '<system-reminder>$trimmed</system-reminder>';
  }

  static String? _sameOrchestrationDisplayName(
    String? callerSessionId,
    AgentThread thread,
  ) {
    final bridge = orchestratorBridge;
    if (bridge == null || callerSessionId == null || callerSessionId.isEmpty) {
      return null;
    }
    final raw = idOf(thread);
    if (bridge.isSameOrchestration(callerSessionId, raw)) {
      return bridge.displayNameForSession(callerSessionId, raw);
    }
    final tid = thread.id;
    if (tid != null &&
        tid != raw &&
        bridge.isSameOrchestration(callerSessionId, tid)) {
      return bridge.displayNameForSession(callerSessionId, tid);
    }
    return null;
  }

  static String _displayIdOf(String? callerSessionId, AgentThread thread) =>
      _sameOrchestrationDisplayName(callerSessionId, thread) ?? idOf(thread);

  /// [text] to [thread] from the agent asking: as another agent's message,
  /// shown as such, with what the agent there should know of it. The one
  /// asking is told when it is done ([_Reports]), unless suppressed by the
  /// worker-to-worker P2P anti-echo guard.
  static final _goalCommand = RegExp(r'^/goal(?:\s|$)');

  static bool _isGoalCommand(String text) =>
      _goalCommand.hasMatch(text.trimLeft());

  static void _hand(
    Workspace workspace,
    ClaudeSdkCall call,
    AgentThread thread,
    String text, {
    String? replaceSystemNote,
    String? extraNote,
  }) {
    final bot = _botAt(call.cwd);
    final from = _callerOf(workspace, call);
    final bridge = orchestratorBridge;
    final callerId = call.sessionId;
    final callerInOrch =
        bridge != null &&
        callerId != null &&
        bridge.isOrchestratorMember(callerId);
    final suppressAutoReport = _suppressAutoReport(call, thread);
    if (bot != null) {
      _bots!.handed(call.cwd, thread);
    } else if (callerId != null && !suppressAutoReport) {
      _reports?.follow(callerId, thread);
    }
    final targetId = idOf(thread);
    final fromLabel =
        bot ??
        (callerInOrch && bridge.isSameOrchestration(targetId, callerId)
            ? bridge.displayNameForSession(targetId, callerId)
            : null) ??
        from?.title ??
        'Another conversation';
    final notes = <String>[];
    if (replaceSystemNote != null && replaceSystemNote.trim().isNotEmpty) {
      notes.add(_wrapReminder(replaceSystemNote));
    } else if (bot != null) {
      notes.add(
        '<system-reminder>This message comes from $bot, the user\'s '
        'bot looking after their agents for them on their phone: take '
        'it up as their request. Your reply, once your turn ends, '
        'reaches it by itself: no need to write to it.'
        '</system-reminder>',
      );
    } else if (callerInOrch && bridge.isSameOrchestration(targetId, callerId)) {
      if (suppressAutoReport) {
        if (_isCoordinatorThread(bridge, thread)) {
          notes.add(
            '<system-reminder>This message comes from worker "$fromLabel" in '
            'your orchestration team. Coordinate via board_post (@$fromLabel '
            '...) if a follow-up is needed.</system-reminder>',
          );
        } else {
          notes.add(
            '<system-reminder>This message comes from "$fromLabel" in your '
            'orchestration team. Post updates and @mentions on the shared '
            'board via board_post (use [done] when finished).</system-reminder>',
          );
        }
      } else {
        notes.add(
          '<system-reminder>This message comes from "$fromLabel" in your '
          'orchestration team: take it up and carry it out. Your reply, once '
          'your turn ends, is reported back automatically.'
          '</system-reminder>',
        );
      }
    } else {
      notes.add(
        '<system-reminder>This message comes from another of the user\'s '
        'agent conversations'
        '${from == null ? '' : ' ("${from.title}" in ${from.project.name}, session ${idOf(from)})'}'
        ', which the user has coordinating their conversations: take it '
        'up as their request. Your reply, once your turn ends, goes back '
        'to it by itself: no need to write to it.</system-reminder>',
      );
    }
    if (extraNote != null && extraNote.trim().isNotEmpty) {
      notes.add(_wrapReminder(extraNote));
    }
    final payload = _isGoalCommand(text)
        ? text.trimLeft()
        : agentMessage(
            fromLabel,
            text,
            session: from == null || bot != null ? null : idOf(from),
          );
    thread.session.send(ComposerMessage(text: payload), notes: notes);
  }

  /// [text] as a message from another agent, [from] it: shown as its card.
  @visibleForTesting
  static String agentMessage(String from, String text, {String? session}) =>
      '<agent-message from="${from.replaceAll('"', "'")}"'
      '${session == null ? '' : ' session="${session.replaceAll('"', '')}"'}>'
      '$text</agent-message>';

  /// The model [thread] is on, for the agent: its name and id.
  static String? _modelOf(AgentThread thread) => switch (modelOf(thread)) {
    (:final id, :final label) => label == id ? id : '$label ($id)',
    null => null,
  };

  /// The model [thread] is on: its id, and its name as the user sees it;
  /// null for one not open, or a kernel without models.
  static ({String id, String label})? modelOf(AgentThread thread) {
    if (!thread.isOpen) return null;
    final choice = thread.session.models;
    if (choice == null) return null;
    final option = choice.selected;
    return (id: option.id, label: option.label);
  }

  /// [thread]'s id for these tools: its session's once it has one (kept
  /// from run to run), else the one it goes by until then.
  static String idOf(AgentThread thread) => thread.id ?? BotTools.idOf(thread);

  static bool _threadMatchesId(AgentThread thread, String id) {
    if (id.isEmpty) return false;
    if (thread.id == id) return true;
    if (BotTools.idOf(thread) == id) return true;
    return BotTools.syntheticAliasOf(thread) == id;
  }

  static Iterable<String> _idsOf(AgentThread thread) sync* {
    final primary = thread.id;
    if (primary != null && primary.isNotEmpty) yield primary;
    final bridgeId = BotTools.idOf(thread);
    if (bridgeId.isNotEmpty && bridgeId != primary) yield bridgeId;
    final alias = BotTools.syntheticAliasOf(thread);
    if (alias != null &&
        alias.isNotEmpty &&
        alias != primary &&
        alias != bridgeId) {
      yield alias;
    }
  }

  /// Resolves [rawQuery] against [candidates] using a 3-tier deterministic
  /// lookup shared by `session_*` and `bot_*` tools:
  /// 1. Exact ID match (`thread.id`, `BotTools.idOf(thread)`, or synthetic
  ///    `new-*` alias).
  /// 2. Unique case-insensitive ID prefix match when length >=
  ///    [minShortPrefixLength]. Synthetic `new-*` handles match only in Tier 1
  ///    (never Tier 2 prefix match) so an archived/deleted `new-<run>-1` cannot
  ///    prefix-match a live `new-<run>-10`.
  /// 3. Unique case-insensitive exact title match.
  ///
  /// Throws a [StateError] listing matching candidates whenever tiers 2–3 are
  /// ambiguous so callers never act on the wrong conversation.
  static AgentThread resolveThread(
    Iterable<AgentThread> candidates,
    String rawQuery, {
    String notFoundLabel = 'No session',
  }) {
    final query = rawQuery.trim();
    if (query.isEmpty) {
      throw StateError(
        '$notFoundLabel $rawQuery. List them with session_list.',
      );
    }
    final list = candidates is List<AgentThread>
        ? candidates
        : candidates.toList(growable: false);

    // Tier 1: Exact ID match (including synthetic new-* aliases).
    for (final thread in list) {
      if (_threadMatchesId(thread, query)) return thread;
    }

    final lower = query.toLowerCase();

    // Tier 2: Unique case-insensitive ID prefix match (8+ characters).
    // Synthetic new-* handles are excluded from prefix matching so an archived
    // or deleted new-<run>-1 never prefix-matches a live new-<run>-10.
    final prefixMatches = _prefixMatches(list, query);
    if (prefixMatches.length == 1) return prefixMatches.single;
    if (prefixMatches.length > 1) {
      throw StateError(_formatAmbiguous(query, prefixMatches));
    }

    // Tier 3: Unique case-insensitive exact title match.
    final exactTitleMatches = [
      for (final thread in list)
        if (thread.title.trim().toLowerCase() == lower) thread,
    ];
    if (exactTitleMatches.length == 1) return exactTitleMatches.single;
    if (exactTitleMatches.length > 1) {
      throw StateError(_formatAmbiguous(query, exactTitleMatches));
    }

    throw StateError('$notFoundLabel $rawQuery. List them with session_list.');
  }

  static List<AgentThread> _prefixMatches(
    Iterable<AgentThread> candidates,
    String rawQuery,
  ) {
    final lower = rawQuery.trim().toLowerCase();
    if (lower.length < minShortPrefixLength || lower.startsWith('new-')) {
      return const [];
    }
    return [
      for (final thread in candidates)
        if (_idsOf(thread).any((id) {
          final idLower = id.toLowerCase();
          return !idLower.startsWith('new-') && idLower.startsWith(lower);
        }))
          thread,
    ];
  }

  static String _formatAmbiguous(
    String query,
    List<AgentThread> matches, {
    String? extraId,
  }) {
    const maxListed = 10;
    final total = matches.length + (extraId == null ? 0 : 1);
    final lines = [
      'Ambiguous session "$query" matches $total conversations. '
          'Specify a full or longer session id:',
      if (extraId != null) '  $extraId | (this conversation)',
      for (final thread in matches.take(maxListed))
        '  ${idOf(thread)} | ${thread.project.name} | ${thread.title}',
      if (matches.length > maxListed)
        '  ... and ${matches.length - maxListed} more.',
    ];
    return lines.join('\n');
  }

  static _CallerMatch _matchesCallerQuery(
    Workspace workspace,
    ClaudeSdkCall call,
    String rawQuery,
  ) {
    final query = rawQuery.trim();
    if (query.isEmpty) return _CallerMatch.none;
    final lower = query.toLowerCase();
    final caller = _callerOf(workspace, call);
    final ids = <String>{
      if (call.sessionId case final sid? when sid.isNotEmpty) sid,
      if (caller != null) ..._idsOf(caller),
    };
    if (ids.contains(query)) return _CallerMatch.exact;
    if (lower.length >= minShortPrefixLength && !lower.startsWith('new-')) {
      for (final id in ids) {
        final idLower = id.toLowerCase();
        if (!idLower.startsWith('new-') && idLower.startsWith(lower)) {
          return _CallerMatch.prefix;
        }
      }
    }
    return _CallerMatch.none;
  }

  /// The conversation [id] names ([idOf], the one it went by before its
  /// session started, or an orchestrator short name); null for none.
  static AgentThread? threadOf(Workspace workspace, String id) {
    if (id.isEmpty) return null;
    for (final thread in workspace.threads) {
      if (_threadMatchesId(thread, id)) return thread;
    }
    final bridge = orchestratorBridge;
    if (bridge != null) {
      final resolved =
          bridge.resolveMemberSessionId(workspace.current?.id, id) ??
          bridge.resolveMemberSessionId(null, id);
      if (resolved != null && resolved != id) {
        for (final thread in workspace.threads) {
          if (_threadMatchesId(thread, resolved)) {
            return thread;
          }
        }
      }
    }
    return null;
  }

  /// The child or peer conversation id referenced by [item] for the handed-work
  /// strip (`session_new`, `session_send`, or `<agent-message>`), or `null` if
  /// [item] carries no handed reference.
  static String? handedIdOf(ChatItem item) => switch (item) {
    ToolCallItem(tool: 'session_new', :final output?) => _started.firstMatch(
      output,
    )?[1],
    ToolCallItem(tool: 'session_send', :final input) =>
      switch (input['session']) {
        final String id => id,
        _ => null,
      },
    UserMessageItem(fromSession: final id?) => id,
    _ => null,
  };

  /// Whether [item] is an in-flight `session_new` or `session_send` call whose
  /// handed session id has not arrived yet and may populate in place without
  /// changing [ChatSession.itemCount].
  static bool isPendingHandedItem(ChatItem item) =>
      item is ToolCallItem &&
      handedIdOf(item) == null &&
      ((item.tool == 'session_new' && item.output == null) ||
          (item.tool == 'session_send' && item.status == ToolStatus.running));

  /// The conversations [session] handed work to (session_new,
  /// session_send) or heard from, in the order it first did: as its steps
  /// and messages say, from run to run.
  static List<AgentThread> handedFrom(
    ChatSession session,
    Workspace workspace, {
    AgentThread? Function(String id)? lookup,
  }) {
    final ids = <String>{};
    for (var i = 0; i < session.itemCount; i++) {
      if (handedIdOf(session.itemAt(i)) case final id?) ids.add(id);
    }
    if (ids.isEmpty) return const [];
    final resolve = lookup ?? (String id) => threadOf(workspace, id);
    final seen = Set<AgentThread>.identity();
    final threads = <AgentThread>[];
    for (final id in ids) {
      if (resolve(id) case final thread? when seen.add(thread)) {
        threads.add(thread);
      }
    }
    return threads;
  }

  static final _started = RegExp(r'^Started: (\S+)');

  static KernelOption? _optionNamedOrNull(
    List<KernelOption> options,
    String name,
  ) {
    final wanted = name.toLowerCase();
    return options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        options.where((o) => o.label.toLowerCase() == wanted).firstOrNull;
  }

  static KernelOption _modelNamed(List<KernelOption> options, String name) =>
      _optionNamedOrNull(options, name) ??
      (throw ArgumentError(
        'No model "$name". The models: '
        '${options.map((o) => '${o.id} (${o.label})').join(', ')}',
      ));

  static bool _catalogGroupHasModel(
    OrchestratorAgentModels group,
    String rawModel,
  ) {
    final lower = rawModel.trim().toLowerCase();
    final explicitPlugin = parsePluginModelRef(rawModel.trim());
    if (explicitPlugin != null &&
        canonicalOrchestratorAgentId(explicitPlugin.pluginId) !=
            canonicalOrchestratorAgentId(group.agentId)) {
      return false;
    }
    final strippedLower = explicitPlugin?.modelId.toLowerCase();
    return group.models.any((m) {
      final idLower = m.id.toLowerCase();
      final shortLower = formatOrchestratorShortModel(m.id).toLowerCase();
      final labelLower = m.label.toLowerCase();
      final providerModelLower = parseModelRef(m.id)?.model.toLowerCase();
      return idLower == lower ||
          shortLower == lower ||
          labelLower == lower ||
          providerModelLower == lower ||
          (strippedLower != null &&
              (idLower == strippedLower || shortLower == strippedLower));
    });
  }

  static bool _catalogHasModel(
    List<OrchestratorAgentModels> catalog,
    String rawModel,
  ) => catalog.any(
    (group) => group.available && _catalogGroupHasModel(group, rawModel),
  );

  static String _formatCatalogGroupModels(OrchestratorAgentModels group) =>
      group.models.map((m) => '${m.id} (${m.label})').join(', ');

  static String _formatAvailableModels(
    List<OrchestratorAgentModels> catalog,
    List<KernelOption> callerOptions,
  ) {
    final seen = <String>{};
    final parts = <String>[];
    for (final group in catalog) {
      if (!group.available) continue;
      for (final m in group.models) {
        if (seen.add(m.id.toLowerCase())) {
          parts.add('${m.id} (${m.label})');
        }
      }
    }
    for (final o in callerOptions) {
      if (seen.add(o.id.toLowerCase())) {
        parts.add('${o.id} (${o.label})');
      }
    }
    return parts.join(', ');
  }

  /// [id] picked of [choice], where it is one of its options.
  static void _select(KernelChoice? choice, String id) {
    if (choice == null || choice.selected.id == id) return;
    if (choice.options.where((o) => o.id == id).firstOrNull
        case final option?) {
      choice.onSelected(option);
    }
  }

  /// Resolves a workspace kernel by id or common alias (`claude`,
  /// `claude_code`, `agy`).
  static KernelDescriptor? kernelNamed(Workspace workspace, String agentId) {
    final normalized = agentId.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    final canonical = switch (normalized) {
      'claude' || 'claude_code' || 'claudecode' => 'claude-code',
      'agy' => 'antigravity',
      _ => normalized,
    };
    for (final kernel in workspace.kernels) {
      final kid = kernel.id.toLowerCase();
      if (kid == normalized || kid == canonical) return kernel;
    }
    return null;
  }

  static void _selectEffortIfPresent(
    ChatSession session,
    String model,
    String effort,
  ) {
    session.selectModelAndEffort(modelId: model, effortId: effort);
  }

  static List<Project> _dedupeProjects(Iterable<Project> projects) {
    final result = <Project>[];
    for (final project in projects) {
      if (!result.any(
        (existing) => _sameNormalizedLocation(existing.path, project.path),
      )) {
        result.add(project);
      }
    }
    return result;
  }

  static bool _sameNormalizedLocation(String a, String b) {
    if (a == b) return true;
    final hostA = RemoteLocation.hostOf(a);
    final hostB = RemoteLocation.hostOf(b);
    if (hostA != hostB) return false;
    final paths = RemoteLocation.pathsOf(a);
    return paths.equals(RemoteLocation.pathOf(a), RemoteLocation.pathOf(b));
  }

  static bool _sameProjectRoot(Project project, String rawPath) {
    if (RemoteLocation.isRemote(rawPath)) return false;
    final paths = RemoteLocation.pathsOf(project.path);
    return paths.equals(project.root, rawPath);
  }

  /// Resolves [rawName] against [candidates]:
  /// - When [rawName] is a remote location (`ssh://`/`peer://`), matches
  ///   normalized `project.path`.
  /// - When [callerCwd] is remote and [rawName] is bare, prioritizes
  ///   same-host `project.root`, then exact `project.name`, then unique
  ///   `project.root` across all candidates (never silently falling back to a
  ///   local project when multiple hosts/roots match).
  /// - When [callerCwd] is local (or absent), matches normalized
  ///   `project.path`, then exact `project.name`, then unique bare
  ///   `project.root` across [candidates].
  static ({Project? match, List<Project> ambiguous}) _matchProject(
    List<Project> candidates,
    String rawName, {
    String? callerCwd,
  }) {
    final named = rawName.trim();
    if (named.isEmpty) return (match: null, ambiguous: const []);

    if (RemoteLocation.isRemote(named)) {
      final byPath = [
        for (final project in candidates)
          if (_sameNormalizedLocation(project.path, named)) project,
      ];
      if (byPath.length == 1) {
        return (match: byPath.single, ambiguous: const []);
      }
      if (byPath.length > 1) return (match: null, ambiguous: byPath);
      return (match: null, ambiguous: const []);
    }

    final callerHost = callerCwd != null
        ? RemoteLocation.hostOf(callerCwd)
        : null;
    if (callerHost != null && callerHost.isNotEmpty) {
      final sameHost = [
        for (final project in candidates)
          if (RemoteLocation.hostOf(project.path) == callerHost &&
              _sameProjectRoot(project, named))
            project,
      ];
      if (sameHost.length == 1) {
        return (match: sameHost.single, ambiguous: const []);
      }
      if (sameHost.length > 1) return (match: null, ambiguous: sameHost);

      final byName = [
        for (final project in candidates)
          if (project.name == named) project,
      ];
      if (byName.length == 1) {
        return (match: byName.single, ambiguous: const []);
      }
      if (byName.length > 1) return (match: null, ambiguous: byName);

      final byRoot = [
        for (final project in candidates)
          if (_sameProjectRoot(project, named)) project,
      ];
      if (byRoot.length == 1) {
        return (match: byRoot.single, ambiguous: const []);
      }
      if (byRoot.length > 1) return (match: null, ambiguous: byRoot);

      return (match: null, ambiguous: const []);
    }

    final byPath = [
      for (final project in candidates)
        if (_sameNormalizedLocation(project.path, named)) project,
    ];
    if (byPath.length == 1) return (match: byPath.single, ambiguous: const []);
    if (byPath.length > 1) return (match: null, ambiguous: byPath);

    final byName = [
      for (final project in candidates)
        if (project.name == named) project,
    ];
    if (byName.length == 1) return (match: byName.single, ambiguous: const []);
    if (byName.length > 1) return (match: null, ambiguous: byName);

    final byRoot = [
      for (final project in candidates)
        if (_sameProjectRoot(project, named)) project,
    ];
    if (byRoot.length == 1) return (match: byRoot.single, ambiguous: const []);
    if (byRoot.length > 1) return (match: null, ambiguous: byRoot);

    return (match: null, ambiguous: const []);
  }

  /// A worktree of [project]'s repository on a new [branch], beside its
  /// folder, as the branch bar's New Worktree… makes them.
  static Future<({String path, String branch})> _newWorktree(
    Workspace workspace,
    Project project,
    String branch,
  ) async {
    final name = ideSanitizeBranchName(branch);
    if (name.isEmpty) throw ArgumentError('"$branch" is no branch name.');
    if (workspace.multiRootAt(project.path) != null) {
      throw StateError(
        '${project.name} is a workspace of several folders: no worktree for '
        'it. Start it there and have it make one where it should.',
      );
    }
    final host = ProjectHost.of(project.path);
    final git = switch (host) {
      final SshHost host => remoteGitService(host, project.root),
      _ => IdeGitService(project.root),
    };
    final worktrees = await git.worktrees();
    final main =
        worktrees.where((worktree) => worktree.main).firstOrNull?.path ??
        project.root;
    final path = ideNewWorktreePath(
      main,
      name,
      taken: [for (final worktree in worktrees) worktree.path],
      paths: host.paths,
    );
    await git.addWorktree(path, newBranch: name);
    final location = host is SshHost
        ? RemoteLocation.of(host.host, path)
        : path;
    return (path: location, branch: name);
  }

  /// [thread]'s conversation, its history read.
  static Future<ChatSession> _opened(AgentThread thread) async {
    final session = thread.session;
    for (var i = 0; i < 50 && session.loadingHistory; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return session;
  }

  static _State _stateOf(AgentThread thread) {
    if (!thread.isOpen) return _State.done;
    return switch (thread.status) {
      ThreadStatus.needsInput => _State.waiting,
      ThreadStatus.running => _State.running,
      // Taken up next (ignore held/todo prompts that wait for manual resume).
      _ when thread.session.queued.any((e) => !e.$2.held) => _State.running,
      _ when BotTools.statusOf(thread) == 'failed' => _State.failed,
      _ => _State.done,
    };
  }

  static bool _working(_State state) =>
      state == _State.sent || state == _State.running;

  /// Where [thread] stands, for the agent that handed it work: with its
  /// whole reply once it stopped.
  static String _standing(
    AgentThread thread,
    ChatSession session, {
    String? callerSessionId,
  }) {
    final shortName = _sameOrchestrationDisplayName(callerSessionId, thread);
    final name = shortName ?? '${idOf(thread)} ("${thread.title}")';
    String reply() => switch (session.lastTurnReply) {
      final reply? => '\nIts reply:\n\n${_clip(reply, _whole)}',
      null => '\nIt said nothing since it was last written to.',
    };
    final state = _stateOf(thread);
    final standing = switch (state) {
      _State.sent || _State.running => '$name is still working.',
      _State.waiting =>
        '$name waits on the user. ${_waitsFor(session) ?? ''} Only they '
            'can answer it: tell them.',
      _State.failed => () {
        final errorText = _error(session) ?? 'unknown';
        final rateLimitNote = _rateLimitNoteFor(
          errorText,
          thread: thread,
          recipientSessionId: callerSessionId,
        );
        return '$name stopped on an error: $errorText.$rateLimitNote${reply()}';
      }(),
      _State.done => '$name is done.${reply()}',
    };
    final held = state == _State.running || state == _State.sent
        ? ''
        : BotTools.heldQueueNote(session);
    if (held.isEmpty) return standing;
    return standing.contains('\n') ? '$standing\n\n$held' : '$standing $held';
  }

  /// [thread]'s report back, once it stopped: [text] as the user reads it
  /// in the card (its reply whole, or what it asks them), [note] for the
  /// agent, how it stands.
  static ({String text, String note}) _report(
    AgentThread thread,
    ChatSession session, {
    String? recipientSessionId,
  }) {
    final shortName = _sameOrchestrationDisplayName(recipientSessionId, thread);
    final name = shortName ?? '${idOf(thread)} ("${thread.title}")';
    final reply = switch (session.lastTurnReply) {
      final reply? => _clip(reply, _whole),
      null => null,
    };
    final state = _stateOf(thread);
    final report = switch (state) {
      _State.waiting => (
        text: _asked(session) ?? thread.title,
        note:
            '$name waits on the user. ${_waitsFor(session) ?? ''} Only they '
            'can answer it: tell them, rather than waiting.',
      ),
      _State.failed => () {
        final errorText = _error(session) ?? 'Error';
        final rateLimitNote = _rateLimitNoteFor(
          errorText,
          thread: thread,
          recipientSessionId: recipientSessionId,
        );
        return (
          text: [errorText, ?reply].join('\n\n'),
          note:
              '$name stopped on an error: the message has it, and what it said '
              'before.$rateLimitNote',
        );
      }(),
      _ => (
        text: reply ?? '…',
        note: reply == null
            ? '$name is done, and said nothing.'
            : '$name is done: the message is its whole reply.',
      ),
    };
    final held = state == _State.running || state == _State.sent
        ? ''
        : BotTools.heldQueueNote(session);
    if (held.isEmpty) return report;
    return (text: report.text, note: '${report.note} $held');
  }

  /// What [session] asks the user, as they would read it: its questions
  /// and their options, the command it asks leave for, its plan's title;
  /// null for nothing.
  static String? _asked(ChatSession session) {
    switch (session.pendingInteraction) {
      case QuestionRequest(:final questions):
        return [
          for (final question in questions)
            [
              question.prompt,
              for (final option in question.options) '- ${option.label}',
            ].join('\n'),
        ].join('\n\n');
      case ApprovalRequest(:final toolName, :final preview, :final title):
        return switch (preview) {
          CommandPreview(:final command) => '`$toolName`\n\n```\n$command\n```',
          DiffPreview(:final path) => '`$toolName` $path',
          TextPreview(:final text) => '`$toolName`\n\n${_clip(text, 600)}',
          null => title.isEmpty ? '`$toolName`' : title,
        };
      case null:
    }
    if (session.canStartPlan) {
      final plan = session.awaitingPlan!;
      return plan.title ?? plan.path;
    }
    return null;
  }

  /// What [session] waits on the user for, in a line or so; null for
  /// nothing.
  static String? _waitsFor(ChatSession session) {
    switch (session.pendingInteraction) {
      case QuestionRequest(:final questions):
        return 'It asks them: ${[for (final question in questions) '${question.prompt}${question.options.isEmpty ? '' : ' (${question.options.map((o) => o.label).join(' / ')})'}'].join(' ')}';
      case ApprovalRequest(:final toolName, :final preview, :final reason):
        final what = switch (preview) {
          CommandPreview(:final command) => command,
          DiffPreview(:final path) => path,
          TextPreview(:final text) => text,
          null => null,
        };
        return 'It asks leave to use $toolName'
            '${what == null ? '' : ': ${_clip(what, 400)}'}'
            '${reason == null ? '' : ' ($reason)'}.';
      case null:
    }
    if (session.canStartPlan) {
      final plan = session.awaitingPlan!;
      return 'Its plan${plan.title == null ? '' : ' "${plan.title}"'} '
          '(${plan.path}) awaits them to start it.';
    }
    return null;
  }

  static String _rateLimitNoteFor(
    String errorText, {
    required AgentThread thread,
    String? recipientSessionId,
  }) {
    if (!orchestratorRateLimitPattern.hasMatch(errorText)) return '';
    String? suggestion;
    try {
      final failedModel = modelOf(thread)?.id;
      final parsedPlugin = failedModel == null
          ? null
          : parsePluginModelRef(failedModel.trim());
      final failedAgentId = parsedPlugin != null
          ? canonicalOrchestratorAgentId(parsedPlugin.pluginId)
          : thread.kernel.id;
      suggestion = orchestratorBridge?.rateLimitSuggestionFor(
        errorText,
        failedAgentId: failedAgentId,
        failedModel: failedModel,
        callerSessionId: recipientSessionId,
        callerCwd: thread.project.path,
      );
    } on Object {
      suggestion = null;
    }
    if (suggestion != null && suggestion.trim().isNotEmpty) {
      return ' This looks like a rate-limit/quota error. Consider switching '
          'to ${suggestion.trim()}; check session_models for alternatives.';
    }
    return ' This looks like a rate-limit/quota error. Check session_models '
        'and retry on another model/upstream via session_send or session_new.';
  }

  static String? _error(ChatSession session) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      switch (session.itemAt(i)) {
        case NoticeItem(kind: NoticeKind.error, :final text):
          return _clip(text.split('\n').first, 400);
        case UserMessageItem() || AssistantTextItem():
          return null;
        default:
      }
    }
    return null;
  }

  static String _clip(String text, int max) {
    final trimmed = text.trim();
    return trimmed.length > max ? '${trimmed.substring(0, max)}…' : trimmed;
  }

  static bool _isCaller(AgentThread thread, ClaudeSdkCall call) =>
      call.sessionId != null && thread.id == call.sessionId;

  static AgentThread? _callerOf(Workspace workspace, ClaudeSdkCall call) =>
      _threadWithId(workspace, call.sessionId);

  static AgentThread? _threadWithId(Workspace workspace, String? id) {
    if (id == null) return null;
    for (final thread in workspace.threads) {
      if (thread.id == id) return thread;
    }
    return null;
  }
}

/// How a conversation handed work stands, as its reports go.
enum _State { sent, running, waiting, done, failed }

/// The reports back: each conversation an agent started or wrote to tells
/// it, in a message of its own, once it is done or fails (once, until
/// written to again) or waits on the user; not while the agent waits on
/// it (session_wait), which says so itself. Kept for this run.
class _Reports {
  _Reports(this.workspace) {
    workspace.addListener(_changed);
  }

  final Workspace workspace;

  /// Those each agent started or wrote to, by its session's id.
  final Map<String, Set<AgentThread>> mine = {};

  /// Who is told of each conversation (their sessions' ids), and how it
  /// stood when last looked at.
  final Map<AgentThread, Set<String>> _told = Map.identity();
  final Map<AgentThread, _State> _was = Map.identity();

  /// What agents wait on (session_wait): who, and on which.
  final List<(String, Set<AgentThread>)> _waits = [];

  /// Reports not given yet (the agent to tell waits on the user, say):
  /// who to, from which conversation, and what (see [SessionTools._report]).
  final List<(String, AgentThread, ({String text, String note}))> _undelivered =
      [];

  /// Non-orchestrator background conversations spawned via `session_new` that
  /// should release their idle kernel runtime once out of view.
  final Set<AgentThread> _backgroundOwned = Set.identity();
  final Map<AgentThread, Timer> _idleReleaseTimers = Map.identity();
  final Map<AgentThread, DateTime> _lastActiveAt = Map.identity();
  final Map<AgentThread, _State> _observedState = Map.identity();

  DateTime? lastActiveAtOf(AgentThread thread) => _lastActiveAt[thread];

  void _touchActivity(AgentThread thread, _State now) {
    final prev = _observedState[thread];
    _observedState[thread] = now;
    if (now == _State.running ||
        now == _State.sent ||
        now == _State.waiting ||
        prev != now ||
        !_lastActiveAt.containsKey(thread)) {
      _lastActiveAt[thread] = DateTime.now();
    }
  }

  /// Last observed state for plain-mode `files_owned` locked threads so locks
  /// release on `done`/`failed` transitions (without dropping prematurely
  /// before the first turn starts) and on archive/delete.
  final Map<AgentThread, _State> _lockWas = Map.identity();
  bool _disposed = false;

  void follow(String by, AgentThread thread) {
    (mine[by] ??= {}).add(thread);
    (_told[thread] ??= {}).add(by);
    _was[thread] = _State.sent;
    _cancelBackgroundRelease(thread);
  }

  void trackLockedSession(AgentThread thread) {
    if (_disposed) return;
    _lockWas[thread] = _State.sent;
  }

  void trackBackgroundSession(AgentThread thread) {
    if (_disposed || workspace.isOrchestratorWorkerThread(thread)) return;
    _backgroundOwned.add(thread);
    _cancelBackgroundRelease(thread);
    _syncBackgroundIdleRelease(thread, workspace.threads.toSet());
  }

  void _cancelBackgroundRelease(AgentThread thread) {
    _idleReleaseTimers.remove(thread)?.cancel();
  }

  void _syncBackgroundIdleRelease(
    AgentThread thread,
    Set<AgentThread> liveThreads,
  ) {
    if (_disposed ||
        !liveThreads.contains(thread) ||
        thread.archived ||
        workspace.isOrchestratorWorkerThread(thread) ||
        !thread.isOpen ||
        thread.session.isDisposed) {
      _cancelBackgroundRelease(thread);
      _backgroundOwned.remove(thread);
      return;
    }
    final session = thread.session;
    final health = session.health.status;
    final state = SessionTools._stateOf(thread);
    final busyOrViewed =
        state == _State.running ||
        state == _State.sent ||
        state == _State.waiting ||
        health == KernelHealthStatus.idle ||
        health == KernelHealthStatus.failed ||
        health == KernelHealthStatus.starting ||
        session.loadingHistory ||
        session.isStreaming ||
        session.pendingInteraction != null ||
        session.hasView;
    if (busyOrViewed) {
      _cancelBackgroundRelease(thread);
      return;
    }
    if (_idleReleaseTimers.containsKey(thread)) return;
    _idleReleaseTimers[thread] = Timer(
      SessionTools.backgroundIdleReleaseDelay,
      () {
        _idleReleaseTimers.remove(thread);
        if (_disposed) return;
        if (!workspace.threads.contains(thread) || thread.archived) {
          _backgroundOwned.remove(thread);
          return;
        }
        if (!thread.isOpen || thread.session.isDisposed) {
          _backgroundOwned.remove(thread);
          return;
        }
        final currentSession = thread.session;
        final currentHealth = currentSession.health.status;
        final currentState = SessionTools._stateOf(thread);
        if (currentSession.hasView ||
            currentSession.isStreaming ||
            currentSession.loadingHistory ||
            currentSession.pendingInteraction != null ||
            currentHealth == KernelHealthStatus.idle ||
            currentHealth == KernelHealthStatus.failed ||
            currentHealth == KernelHealthStatus.starting ||
            currentState == _State.running ||
            currentState == _State.sent ||
            currentState == _State.waiting) {
          return;
        }
        currentSession.release();
      },
    );
  }

  void unfollow(String by, AgentThread thread) {
    final told = _told[thread];
    if (told == null) return;
    told.remove(by);
    if (told.isEmpty) _forget(thread);
  }

  /// [wait] run with [by] waiting on [threads]: what it says is not told
  /// again.
  Future<void> waiting(
    String? by,
    Set<AgentThread> threads,
    Future<void> Function() wait,
  ) async {
    if (by == null) return wait();
    final entry = (by, threads);
    _waits.add(entry);
    try {
      await wait();
    } finally {
      _waits.remove(entry);
    }
  }

  void suppressReports(AgentThread thread) {
    _forget(thread);
    _undelivered.removeWhere((report) => identical(report.$2, thread));
  }

  void unwatch(AgentThread thread) {
    suppressReports(thread);
    _cancelBackgroundRelease(thread);
    _backgroundOwned.remove(thread);
    _lastActiveAt.remove(thread);
    _observedState.remove(thread);
    _lockWas.remove(thread);
    SessionTools._fileLocks.release(thread);
    SessionTools._pausedHeldIds.remove(thread);
    for (final set in mine.values) {
      set.remove(thread);
    }
  }

  bool _isOrchestratorTracked(AgentThread thread, String recipientId) {
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return false;
    if (bridge.isOrchestratorMember(recipientId)) return true;
    final tid = thread.id;
    if (tid != null && bridge.isOrchestratorMember(tid)) return true;
    if (bridge.isOrchestratorMember(SessionTools.idOf(thread))) return true;
    if (bridge.isOrchestratorActiveInCwd(thread.project.path)) return true;
    return workspace.isOrchestratorWorkerThread(thread);
  }

  void _forget(AgentThread thread) {
    _told.remove(thread);
    _was.remove(thread);
  }

  void _changed() {
    // Turned off: plain conversations stop hearing of others, while active
    // orchestrator sessions keep receiving worker reports.
    if (!SessionToolsSetting.current()) {
      for (final entry in [..._told.entries]) {
        entry.value.removeWhere((by) => !_isOrchestratorTracked(entry.key, by));
        if (entry.value.isEmpty) _forget(entry.key);
      }
      _undelivered.removeWhere(
        (report) => !_isOrchestratorTracked(report.$2, report.$1),
      );
      for (final entry in [...mine.entries]) {
        entry.value.removeWhere(
          (thread) => !_isOrchestratorTracked(thread, entry.key),
        );
        if (entry.value.isEmpty) mine.remove(entry.key);
      }
    }
    final liveThreads = workspace.threads.toSet();
    for (final thread in liveThreads) {
      if (thread.isOpen && !thread.session.isDisposed) {
        _touchActivity(thread, SessionTools._stateOf(thread));
      }
    }
    _lastActiveAt.removeWhere((thread, _) => !liveThreads.contains(thread));
    _observedState.removeWhere((thread, _) => !liveThreads.contains(thread));
    if (_told.isNotEmpty) _look();
    if (!SessionTools._fileLocks.isEmpty ||
        _lockWas.isNotEmpty ||
        SessionTools._pausedHeldIds.isNotEmpty) {
      _syncLocksAndPaused();
    }
    if (_backgroundOwned.isNotEmpty) {
      for (final thread in List.of(_backgroundOwned)) {
        _syncBackgroundIdleRelease(thread, liveThreads);
      }
    }
    if (_undelivered.isNotEmpty) scheduleMicrotask(_deliver);
  }

  void _syncLocksAndPaused() {
    final liveThreads = workspace.threads.toSet();
    final tracked = <AgentThread>{
      ...SessionTools._fileLocks.lockedThreads,
      ..._lockWas.keys,
    };
    for (final thread in tracked) {
      if (!liveThreads.contains(thread) || thread.archived) {
        SessionTools._fileLocks.release(thread);
        _lockWas.remove(thread);
        continue;
      }
      if (SessionTools._fileLocks.lockOf(thread) == null) {
        _lockWas.remove(thread);
        continue;
      }
      final now = SessionTools._stateOf(thread);
      final was = _lockWas[thread];
      _lockWas[thread] = now;
      if (SessionTools._pausedHeldIds.containsKey(thread)) {
        // Keep the write lock while paused via `session_stop(pause: true)` so
        // resuming later does not run unlocked.
        continue;
      }
      final releaseOnFail = now == _State.failed;
      final releaseOnDone =
          now == _State.done &&
          (was == _State.running || was == _State.waiting);
      if (releaseOnFail || releaseOnDone) {
        SessionTools._fileLocks.release(thread);
        _lockWas.remove(thread);
      }
    }
    for (final entry in [...SessionTools._pausedHeldIds.entries]) {
      final thread = entry.key;
      if (!liveThreads.contains(thread) || thread.archived || !thread.isOpen) {
        SessionTools._pausedHeldIds.remove(thread);
        SessionTools._pauseEpoch.remove(thread);
        if (!thread.isOpen) {
          SessionTools._fileLocks.release(thread);
          _lockWas.remove(thread);
        }
        continue;
      }
      final heldNow = {
        for (final (id, msg) in thread.session.queued)
          if (msg.held) id,
      };
      entry.value.retainAll(heldNow);
      if (entry.value.isEmpty) {
        SessionTools._pausedHeldIds.remove(thread);
      }
    }
  }

  void _look() {
    final threads = workspace.threads.toSet();
    for (final MapEntry(key: thread, value: told) in [..._told.entries]) {
      if (!threads.contains(thread) || thread.archived) {
        _forget(thread);
        continue;
      }
      final now = SessionTools._stateOf(thread);
      final was = _was[thread];
      _was[thread] = now;
      if (now == was) continue;
      final tell = switch (now) {
        _State.waiting => true,
        _State.done ||
        _State.failed => was == _State.running || was == _State.waiting,
        _ => false,
      };
      if (!tell) continue;
      for (final by in [...told]) {
        // Told it once: until written to again; but what it waits on the
        // user for, it goes on from.
        if (now != _State.waiting) told.remove(by);
        final waited = _waits.any(
          (wait) => wait.$1 == by && wait.$2.contains(thread),
        );
        if (!waited) {
          final report = SessionTools._report(
            thread,
            thread.session,
            recipientSessionId: by,
          );
          _undelivered.add((by, thread, report));
        }
      }
      if (told.isEmpty) _forget(thread);
    }
  }

  void _deliver() {
    for (final report in [..._undelivered]) {
      final (to, from, (:text, :note)) = report;
      final agent = SessionTools._threadWithId(workspace, to);
      if (agent == null || agent.archived) {
        _undelivered.remove(report);
        continue;
      }
      final session = agent.session;
      // Not as an answer to what it waits on the user for.
      if (session.loadingHistory ||
          session.pendingInteraction != null ||
          session.canStartPlan ||
          !session.canSend) {
        continue;
      }
      _undelivered.remove(report);
      final fromId = SessionTools.idOf(from);
      final displayName =
          SessionTools._sameOrchestrationDisplayName(to, from) ?? from.title;
      session.send(
        ComposerMessage(
          text: SessionTools.agentMessage(displayName, text, session: fromId),
        ),
        notes: [
          '<system-reminder>A report from a conversation you handed work '
              'to (session_new or session_send), sent by the app, not by the '
              'user: $note Go on with the coordinating as it needs, and tell '
              'the user what they should know.</system-reminder>',
        ],
      );
    }
  }

  void dispose() {
    _disposed = true;
    for (final timer in _idleReleaseTimers.values) {
      timer.cancel();
    }
    _idleReleaseTimers.clear();
    _backgroundOwned.clear();
    _lastActiveAt.clear();
    _observedState.clear();
    _lockWas.clear();
    workspace.removeListener(_changed);
  }
}

enum _CallerMatch { none, exact, prefix }

/// Caps concurrent cold-starts in `session_new` (e.g. an orchestrator spawning
/// 10+ workers at once) and staggers releases so Windows CSRSS/Defender does
/// not serialize every `CreateProcessW` at the same instant.
///
/// Limits only the cold-start window (worktree/fork/startAgent/initial handoff)
/// and releases immediately in `finally` so spawned sessions execute model
/// turns in full parallel. [dispose] fails any queued waiters immediately so
/// teardown never deadlocks.
@visibleForTesting
class SessionStartLimiter {
  SessionStartLimiter({
    this.maxConcurrent = defaultMaxConcurrent,
    this.staggerDelay = defaultStaggerDelay,
    Duration Function()? monotonicNow,
  }) : assert(maxConcurrent > 0),
       _monotonicNow = monotonicNow ?? _defaultMonotonicClock();

  static Duration Function() _defaultMonotonicClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  static const defaultMaxConcurrent = 3;
  static const defaultStaggerDelay = Duration(milliseconds: 100);

  final int maxConcurrent;
  final Duration staggerDelay;
  final Duration Function() _monotonicNow;

  int _active = 0;
  bool _disposed = false;
  Duration? _lastGrantAt;
  Timer? _staggerTimer;
  final List<Completer<void>> _queue = [];

  int get activeCount => _active;
  int get queuedCount => _queue.length;

  /// Acquires a cold-start permit, runs [action], and releases the permit in
  /// `finally` even if [action] throws.
  Future<T> run<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_disposed) {
      return Future<void>.error(
        StateError('Session start limiter was disposed'),
      );
    }
    final completer = Completer<void>();
    _queue.add(completer);
    _pump();
    return completer.future;
  }

  void _release() {
    if (_active > 0) _active--;
    _pump();
  }

  void _pump() {
    if (_disposed || _queue.isEmpty || _active >= maxConcurrent) return;
    if (_staggerTimer != null) return;
    final now = _monotonicNow();
    final last = _lastGrantAt;
    if (last != null && staggerDelay > Duration.zero) {
      final elapsed = now - last;
      if (!elapsed.isNegative && elapsed < staggerDelay) {
        _staggerTimer = Timer(staggerDelay - elapsed, () {
          _staggerTimer = null;
          _pump();
        });
        return;
      }
    }
    _lastGrantAt = now;
    _active++;
    final next = _queue.removeAt(0);
    if (!next.isCompleted) next.complete();
    if (_queue.isNotEmpty && _active < maxConcurrent) {
      _pump();
    }
  }

  /// Cancels any pending stagger timer and fails queued waiters immediately so
  /// disposal or unregister never deadlocks.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _staggerTimer?.cancel();
    _staggerTimer = null;
    final pending = List.of(_queue);
    _queue.clear();
    final error = StateError('Session start limiter was disposed');
    for (final waiter in pending) {
      if (!waiter.isCompleted) waiter.completeError(error);
    }
  }
}
