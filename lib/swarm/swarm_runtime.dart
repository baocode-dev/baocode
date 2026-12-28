import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../bots/bot_tools.dart' show BotTools;
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/turn_notes.dart';
import '../kernel/agent_kernel.dart';
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/edit_refusals.dart';
import '../kernel/extension_switches.dart';
import '../kernel/kernel_types.dart';
import '../kernel/plugins/plugin_model_ref.dart';
import '../remote/remote_location.dart';
import '../usage/usage_ledger.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'swarm_board.dart';
import 'swarm_files.dart';
import 'swarm_policy.dart';
import 'swarm_texts.dart';

/// One editable worker row inside a pending [SwarmDraft].
class SwarmDraftWorker {
  SwarmDraftWorker({
    required this.id,
    required this.name,
    required this.brief,
    required this.modelId,
    required this.modelLabel,
    this.role = '',
    this.copies = false,
    this.enabled = true,
  });

  final String id;
  String name;
  String role;
  String brief;
  String modelId;
  String modelLabel;
  bool copies;
  bool enabled;
}

/// A previous draft round sent back by the user with revision feedback.
class SwarmDraftRound {
  const SwarmDraftRound({
    required this.round,
    required this.workerCount,
    required this.feedback,
  });

  final int round;
  final int workerCount;
  final String feedback;
}

/// A proposed swarm roster awaiting user confirmation before any worker
/// conversation is created or consumes quota.
class SwarmDraft {
  SwarmDraft({required this.by});

  final String by;
  int round = 1;
  final List<SwarmDraftWorker> workers = [];
  final List<SwarmDraftRound> sentBack = [];
  bool launched = false;
  bool dismissed = false;
  bool launching = false;
  String? error;
  List<({String name, String modelLabel, bool copies})> launchedSummary =
      const [];

  List<SwarmDraftWorker> get activeWorkers => [
    for (final worker in workers)
      if (worker.enabled && worker.name.trim().isNotEmpty) worker,
  ];
}

/// A swarm: its board, pending launch draft (if any), and the conversations of
/// its members.
class Swarm {
  Swarm(this.id, this.board);

  /// Its coordinator's session.
  final String id;
  final SwarmBoard board;

  /// Pending or recently launched roster confirmation state.
  SwarmDraft? draft;

  /// The workers' conversations started in this run, by name: a new one's
  /// session has no id yet.
  final Map<String, AgentThread> _started = {};

  /// Those in a turn, when last looked at.
  final Set<String> _running = {};
  Timer? _monitorTimer;
  int _lastProgress = -1;
  int _quietTicks = 0;
  int _checks = 0;
  int _lastAlert = -1;
  final Set<SwarmSupport> _optedIn = {};
  final Set<SwarmSupport> _declined = {};
}

/// Has the swarms go on (docs/swarm-plugin.md): starts the workers'
/// conversations, sees their turns begin and end, and wakes them as their
/// board says ([SwarmBoard]).
class SwarmRuntime extends ChangeNotifier {
  SwarmRuntime(
    this.workspace, {
    this.files,
    SwarmPolicy Function()? policy,
    this.supportSkills,
    this._confirmBeforeLaunch = false,
  }) : _policy = policy ?? (() => const SwarmPolicy());

  static const feature = 'swarm';

  final Workspace workspace;

  /// The session's available skills. Injected by tests and alternate hosts.
  final Set<String> Function(ChatSession)? supportSkills;
  final SwarmFiles? files;
  final SwarmPolicy Function() _policy;
  SwarmPolicy get policy => _policy();

  bool _confirmBeforeLaunch;

  /// Whether initial swarm launch waits for the user to confirm the roster.
  bool get confirmBeforeLaunch => _confirmBeforeLaunch;

  /// A preference change applies to the next roster. Sending a draft back
  /// for revision keeps that draft pending even while its worker list is empty.
  bool needsConfirmation(Swarm swarm) =>
      confirmBeforeLaunch || swarm.draft?.launched == false;

  /// Whether new swarms skip confirmation and launch immediately.
  bool get autoLaunch => !_confirmBeforeLaunch;

  void setAutoLaunch(bool value) {
    if (_confirmBeforeLaunch == !value) return;
    _confirmBeforeLaunch = !value;
    files?.writeAutoLaunch(value);
    if (!_disposed) notifyListeners();
  }

  /// By their coordinators' sessions, in the order they were made.
  final Map<String, Swarm> swarms = {};

  bool _disposed = false;
  int _draftSeq = 0;

  Future<void> start() async {
    workspace
      ..addListener(_look)
      ..conversationSetup = _setupOf
      ..onCall = _onCall
      ..endsQuietly = _endsQuietly;
    TurnNotes.register(feature, _noteFor);
    ClaudeSdkTools.refuse(feature, _refuses);
    EditRefusals.register(feature, _keepsFrom);
    UsageLedger.workersOf[feature] = _workersOf;
    if (_confirmBeforeLaunch &&
        await (files?.readAutoLaunch() ?? Future.value(false))) {
      _confirmBeforeLaunch = false;
    }
    final kept = await files?.load() ?? const {};
    if (_disposed) return;
    for (final MapEntry(key: id, value: board) in kept.entries) {
      swarms.putIfAbsent(id, () => Swarm(id, board));
    }
    notifyListeners();
  }

