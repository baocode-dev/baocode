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
import '../kernel/kernel_types.dart';
import '../kernel/plugins/plugin_model_ref.dart';
import '../remote/remote_location.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'swarm_board.dart';
import 'swarm_files.dart';
import 'swarm_policy.dart';
import 'swarm_texts.dart';

/// A swarm: its board, and the conversations of its members.
class Swarm {
  Swarm(this.id, this.board);

  /// Its coordinator's session.
  final String id;
  final SwarmBoard board;

  /// The workers' conversations started in this run, by name: a new one's
  /// session has no id yet.
  final Map<String, AgentThread> _started = {};

  /// Those in a turn, when last looked at.
  final Set<String> _running = {};
}

/// Has the swarms go on (docs/swarm-plugin.md): starts the workers'
/// conversations, sees their turns begin and end, and wakes them as their
/// board says ([SwarmBoard]).
class SwarmRuntime extends ChangeNotifier {
  SwarmRuntime(this.workspace, {this.files, SwarmPolicy Function()? policy})
    : _policy = policy ?? (() => const SwarmPolicy());

  static const feature = 'swarm';

  final Workspace workspace;
  final SwarmFiles? files;
  final SwarmPolicy Function() _policy;
  SwarmPolicy get policy => _policy();

  /// By their coordinators' sessions, in the order they were made.
  final Map<String, Swarm> swarms = {};

  bool _disposed = false;

  Future<void> start() async {
    workspace
      ..addListener(_look)
      ..conversationSetup = _setupOf
      ..endsQuietly = _endsQuietly;
    TurnNotes.register(feature, _noteFor);
    ClaudeSdkTools.refuse(feature, _refuses);
    EditRefusals.register(feature, _keepsFrom);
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
      ..endsQuietly = null;
    TurnNotes.unregister(feature);
    ClaudeSdkTools.refuse(feature, null);
    EditRefusals.unregister(feature);
    for (final swarm in swarms.values) {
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

  /// Whether [session]'s last turn was on what the user wrote there, not on
  /// what another agent did.
  static bool _askedByUser(ChatSession session) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (session.itemAt(i) case UserMessageItem(:final fromAgent)) {
        return fromAgent == null;
      }
    }
    return false;
  }

  /// A worker's conversation, as it is started again.
  KernelWorkspace? _setupOf(String session, KernelWorkspace? folder) =>
      switch (memberOf(session)) {
        (_, final member) when !member.isCoordinator && !member.killed =>
          _workerSetup(member, folder),
        _ => null,
      };

  /// What a worker is told and has: its tools and the app's, none of the
  /// user's MCP servers. In its prompt, not its first message, for it to
  /// stay when the conversation is compacted.
  KernelWorkspace _workerSetup(
    SwarmBoardMember member,
    KernelWorkspace? folder,
  ) => KernelWorkspace(
    folders: folder?.folders ?? const [],
    tools: policy.workerTools,
    instructions: [
      if (folder != null && folder.instructions.isNotEmpty) folder.instructions,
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

  /// Adds [workers] for [by], on [model], each in a working copy of its own
  /// with [copies]: their conversations started, and briefed.
  Future<List<SwarmPost>> add(
    Swarm swarm,
    String by,
    List<({String name, String brief})> workers, {
    required KernelOption model,
    bool copies = false,
  }) async {
    final board = swarm.board;
    final names = [for (final worker in workers) worker.name];
    void check() {
      _checkRunning(swarm);
      board.alive(by);
      board.checkNew(names);
    }

    // Before anything is made; and again after, as others may add too.
    check();
    final from = threadOf(swarm, by);
    if (from == null) throw SwarmRefusal('@$by has no conversation left.');
    final copied = <({String path, String branch})?>[
      for (final name in names)
        copies
            ? await SessionTools.newWorktree(
                workspace,
                from.project,
                'swarm/${swarm.id.split('-').first}-$name',
                asItStands: true,
              )
            : null,
    ];
    check();
    final caller = from.session;
    final briefs = board.add(by, [
      for (final (i, (:name, :brief)) in workers.indexed)
        (
          member: SwarmBoardMember(
            name,
            addedBy: by,
            model: model.label,
            folder: copied[i]?.path,
            branch: copied[i]?.branch,
          ),
          brief: brief,
        ),
    ]);
    briefs.forEach(_kept(swarm));
    for (final (i, (:name, :brief)) in workers.indexed) {
      final member = board.members[name]!;
      final thread = workspace.startChild(
        member.folder == null
            ? from.project
            : workspace.projectAt(member.folder!),
        from,
        settings: {
          KernelChoiceKind.model.name: model.id,
          if (caller.selected(KernelChoiceKind.model) == model.id)
            KernelChoiceKind.effort.name: ?caller.selected(
              KernelChoiceKind.effort,
            ),
        },
        setup: (folder) => _workerSetup(member, folder),
      );
      workspace.rename(thread, name);
      swarm._started[name] = thread;
      // On those of who adds it, from its start.
      member.permission = thread.session.selected(KernelChoiceKind.permission);
      _follow(swarm, member, thread.session);
      _tell(
        swarm,
        name,
        'Your part, #${briefs[i].seq} on the board:\n\n$brief',
        starter: '[swarm] start on your part, #${briefs[i].seq}.',
        from: by,
      );
    }
    _changed(swarm);
    _deliver();
    return briefs;
  }

  /// [text] posted by [author]: those it calls on are woken.
  ({SwarmPost post, List<String> warnings}) post(
    Swarm swarm,
    String author,
    String text,
  ) {
    final (:post, :rings, :warnings) = swarm.board.post(author, text);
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
    final unfinished = member.failure != null || member.cutOff;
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
    // Not told yet of what they were woken for: theirs to go on with after.
    for (final told in _toTell.where((told) => told.swarm == swarm).toList()) {
      _toTell.remove(told);
      swarm.board.turnEnded(told.name, SwarmTurnEnd.stopped);
    }
    for (final member in swarm.board.live) {
      final thread = threadOf(swarm, member.name);
      if (_streams(thread)) thread!.session.stop();
    }
    _changed(swarm);
  }

  void goOn(Swarm swarm) {
    for (final (:name, :post) in swarm.board.goOn()) {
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
        } else {
          if (!swarm._running.remove(name)) continue;
          _ended(swarm, name, thread);
        }
        changed = true;
      }
      if (!changed) continue;
      if (board.stall() case final why?) {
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
      if (_disposed || swarm.board.held || !_toTell.contains(told)) continue;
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
    files?.keep(swarm.id, swarm.board);
    if (!_disposed) notifyListeners();
  }
}
