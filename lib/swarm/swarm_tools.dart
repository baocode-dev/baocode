import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/kernel_types.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'swarm_board.dart';
import 'swarm_policy.dart';
import 'swarm_runtime.dart';

/// The four tools the members of a swarm have (docs/swarm-plugin.md, 4),
/// named as Antigravity's: `mcp__baocode__swarm` and the board's.
abstract final class SwarmTools {
  static const swarm = 'swarm';
  static const post = 'post_message';
  static const read = 'read_board';
  static const wait = 'swarm_wait';
  static const names = [swarm, post, read, wait];

  static void unregister() => names.forEach(ClaudeSdkTools.unregister);

  static void register(SwarmRuntime runtime) {
    for (final tool in _tools(runtime)) {
      ClaudeSdkTools.register(tool);
    }
  }

  static List<ClaudeSdkTool> _tools(SwarmRuntime runtime) {
    final workspace = runtime.workspace;

    bool visibleIn(String? session, Set<String> commands) =>
        commands.contains('/swarm') || runtime.memberOf(session) != null;

    (Swarm, SwarmBoardMember) member(ClaudeSdkCall call) =>
        runtime.memberOf(call.sessionId) ??
        (throw const SwarmRefusal(
          'There is no swarm here. Only the user starts one: they type '
          '/swarm and the task.',
        ));

    /// The swarm the one asking is in, or now leads: the user asked it to.
    (Swarm, String) leading(ClaudeSdkCall call, AgentThread caller) {
      if (runtime.memberOf(call.sessionId) case (final swarm, final member)?) {
        return (swarm, member.name);
      }
      if (!_askedFor(caller.session)) {
        throw const SwarmRefusal(
          'Only the user starts a swarm: they type /swarm and the task. If '
          'this one is worth it, tell them so.',
        );
      }
      return (runtime.lead(caller), SwarmBoard.coordinator);
    }

    AgentThread callerOf(ClaudeSdkCall call) =>
        switch (call.sessionId) {
          final id? => SessionTools.threadOf(workspace, id),
          null => null,
        } ??
        (throw const SwarmRefusal('This conversation is not known.'));

    /// Any model in the caller's picker can be used for a worker.
    KernelOption modelFor(ChatSession caller, Object? asked) {
      final options = caller.models?.options ?? const <KernelOption>[];
      String available() =>
          [for (final option in options) '${option.id} | ${option.label}']
              .join('\n');
      if (asked is String && asked.trim().isNotEmpty) {
        final name = asked.trim();
        return SwarmPolicy.named(name, options) ??
            (throw SwarmRefusal('There is no model "$name".\n${available()}'));
      }
      for (final id in [
        caller.selected(KernelChoiceKind.model),
        workspace.newAgentModel,
      ]) {
        final option = options.where((option) => option.id == id).firstOrNull;
        if (option != null) return option;
      }
      throw SwarmRefusal(
        'Choose an available model with `model`.\n${available()}',
      );
    }

    Future<String> add(Map<String, Object?> input, ClaudeSdkCall call) async {
      final caller = callerOf(call);
      if (caller.session.selected(KernelChoiceKind.mode) case final mode?
          when mode != 'agent') {
        throw SwarmRefusal(
          'You are in $mode mode, and workers do the work: tell the user what '
          'a swarm would do, and add them once they have you start.',
        );
      }
      final workers = _workersOf(input);
      final copies = switch (input['workspace']) {
        null || 'inherit' => false,
        'share' => true,
        final other => throw SwarmRefusal(
          'workspace is "inherit" or "share", not "$other".',
        ),
      };
      final (swarm, by) = leading(call, caller);
      final model = modelFor(caller.session, input['model']);
      // Initial coordinator launch stages into the confirmation card when enabled.
      if (by == SwarmBoard.coordinator &&
          swarm.board.liveWorkers.isEmpty &&
          runtime.needsConfirmation(swarm)) {
        final draft = runtime.stageDraft(swarm, by, [
          for (final worker in workers)
            (
              name: worker.name,
              role: '',
              brief: worker.brief,
              model: model,
              copies: copies,
            ),
        ]);
        return 'Staged ${[for (final worker in workers) '@${worker.name}'].join(', ')} '
            'in the pending launch roster (${draft.workers.length} staged, '
            'round ${draft.round}) for user confirmation. Stage any remaining '
            'workers, then briefly summarize the plan and end your turn — '
            'nothing starts until the user confirms.';
      }
      final briefs = await runtime.add(
        swarm,
        by,
        workers,
        model: model,
        copies: copies,
      );
      final board = swarm.board;
      return [
        'Added ${[for (final worker in workers) '@${worker.name}'].join(', ')} '
            'on ${model.label}: ${board.liveWorkers.length} alive. '
            '${briefs.length == 1 ? 'The brief is' : 'Their briefs are'} '
            '${[for (final brief in briefs) '#${brief.seq}'].join(', ')} on '
            'the board.',
        if (briefs.length > workers.length)
          'Support roles: ${briefs.skip(workers.length).map((brief) => brief.text.split(" ").first).join(", ")}.',
        if (copies) ...[
          for (final (:name, brief: _) in workers)
            '@$name works in ${board.members[name]!.folder} (branch '
                '${board.members[name]!.branch}).',
          'Each copy starts as the folder is now, with what is not '
              'committed: have each commit its own changes alone.',
        ],
        'Add the others there are to be, then end your turn: you are woken '
            'when a post calls on @$by.',
      ].join('\n');
    }

    Future<String> propose(
      Map<String, Object?> input,
      ClaudeSdkCall call,
    ) async {
      final caller = callerOf(call);
      if (caller.session.selected(KernelChoiceKind.mode) case final mode?
          when mode != 'agent') {
        throw SwarmRefusal(
          'You are in $mode mode, and workers do the work: tell the user what '
          'a swarm would do, and propose them once they have you start.',
        );
      }
      final (swarm, by) = leading(call, caller);
      if (by != SwarmBoard.coordinator) {
        throw const SwarmRefusal(
          'Only the coordinator proposes a launch roster; use `add` for '
          'helpers.',
        );
      }
      final rawTitle = '${input['title'] ?? ''}'.trim();
      if (rawTitle.isNotEmpty) runtime.entitle(swarm, rawTitle);
      final rawWorkers = input['workers'];
      if (rawWorkers is! List || rawWorkers.isEmpty) {
        throw const SwarmRefusal(
          'propose needs a non-empty `workers` array of {name, brief, ...}.',
        );
      }
      if (rawWorkers.length > _mostAtOnce) {
        throw SwarmRefusal(
          'At most $_mostAtOnce workers may be proposed per call.',
        );
      }
      final staged =
          <
            ({
              String name,
              String role,
              String brief,
              KernelOption model,
              bool copies,
            })
          >[];
      for (final entry in rawWorkers) {
        if (entry is! Map) {
          throw const SwarmRefusal(
            'Each worker in `workers` must be an object.',
          );
        }
        final map = entry.cast<String, Object?>();
        final name = _nameIn(map);
        final brief = '${map['brief'] ?? ''}'.trim();
        if (brief.isEmpty) {
          throw SwarmRefusal('@$name needs a non-empty `brief`.');
        }
        final role = '${map['role'] ?? ''}'.trim();
        final copies = switch (map['workspace']) {
          null || 'inherit' => false,
          'share' => true,
          final other => throw SwarmRefusal(
            'workspace is "inherit" or "share", not "$other".',
          ),
        };
        final model = modelFor(caller.session, map['model']);
        staged.add((
          name: name,
          role: role,
          brief: brief,
          model: model,
          copies: copies,
        ));
      }
      if (!runtime.needsConfirmation(swarm)) {
        final briefs = await runtime.addBatch(swarm, by, [
          for (final w in staged)
            (name: w.name, brief: w.brief, model: w.model, copies: w.copies),
        ]);
        final launched = [
          for (final brief in briefs)
            swarm.board.members[brief.text.split(' ').first.substring(1)]!,
        ];
        return 'Auto-launched ${[for (final w in launched) '@${w.name} (${w.model})'].join(', ')}: '
            'briefs ${[for (final b in briefs) '#${b.seq}'].join(', ')} are on '
            'the board. End your turn; you are woken when a post calls on @$by.';
      }
      final draft = runtime.stageDraft(swarm, by, staged, replace: true);
      return 'Proposed draft roster (round ${draft.round}) with '
          '${draft.workers.length} workers: '
          '${[for (final w in draft.workers) '@${w.name} (${w.modelLabel})'].join(', ')}. '
          'Tell the user briefly and end your turn — nothing starts until they '
          'confirm launch or send back revisions.';
    }

    String status(ClaudeSdkCall call) {
      final (swarm, asking) = member(call);
      final board = swarm.board;
      return [
        '${board.title.isEmpty ? 'The swarm' : '"${board.title}"'}: the board '
            'is at #${board.head}, ${board.liveWorkers.length} workers are '
            'alive${board.held ? ', all stopped by the user' : ''}.',
        'name | does | last post | read up to | model | added by',
        for (final member in board.live)
          [
            '@${member.name}${member == asking ? ' (you)' : ''}',
            [
              _doing(runtime, swarm, member),
              if (member.support case final role?) role.skill,
            ].join(' '),
            _lastPost(board, member),
            '#${member.lastRead}',
            member.model ?? '?',
            member.addedBy == null ? 'the user' : '@${member.addedBy}',
            if (member.folder case final folder?)
              '$folder (branch ${member.branch})',
          ].join(' | '),
        if (board.members.length > board.live.length)
          'Ended: ${[for (final member in board.members.values)
            if (member.killed) '@${member.name}'].join(', ')}.',
      ].join('\n');
    }

    String move(Map<String, Object?> input, ClaudeSdkCall call) {
      final (swarm, by) = member(call);
      final name = _nameIn(input);
      if (name == SwarmBoard.coordinator) {
        throw const SwarmRefusal(
          "The coordinator's model is the user's to pick.",
        );
      }
      swarm.board.checkManages(by.name, name, 'switch the model of');
      final model = modelFor(callerOf(call).session, input['model']);
      runtime.moveTo(swarm, name, model);
      return '@$name is on ${model.label} now.';
    }

    String kill(Map<String, Object?> input, ClaudeSdkCall call) {
      final (swarm, by) = member(call);
      final board = swarm.board;
      final name = _nameIn(input);
      board.checkManages(by.name, name, 'end');
      runtime.kill(swarm, name);
      final ended = board.members[name]!;
      final helpers = [
        for (final member in board.liveWorkers)
          if (member.addedBy == name) '@${member.name}',
      ];
      return [
        'Ended @$name.',
        if (ended.folder case final folder?)
          'Its working copy stays: $folder (branch ${ended.branch}).',
        if (helpers.isNotEmpty)
          'The helpers it added are still alive: ${helpers.join(', ')}.',
      ].join(' ');
    }

    return [
      ClaudeSdkTool(
        name: swarm,
        description:
            'The swarm this conversation is in: workers, each an agent in a '
            'conversation of its own, who talk on one message board. Only '
            'once the user typed /swarm, or in a swarm already: never begin '
            'one yourself. `propose` the initial roster for review. '
            'When confirmation is on, initial `add` calls also wait for '
            'the user. Otherwise `add` starts a worker (`name`, `brief`; `tasks` '
            'for one each, name-1, name-2…; `n` for copies), its brief '
            'posted on the board and all it knows. `status` says what each '
            'does. `model` moves a sleeping worker to another model. `kill` '
            'ends a worker for good. `title` names the swarm. A worker may '
            'add helpers for its own part, and move and end those. '
            'Only the narrator uses overview (headline, as_of_seq).',
        inputSchema: const {
          'type': 'object',
          'properties': {
            'action': {
              'type': 'string',
              'enum': [
                'propose',
                'add',
                'status',
                'model',
                'kill',
                'title',
                'overview',
              ],
            },
            'headline': {'type': 'string', 'maxLength': 1600},
            'as_of_seq': {'type': 'integer', 'minimum': 1},
            'workers': {
              'type': 'array',
              'description':
                  'For propose: initial roster of workers for user '
                  'confirmation before launch.',
              'items': {
                'type': 'object',
                'properties': {
                  'name': {'type': 'string'},
                  'role': {
                    'type': 'string',
                    'description': 'Short 2-6 word role label shown in UI.',
                  },
                  'brief': {'type': 'string'},
                  'model': {'type': 'string'},
                  'workspace': {
                    'type': 'string',
                    'enum': ['inherit', 'share'],
                  },
                },
                'required': ['name', 'brief'],
              },
            },
            'name': {
              'type': 'string',
              'description':
                  'The worker, named for its job (`parser`): lowercase '
                  'letters, digits, - and _, at most 24.',
            },
            'brief': {
              'type': 'string',
              'description':
                  'For add: what it owns, what it must leave alone, the '
                  'facts it needs, and what done means. Everyone can read it.',
            },
            'tasks': {
              'type': 'array',
              'items': {'type': 'string'},
              'description':
                  'For add, when the user asks for many of one kind: a worker '
                  'for each, given `brief` and its task.',
            },
            'n': {
              'type': 'integer',
              'minimum': 1,
              'description':
                  'For add, when the user asks for many of one kind: this '
                  'many copies on the same brief.',
            },
            'model': {
              'type': 'string',
              'description':
                  'For add and model: choose an available model by id or name. '
                  'Defaults to the current model or the new conversation default.',
            },
            'workspace': {
              'type': 'string',
              'enum': ['inherit', 'share'],
              'description':
                  'For add: inherit (default), the project\'s own folder; '
                  'share, a git worktree of its own on a new branch, as the '
                  'folder is now, for authors who change files while others '
                  'do.',
            },
            'title': {'type': 'string', 'description': 'For title.'},
          },
          'required': ['action'],
        },
        offeredIn: runtime.runsIn,
        visibleIn: visibleIn,
        annotations: _ownDoing,
        kind: ToolKind.agent,
        summary: (input, _) => [
          input['action'],
          input['name'] ?? input['title'],
        ].nonNulls.join(' '),
        run: (input, call) async => switch (input['action']) {
          'propose' => await propose(input, call),
          'add' => await add(input, call),
          'status' => status(call),
          'overview' => () {
            final (swarm, author) = member(call);
            runtime.publishOverview(
              swarm,
              author.name,
              input['headline'] is String ? input['headline']! as String : '',
              input['as_of_seq'] is int ? input['as_of_seq']! as int : 0,
            );
            return 'Overview updated.';
          }(),
          'model' => move(input, call),
          'kill' => kill(input, call),
          'title' => () {
            final (swarm, by) = leading(call, callerOf(call));
            if (by != SwarmBoard.coordinator) {
              throw const SwarmRefusal('The title is the coordinator\'s.');
            }
            final title = '${input['title'] ?? ''}'.trim();
            if (title.isEmpty) throw const SwarmRefusal('title is empty.');
            runtime.entitle(swarm, title);
            return 'The swarm is "$title".';
          }(),
          final other => throw SwarmRefusal(
            'action is propose, add, status, model, kill, title or overview, not '
            '"$other".',
          ),
        },
      ),
      ClaudeSdkTool(
        name: post,
        description:
            "Posts a message on your swarm's board, where every member can "
            'read it. `@name` wakes that member, `@all` everyone: call on '
            'whoever acts next, and refer to posts by number (#12).',
        inputSchema: const {
          'type': 'object',
          'properties': {
            'text': {'type': 'string'},
          },
          'required': ['text'],
        },
        offeredIn: runtime.runsIn,
        visibleIn: visibleIn,
        annotations: _ownDoing,
        kind: ToolKind.message,
        summary: (input, _) => '${input['text'] ?? ''}'.split('\n').first,
        run: (input, call) async {
          final (swarm, author) = member(call);
          final (:post, :warnings) = runtime.post(
            swarm,
            author.name,
            '${input['text'] ?? ''}',
          );
          final called = [
            for (final member in swarm.board.live)
              if (swarm.board.callsOn(post, member.name)) member,
          ];
          String names(bool held) => [
            for (final member in called)
              if (member.held == held) '@${member.name}',
          ].join(', ');
          return [
            'Posted as #${post.seq}.',
            if (called.isEmpty)
              'It calls on nobody, so nobody is woken for it.',
            if (names(false) case final reading when reading.isNotEmpty)
              '$reading will read it.',
            if (names(true) case final paused when paused.isNotEmpty)
              '$paused will not read it until the user, who paused them, has '
                  'them go on: do not wait for it.',
            ...warnings,
          ].join(' ');
        },
      ),
      ClaudeSdkTool(
        name: read,
        description:
            "Reads your swarm's board: the posts you have not read, oldest "
            'first. `seqs` for those of these numbers, `since` for those '
            'after one.',
        inputSchema: const {
          'type': 'object',
          'properties': {
            'since': {'type': 'integer'},
            'status': {
              'type': 'boolean',
              'description': 'Show the roster instead of reading posts.',
            },
            'seqs': {
              'type': 'array',
              'items': {'type': 'integer'},
            },
            'limit': {'type': 'integer', 'description': '20 if none.'},
          },
        },
        offeredIn: runtime.runsIn,
        visibleIn: visibleIn,
        annotations: const {..._ownDoing, 'readOnlyHint': true},
        kind: ToolKind.read,
        summary: (_, _) => 'swarm board',
        run: (input, call) async {
          if (input['status'] == true) return status(call);
          final (swarm, reader) = member(call);
          final (:posts, :more, :missed) = runtime.read(
            swarm,
            reader.name,
            since: (input['since'] as num?)?.toInt(),
            limit: (input['limit'] as num?)?.toInt() ?? 20,
            seqs: (input['seqs'] as List<Object?>?)
                ?.whereType<num>()
                .map((seq) => seq.toInt())
                .toList(),
          );
          return [
            for (final post in posts)
              '#${post.seq} @${post.agent}, ${_time(post)}:\n${post.text}',
            [
              if (posts.isEmpty) 'Nothing you have not read.',
              'The board is at #${swarm.board.head}.',
              if (more) 'There is more: read_board again.',
              if (missed != null)
                'You passed over #$missed, which calls on you: read it.',
            ].join(' '),
          ].join('\n\n');
        },
      ),
      ClaudeSdkTool(
        name: wait,
        description:
            'Has you sleep once your turn ends, at no cost, until a post '
            'calls on you; with `mentions_only: false`, until anything is '
            'posted. Ending your turn does the first by itself: call this '
            'for the second.',
        inputSchema: const {
          'type': 'object',
          'properties': {
            'mentions_only': {'type': 'boolean'},
          },
        },
        offeredIn: runtime.runsIn,
        visibleIn: visibleIn,
        annotations: _ownDoing,
        kind: ToolKind.other,
        summary: (_, _) => 'swarm board',
        run: (input, call) async {
          final (swarm, asking) = member(call);
          final any = input['mentions_only'] == false;
          final unread = runtime.askToSleep(
            swarm,
            asking.name,
            any ? SwarmWake.anything : SwarmWake.mentions,
          );
          return unread.isEmpty
              ? 'You sleep once this turn ends: end it now, and call '
                    'nothing more. You are woken when '
                    '${any ? 'anything is posted' : 'a post calls on you'}.'
              : 'Not yet: ${unread.map((post) => '#${post.seq}').join(', ')} '
                    'came for you. read_board first.';
        },
      ),
    ];
  }

  /// What stays in the app and destroys nothing: the user asked for it as
  /// they started the swarm.
  static const _ownDoing = {'destructiveHint': false, 'openWorldHint': false};

  /// Whether the user asked for a swarm in [session]: typed `/swarm`.
  static bool _askedFor(ChatSession session) {
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (session.itemAt(i) case UserMessageItem(:final text, fromAgent: null)
          when SwarmRuntime.asks(text)) {
        return true;
      }
    }
    return false;
  }

  static String _nameIn(Map<String, Object?> input) {
    final name = '${input['name'] ?? ''}'.trim();
    if (name.isEmpty) throw const SwarmRefusal('name is empty: which worker?');
    return name.startsWith('@') ? name.substring(1) : name;
  }

  /// As many posts as Antigravity's board takes in a minute: no more briefs
  /// come of one call, whatever number the model writes.
  static const _mostAtOnce = 600;

  /// The workers `add` is asked for: one, one a task, or copies.
  static List<({String name, String brief})> _workersOf(
    Map<String, Object?> input,
  ) {
    final name = _nameIn(input);
    final brief = '${input['brief'] ?? ''}'.trim();
    // Check before generating any briefs: n is supplied by the model.
    final n = input['n'];
    final items = input['tasks'] as List<Object?>? ?? const [];
    if (n != null && (n is! int || n < 1 || n > _mostAtOnce) ||
        items.length > _mostAtOnce) {
      throw const SwarmRefusal(
        'The worker count must be an integer between 1 and $_mostAtOnce.',
      );
    }
    final tasks = [for (final task in items) '$task'.trim()];
    if (tasks.any((task) => task.isEmpty) || brief.isEmpty && tasks.isEmpty) {
      throw const SwarmRefusal(
        'A worker knows only its brief: say what it is to do.',
      );
    }
    if (tasks.isNotEmpty && n != null) {
      throw const SwarmRefusal('Give tasks or n, not both.');
    }
    if (tasks.isNotEmpty) {
      return [
        for (final (i, task) in tasks.indexed)
          (
            name: '$name-${i + 1}',
            brief: [if (brief.isNotEmpty) brief, task].join('\n\n'),
          ),
      ];
    }
    if (n is! int || n == 1) return [(name: name, brief: brief)];
    return [
      for (var i = 1; i <= n; i++)
        (
          name: '$name-$i',
          brief: '$brief\n\nYou are copy $i of $n, all on this brief.',
        ),
    ];
  }

  /// When [member] was last heard of on the board: one asleep that never was
  /// has told nobody anything.
  static String _lastPost(SwarmBoard board, SwarmBoardMember member) =>
      switch (board.posts.where((post) => post.agent == member.name)) {
        final posts when posts.isNotEmpty =>
          '#${posts.last.seq}, ${_time(posts.last)}',
        _ => 'none',
      };

  static String _time(SwarmPost post) =>
      post.at.toIso8601String().substring(11, 16);

  /// What [member] does, in a few words.
  static String _doing(
    SwarmRuntime runtime,
    Swarm swarm,
    SwarmBoardMember member,
  ) {
    if (member.held) return 'paused by the user';
    if (runtime.waitsOnUser(swarm, member.name)) return 'waits on the user';
    if (!member.asleep) return 'works';
    return switch (member) {
      SwarmBoardMember(:final failure?) => 'asleep, stopped on $failure',
      SwarmBoardMember(cutOff: true) => 'asleep, stopped before it was done',
      _ => 'asleep',
    };
  }
}