  /// The feature turned off: those at work stop, all they said kept.
  @override
  void dispose() {
    _disposed = true;
    workspace
      ..removeListener(_look)
      ..conversationSetup = null
      ..onCall = null
      ..endsQuietly = null;
    TurnNotes.unregister(feature);
    ClaudeSdkTools.refuse(feature, null);
    EditRefusals.unregister(feature);
    UsageLedger.workersOf.remove(feature);
    for (final swarm in swarms.values) {
      swarm._monitorTimer?.cancel();
      for (final member in swarm.board.liveWorkers) {
        final thread = threadOf(swarm, member.name);
        if (_streams(thread)) thread!.session.stop();
      }
    }
    super.dispose();
  }

  /// Whether a conversation in [cwd] may have a swarm: one on another
  /// machine has no /swarm, nor workers there.
  bool runsIn(String cwd) =>
      !workspace.isAppFolder(cwd) && !RemoteLocation.isRemote(cwd);

  // --- Who is who --------------------------------------------------------

  /// The conversation of [name]; null once it is gone.
  AgentThread? threadOf(Swarm swarm, String name) {
    final started = swarm._started[name];
    if (started != null && workspace.threads.contains(started)) return started;
    final id = swarm.board.members[name]?.conversation;
    return id == null ? null : SessionTools.threadOf(workspace, id);
  }

  /// Whether [name] waits on the user, for leave or an answer.
  bool waitsOnUser(Swarm swarm, String name) =>
      threadOf(swarm, name)?.status == ThreadStatus.needsInput;

  /// The swarm the conversation of [session] is in, and which member it is.
  (Swarm, SwarmBoardMember)? memberOf(String? session) {
    if (session == null) return null;
    for (final swarm in swarms.values) {
      for (final member in swarm.board.members.values) {
        if ((member.conversation ?? swarm._started[member.name]?.id) ==
            session) {
          return (swarm, member);
        }
      }
    }
    return null;
  }

  /// The sessions of the workers [lead] leads, those ended or deleted since
  /// too: what they took was for its task.
  Iterable<String> _workersOf(String lead) => [
    for (final member
        in swarms[lead]?.board.members.values ?? const <SwarmBoardMember>[])
      if (!member.isCoordinator) ?member.conversation,
  ];

  static bool _streams(AgentThread? thread) =>
      thread != null && thread.isOpen && thread.session.isStreaming;

  /// A turn another agent had it take: a worker's is its lead's to hear of,
  /// and the lead's own while others are still at it. What the user asked
  /// for themselves they are told of, as ever.
  bool _endsQuietly(AgentThread thread) {
    final (swarm, member) = memberOf(thread.id) ?? (null, null);
    if (swarm == null || member == null || _askedByUser(thread.session)) {
      return false;
    }
    return !member.isCoordinator ||
        swarm.board.liveWorkers.any((worker) => !worker.asleep);
  }

  /// One asleep wakes for the next post that calls on it, until it is ended
  /// or the lead says that all is done.
  bool _onCall(AgentThread thread) => switch (memberOf(thread.id)) {
    (final swarm, final member) => !member.killed && !swarm.board.finished,
    null => false,
  };

  /// Whether [session]'s last turn was on what the user wrote there, not on
  /// what another agent did.
  static bool _askedByUser(ChatSession session) => session.askedByUser;

  /// A worker's conversation, as it is started again.
  KernelWorkspace? _setupOf(String session, KernelWorkspace? folder) =>
      switch (memberOf(session)) {
        (_, final member) when !member.isCoordinator && !member.killed =>
          _workerSetup(member, folder),
        _ => null,
      };

  /// Keep enabled user MCP servers alongside the app's tools. The model
  /// still uses its normal permission mode and disabled-tool settings.
  KernelWorkspace _workerSetup(
    SwarmBoardMember member,
    KernelWorkspace? folder,
  ) => KernelWorkspace(
    folders: folder?.folders ?? const [],
    tools: policy.workerTools,
    userServers: true,
    refuseShellCommand: SwarmPolicy.refuseHomeScan,
    activeCommands: const {'/swarm'},
    instructions: [
      SwarmTexts.searchScope,
      if (folder != null && folder.instructions.isNotEmpty) folder.instructions,
      if (member.support case final role?)
        SwarmTexts.supportFor(
          member.name,
          monitor: role == SwarmSupport.monitor,
        )
      else
        SwarmTexts.workerFor(
          policy.worker,
          name: member.name,
          boss: member.addedBy ?? SwarmBoard.coordinator,
          folder: member.folder,
          branch: member.branch,
        ),
    ].join('\n\n'),
  );

  /// The app's tools a worker goes without: it has no one to talk to but the
  /// board, and sets nothing up for the user.
  String? _refuses(ClaudeSdkCall call, String tool) {
    if (!_notForWorkers.hasMatch(tool)) return null;
    final (_, member) = memberOf(call.sessionId) ?? (null, null);
    if (member == null || member.isCoordinator || member.killed) return null;
    return 'Not for a worker of a swarm: ask on the board (post_message).';
  }

  /// Two members do not write one file at once: it is the first one's till
  /// their turn ends ([SwarmBoard.claim]).
  String? _keepsFrom(String? session, String path) {
    final (swarm, member) = memberOf(session) ?? (null, null);
    if (swarm == null || member == null || member.killed) return null;
    final root = member.folder ?? threadOf(swarm, member.name)?.project.root;
    final absolute = root == null || p.isAbsolute(path)
        ? path
        : p.join(root, path);
    final has = swarm.board.claim(member.name, SwarmFiles.editPath(absolute));
    if (has == null) return null;
    return 'Not written: @$has is changing $path, and has it until its turn '
        'ends. Do not write it another way. Go on with what else is yours; '
        'for this file, post `@$has` what you need changed in it, or that '
        'they call on you once they are done, and end your turn.';
  }

