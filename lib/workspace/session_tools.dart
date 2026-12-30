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
import '../ide/git/git_service_stub.dart'
    if (dart.library.io) '../ide/git/git_service_io.dart'
    as git_platform;
import '../kernel/agent_kernel.dart'
    show KernelChoiceKind, KernelDescriptor, SessionRecord;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/kernel_types.dart';
import '../remote/project_host.dart';
import '../remote/remote_location.dart';
import '../remote/remote_services.dart' show remoteGitService;
import '../remote/ssh_host.dart' show SshHost;
import '../usage/usage_ledger.dart';
import 'agent_work_path.dart';
import 'chat_branch_bar.dart' show ideNewWorktreePath;
import 'orchestrator_session_bridge.dart';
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
      'session_changes lists the files one edited, to '
      'check its work; session_rename updates a conversation\'s title '
      'without waking or interrupting it; session_models, the models one '
      'can be on, as the user picks them.';

  static const _orchestratorInstructions =
      'BaoCode Orchestrator Mode is active for this workspace: use '
      'session_new (coordinator-only) to spawn parallel workers, '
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

  /// Worktrees created via `session_new`, by thread, for `session_merge`.
  static final Map<AgentThread, ({String path, String branch})> _worktrees =
      Map.identity();

  /// Returns the recorded git worktree `(path, branch)` created for [thread],
  /// or `null` if [thread] was not spawned in a worktree.
  static ({String path, String branch})? worktreeOf(AgentThread thread) =>
      _worktrees[thread];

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
      final canReadViaTool =
          offersSessionRead && (!inOrchestration || sameOrch);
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
      _workspace?.orchestratorParentSessionIdOf(session);

  static Set<String> _resolveChildrenForUsage(String parentSession) => {
    ...?orchestratorBridge?.childSessionIdsOf(parentSession),
    ...?_workspace?.orchestratorChildSessionIdsOf(parentSession),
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
      if (_botAt(cwd) == null &&
          (orchestratorBridge?.isOrchestratorActiveInCwd(cwd) ?? false)) {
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

    /// The conversations listed, but the one asking.
    List<AgentThread> chats(
      ClaudeSdkCall call, {
      bool includeExternal = false,
    }) {
      final bridge = orchestratorBridge;
      final inOrchestration =
          bridge != null && bridge.isOrchestratorMember(call.sessionId);
      final allowExternal =
          includeExternal && inOrchestration && isCoordinatorCaller(call);
      return [
        for (final thread in workspace.threads)
          if (!thread.archived &&
              !workspace.isAppFolder(thread.project.path) &&
              !_isCaller(thread, call) &&
              (inOrchestration
                  ? (isSameOrchestrationThread(call.sessionId, thread) ||
                        (allowExternal && isExternalReadable(call, thread)))
                  : workspace.listsInSidebar(thread)))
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
      if (inOrchestration) {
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
      } else if (workspace.isOrchestratorWorkerThread(found)) {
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
      final listed = [
        for (final project in workspace.sidebarProjects)
          if (!workspace.isAppFolder(project.path)) project,
      ];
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
      return listed.where((project) => project.path == named).firstOrNull ??
          listed.where((project) => project.name == named).firstOrNull ??
          (throw ArgumentError('No project "$named". ${theirs()}'));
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
          final project = input['project'] as String?;
          final status = input['status'] as String? ?? 'all';
          final query = (input['query'] as String?)?.toLowerCase();
          final yours = mine(call);
          final onlyMine = input['mine'] == true;
          final limit = ((input['limit'] as num?)?.toInt() ?? 20).clamp(1, 100);
          final lines = [
            for (final thread in chats(call, includeExternal: includeExternal))
              if ((project == null ||
                      thread.project.name == project ||
                      thread.project.path == project) &&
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
        'Starts a new conversation on a task, its first message [text] as '
            "from the user: in a project of theirs (this one's if none), "
            'with their approvals as yours are, on the model given '
            "(session_models lists them) or else the user's default for new "
            'conversations. Outside Orchestrator Mode it reports back by '
            'itself once done, failed, or waiting on the user; in Orchestrator '
            'Mode updates arrive on the shared board via board_post '
            '(@mentions) instead. Only for work the user has you hand out.',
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
          final plan =
              (bridge != null &&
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
                )
              : null;

          if (plan != null) {
            var spawned = false;
            try {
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
                spawned = true;
                SessionTools.releaseSpawnCleanup(plan, run: false);
                final suppressAutoReport = _suppressAutoReport(call, thread);
                final handAsGoal = _isGoalCommand(text);
                final worktreeNote = switch (worktree) {
                  (:final path, :final branch) =>
                    'Work in $path (branch $branch, a worktree made for this '
                        'task): read and edit the files and run the commands '
                        'there.',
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
                    'It works in $path, on the new branch $branch.',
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
              });
            } finally {
              if (!spawned) {
                SessionTools.releaseSpawnCleanup(plan, run: true);
              }
            }
          }

          // Checked before anything is made.
          final model = switch (requestedModel) {
            final String name => _modelNamed(
              caller?.session.models?.options ?? const [],
              name,
            ),
            null => null,
          };
          final targetKernel = requestedAgent == null
              ? null
              : kernelNamed(workspace, requestedAgent);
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
            final thread =
                targetKernel != null || worktree != null || forkedRecord != null
                ? workspace.startAgent(
                    project,
                    kernel:
                        targetKernel ??
                        (forkedRecord != null ? caller?.kernel : null),
                    cwd: worktree?.path ?? forkedRecord?.cwd,
                    resume: forkedRecord,
                  )
                : workspace.startAgent(project);
            if (worktree != null) _worktrees[thread] = worktree;
            if (forkedRecord != null) {
              await _opened(thread);
            }
            final session = thread.session;
            if (model != null) {
              _select(session.models, model.id);
            }
            if (requestedEffort != null) {
              _selectEffortIfPresent(session, model?.id ?? '', requestedEffort);
            }
            // A bot's leave (all, with no one at the computer) not passed on:
            // the user's default for new conversations.
            if (_botAt(call.cwd) == null) {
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
                'Work in $path (branch $branch, a worktree made for this '
                    'task): read and edit the files and run the commands '
                    'there.',
              null => null,
            };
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
                'It works in $path, on the new branch $branch.',
              if (forkedRecord != null)
                'Forked context from caller conversation.',
              if (handAsGoal)
                'Forwarded /goal directly (check session_read for goal '
                    'activation).',
              _toldOf(call.cwd),
            ].join(' ');
          });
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
          String? selectedModelId;
          if (input['model'] case final String name
              when name.trim().isNotEmpty) {
            final model = _modelNamed(
              session.models?.options ?? const [],
              name.trim(),
            );
            if (working && session.switchRestarts(model.id)) {
              return 'Not delivered: it is at work, and ${model.id} would '
                  'restart it on another upstream. Try again once its turn '
                  'ends (session_wait).';
            }
            selectedModelId = model.id;
            _select(session.models, model.id);
          }
          if (input['effort'] case final String effort
              when effort.trim().isNotEmpty) {
            _selectEffortIfPresent(
              session,
              selectedModelId ?? '',
              effort.trim(),
            );
          }
          final handAsGoal = _isGoalCommand(text);
          final suppressAutoReport = _suppressAutoReport(call, thread);
          _hand(workspace, call, thread, text);
          _sent[key] = (text, now);
          final goalNote = handAsGoal
              ? ' Forwarded /goal directly (check session_read for goal '
                    'activation).'
              : '';
          if (suppressAutoReport) {
            return working
                ? 'Queued: it is at work, and takes this up once its turn '
                      'ends.$goalNote'
                : 'Sent: it is on it.$goalNote';
          }
          return working
              ? 'Queued: it is at work, and takes this up once its turn '
                    'ends.$goalNote ${_toldOf(call.cwd)}'
              : 'Sent: it is on it.$goalNote ${_toldOf(call.cwd)}';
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
            'to stop says where it stands, with its whole reply. Outside '
            'Orchestrator Mode those you started or wrote to report back by '
            'themselves (wait only when you have nothing else to do); in '
            'Orchestrator Mode end your turn and wait for automatic '
            'board_post (@指挥官) wakeups rather than waiting or polling.',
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
            'asks. What waits in its queue is taken up next.',
        {'session': sessionId},
        (input, call) async {
          final thread = chat(input['session'], call);
          if (!thread.isOpen || !thread.session.isStreaming) {
            return 'It is not working on anything.';
          }
          // Stopped by the one who would be told of it.
          if (call.sessionId case final by?) _reports?.unfollow(by, thread);
          thread.session.stop();
          return thread.session.queued.every((e) => e.$2.held)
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
            if (at != null && !at.startsWith(thread.project.root))
              'It last worked at $at.',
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
              final wt = ideWorktreeOf(candidatePath, worktrees, host.paths);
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
          var worktreeClean = true;
          if (worktreePath != null && worktreePath.isNotEmpty) {
            final wtGit = switch (host) {
              final SshHost h => remoteGitService(h, worktreePath),
              _ => IdeGitService(worktreePath),
            };
            final status = await wtGit.status();
            if (status != null && status.resources.isNotEmpty) {
              worktreeClean = false;
              if (!force) {
                throw StateError(
                  'Worktree $worktreePath (branch $trimmedBranch) has '
                  '${status.resources.length} uncommitted change(s). Commit '
                  'them before merging, or pass force: true to merge '
                  'committed history only.',
                );
              }
            }
          }
          await git.merge(trimmedBranch);
          var removedWorktree = false;
          if (worktreePath != null &&
              worktreePath.isNotEmpty &&
              worktreeClean &&
              host is! SshHost) {
            try {
              final removed = await git_platform.runGit([
                'worktree',
                'remove',
                '--',
                worktreePath,
              ], workingDirectory: project.root);
              if (removed.exitCode == 0) {
                removedWorktree = true;
                _worktrees.remove(thread);
                try {
                  await git.deleteBranch(trimmedBranch);
                } on Object {
                  // Best-effort branch cleanup after successful merge.
                }
              }
            } on Object {
              // Keep the successful merge even if worktree removal fails.
            }
          }
          if (callerInOrch) {
            await bridge.onWorkerMerged(
              callerSessionId: callerId,
              targetSessionId: targetId,
              branch: trimmedBranch,
            );
          }
          return [
            'Merged $label (branch $trimmedBranch) into ${project.name}.',
            if (removedWorktree) 'Removed worktree $worktreePath.',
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
    } else if (callerInOrch) {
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

  static KernelOption _modelNamed(List<KernelOption> options, String name) {
    final wanted = name.toLowerCase();
    return options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        options.where((o) => o.label.toLowerCase() == wanted).firstOrNull ??
        (throw ArgumentError(
          'No model "$name". The models: '
          '${options.map((o) => '${o.id} (${o.label})').join(', ')}',
        ));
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
    return (path: path, branch: name);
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
    return switch (_stateOf(thread)) {
      _State.sent || _State.running => '$name is still working.',
      _State.waiting =>
        '$name waits on the user. ${_waitsFor(session) ?? ''} Only they '
            'can answer it: tell them.',
      _State.failed =>
        '$name stopped on an error: ${_error(session) ?? 'unknown'}.'
            '${reply()}',
      _State.done => '$name is done.${reply()}',
    };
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
    return switch (_stateOf(thread)) {
      _State.waiting => (
        text: _asked(session) ?? thread.title,
        note:
            '$name waits on the user. ${_waitsFor(session) ?? ''} Only they '
            'can answer it: tell them, rather than waiting.',
      ),
      _State.failed => (
        text: [_error(session) ?? 'Error', ?reply].join('\n\n'),
        note:
            '$name stopped on an error: the message has it, and what it said '
            'before.',
      ),
      _ => (
        text: reply ?? '…',
        note: reply == null
            ? '$name is done, and said nothing.'
            : '$name is done: the message is its whole reply.',
      ),
    };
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
  bool _disposed = false;

  void follow(String by, AgentThread thread) {
    (mine[by] ??= {}).add(thread);
    (_told[thread] ??= {}).add(by);
    _was[thread] = _State.sent;
    _cancelBackgroundRelease(thread);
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
    final state = SessionTools._stateOf(thread);
    final busyOrViewed =
        state == _State.running ||
        state == _State.sent ||
        state == _State.waiting ||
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
        final currentState = SessionTools._stateOf(thread);
        if (currentSession.hasView ||
            currentSession.isStreaming ||
            currentSession.pendingInteraction != null ||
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
    if (_told.isNotEmpty) _look();
    if (_backgroundOwned.isNotEmpty) {
      final liveThreads = workspace.threads.toSet();
      for (final thread in List.of(_backgroundOwned)) {
        _syncBackgroundIdleRelease(thread, liveThreads);
      }
    }
    if (_undelivered.isNotEmpty) scheduleMicrotask(_deliver);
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
