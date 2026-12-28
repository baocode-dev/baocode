/// A swarm's board: who is in it, what was posted, and who wakes for it
/// (docs/swarm-plugin.md, 3). Nothing here knows of a conversation: what is
/// to be done about one (ring it) is answered, for [SwarmRuntime] to do.
library;

import 'dart:convert';

import 'package:bao_remote/acp.dart' show parseMentions;
import 'package:path/path.dart' as p;

/// Why the board does not do as asked, as the agent asking is told.
class SwarmRefusal implements Exception {
  const SwarmRefusal(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What a member waits for.
enum SwarmWake {
  /// Nothing: it is in a turn, or was just given one, and is not cut short.
  working,

  /// Asleep until a post calls on it.
  mentions,

  /// Asleep until anything is posted.
  anything,
}

/// How a member's turn ended.
enum SwarmTurnEnd { replied, stopped, failed, outOfQuota }

class SwarmPost {
  const SwarmPost({
    required this.seq,
    required this.agent,
    required this.text,
    required this.at,
    this.kind,
  });

  static const brief = 'brief';

  static SwarmPost? fromJson(Object? json) => switch (json) {
    {
      'seq': final int seq,
      'agent': final String agent,
      'text': final String text,
    } =>
      SwarmPost(
        seq: seq,
        agent: agent,
        text: text,
        at:
            DateTime.tryParse('${json['time']}') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        kind: json['kind'] as String?,
      ),
    _ => null,
  };

  final int seq;
  final String agent;
  final String text;
  final DateTime at;

  /// [brief], a worker's assignment; null for what a member posted.
  final String? kind;

  bool get isBrief => kind == brief;

  /// Starts with `[done]`, whoever it calls on aside.
  bool get isDone => _done.hasMatch(text);
  static final _done = RegExp(
    r'^\s*(?:@[\w-]+[,:]?\s+)*\[done\]',
    caseSensitive: false,
  );

  Map<String, Object?> toJson() => {
    'seq': seq,
    'agent': agent,
    'text': text,
    'time': at.toIso8601String().split('.').first.replaceFirst('T', ' '),
    'kind': ?kind,
  };
}

/// Only the coordinator can start these roles. Persist the assignment so a
/// pre-existing ordinary worker called "monitor" keeps its original job.
enum SwarmSupport {
  monitor,
  narrator;

  String get skill => 'swarm_$name';

  static SwarmSupport? named(String name) {
    final base = name.replaceFirst(RegExp(r'-[0-9]+$'), '');
    return values.where((role) => role.name == base).firstOrNull;
  }
}

/// One of the swarm: the coordinator, or a worker.
class SwarmBoardMember {
  SwarmBoardMember(
    this.name, {
    this.conversation,
    this.addedBy,
    this.support,
    this.model,
    this.permission,
    this.folder,
    this.branch,
    this.wake = SwarmWake.working,
    this.waitSince = 0,
    this.lastRead = 0,
    this.lastNudged = 0,
    this.lastBlocked = 0,
    this.killed = false,
  });

  factory SwarmBoardMember.fromJson(String name, Map<Object?, Object?> json) {
    int at(String key) => (json[key] as num?)?.toInt() ?? 0;
    final conversation = json['conversation_id'];
    return SwarmBoardMember(
        name,
        conversation: conversation is String && conversation.isNotEmpty
            ? conversation
            : null,
        addedBy: json['added_by'] as String?,
        support: SwarmSupport.values
            .where((r) => r.name == json['support'])
            .firstOrNull,
        model: json['model'] as String?,
        permission: json['permission'] as String?,
        folder: json['workspace'] as String?,
        branch: json['branch'] as String?,
        // None is in a turn as the app starts.
        wake: json['wake_mode'] == SwarmWake.anything.name
            ? SwarmWake.anything
            : SwarmWake.mentions,
        waitSince: at('wait_since'),
        lastRead: at('last_read_seq'),
        lastNudged: at('last_nudged_seq'),
        lastBlocked: at('last_park_blocked_seq'),
        killed: json['killed'] == true,
      )
      ..held = json['held'] == true
      ..cutOff =
          json['cut_off'] == true ||
          json['wake_mode'] == SwarmWake.working.name;
  }

  final String name;

  /// Its conversation's session; a worker's own once it started.
  String? conversation;

  /// Who added it, and hears from it; null for the coordinator.
  final String? addedBy;
  final SwarmSupport? support;

  /// The model it is on, as the user picks them.
  String? model;

  /// The approvals it was given, those of who added it: it is on others only
  /// once the user picked them for it.
  String? permission;

  /// Its own working copy and the branch it is on, where it has one.
  final String? folder, branch;

  SwarmWake wake;

  /// It wakes for a post after this one.
  int waitSince;

  /// The last post it read, everything before it read too.
  int lastRead;

  /// The newest post it was told of as a turn began: told once.
  int lastNudged;

  /// The newest post it was kept from sleeping for: kept once.
  int lastBlocked;

  bool killed;

  /// Why its last turn failed ([failedOn]); null once it has another.
  String? failure;
  SwarmTurnEnd? failedOn;

  /// Its last words, where it ended a turn without posting anything.
  String? unposted;

  /// The user stopped its last turn, or the app closed on it: what it was
  /// at is not finished, and nothing but a post or the user moves it.
  bool cutOff = false;

  /// The user paused it alone: the others go on, and it is woken for nothing
  /// until they have it go on, or write to it.
  bool held = false;

  bool _posted = false;
  SwarmWake? _asked;

  bool get isCoordinator => name == SwarmBoard.coordinator;
  bool get asleep => wake != SwarmWake.working;

  Map<String, Object?> toJson() => {
    'conversation_id': conversation ?? '',
    'role': isCoordinator ? 'coordinator' : 'worker',
    'added_by': ?addedBy,
    'support': ?support?.name,
    'model': ?model,
    'permission': ?permission,
    'workspace_mode': folder == null ? 'inherit' : 'share',
    'workspace': ?folder,
    'branch': ?branch,
    'wake_mode': wake.name,
    if (cutOff) 'cut_off': true,
    if (held) 'held': true,
    'wait_since': waitSince,
    'last_read_seq': lastRead,
    'last_nudged_seq': lastNudged,
    'last_park_blocked_seq': lastBlocked,
    'killed': killed,
  };
}

class SwarmBoard {
  SwarmBoard({this.title = '', DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// As kept ([toJson], and each post's line): a line cut short, by a crash
  /// while it was written, is passed over.
  factory SwarmBoard.fromJson(
    Map<Object?, Object?> json,
    Iterable<String> lines, {
    DateTime Function()? clock,
  }) {
    final board = SwarmBoard(title: '${json['title'] ?? ''}', clock: clock)
      ..held = json['held'] == true;
    if (json['overview'] case final String text) {
      board.overview = text;
      board.overviewSeq = (json['overview_seq'] as num?)?.toInt() ?? 0;
    }
    if (json['members'] case final Map<Object?, Object?> members) {
      members.forEach((name, member) {
        if (name is String && member is Map) {
          board.members[name] = SwarmBoardMember.fromJson(name, member);
        }
      });
    }
    for (final line in lines) {
      try {
        final post = SwarmPost.fromJson(jsonDecode(line));
        if (post != null && post.seq > board.head) board.posts.add(post);
      } on FormatException {
        continue;
      }
    }
    return board;
  }

  static const coordinator = 'coordinator';
  static const user = 'user';
  static const maxText = 64 * 1024;
  static const maxName = 24;

  final DateTime Function() _clock;

  String title;

  /// The last summary is separate from posts: refreshing it never wakes anyone.
  String? overview;
  int overviewSeq = 0;

  SwarmBoardMember? supportMember(SwarmSupport role) =>
      liveWorkers.where((m) => m.support == role).firstOrNull;

  Iterable<SwarmBoardMember> get authors =>
      liveWorkers.where((m) => m.support == null);

  bool get monitorPaused => held || authors.any((member) => member.held);

  bool get readyForMonitor =>
      !monitorPaused &&
      !finished &&
      authors.isNotEmpty &&
      members[coordinator]?.cutOff == false &&
      live.where((m) => m.support == null).every((m) => m.asleep);

  /// The user stopped them all: nobody is woken until they go on.
  bool held = false;

  /// In the order they came; those ended stay, their names taken.
  final Map<String, SwarmBoardMember> members = {};
  final List<SwarmPost> posts = [];

  int get head => posts.isEmpty ? 0 : posts.last.seq;

  Iterable<SwarmBoardMember> get live =>
      members.values.where((member) => !member.killed);

  Iterable<SwarmBoardMember> get liveWorkers =>
      live.where((member) => !member.isCoordinator);

  Map<String, Object?> toJson() => {
    'title': title,
    if (overview != null) 'overview': overview,
    if (overview != null) 'overview_seq': overviewSeq,
    if (held) 'held': true,
    'members': {
      for (final member in members.values) member.name: member.toJson(),
    },
  };

  /// The one of [name], alive.
  SwarmBoardMember alive(String name) => switch (members[name]) {
    null => throw SwarmRefusal('No swarm member is named "$name".'),
    final member when member.killed => throw SwarmRefusal(
      '@$name was ended and cannot come back: add a new worker instead.',
    ),
    final member => member,
  };

  // --- Who is in it ------------------------------------------------------

  static final _name = RegExp(r'^[a-z0-9][a-z0-9_-]*$');

  /// Refuses [names] that cannot be new workers': before anything is made
  /// for them.
  void checkNew(List<String> names) {
    for (final name in names) {
      if (name.length > maxName || !_name.hasMatch(name)) {
        throw SwarmRefusal(
          'name "$name" must be lowercase letters, digits, - or _, starting '
          'with a letter or digit, at most $maxName characters: name a '
          'worker for its job.',
        );
      }
      if (const {coordinator, 'all', 'user'}.contains(name) ||
          name.startsWith('$coordinator-')) {
        throw SwarmRefusal('The name "$name" is reserved.');
      }
      if (members.containsKey(name)) {
        throw SwarmRefusal(
          'The swarm already had a member named "$name": names are not '
          'used again.',
        );
      }
    }
    if (names.toSet().length != names.length) {
      throw const SwarmRefusal('Two of the workers have the same name.');
    }
  }

  /// Adds [workers], each briefed by [by]: a post that calls on it, and its
  /// first message, so it is not rung for it. It starts past the briefs.
  List<SwarmPost> add(
    String by,
    List<({SwarmBoardMember member, String brief})> workers,
  ) {
    alive(by);
    final briefs = [
      for (final (:member, :brief) in workers)
        _append(by, '@${member.name} $brief', kind: SwarmPost.brief),
    ];
    for (final (:member, brief: _) in workers) {
      member
        ..wake = SwarmWake.working
        ..waitSince = head
        ..lastRead = head
        ..lastNudged = head;
      members[member.name] = member;
    }
    return briefs;
  }

  /// Refuses [by] what only who added [name] may do to it, or the
  /// coordinator.
  void checkManages(String by, String name, String what) {
    alive(by);
    final member = alive(name);
    if (by == coordinator || member.addedBy == by) return;
    throw SwarmRefusal(
      'You may $what only the workers you added, not @$name: ask '
      '@${member.addedBy ?? coordinator} on the board.',
    );
  }

  void kill(String name) {
    final member = alive(name);
    if (member.isCoordinator) {
      throw const SwarmRefusal('The coordinator cannot be ended.');
    }
    member
      ..killed = true
      ..wake = SwarmWake.mentions
      ..failure = null
      ..unposted = null;
    _letGo(name);
  }

  // --- Who changes what ---------------------------------------------------

  /// Who is changing which file, by its path: whoever wrote it first, until
  /// their turn ends. Not kept: nobody is in a turn as the app starts.
  final Map<String, String> _changing = {};

  /// [name] is about to change the file at [path], absolute (a working copy
  /// of its own has files of its own). It is theirs from then on, till their
  /// turn ends; null for that, else who has it.
  String? claim(String name, String path) {
    final file = p.canonicalize(path);
    final has = _changing[file];
    if (has != null && has != name) return has;
    // One not in a turn has no end of it to let go at.
    if (members[name] case final member? when !member.asleep) {
      _changing[file] = name;
    }
    return null;
  }

  void _letGo(String name) => _changing.removeWhere((_, who) => who == name);

  // --- What is said ------------------------------------------------------

  /// [text] as [author] posts it: the post, who is to be rung for it, and
  /// what is wrong with whom it calls on.
  ({SwarmPost post, List<String> rings, List<String> warnings}) post(
    String author,
    String text,
  ) {
    final from = author == user ? null : alive(author);
    var said = text.trim();
    if (said.isEmpty) throw const SwarmRefusal('text is empty.');
    const tooLong = SwarmRefusal(
      'The post is too long (64 KB at most): put it in a file and post '
      'its path.',
    );
    final bytes = utf8.encode(said).length;
    if (bytes > maxText) throw tooLong;
    final spoken = _spoken(said);
    if (_placeholder.firstMatch(spoken)?[0]?.trim() case final placeholder?) {
      throw SwarmRefusal(
        '`$placeholder` calls on nobody: name a member, or @all (put it in '
        'backticks to quote it).',
      );
    }
    final warnings = _nobody(spoken);
    if (author == user) {
      // Only an unaddressed message defaults to @all. An unknown or ended
      // recipient must not turn a directed instruction into a broadcast.
      if (warnings.isNotEmpty) throw SwarmRefusal(warnings.first);
      final targets = parseMentions(spoken, members.keys.toSet());
      if (!targets.isAll && targets.mentions.isEmpty) {
        if (_address.hasMatch(spoken)) {
          throw const SwarmRefusal('Choose a member or use @all.');
        }
        const prefix = '@all ';
        if (bytes + prefix.length > maxText) throw tooLong;
        said = '$prefix$said';
      }
    }
    if (from?.support == SwarmSupport.narrator) {
      throw const SwarmRefusal('Use swarm overview. Narrators do not post.');
    }
    if (from?.support == SwarmSupport.monitor) {
      final target = RegExp(r'^@([\w-]+)\s+\[stall\]\s+')
          .firstMatch(said)
          ?.group(1);
      final recipient = members[target];
      final targets = parseMentions(spoken, members.keys.toSet());
      final refs = RegExp(r'#(\d+)')
          .allMatches(said)
          .map((m) => int.tryParse(m[1]!))
          .toList();
      if (!readyForMonitor ||
          recipient == null ||
          targets.isAll ||
          targets.mentions.length != 1 ||
          targets.mentions.single != target ||
          recipient.killed ||
          recipient.support != null ||
          _called.allMatches(spoken).length != 1 ||
          warnings.isNotEmpty ||
          refs.isEmpty ||
          refs.any((seq) => seq == null || seq < 1 || seq > head)) {
        throw const SwarmRefusal(
          'Only during a stall, address one live member with @name [stall] and a post number.',
        );
      }
    }
    final post = _append(author, said);
    if (from != null) {
      from
        .._posted = true
        ..unposted = null;
    }
    final rings = <String>[
      for (final member in live)
        if (_wakes(member, post)) member.name,
    ];
    for (final name in rings) {
      members[name]!.wake = SwarmWake.working;
    }
    return (post: post, rings: rings, warnings: warnings);
  }

  SwarmPost _append(String author, String text, {String? kind}) {
    final post = SwarmPost(
      seq: head + 1,
      agent: author,
      text: text,
      at: _clock(),
      kind: kind,
    );
    posts.add(post);
    // Nobody has a brief to read but whom it is for, nor its own post.
    for (final member in live) {
      if (member.name == author || post.isBrief) _pass(member, post.seq);
    }
    return post;
  }

  /// Counts [seq] as read by [member], who had read all before it.
  static void _pass(SwarmBoardMember member, int seq) {
    if (member.lastRead == seq - 1) member.lastRead = seq;
    if (member.waitSince == seq - 1) member.waitSince = seq;
  }

  /// [text] without what it quotes as code, where an `@name` calls nobody.
  static String _spoken(String text) =>
      text.replaceAll(_fenced, ' ').replaceAll(_quoted, ' ');
  static final _fenced = RegExp(r'```[\s\S]*?(?:```|$)');
  static final _quoted = RegExp(r'`[^`\n]*`');
  static final _placeholder = RegExp(
    r'(?:^|(?<=[^\w-]))@(?:<[^>\s]*>|(?:name|mention)(?![\w-]))',
    caseSensitive: false,
  );
  static final _address = RegExp(r'(?:^|[^\w@./-])@');
  static final _called = RegExp(r'(?:^|[^\w@./-])@([A-Za-z0-9][\w-]*)');

  /// What to tell the author of the names called on in [spoken] that no
  /// one alive has.
  List<String> _nobody(String spoken) {
    final names = {
      for (final match in _called.allMatches(spoken)) match[1]!.toLowerCase(),
    }..remove('all');
    final alive = {for (final member in live) member.name};
    return [
      for (final name in names)
        if (parseMentions('@$name', alive).mentions.isEmpty)
          members.containsKey(name)
              ? '@$name was ended: it reads nothing any more.'
              : '@$name is no member of the swarm.',
    ];
  }

  /// Whether [post] calls on [name]: by its name, its group's (`@fix` for
  /// `fix-1`), or `@all`.
  bool callsOn(SwarmPost post, String name) {
    if (post.agent == name || post.isBrief) return false;
    final (:mentions, channels: _, :isAll) = parseMentions(
      _spoken(post.text),
      members.keys.toSet(),
    );
    return isAll || mentions.contains(name);
  }

  /// Whom [post] calls on, as shown: not its own author, who may name
  /// itself in it.
  List<String> calledOn(SwarmPost post) {
    final (:mentions, channels: _, :isAll) = parseMentions(
      _spoken(post.text),
      members.keys.toSet(),
    );
    return [if (isAll) 'all', ...mentions.where((name) => name != post.agent)];
  }

  bool _wakes(SwarmBoardMember member, SwarmPost post) =>
      !held &&
      !member.held &&
      post.agent != member.name &&
      post.seq > member.waitSince &&
      switch (member.wake) {
        SwarmWake.working => false,
        SwarmWake.mentions => callsOn(post, member.name),
        SwarmWake.anything => !post.isBrief,
      };

  /// The posts [member] has not read that, asleep as [wake], it would have
  /// woken for.
  List<SwarmPost> _waitingFor(SwarmBoardMember member, SwarmWake wake) => [
    for (final post in posts)
      if (post.seq > member.lastRead &&
          post.agent != member.name &&
          !post.isBrief &&
          (wake == SwarmWake.anything || callsOn(post, member.name)))
        post,
  ];

  /// The posts of others [name] has not read.
  int unread(String name) {
    final member = members[name]!;
    if (member.killed) return 0;
    return posts
        .where(
          (post) =>
              post.seq > member.lastRead && post.agent != name && !post.isBrief,
        )
        .length;
  }

  // --- What is read ------------------------------------------------------

  /// Longest page, in characters: a post longer comes alone.
  static const _page = 20000;

  /// What [name] reads: the posts of [seqs]; else those after [since], or
  /// after the last it read, the oldest [limit] of them. [missed] is a post
  /// that calls on it and that it passed over: it is not counted as further
  /// than that until it is read.
  ({List<SwarmPost> posts, bool more, int? missed}) read(
    String name, {
    int? since,
    int limit = 20,
    List<int>? seqs,
  }) {
    final member = alive(name);
    if (seqs != null && seqs.isNotEmpty) {
      return (
        posts: [
          for (final post in posts)
            if (seqs.contains(post.seq)) post,
        ],
        more: false,
        missed: null,
      );
    }
    final from = since ?? member.lastRead;
    final after = [
      for (final post in posts)
        if (post.seq > from) post,
    ];
    final page = <SwarmPost>[];
    var length = 0;
    for (final post in after.take(limit.clamp(1, 200))) {
      length += post.text.length;
      if (page.isNotEmpty && length > _page) break;
      page.add(post);
    }
    final missed = _waitingFor(
      member,
      SwarmWake.mentions,
    ).where((post) => post.seq <= from).firstOrNull;
    final last = page.lastOrNull?.seq ?? from;
    if (missed == null && last > member.lastRead) {
      member.lastRead = last > head ? head : last;
    }
    return (posts: page, more: page.length < after.length, missed: missed?.seq);
  }

  // --- Waking and sleeping -----------------------------------------------

  /// [name] is sent a message. The board's last post, where it is to be told
  /// there is more than it read; null when there is not, or it was told.
  int? nudge(String name) {
    final member = members[name]!;
    if (head <= member.lastNudged || unread(name) == 0) return null;
    return member.lastNudged = head;
  }

  /// [name] begins a turn.
  void turnStarted(String name) {
    members[name]!
      ..wake = SwarmWake.working
      ..failure = null
      ..failedOn = null
      ..unposted = null
      ..cutOff = false
      .._posted = false
      .._asked = null;
  }

  /// [name] asks to sleep. The posts it is to read first, once per post;
  /// none where it may.
  List<SwarmPost> askToSleep(String name, SwarmWake wake) {
    final member = alive(name);
    final waiting = _waitingFor(member, wake);
    if (waiting.isNotEmpty && member.lastBlocked < head) {
      member.lastBlocked = head;
      return waiting;
    }
    member._asked = wake;
    return const [];
  }

  /// [name]'s turn is over: it sleeps. The post it is to be rung for at
  /// once, one that calls on it and that it left unread: once per post, or
  /// one that never reads it would be woken for ever. Null for none.
  SwarmPost? turnEnded(String name, SwarmTurnEnd how, {String? said}) {
    _letGo(name);
    final member = members[name]!;
    if (member.killed) return null;
    final wake = switch ((how, member.support)) {
      (SwarmTurnEnd.replied, SwarmSupport.narrator) => SwarmWake.anything,
      (SwarmTurnEnd.replied, null) => member._asked ?? SwarmWake.mentions,
      _ => SwarmWake.mentions,
    };
    member
      ..wake = wake
      ..waitSince = member.lastRead
      .._asked = null;
    switch (how) {
      case SwarmTurnEnd.failed || SwarmTurnEnd.outOfQuota:
        member
          ..failure = said ?? 'an error'
          ..failedOn = how;
        return null;
      case SwarmTurnEnd.stopped:
        member.cutOff = true;
        return null;
      case SwarmTurnEnd.replied:
        if (!member._posted &&
            !member.isCoordinator &&
            member.support == null) {
          member.unposted = said;
        }
        return ringsNow(name);
    }
  }

  /// The post [name], asleep, is to be rung for: the last of those it has
  /// not read, as a turn of its ends or the user has them go on. Once per
  /// post; null for none.
  SwarmPost? ringsNow(String name) {
    final member = members[name]!;
    if (held ||
        member.held ||
        member.killed ||
        !member.asleep ||
        member.lastBlocked >= head) {
      return null;
    }
    final post = _waitingFor(member, member.wake).lastOrNull;
    if (post == null) return null;
    member
      ..lastBlocked = head
      ..wake = SwarmWake.working;
    return post;
  }

  /// Nobody is at work, and some were stopped in the middle of something, by
  /// the user or as the app closed: the user's to have [goOn].
  bool get paused =>
      held ||
      live.every((member) => member.asleep) &&
          live.any((member) => member.cutOff && !member.held);

  /// The user has them go on, or [only] the one they had paused: whom to ring
  /// and for which post, none for those stopped in the middle of something,
  /// to resume it. One paused alone goes on only as it is the one asked for.
  List<({String name, SwarmPost? post})> goOn({String? only}) {
    if (only == null) {
      held = false;
    } else {
      alive(only).held = false;
      // All are stopped: it goes on with the others.
      if (held) return const [];
    }
    final going = <({String name, SwarmPost? post})>[];
    for (final member in live) {
      if (member.held || only != null && member.name != only) continue;
      member.lastBlocked = 0;
      if (member.cutOff) {
        member.wake = SwarmWake.working;
        going.add((name: member.name, post: null));
      } else if (ringsNow(member.name) case final post?) {
        going.add((name: member.name, post: post));
      }
    }
    return going;
  }

  /// The coordinator said it is done, and nothing since.
  bool get finished {
    for (final post in posts.reversed) {
      if (post.agent == coordinator && !post.isBrief) return post.isDone;
      if (post.isBrief) return false;
    }
    return false;
  }

  int _stallTold = -1;

  /// Why nobody will go on: all of them sleep, the work is not done, and
  /// only the coordinator can help it. Told once per post; null for no
  /// stall. In place of a member that watches for one, at no cost.
  String? stall() {
    final lead = members[coordinator];
    if (lead == null ||
        // The user stopped it: theirs to have it go on.
        lead.cutOff ||
        held ||
        finished ||
        _stallTold == head ||
        authors.isEmpty ||
        live.any((member) => member.support == null && !member.asleep)) {
      return null;
    }
    final unread = [
      for (final post in posts)
        if (post.seq > lead.lastRead && post.agent != coordinator)
          '#${post.seq}',
    ];
    final reasons = [
      for (final member in authors)
        if (member.failure case final failure?)
          '@${member.name} stopped on $failure'
        else if (member.unposted case final said?)
          '@${member.name} ended its turn without posting. It said: $said'
        // One paused alone is the user's to have go on.
        else if (member.cutOff && !member.held)
          '@${member.name} was stopped before it was finished',
      if (unread.isNotEmpty)
        '${unread.join(', ')} called on nobody, and you have not read '
            '${unread.length == 1 ? 'it' : 'them'}',
    ];
    if (reasons.isEmpty) return null;
    _stallTold = head;
    return reasons.join('\n');
  }
}