  static final _notForWorkers = RegExp(r'^(?:session|schedule|plugin)_');

  /// What an agent is told with a message: a member, that the board went on;
  /// one whose user types `/swarm` where there is no such command (a plugin's
  /// agent, which has none of Claude Code's skills), what the command says.
  String? _noteFor(ChatSession session, String text) {
    final (swarm, member) = memberOf(session.sessionId) ?? (null, null);
    if (member != null && member.killed) return null;
    final leads = member?.isCoordinator ?? true;
    final head = member == null ? null : swarm!.board.nudge(member.name);
    if (head != null) _changed(swarm!);
    final notes = [
      if (leads && asks(text) && _onPlugin(session)) policy.coordinator,
      if (head != null)
        'The swarm\'s board is at #$head, and you have read up to '
            '#${member!.lastRead}: read_board before you go on.',
    ];
    return notes.isEmpty
        ? null
        : '<system-reminder>${notes.join('\n\n')}</system-reminder>';
  }

  /// Whether the user asks for a swarm in [text].
  static bool asks(String text) => _command.hasMatch(text);
  static final _command = RegExp(r'^\s*/swarm(?:\s|$)');

  static bool _onPlugin(ChatSession session) =>
      parsePluginModelRef(session.selected(KernelChoiceKind.model)) != null;

  // --- What members do ---------------------------------------------------

  /// The swarm [lead] leads, made as its first worker is added.
  Swarm lead(AgentThread lead) {
    final id = lead.id!;
    final swarm = swarms[id] ??= Swarm(id, SwarmBoard());
    swarm.board.members.putIfAbsent(
      SwarmBoard.coordinator,
      () => SwarmBoardMember(
        SwarmBoard.coordinator,
        conversation: id,
        model: SessionTools.modelOf(lead)?.label,
      ),
    );
    return swarm;
  }

  void _checkRunning(Swarm swarm) {
    if (_disposed || swarm.board.held) {
      throw const SwarmRefusal('The swarm was stopped by the user.');
    }
  }

  /// The swarm whose coordinator is [session] and its active/recent draft.
  (Swarm, SwarmDraft)? draftOf(String? session) {
    if (session == null) return null;
    final found = memberOf(session);
    if (found == null) return null;
    final (swarm, member) = found;
    if (!member.isCoordinator) return null;
    final draft = swarm.draft;
    if (draft == null || draft.dismissed) return null;
    return (swarm, draft);
  }

  /// Use the host's live model picker for both the roster and model changes.
  List<KernelOption> workerModelOptions(Swarm swarm) {
    final lead = threadOf(swarm, SwarmBoard.coordinator);
    return lead?.session.models?.options ??
        swarm.board.live
            .map((m) => threadOf(swarm, m.name)?.session.models?.options)
            .nonNulls
            .firstOrNull ??
        const <KernelOption>[];
  }

  bool canEnable(Swarm swarm, SwarmSupport role) =>
      policy.workerTools.contains('Skill') &&
      ExtensionSwitches.current().skillEnabled(role.skill) &&
      swarm.board.supportMember(role) == null &&
      _supportModel(swarm) != null;

  /// Use the coordinator's model for optional roles unless the user changes it.
  KernelOption? _supportModel(Swarm swarm) {
    final lead = threadOf(swarm, SwarmBoard.coordinator);
    final id = lead != null && lead.isOpen
        ? lead.session.selected(KernelChoiceKind.model)
        : swarm.draft?.workers.firstOrNull?.modelId;
    return workerModelOptions(swarm).where((o) => o.id == id).firstOrNull;
  }

  Set<SwarmSupport> availableSupport(Swarm swarm) {
    final lead = threadOf(swarm, SwarmBoard.coordinator);
    if (!policy.workerTools.contains('Skill')) return {};
    final skills = lead == null || !lead.isOpen
        ? const <String>{}
        : supportSkills?.call(lead.session) ??
              lead.session.commands.map((command) => command.name).toSet();
    return {
      for (final role in SwarmSupport.values)
        if (ExtensionSwitches.current().skillEnabled(role.skill) &&
            (skills.contains(role.skill) || swarm._optedIn.contains(role)) &&
            !swarm._declined.contains(role))
          role,
    };
  }

  /// An explicit request in the confirmation card enables the bundled
  /// implementation for this roster only. Nothing starts on selection.
  void selectSupport(Swarm swarm, SwarmSupport role, bool selected) {
    updateDraft(swarm, (draft) {
      if (selected) {
        swarm._optedIn.add(role);
        swarm._declined.remove(role);
        _stageSupport(swarm, draft);
      } else {
        swarm._optedIn.remove(role);
        swarm._declined.add(role);
        draft.workers.removeWhere((w) => SwarmSupport.named(w.name) == role);
      }
    });
  }

  String _supportName(Swarm swarm, SwarmSupport role) {
    var name = role.name;
    for (var i = 2; swarm.board.members.containsKey(name); i++) {
      name = '${role.name}-$i';
    }
    return name;
  }

  String _supportBrief(Swarm swarm, SwarmSupport role) {
    final source = swarm._optedIn.contains(role)
        ? 'Follow your built-in role instructions.'
        : 'Load ${role.skill} and use the role instructions provided by this host.';
    return role == SwarmSupport.monitor
        ? '$source Check for stalls. The host handles timing.'
        : '$source Keep the overview current using swarm overview. Do not post.';
  }

  void _stageSupport(Swarm swarm, SwarmDraft draft) {
    final model = _supportModel(swarm);
    if (model == null) return;
    for (final role in availableSupport(swarm)) {
      if (swarm.board.supportMember(role) != null ||
          draft.workers.any((w) => SwarmSupport.named(w.name) == role)) {
        continue;
      }
      draft.workers.add(
        SwarmDraftWorker(
          id: 'dw-${++_draftSeq}',
          name: _supportName(swarm, role),
          role: role.skill,
          brief: _supportBrief(swarm, role),
          modelId: model.id,
          modelLabel: model.label,
        ),
      );
    }
  }

  /// Adds [workers] for [by], on [model], each in a working copy of its own
  /// with [copies]: their conversations started, and briefed.
  Future<List<SwarmPost>> add(
    Swarm swarm,
    String by,
    List<({String name, String brief})> workers, {
    required KernelOption model,
    bool copies = false,
  }) => addBatch(swarm, by, [
    for (final worker in workers)
      (name: worker.name, brief: worker.brief, model: model, copies: copies),
  ]);

  /// Adds [workers] for [by], where each worker carries its own model and
  /// working-copy mode.
  Future<List<SwarmPost>> addBatch(
    Swarm swarm,
    String by,
    List<({String name, String brief, KernelOption model, bool copies})>
    workers,
  ) async {
    final board = swarm.board;
    final enabled = availableSupport(swarm);
    if (by == SwarmBoard.coordinator &&
        board.liveWorkers.isEmpty &&
        swarm.draft?.launching != true &&
        enabled.isNotEmpty) {
      final model = _supportModel(swarm);
      if (model != null) {
        workers = [
          ...workers,
          for (final role in enabled)
            if (!workers.any((w) => SwarmSupport.named(w.name) == role))
              (
                name: _supportName(swarm, role),
                brief: _supportBrief(swarm, role),
                model: model,
                copies: false,
              ),
        ];
      }
    }
    final names = [for (final worker in workers) worker.name];
    void check() {
      _checkRunning(swarm);
      if (board.alive(by).support != null) {
        throw const SwarmRefusal('Support workers cannot delegate.');
      }
      board.checkNew(names);
      final roles = <SwarmSupport>{};
      for (final worker in workers) {
        final role = SwarmSupport.named(worker.name);
        if (role == null) continue;
        if (by != SwarmBoard.coordinator || !enabled.contains(role)) {
          throw SwarmRefusal(
            'Enable ${role.skill} in the roster or choose another name.',
          );
        }
        if (!roles.add(role) || board.supportMember(role) != null) {
          throw SwarmRefusal('There is already a ${role.name}.');
        }
      }
      if (board.authors.isEmpty && roles.length == workers.length) {
        throw const SwarmRefusal('Select at least one task worker.');
      }
    }

    // Before anything is made; and again after, as others may add too.
    check();
    final from = threadOf(swarm, by);
    if (from == null) throw SwarmRefusal('@$by has no conversation left.');
    final copied = <({String path, String branch})?>[
      for (final worker in workers)
        worker.copies
            ? await SessionTools.newWorktree(
                workspace,
                from.project,
                'swarm/${swarm.id.split('-').first}-${worker.name}',
                asItStands: true,
              )
            : null,
    ];
    check();
    final caller = from.session;
    final briefs = board.add(by, [
      for (final (i, worker) in workers.indexed)
        (
          member: SwarmBoardMember(
            worker.name,
            addedBy: by,
            support: SwarmSupport.named(worker.name),
            model: worker.model.label,
            folder: copied[i]?.path,
            branch: copied[i]?.branch,
          ),
          brief: worker.brief,
        ),
    ]);
    briefs.forEach(_kept(swarm));
    for (final (i, worker) in workers.indexed) {
      final member = board.members[worker.name]!;
      final thread = workspace.startChild(
        member.folder == null
            ? from.project
            : workspace.projectAt(member.folder!),
        from,
        settings: {
          KernelChoiceKind.model.name: worker.model.id,
          if (caller.selected(KernelChoiceKind.model) == worker.model.id)
            KernelChoiceKind.effort.name: ?caller.selected(
              KernelChoiceKind.effort,
            ),
        },
        setup: (folder) => _workerSetup(member, folder),
      );
      workspace.rename(thread, worker.name);
      swarm._started[worker.name] = thread;
      // On those of who adds it, from its start.
      member.permission = thread.session.selected(KernelChoiceKind.permission);
      _follow(swarm, member, thread.session);
      _tell(
        swarm,
        worker.name,
        'Your part, #${briefs[i].seq} on the board:\n\n${worker.brief}',
        starter: '[swarm] start on your part, #${briefs[i].seq}.',
        from: by,
      );
    }
    _changed(swarm);
    _deliver();
    return briefs;
  }

  /// Stages proposed [workers] onto [swarm]'s confirmation draft without
  /// launching any worker conversation yet.
  SwarmDraft stageDraft(
    Swarm swarm,
    String by,
    List<
      ({
        String name,
        String role,
        String brief,
        KernelOption model,
        bool copies,
      })
    >
    workers, {
    bool replace = false,
  }) {
    _checkRunning(swarm);
    final board = swarm.board;
    board.alive(by);
    if (swarm.draft?.launching == true) {
      throw const SwarmRefusal('The roster is already launching.');
    }
    final names = [for (final w in workers) w.name];
    board.checkNew(names);
    for (final name in names) {
      final role = SwarmSupport.named(name);
      if (role != null && !availableSupport(swarm).contains(role)) {
        throw SwarmRefusal(
          '$name is reserved. Choose a task name or enable ${role.skill}.',
        );
      }
    }
    final draft = (swarm.draft == null || swarm.draft!.launched)
        ? (swarm.draft = SwarmDraft(by: by))
        : swarm.draft!;
    if (replace) draft.workers.clear();
    for (final w in workers) {
      final existingIdx = draft.workers.indexWhere((e) => e.name == w.name);
      final item = SwarmDraftWorker(
        id: 'dw-${++_draftSeq}',
        name: w.name,
        role: w.role,
        brief: w.brief,
        modelId: w.model.id,
        modelLabel: w.model.label,
        copies: w.copies,
      );
      if (existingIdx >= 0) {
        draft.workers[existingIdx] = item;
      } else {
        draft.workers.add(item);
      }
    }
    if (by == SwarmBoard.coordinator && board.liveWorkers.isEmpty) {
      _stageSupport(swarm, draft);
    }
    draft
      ..error = null
      ..dismissed = false;
    if (!_disposed) notifyListeners();
    return draft;
  }

  /// Mutates [swarm]'s pending draft from the confirmation card UI.
  void updateDraft(Swarm swarm, void Function(SwarmDraft draft) mutate) {
    final draft = swarm.draft;
    if (draft == null || draft.launched || draft.launching) return;
    mutate(draft);
    draft.error = null;
    if (!_disposed) notifyListeners();
  }

  /// Launches all enabled workers in [swarm]'s pending draft with the user's
  /// edited names, briefs, models, and working-copy choices.
  Future<void> launchDraft(Swarm swarm) async {
    final draft = swarm.draft;
    if (draft == null || draft.launched || draft.launching) return;
    // The coordinator can finish its proposal turn before the user confirms
    // the roster. When there were no workers yet, _look had no live worker
    // reason to reconcile that finished turn. Settle it before workers start
    // so the first worker report can wake the coordinator.
    final lead = threadOf(swarm, SwarmBoard.coordinator);
    final leadMember = swarm.board.members[SwarmBoard.coordinator];
    if (lead != null &&
        lead.isOpen &&
        leadMember?.wake == SwarmWake.working &&
        !_streams(lead) &&
        _free(lead.session)) {
      _ended(swarm, SwarmBoard.coordinator, lead);
    }
    final active = draft.activeWorkers;
    if (active.isEmpty) {
      draft.error = 'Select at least one worker to launch.';
      if (!_disposed) notifyListeners();
      return;
    }
    draft
      ..launching = true
      ..error = null;
    if (!_disposed) notifyListeners();
    try {
      final options = workerModelOptions(swarm);
      final specs =
          <({String name, String brief, KernelOption model, bool copies})>[];
      for (final worker in active) {
        var name = worker.name.trim().toLowerCase();
        if (name.startsWith('@')) name = name.substring(1);
        final brief = worker.brief.trim();
        if (brief.isEmpty) {
          throw SwarmRefusal('@$name has an empty task brief.');
        }
        final matched = options
            .where((o) => o.id == worker.modelId)
            .firstOrNull;
        if (matched == null) {
          throw SwarmRefusal(
            'The model "${worker.modelLabel}" for @$name is no longer '
            'available. Choose another model before launching.',
          );
        }
        specs.add((
          name: name,
          brief: brief,
          model: matched,
          copies: worker.copies,
        ));
      }
      await addBatch(swarm, draft.by, specs);
      draft
        ..launched = true
        ..launchedSummary = [
          for (final spec in specs)
            (
              name: spec.name,
              modelLabel: spec.model.label,
              copies: spec.copies,
            ),
        ];
    } on Object catch (error) {
      draft.error = '$error';
    } finally {
      draft.launching = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Sends the current draft roster back to the coordinator with user feedback.
  void sendBackDraft(Swarm swarm, String feedback) {
    final draft = swarm.draft;
    if (draft == null || draft.launched || draft.launching) return;
    final note = feedback.trim();
    if (note.isEmpty) return;
    draft.sentBack.add(
      SwarmDraftRound(
        round: draft.round,
        workerCount: draft.activeWorkers.length,
        feedback: note,
      ),
    );
    draft
      ..round += 1
      ..workers.clear()
      ..error = null;
    final lead = swarm.board.members[SwarmBoard.coordinator];
    if (lead != null) lead.wake = SwarmWake.working;
    _tell(
      swarm,
      SwarmBoard.coordinator,
      '[swarm] The user sent back draft roster round ${draft.round - 1} with '
      'feedback:\n$note\n\nRevise the roster and call swarm{action:"propose"} '
      'again.',
    );
    if (!_disposed) notifyListeners();
    _deliver();
  }

  /// Hides a launched confirmation receipt card from the chat dock.
  void dismissDraft(Swarm swarm) {
    final draft = swarm.draft;
    if (draft == null) return;
    draft.dismissed = true;
    if (!_disposed) notifyListeners();
  }

  /// The board checks the intended recipients before waking anyone.
  SwarmPost postFromUser(Swarm swarm, String text) =>
      post(swarm, SwarmBoard.user, text).post;

  /// Switches a worker's model from the user UI, stopping its current turn
  /// first if it is mid-flight, then resuming on the new model.
  void switchWorkerModel(Swarm swarm, String name, KernelOption model) {
    _checkRunning(swarm);
    final member = swarm.board.alive(name);
    final thread = threadOf(swarm, name);
    final choice = thread?.session.models;
    if (choice == null) throw SwarmRefusal('@$name has no conversation left.');
    if (member.asleep && !_streams(thread)) {
      moveTo(swarm, name, model);
      return;
    }
    swarm._running.remove(name);
    _toTell.removeWhere((told) => told.swarm == swarm && told.name == name);
    if (_streams(thread)) thread!.session.stop();
    choice.onSelected(model);
    member
      ..model = model.label
      ..wake = SwarmWake.working
      ..cutOff = false
      ..failure = null
      ..failedOn = null;
    _tell(
      swarm,
      name,
      '[swarm] the user switched you to ${model.label}: continue from where '
      'you left off.',
    );
    _changed(swarm);
    _deliver();
  }

  /// [text] posted by [author]: those it calls on are woken.
  ({SwarmPost post, List<String> warnings}) post(
    Swarm swarm,
    String author,
    String text,
  ) {
    final board = swarm.board;
    final monitor = board.members[author]?.support == SwarmSupport.monitor;
    if (monitor && swarm._lastAlert == board.head) {
      throw const SwarmRefusal('Wait for a new stall check.');
    }
    final (:post, :rings, :warnings) = board.post(author, text);
    if (monitor) swarm._lastAlert = post.seq;
    _kept(swarm)(post);
    for (final name in rings) {
      _ring(swarm, name, post);
    }
    _changed(swarm);
    _deliver();
    return (post: post, warnings: warnings);
  }

  ({List<SwarmPost> posts, bool more, int? missed}) read(
    Swarm swarm,
    String name, {
    int? since,
    int limit = 20,
    List<int>? seqs,
  }) {
    final page = swarm.board.read(name, since: since, limit: limit, seqs: seqs);
    _changed(swarm);
    return page;
  }

  List<SwarmPost> askToSleep(Swarm swarm, String name, SwarmWake wake) {
    final unread = swarm.board.askToSleep(name, wake);
    _changed(swarm);
    return unread;
  }

  void entitle(Swarm swarm, String title) {
    swarm.board.title = title;
    _changed(swarm);
  }

  /// Has [member] on the approvals of who added it as they are now, a
  /// request it waits on the user for let go with them: what they may do
  /// unasked, it may. Not once the user picked others for it.
  void _follow(Swarm swarm, SwarmBoardMember member, ChatSession session) {
    if (member.isCoordinator) return;
    final by = switch (swarm.board.members[member.addedBy]) {
      final by? when !by.killed => by.name,
      _ => SwarmBoard.coordinator,
    };
    final boss = threadOf(swarm, by);
    if (boss == null || !boss.isOpen) return;
    final theirs = boss.session.selected(KernelChoiceKind.permission);
    final own = session.permissions;
    if (theirs == null || own == null) return;
    KernelOption? of(String id) =>
        own.options.where((option) => option.id == id).firstOrNull;
    // Claude's own models alone can be left to judge for the user (`auto`):
    // another is on the nearest that lets it do no more.
    final fit = of(theirs) ?? of('acceptEdits');
    if (fit == null ||
        fit.id == own.selected.id ||
        own.selected.id != member.permission) {
      return;
    }
    member.permission = fit.id;
    own.onSelected(fit);
    _changed(swarm);
  }

  /// Has the worker [name], asleep, go on on [model].
  void moveTo(Swarm swarm, String name, KernelOption model) {
    _checkRunning(swarm);
    final member = swarm.board.alive(name);
    final thread = threadOf(swarm, name);
    final choice = thread?.session.models;
    if (choice == null) throw SwarmRefusal('@$name has no conversation left.');
    if (!member.asleep || _streams(thread)) {
      throw SwarmRefusal('@$name is in a turn: switch it once it sleeps.');
    }
    final unfinished =
        !member.held && (member.failure != null || member.cutOff);
    choice.onSelected(model);
    member.model = model.label;
    if (unfinished) {
      member.wake = SwarmWake.working;
      _tell(
        swarm,
        name,
        '[swarm] you are on ${model.label} now: go on from where you left '
        'off.',
      );
    }
    _changed(swarm);
    _deliver();
  }

  /// Ends the worker [name] for good; what it said and changed stays.
  void kill(Swarm swarm, String name) {
    swarm.board.kill(name);
    swarm._running.remove(name);
    _toTell.removeWhere((told) => told.swarm == swarm && told.name == name);
    final thread = threadOf(swarm, name);
    if (_streams(thread)) thread!.session.stop();
    _changed(swarm);
  }

  // --- What the user does ------------------------------------------------

  /// Stops them all, and wakes none until [goOn].
  void stopAll(Swarm swarm) {
    swarm.board.held = true;
    for (final member in [...swarm.board.live]) {
      _stop(swarm, member.name);
    }
    _changed(swarm);
  }

  /// Stops the worker [name] alone, and wakes it for nothing until the user
  /// has it go on ([goOn]) or writes to it.
  void pause(Swarm swarm, String name) {
    swarm.board.alive(name).held = true;
    _stop(swarm, name);
    _changed(swarm);
  }

  void _stop(Swarm swarm, String name) {
    // Not told yet of what it was woken for: its to go on with after.
    for (final told
        in _toTell
            .where((told) => told.swarm == swarm && told.name == name)
            .toList()) {
      _toTell.remove(told);
      swarm.board.turnEnded(name, SwarmTurnEnd.stopped);
    }
    final thread = threadOf(swarm, name);
    if (_streams(thread)) thread!.session.stop();
  }

  /// Has them go on, or [only] the one the user had paused.
  void goOn(Swarm swarm, {String? only}) {
    for (final (:name, :post) in swarm.board.goOn(only: only)) {
      if (post != null) {
        _ring(swarm, name, post);
      } else {
        _tell(
          swarm,
          name,
          '[swarm] you were stopped before you were done, and the user now '
          'has you go on: from where you left off.',
        );
      }
    }
    _changed(swarm);
    _deliver();
  }

  /// Narration is out of band: it never changes board sequence numbers.
  void publishOverview(Swarm swarm, String by, String headline, int seq) {
    _checkRunning(swarm);
    final board = swarm.board;
    final member = board.alive(by);
    if (member.support != SwarmSupport.narrator) {
      throw const SwarmRefusal('Only the narrator can update the overview.');
    }
    if (seq <= 0 ||
        seq < board.overviewSeq ||
        seq > member.lastRead ||
        seq > board.head ||
        headline.trim().isEmpty ||
        headline.length > 1600) {
      throw const SwarmRefusal(
        'Use a current board cursor and 1–1600 characters.',
      );
    }
    board
      ..overview = headline.trim()
      ..overviewSeq = seq;
    _changed(swarm);
  }

  bool _hasMonitor(SwarmBoard board) {
    final monitor = board.supportMember(SwarmSupport.monitor);
    return monitor != null &&
        !monitor.cutOff &&
        monitor.failure == null &&
        board.authors.isNotEmpty &&
        !board.finished &&
        !board.held;
  }

  /// One local timer per monitored swarm. Busy teams cost no monitor turns.
  void _syncMonitor(Swarm swarm) {
    if (_disposed || !_hasMonitor(swarm.board) || swarm.board.monitorPaused) {
      swarm._monitorTimer?.cancel();
      swarm._monitorTimer = null;
      return;
    }
    swarm._monitorTimer ??= Timer.periodic(
      const Duration(minutes: 3),
      (_) => checkMonitor(swarm),
    );
  }

  @visibleForTesting
  void checkMonitor(Swarm swarm) {
    final board = swarm.board;
    if (_disposed || !_hasMonitor(board) || !board.readyForMonitor) return;
    final monitor = board.supportMember(SwarmSupport.monitor)!;
    if (!monitor.asleep || waitsOnUser(swarm, monitor.name)) return;
    final progress =
        board.posts.reversed
            .where(
              (p) => board.members[p.agent]?.support != SwarmSupport.monitor,
            )
            .firstOrNull
            ?.seq ??
        0;
    if (progress != swarm._lastProgress) {
      swarm._lastProgress = progress;
      swarm._checks = 0;
      swarm._quietTicks = 0;
    }
    if (swarm._checks >= 3) return;
    final tick = swarm._quietTicks++;
    if (tick % 3 != 0) return;
    swarm._checks++;
    swarm._lastAlert = -1;
    monitor.wake = SwarmWake.working;
    _tell(
      swarm,
      monitor.name,
      '[monitor] Check for a stall at #${board.head}. Read the board and status. '
      'Check ${swarm._checks} of 3 without new activity.',
    );
    _changed(swarm);
    _deliver();
  }

  // --- Turns, and waking -------------------------------------------------

  /// Sees whose turns began or ended since it last looked.
  void _look() {
    for (final swarm in swarms.values) {
      final board = swarm.board;
      // Until its lead, who ended the last worker, is done too.
      if (board.liveWorkers.isEmpty && swarm._running.isEmpty) continue;
      var changed = false;
      for (final member in [...board.live]) {
        final name = member.name;
        final thread = threadOf(swarm, name);
        if (member.conversation == null && thread?.id != null) {
          member.conversation = thread!.id;
          changed = true;
        }
        if (thread != null && thread.isOpen) {
          _follow(swarm, member, thread.session);
        }
        if (_streams(thread)) {
          if (!swarm._running.add(name)) continue;
          board.turnStarted(name);
          if (board.held || member.held) {
            _runsStopped(swarm, member, thread!.session);
          }
        } else {
          if (!swarm._running.remove(name)) continue;
          _ended(swarm, name, thread);
        }
        changed = true;
      }
      if (!changed) continue;
      final stall = _hasMonitor(board) ? null : board.stall();
      if (stall case final why?) {
        const asleep =
            '[swarm] everyone is asleep, and nobody will go on by itself';
        board.members[SwarmBoard.coordinator]!.wake = SwarmWake.working;
        _tell(
          swarm,
          SwarmBoard.coordinator,
          '$asleep:\n$why',
          starter: '$asleep.',
        );
      }
      _changed(swarm);
    }
    if (_toTell.isNotEmpty) scheduleMicrotask(_deliver);
  }

  /// [member], stopped by the user, is in a turn all the same. One it took up
  /// by itself (a command it had left running is over) is stopped too; what
  /// the user writes to it has one they paused go on.
  void _runsStopped(Swarm swarm, SwarmBoardMember member, ChatSession session) {
    // Its beginning is being told: what it is on comes next.
    scheduleMicrotask(() {
      if (_disposed || !session.isStreaming) return;
      if (session.isUnprompted) {
        session.stop();
      } else if (member.held && _askedByUser(session)) {
        member.held = false;
        _changed(swarm);
      }
    });
  }

  void _ended(Swarm swarm, String name, AgentThread? thread) {
    final session = thread?.session;
    final (how, said) = switch (session) {
      null => (SwarmTurnEnd.failed, 'its conversation being deleted'),
      ChatSession(:final usageLimitResetsAt?) => (
        SwarmTurnEnd.outOfQuota,
        'its usage limit, which resets at '
            '${usageLimitResetsAt.toLocal().toString().substring(0, 16)}',
      ),
      ChatSession(lastTurnInterrupted: true) => (SwarmTurnEnd.stopped, null),
      _ when BotTools.statusOf(thread!) == 'failed' => (
        SwarmTurnEnd.failed,
        'an error: ${_errorOf(session)}',
      ),
      // Its words were for the user: nothing the board lacks.
      _ when _askedByUser(session) => (SwarmTurnEnd.replied, null),
      _ => (SwarmTurnEnd.replied, _clip(session.lastTurnReply ?? 'nothing')),
    };
    final post = swarm.board.turnEnded(name, how, said: said);
    if (post != null) _ring(swarm, name, post);
  }

  static String _errorOf(ChatSession session) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (session.itemAt(i) case NoticeItem(
        kind: NoticeKind.error,
        :final text,
      )) {
        return _clip(text.split('\n').first);
      }
    }
    return 'unknown';
  }

  static String _clip(String text) =>
      text.length > 600 ? '${text.substring(0, 600)}…' : text;

  /// What members are still to be told, in the order it came: one in the
  /// middle of something, or waiting on the user, is not cut short.
  final List<
    ({
      Swarm swarm,
      String name,
      String text,
      String? starter,
      String? from,
      int? seq,
    })
  >
  _toTell = [];

  /// Has [name] told [text]. With another member's words in it, [starter]
  /// starts the turn in its place, and says none of them: they are not the
  /// user's, and no hook on what the user says is to go by them.
  void _tell(
    Swarm swarm,
    String name,
    String text, {
    String? starter,
    String? from,
    int? seq,
  }) => _toTell.add((
    swarm: swarm,
    name: name,
    text: text,
    starter: starter,
    from: from,
    seq: seq,
  ));

  /// Wakes [name] for [post]: told its number, no more, once however many
  /// came.
  void _ring(Swarm swarm, String name, SwarmPost post) {
    _toTell.removeWhere(
      (told) => told.swarm == swarm && told.name == name && told.seq != null,
    );
    _tell(
      swarm,
      name,
      '[swarm] new board message #${post.seq}',
      from: post.agent,
      seq: post.seq,
    );
  }

  void _deliver() {
    if (_disposed) return;
    for (final told in [..._toTell]) {
      final (:swarm, :name, :text, :starter, :from, :seq) = told;
      if (_disposed ||
          swarm.board.held ||
          swarm.board.members[name]!.held ||
          !_toTell.contains(told)) {
        continue;
      }
      final thread = threadOf(swarm, name);
      if (thread == null || thread.archived) {
        _toTell.remove(told);
        swarm.board.turnEnded(
          name,
          SwarmTurnEnd.failed,
          said: 'its conversation being archived or deleted',
        );
        _changed(swarm);
        continue;
      }
      final session = thread.session;
      if (!_free(session)) {
        _onceFree(session);
        continue;
      }
      _toTell.remove(told);
      // Read meanwhile, in a turn the user gave it.
      if (seq != null && swarm.board.members[name]!.lastRead >= seq) continue;
      _follow(swarm, swarm.board.members[name]!, session);
      final sender = from == null ? null : threadOf(swarm, from);
      String said(String text) => SessionTools.agentMessage(
        sender?.title ?? _title(swarm),
        text,
        session: sender == null ? null : SessionTools.idOf(sender),
      );
      session.send(
        ComposerMessage(text: said(text)),
        starter: starter == null ? null : said(starter),
      );
    }
  }

  /// Whether [session] can be told something now.
  static bool _free(ChatSession session) =>
      !session.loadingHistory &&
      !session.isStreaming &&
      session.pendingInteraction == null &&
      !session.canStartPlan;

  /// Those [_onceFree] listens to.
  final Set<ChatSession> _awaited = {};

  /// Delivers again once [session] is free: that its history is read (it was
  /// closed, or the app just started) only it tells, not the workspace.
  void _onceFree(ChatSession session) {
    if (!_awaited.add(session)) return;
    void check() {
      if (!_disposed && !_free(session)) return;
      session.removeListener(check);
      _awaited.remove(session);
      scheduleMicrotask(_deliver);
    }

    session.addListener(check);
  }

  String _title(Swarm swarm) =>
      swarm.board.title.isEmpty ? 'Swarm' : swarm.board.title;

  void Function(SwarmPost) _kept(Swarm swarm) =>
      (post) => files?.append(swarm.id, post);

  void _changed(Swarm swarm) {
    _syncMonitor(swarm);
    files?.keep(swarm.id, swarm.board);
    if (!_disposed) notifyListeners();
  }
}
