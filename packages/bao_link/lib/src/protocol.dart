import 'bots.dart';
import 'groups.dart';

/// What a phone asks a desktop ([LinkPeer.call]).
abstract final class LinkMethods {
  /// The first request: `{"name", "system", "token"?, "request"?}`;
  /// answered with `{"device": DeviceInfo}`. Turned down (`unpaired`) for a
  /// phone the desktop does not know, unless it pairs: with the QR code's
  /// token (base64url), or, found nearby ([LinkAdvert]), asking to
  /// (`"request": true`) while the desktop pairs (else `notPairing`).
  /// Pairing, the answer has `"pairing": true`; asked for, `"approval":
  /// true` too: the desktop's user has to allow it.
  static const hello = 'hello';

  /// While pairing, the safety codes matched on the phone: the desktop keeps
  /// it from then on. One that asked to pair is answered once the desktop's
  /// user allowed it (`rejected` when they did not).
  static const confirm = 'confirm';

  /// The phone unpairs itself.
  static const unpair = 'unpair';

  /// `{}`: minimal liveness probe answered with `{"ok": true, "ts": <epochMs>}`.
  /// Intended for fast foreground resume checks instead of requesting full [state].
  static const ping = 'ping';

  /// `{}`: the [LinkState] now; [LinkEvents.state] follows each change.
  static const state = 'state';

  /// `{"session", "window"?, "have"?}`: follows the session,
  /// [LinkEvents.session] bringing all of it at once, then what changes.
  /// With `window` (an int N), only the last N items at first, and more as
  /// it asks ([earlier]); `start` and `count` of every update are then
  /// counted from the first item the phone has, not the session's first.
  /// With `have` (the [linkDigest]s of the items the phone still has of
  /// it, from a connection before), its first update starts where the
  /// phone's first item is, and leaves out those it has as they are: its
  /// `start` is how many. [LinkPeer] sends it, and makes the update whole
  /// again, by itself ([LinkSessionMirror]).
  static const open = 'open';

  /// `{"session", "count"?}` -> `{"items": [...], "earlier"}`: up to
  /// `count` (50 if none) items before the first the phone has, oldest
  /// first, read from the desktop's history first when it has no more in
  /// memory. The phone puts them before its own; `earlier` tells whether
  /// there are yet more. Only for a session [open]ed with `window`.
  static const earlier = 'earlier';

  /// `{"session"}`: no longer followed.
  static const close = 'close';

  /// `{"session"?, "project"?, "bot"?, "text", "images"?, "mentions"?,
  /// "now"?, "id"?}`: a message to the bot's conversation ([LinkBot.id]),
  /// started if it has none; else to the session; with neither, to a new
  /// one in the project. With `id` (the phone's for it), one sent again
  /// (its answer lost) is answered as before, not taken twice.
  /// Images are `{"data" (base64), "type", "name"?}`; mentions, the
  /// project's files the text names (`@path`), from its root. With `now`,
  /// taken up at once, the turn running stopped for it, rather than queued
  /// behind it. Answered with `{"session"}`.
  static const send = 'send';

  /// `{"session", "index", "text", "images"?, "mentions"?,
  /// "revertFiles"?}`: the user's message at `index` (counted from the
  /// phone's first item, as an update's `start` is) sent again as this, as
  /// the desktop's edit of a message: everything after it is discarded,
  /// and the turn runs again from there. With `revertFiles`, what the
  /// agent did to the files from it on is put back first (see
  /// [rewindPlan]); without, the files are left. `notFound` where there is
  /// no message of the user's; `unsupported` where the agent cannot go
  /// back.
  static const edit = 'edit';

  /// `{"session", "index"}`: what [edit] with `revertFiles` would put back
  /// of the files, asked before it, as the desktop asks. Answered with
  /// `{"files": [{"name", "outcome"}], "setting"}`: each file by its path
  /// in the project, `outcome` `restore` (put back as it was), `merge`
  /// (changed elsewhere since: that is kept) or `conflict` (cannot be:
  /// left as it is); `setting`, the desktop's choice — `ask`, or `revert`
  /// or `keep` without asking. No files: nothing to ask. `unknown` from a
  /// desktop before it: nothing is asked, the files are left.
  static const rewindPlan = 'rewindPlan';

  /// `{"session", "index", "revertFiles"?}`: rewinds the conversation to
  /// before the user's message at `index` without resending it, as the
  /// desktop's recall/rewind of a message: everything from it on is
  /// discarded. With `revertFiles`, what the agent did to the files from it
  /// on is put back first (see [rewindPlan]); without, the files are left.
  /// Answered with `{"rewound": bool}`. `notFound` where there is no user
  /// message there; `unsupported` where the agent cannot go back; `unknown`
  /// from a desktop before it.
  static const rewind = 'rewind';

  /// `{"session"}`: forks the conversation into a new session with its history
  /// copied. Answered with `{"session": String}` (the forked session's id).
  /// `notFound` where no such session exists; `unsupported` where the agent
  /// cannot be forked; `unknown` from a desktop before it.
  static const fork = 'fork';

  /// `{"session"}`: stops the turn under way.
  static const stop = 'stop';

  /// `{"session", "id"}`: takes back the queued message `id` before its turn
  /// starts. Answered with `{"cancelled": bool}`. `unknown` from a desktop
  /// before queue sync.
  static const cancelQueued = 'cancelQueued';

  /// `{"session", "id"}`: takes up the queued message `id` at once, stopping
  /// the turn running for it. `unknown` from a desktop before queue sync.
  static const sendQueuedNow = 'sendQueuedNow';

  /// `{"session", "id", "index"}`: puts the queued message `id` at `index`
  /// among those queued (0 is next). `unknown` from a desktop before queue
  /// sync.
  static const moveQueued = 'moveQueued';

  /// `{"session", "id", "held": bool}`: marks the queued message `id` as held
  /// (待定, will not auto-send when the turn ends) or restores it to auto-send.
  /// Answered with `{"changed": bool, "id"?: String}`. `unknown` from a desktop
  /// before held-queue support.
  static const setQueuedHeld = 'setQueuedHeld';

  /// `{"session", "request", "answer"}`: answers what the agent asked (see
  /// [LinkSessionUpdate.interaction]).
  static const answer = 'answer';

  /// `{"session"}`: starts the plan the agent put to the user (its
  /// history's plan item awaiting), as the desktop's Start: `notFound`
  /// when none awaits, `busy` while the turn that put it runs.
  static const startPlan = 'startPlan';

  /// `{"session", "kind", "option"}`: picks a model, a mode, a permission
  /// mode, an effort or a context size (see [LinkChoice]).
  static const choose = 'choose';

  /// `{"session"}`: the quota of the session's model's accounts asked
  /// again ([LinkSessionUpdate.quota]); answered once it came, the update
  /// following.
  static const quota = 'quota';

  /// `{"session", "title"}`.
  static const rename = 'rename';

  /// `{"session", "pinned"}`.
  static const pin = 'pin';

  /// `{"project", "pinned"}`: on top of the projects (see
  /// [ProjectInfo.pinned]), as the desktop's Pin.
  static const pinProject = 'pinProject';

  /// `{"session"}`: off the list (archived on the desktop).
  static const archive = 'archive';

  /// `{"session"}`: deleted, with its conversation, as the desktop's
  /// Delete.
  static const delete = 'delete';

  /// `{"project"}`: off the list, as the desktop's Remove from list: its
  /// folder and its agents stay.
  static const hideProject = 'hideProject';

  /// `{"session", "paths"?}`: keeps the changes to those files (all of
  /// them, with no paths), as the desktop's Keep.
  static const keep = 'keep';

  /// `{"session", "paths"?}`: undoes them, as the desktop's Undo.
  static const undo = 'undo';

  /// `{"session", "task"?, "agent"?}`: stops a task left running (see
  /// [LinkTask]), or the subagent the tool call `agent` started.
  static const stopTask = 'stopTask';

  /// `{"session", "task"}`: a command task's output, its last
  /// [LinkLimits.output] characters: `{"text"}`.
  static const output = 'output';

  /// `{"session", "task"}`: a command task's output as it grows: its last
  /// [LinkLimits.output] characters now, `{"text", "offset"}` (where the
  /// text ends in all of it), then [LinkEvents.output] with what is added
  /// ([LinkOutput]), until [unwatchOutput] or the connection ends.
  static const watchOutput = 'watchOutput';

  /// `{"session", "task"}`: no more [LinkEvents.output] for it.
  static const unwatchOutput = 'unwatchOutput';

  /// `{"project"}`: the project's files, `/`-separated from its root:
  /// `{"paths", "truncated"?, "changes": {path: "added" | "modified"}}`, the
  /// changes being its agents' not kept yet.
  static const files = 'files';

  /// `{"project", "path"}`: what is in a folder of the project (`""` its
  /// root), as it is on disk, what [files] leaves out with it (what Git
  /// ignores, build outputs): `{"folders", "files"}`, their names.
  /// `unknown` from a desktop before it.
  static const folder = 'folder';

  /// `{"project", "path"}`: a file of the project: `{"text", "original"?}`
  /// (`original`, what it was before its agents changed it: empty when they
  /// added it), or `{"binary": true}`, or `{"tooLarge": true, "size"}`.
  static const read = 'read';

  /// `{}`: Claude Code's customizations on the desktop, the user's and
  /// its projects': `{"items": [LinkExtension]}`.
  static const extensions = 'extensions';

  /// `{"project"}`: the new agent the project's next conversation starts,
  /// as the desktop's New Chat has it ready: `{"session"}`. Not listed
  /// until a message is sent to it; [open]ed, it tells the models, modes
  /// and permissions it may start with ([choose] picks them), and [send]
  /// to it starts it.
  static const draft = 'draft';

  /// `{"id"}`: a picture a project shows as its icon ([ProjectInfo.icon]'s
  /// `{"type": "image", "id"}`): `{"kind": "png"|"gif"|"svg", "data"}`
  /// (base64). The id is of its content: the same id, the same picture.
  static const icon = 'icon';

  /// `{"project", "path"}`: a picture of the project (PNG, JPEG, GIF,
  /// WebP), as a reply names it: `{"type", "data"}` (its media type, and
  /// base64), or `{"tooLarge": true, "size"}` past [LinkLimits.image]
  /// (then had in pieces, by [download]). `bad` for a file that is not a
  /// picture.
  static const image = 'image';

  /// `{"project", "path", "pieces"?}`: any file of the machine, its bytes,
  /// for the phone to open in an app of its own (a video, a PDF, an
  /// archive). With `pieces`, however large: `{"size", "pieces": true}`,
  /// then the bytes on the stream, [LinkPieces]. Without (a phone before
  /// those), `{"data"}` (base64), or `{"tooLarge": true, "size"}` past
  /// [LinkLimits.download]; as a desktop before pieces answers either.
  static const download = 'download';

  /// `{"project"?, "bot"?, "name", "data"}` (base64): a file of the
  /// phone's (one the user picked there, one another app shared) put where
  /// the project's agent, or the bot's, reads it without asking: on its
  /// host, apart from the project. Answered with `{"path"}`, full, for a
  /// message to name (`@path`, in its mentions); with `{"tooLarge": true}`
  /// past [LinkLimits.upload]. For a desktop before [uploadPieces].
  static const upload = 'upload';

  /// `{"project"?, "bot"?, "name", "size"}`, the bytes after it on the
  /// stream ([LinkPeer.callWithPieces]): [upload], of any size. `unknown`
  /// from a desktop before it.
  static const uploadPieces = 'uploadPieces';

  /// `{"bot"?, "name", "avatar"?, "avatarImage"?, "identity", "abilities",
  /// "proactive", "chatOnly"?, "writesFirst"?}` (as [LinkBot]'s JSON;
  /// `chatOnly`, `writesFirst` not said, as they were): the bot changed, or a new one (no
  /// `bot`): `{"bot": LinkBot}`. `avatarImage`, `{"data" (base64), "type"}`
  /// (at most [LinkLimits.avatar]), is a new picture for it; else `avatar`
  /// is an emoji, or the picture it has, kept.
  static const saveBot = 'saveBot';

  /// `{"bot"}`: its picture ([LinkBot.avatar], [isAvatarImage]):
  /// `{"type", "data"}` (its media type, and base64); `notFound` when it
  /// has none.
  static const botAvatar = 'botAvatar';

  /// `{"bot"}`: the bot deleted, its conversation and memory with it;
  /// `unsupported` for the assistant.
  static const deleteBot = 'deleteBot';

  /// `{"bot"}`: the bot's conversation deleted, a new one started in its
  /// place ([LinkBot.session] another): what it remembers and who it is
  /// stay; what it meant to come back to goes with it. `unknown` from a
  /// desktop before it.
  static const clearBotChat = 'clearBotChat';

  /// `{"bot"}`: what the bot remembers of the user, as it keeps it (kept
  /// on the desktop, never sent elsewhere): `{"text", "self"}`, `self`
  /// what it noted of itself (a desktop before those has no `self`).
  static const botMemory = 'botMemory';

  /// `{"bot", "text"}`: its memory as the user wrote it; empty clears it.
  static const setBotMemory = 'setBotMemory';

  /// `{"bot", "text"}`: its notes of itself as the user left them; empty
  /// clears them.
  static const setBotSelf = 'setBotSelf';

  /// `{"name", "gender", "signature", "picture"?}`: who the user is, as
  /// their phone's profile says, for their bots to know (`picture`,
  /// `{"data" (base64), "type"}` at most [LinkLimits.avatar], none for
  /// none). Sent when it changes, and on connecting.
  static const setMe = 'setMe';

  /// `{"token"?, "sandbox"?, "needsInput"?, "done"?, "bots"?, "notices"?}`:
  /// what the desktop pushes the phone (through APNs) while it is [away]:
  /// its token (hex; none stops them), `sandbox` for a development build,
  /// and in its own words what it says of an agent asking (`needsInput`)
  /// or done (`done`), `{device}` the desktop's name in them; `bots` to be
  /// told of what bots write, and of their `notices` (by kind, `{title}`
  /// the agent's). A kind with no words is not pushed. Sent on connecting,
  /// and when it changes; kept by the desktop. `unknown` from one before.
  static const push = 'push';

  /// `{"away": bool}`: the phone's app in the background (or in front
  /// again): the desktop pushes it ([push]) what it would have told of
  /// itself. A phone not connected is away too.
  static const away = 'away';

  /// `{"group"?, "name", "members", "passes"?, "rules"?, "gap"?}`: the
  /// group chat changed, or a new one (no `group`), of the bots [members]
  /// names (their ids) and the user; `passes`, how many times its
  /// conversation may be passed on ([LinkGroup.passes]), `rules` its
  /// rules, `gap` the seconds between its bots' answers ([LinkGroup.gap])
  /// (each none, as it was): `{"group": LinkGroup}`.
  /// `unknown` from a desktop before groups.
  static const saveGroup = 'saveGroup';

  /// `{"group"}`: the group deleted, its messages with it.
  static const deleteGroup = 'deleteGroup';

  /// `{"group", "count"?}`: its last `count` messages (50 if not said),
  /// `{"messages": [LinkGroupMessage], "more"}` (`more`: there are
  /// earlier ones); and those that come after, as they come
  /// ([LinkEvents.group]), till [closeGroup]. Read by the user.
  static const openGroup = 'openGroup';

  /// `{"group", "before", "count"?}`: its `count` messages (50 if not
  /// said) before the `before`th: `{"messages", "more"}`.
  static const earlierGroup = 'earlierGroup';

  /// `{"group"}`: its messages no longer sent as they come.
  static const closeGroup = 'closeGroup';

  /// `{"group", "text", "images"?, "id"?, "ref"?}` (`images` as [send]'s;
  /// `ref`, the number of the message it quotes): the user's message to
  /// the group: `{"seq"}`. Sent again with the same `id`, taken once.
  static const sendGroup = 'sendGroup';

  /// `{"group", "image"}`: a picture of one of its messages
  /// ([LinkGroupMessage.images]): `{"type", "data"}`.
  static const groupImage = 'groupImage';

  /// Long-lived duplex binary channel ([LinkPeer.openChannel]) for real-time
  /// remote screen video frames and input control. `unknown` from a desktop
  /// before remote screen support.
  static const screenStream = 'screenStream';

  /// `{}`: remote screen capability, OS permission state, and available
  /// displays. `unknown` from a desktop before remote screen support.
  static const screenStatus = 'screenStatus';

  /// `{}`: reads the desktop's clipboard text (`{"text"}`) on demand during a
  /// remote screen session. `unknown` from a desktop before it.
  static const screenClipboardRead = 'screenClipboardRead';

  /// `{"text", "paste"?}`: writes `text` to the desktop's clipboard (and
  /// optionally pastes it when `paste` is true). `unknown` from a desktop
  /// before it.
  static const screenClipboardWrite = 'screenClipboardWrite';

  /// `{"displayId"?}`: lists supported OS display resolution modes
  /// (`{"displayId", "modes": [{"width", "height", "scale", "refreshHz", "current"}]}`)
  /// for the given (or active) desktop monitor. `unknown` from a desktop before it.
  static const screenListModes = 'screenListModes';

  /// `{"displayId"?, "width", "height"}`: switches the given (or active)
  /// desktop monitor to a supported OS resolution (`{"ok", "width"?, "height"?}`).
  /// Physical monitors are restored when the remote session ends. `unknown`
  /// from a desktop before it.
  static const screenSetResolution = 'screenSetResolution';

  /// `{"text", "session"?, "project"?, "id"?}` -> `{"text"}`: polishes [text]
  /// into a clearer, more specific prompt using the desktop's auxiliary model
  /// (with the session's last reply, model, and working directory when
  /// `session` or `project` is given). `id` lets [cancelPolishPrompt] stop an
  /// in-flight request. `unknown` from a desktop before it.
  static const polishPrompt = 'polishPrompt';

  /// `{"id"}`: cancels an in-flight [polishPrompt] request for `id`.
  static const cancelPolishPrompt = 'cancelPolishPrompt';

  /// Those whose answers, or requests, can be large: each goes on a stream
  /// of its own (see [LinkPeer]), holding up nothing else. A picture sent
  /// (the user's, a bot's) is up to a megabyte: on the control stream, an
  /// agent opened after it waited seconds over a relay.
  static const bulk = {
    read,
    image,
    download,
    upload,
    uploadPieces,
    icon,
    files,
    folder,
    botAvatar,
    extensions,
    groupImage,
    setMe,
    saveBot,
    polishPrompt,
  };
}

/// How much of what a phone asks for it gets, at most.
abstract final class LinkLimits {
  /// A file's text, in bytes.
  static const file = 512 * 1024;

  /// A task's output, in characters: the end of it.
  static const output = 64 * 1024;

  /// A project's files listed.
  static const files = 20000;

  /// A picture's bytes, in one answer; one larger comes in pieces
  /// ([LinkMethods.download]).
  static const image = 8 * 1024 * 1024;

  /// A bot's picture's bytes.
  static const avatar = 1024 * 1024;

  /// A file's bytes, opened in another app, in one answer of base64: what
  /// a phone or desktop before pieces sends. In pieces ([LinkPieces]) any
  /// size goes; the relay, when the way is through one, slows what it
  /// carries to its rate.
  static const download = 8 * 1024 * 1024;

  /// A file's bytes, from the phone ([LinkMethods.upload]), to a desktop
  /// before [LinkMethods.uploadPieces]: as [download].
  static const upload = 8 * 1024 * 1024;

  /// A piece's bytes ([LinkPieces]): one message each, well under a
  /// message's most.
  static const piece = 1024 * 1024;
}

/// A task an agent left running beside the conversation: a command, a
/// subagent.
class LinkTask {
  const LinkTask({
    required this.id,
    required this.kind,
    required this.description,
    required this.status,
    required this.startedAt,
    this.toolUseId,
    this.command,
    this.summary,
    this.output = false,
    this.stoppable = true,
  });

  factory LinkTask.fromJson(Map<String, Object?> json) => LinkTask(
    id: json['id'] as String? ?? '',
    kind: json['kind'] as String? ?? 'other',
    description: json['description'] as String? ?? '',
    status: json['status'] as String? ?? 'running',
    startedAt: DateTime.fromMillisecondsSinceEpoch(
      (json['startedAt'] as num?)?.toInt() ?? 0,
    ),
    toolUseId: json['toolUseId'] as String?,
    command: json['command'] as String?,
    summary: json['summary'] as String?,
    output: json['output'] == true,
    stoppable: json['stoppable'] != false,
  );

  final String id;

  /// `command`, `agent` or `other`.
  final String kind;
  final String description;

  /// `running`, `succeeded` or `failed`.
  final String status;
  final DateTime startedAt;

  /// The tool call that started it: a subagent's id in the history.
  final String? toolUseId;

  /// The command a command task runs.
  final String? command;

  /// Its last progress line, or how it ended.
  final String? summary;

  /// It has output to ask for ([LinkMethods.output]).
  final bool output;

  /// Whether the user can stop this task directly via [LinkMethods.stopTask].
  final bool stoppable;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'description': description,
    'status': status,
    'startedAt': startedAt.millisecondsSinceEpoch,
    'toolUseId': ?toolUseId,
    'command': ?command,
    'summary': ?summary,
    if (output) 'output': true,
    if (!stoppable) 'stoppable': false,
  };
}

/// One of Claude Code's customizations on a desktop: a skill, an MCP
/// server, a plugin, a subagent.
class LinkExtension {
  const LinkExtension({
    required this.kind,
    required this.scope,
    required this.name,
    this.description = '',
    this.project,
    this.enabled,
  });

  factory LinkExtension.fromJson(Map<String, Object?> json) => LinkExtension(
    kind: json['kind'] as String? ?? '',
    scope: json['scope'] as String? ?? 'user',
    name: json['name'] as String? ?? '',
    description: json['description'] as String? ?? '',
    project: json['project'] as String?,
    enabled: json['enabled'] as bool?,
  );

  /// `skill`, `mcp`, `plugin` or `agent`.
  final String kind;

  /// `user`, `project`, `local` or `plugin`.
  final String scope;
  final String name;
  final String description;

  /// The project's id ([ProjectInfo.id]), for one of a project's.
  final String? project;

  /// False when turned off (a plugin not enabled, a server disabled).
  final bool? enabled;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'scope': scope,
    'name': name,
    if (description.isNotEmpty) 'description': description,
    'project': ?project,
    'enabled': ?enabled,
  };
}

/// What a desktop tells a phone, unasked ([LinkPeer.emit]).
abstract final class LinkEvents {
  /// A [LinkState], whenever it changes.
  static const state = 'state';

  /// A [LinkSessionUpdate] of a session followed.
  static const session = 'session';

  /// `{"session", "seq"}`: phone -> desktop acknowledgement that a
  /// [session] update carrying `seq` arrived, so the desktop caps in-flight
  /// updates and coalesces changes instead of queueing stale frames over a
  /// slow link.
  static const ack = 'ack';

  /// The desktop unpaired the phone; the connection ends.
  static const unpaired = 'unpaired';

  /// `{"group", "messages": [LinkGroupMessage]}`: a group's messages that
  /// came, of a group opened ([LinkMethods.openGroup]).
  static const group = 'group';

  /// A [LinkOutput]: what a task watched ([LinkMethods.watchOutput]) wrote.
  static const output = 'output';

  /// `{"session"}`: not sent: the phone's [LinkPeer] tells its app so when
  /// a session's update does not fit what it has (see
  /// [LinkSessionMirror]). The session should be opened again.
  static const resync = 'resync';

  /// `{"session", "items", "earlier"}`: not sent: the phone's [LinkPeer]
  /// tells its app of the items an `earlier` answer put before the first,
  /// in step with the session's updates (as an `open` answer is told as
  /// [session]): each lands on the items as they were when it was sent.
  static const earlier = 'earlier';
}

/// What a watched task wrote ([LinkEvents.output]): [text], ending at
/// [offset] in all its output. With [reset], [text] is its last
/// [LinkLimits.output] characters, in place of what the phone has (the
/// output was cut, or too much came at once); else it follows on.
class LinkOutput {
  const LinkOutput({
    required this.session,
    required this.task,
    required this.offset,
    required this.text,
    this.reset = false,
  });

  static LinkOutput? fromJson(Object? json) => switch (json) {
    {
      'session': final String session,
      'task': final String task,
      'offset': final int offset,
      'text': final String text,
    } =>
      LinkOutput(
        session: session,
        task: task,
        offset: offset,
        text: text,
        reset: json['reset'] == true,
      ),
    _ => null,
  };

  final String session;
  final String task;
  final int offset;
  final String text;
  final bool reset;

  Map<String, Object?> toJson() => {
    'session': session,
    'task': task,
    'offset': offset,
    'text': text,
    if (reset) 'reset': true,
  };
}

/// Error codes of [LinkRemoteException].
abstract final class LinkErrors {
  static const unpaired = 'unpaired';
  static const badToken = 'badToken';
  static const notFound = 'notFound';

  /// Asked to pair while the desktop does not.
  static const notPairing = 'notPairing';

  /// Another phone is pairing.
  static const busy = 'busy';

  /// The desktop's user turned the pairing down.
  static const rejected = 'rejected';

  /// The desktop cannot do that here (an agent that cannot go back).
  static const unsupported = 'unsupported';

  /// The request was not one the desktop knows: one from before it could.
  static const unknown = 'unknown';

  /// The project is on a machine the desktop cannot reach now (a server
  /// over SSH): what is asked of its files could not be.
  static const unreachable = 'unreachable';
}

/// The desktop, as the phone lists it.
class DeviceInfo {
  const DeviceInfo({
    required this.name,
    required this.kind,
    required this.system,
    this.laptop = true,
    this.relays = const [],
    this.addrs = const [],
    this.direct = false,
  });

  factory DeviceInfo.fromJson(Map<String, Object?> json) => DeviceInfo(
    name: json['name'] as String? ?? '',
    kind: json['kind'] as String? ?? 'mac',
    system: json['system'] as String? ?? '',
    laptop: json['laptop'] as bool? ?? true,
    relays: [...?(json['relays'] as List?)?.whereType<String>()],
    addrs: [...?(json['addrs'] as List?)?.whereType<String>()],
    direct: json['direct'] == true,
  );

  final String name;

  /// `mac`, `windows` or `linux`.
  final String kind;

  /// Its OS and version, e.g. `macOS 26.1`.
  final String system;
  final bool laptop;

  /// The relays it keeps to now, and its addresses (`ip:port`): the phone
  /// keeps them for next time (see [LinkAddress]).
  final List<String> relays;
  final List<String> addrs;

  /// It keeps to no relay: phones reach it at [addrs] alone. Its relays
  /// are then empty on purpose, not because it has none yet.
  final bool direct;

  DeviceInfo copyWith({
    List<String>? relays,
    List<String>? addrs,
    bool? direct,
  }) => DeviceInfo(
    name: name,
    kind: kind,
    system: system,
    laptop: laptop,
    relays: relays ?? this.relays,
    addrs: addrs ?? this.addrs,
    direct: direct ?? this.direct,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'kind': kind,
    'system': system,
    'laptop': laptop,
    'relays': relays,
    'addrs': addrs,
    if (direct) 'direct': true,
  };
}

/// A project open on the desktop.
class ProjectInfo {
  const ProjectInfo({
    required this.id,
    required this.name,
    required this.path,
    this.branch,
    this.icon,
    this.pinned,
  });

  factory ProjectInfo.fromJson(Map<String, Object?> json) => ProjectInfo(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    path: json['path'] as String? ?? '',
    branch: json['branch'] as String?,
    icon: switch (json['icon']) {
      final Map<String, Object?> icon => icon,
      _ => null,
    },
    pinned: json['pinned'] as bool?,
  );

  final String id;
  final String name;
  final String path;
  final String? branch;

  /// What it shows in place of its folder, as the desktop keeps it:
  /// `{"type": "emoji", "emoji"}`, `{"type": "codicon", "name", "color"?}`
  /// (a VS Code icon, in a theme's color id), `{"type": "image", "id"}`
  /// (read by [LinkMethods.icon]) or `{"type": "brand", "name"}` (a
  /// model maker's logo). Null for its folder.
  final Map<String, Object?>? icon;

  /// Pinned on top of the projects, as the desktop's sidebar has it
  /// (changed by [LinkMethods.pinProject]); null from a desktop from
  /// before it said.
  final bool? pinned;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'path': path,
    'branch': ?branch,
    'icon': ?icon,
    'pinned': ?pinned,
  };
}

/// Where an agent stands.
enum LinkSessionStatus { running, needsInput, idle }

/// An agent, as the desktop's sidebar lists it.
class SessionSummary {
  const SessionSummary({
    required this.id,
    required this.project,
    required this.title,
    required this.updatedAt,
    this.status = LinkSessionStatus.idle,
    this.unread = false,
    this.pinned = false,
    this.model,
    this.mode,
    this.permission,
    this.alias,
  });

  factory SessionSummary.fromJson(Map<String, Object?> json) => SessionSummary(
    id: json['id'] as String? ?? '',
    project: json['project'] as String? ?? '',
    title: json['title'] as String? ?? '',
    updatedAt: DateTime.fromMillisecondsSinceEpoch(
      json['updated'] as int? ?? 0,
    ),
    status:
        LinkSessionStatus.values.asNameMap()[json['status']] ??
        LinkSessionStatus.idle,
    unread: json['unread'] as bool? ?? false,
    pinned: json['pinned'] as bool? ?? false,
    model: json['model'] as String?,
    mode: json['mode'] as String?,
    permission: json['permission'] as String?,
    alias: json['alias'] as String?,
  );

  final String id;

  /// What the agents call it, when it is not [id]: a conversation the
  /// phone was told of before it had a session of its own goes by an id
  /// given for the run, while the tools (and the bots' cards, which name
  /// one by the id those give) go by its session's once it has one.
  final String? alias;

  /// Its project's [ProjectInfo.id].
  final String project;
  final String title;
  final DateTime updatedAt;
  final LinkSessionStatus status;
  final bool unread;
  final bool pinned;
  final String? model;
  final String? mode;
  final String? permission;

  Map<String, Object?> toJson() => {
    'id': id,
    'project': project,
    'title': title,
    'updated': updatedAt.millisecondsSinceEpoch,
    'status': status.name,
    'unread': unread,
    'pinned': pinned,
    'model': ?model,
    'mode': ?mode,
    'permission': ?permission,
    'alias': ?alias,
  };
}

/// Whether this desktop exposes remote screen preview and control, and where
/// its OS permissions and viewing state stand.
class LinkScreenCapability {
  const LinkScreenCapability({
    this.enabled = false,
    this.canControl = false,
    this.permissionScreen = true,
    this.permissionInput = true,
    this.viewing = false,
  });

  factory LinkScreenCapability.fromJson(Map<String, Object?> json) =>
      LinkScreenCapability(
        enabled: json['enabled'] == true,
        canControl: json['canControl'] == true,
        permissionScreen: json['permissionScreen'] != false,
        permissionInput: json['permissionInput'] != false,
        viewing: json['viewing'] == true,
      );

  /// Paired devices are allowed to view this desktop's screen.
  final bool enabled;

  /// Paired devices are allowed to inject mouse and keyboard input.
  final bool canControl;

  /// The OS has granted screen capture permission (e.g. macOS Screen Recording).
  final bool permissionScreen;

  /// The OS has granted input injection permission (e.g. macOS Accessibility).
  final bool permissionInput;

  /// A paired device is currently viewing or controlling this screen.
  final bool viewing;

  LinkScreenCapability copyWith({
    bool? enabled,
    bool? canControl,
    bool? permissionScreen,
    bool? permissionInput,
    bool? viewing,
  }) => LinkScreenCapability(
    enabled: enabled ?? this.enabled,
    canControl: canControl ?? this.canControl,
    permissionScreen: permissionScreen ?? this.permissionScreen,
    permissionInput: permissionInput ?? this.permissionInput,
    viewing: viewing ?? this.viewing,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'canControl': canControl,
    'permissionScreen': permissionScreen,
    'permissionInput': permissionInput,
    'viewing': viewing,
  };

  @override
  bool operator ==(Object other) =>
      other is LinkScreenCapability &&
      other.enabled == enabled &&
      other.canControl == canControl &&
      other.permissionScreen == permissionScreen &&
      other.permissionInput == permissionInput &&
      other.viewing == viewing;

  @override
  int get hashCode => Object.hash(
    enabled,
    canControl,
    permissionScreen,
    permissionInput,
    viewing,
  );

  @override
  String toString() =>
      'LinkScreenCapability(enabled: $enabled, canControl: $canControl, '
      'permissionScreen: $permissionScreen, permissionInput: $permissionInput, '
      'viewing: $viewing)';
}

/// The desktop's projects and agents.
class LinkState {
  const LinkState({
    required this.device,
    this.projects = const [],
    this.sessions = const [],
    this.bots = const [],
    this.groups = const [],
    this.screen,
  });

  factory LinkState.fromJson(Map<String, Object?> json) => LinkState(
    device: DeviceInfo.fromJson(_map(json['device'])),
    projects: [
      for (final project in (json['projects'] as List?) ?? const [])
        ProjectInfo.fromJson(_map(project)),
    ],
    sessions: [
      for (final session in (json['sessions'] as List?) ?? const [])
        SessionSummary.fromJson(_map(session)),
    ],
    bots: [
      for (final bot in (json['bots'] as List?) ?? const [])
        LinkBot.fromJson(_map(bot)),
    ],
    groups: [
      for (final group in (json['groups'] as List?) ?? const [])
        LinkGroup.fromJson(_map(group)),
    ],
    screen: switch (json['screen']) {
      final Map<String, Object?> screen => LinkScreenCapability.fromJson(
        screen,
      ),
      _ => null,
    },
  );

  final DeviceInfo device;
  final List<ProjectInfo> projects;
  final List<SessionSummary> sessions;

  /// The bots, the assistant first; their conversations are not among
  /// [sessions].
  final List<LinkBot> bots;

  /// The group chats of the user and their [bots].
  final List<LinkGroup> groups;

  /// Remote screen viewing and control capability; null from a desktop before
  /// remote screen support.
  final LinkScreenCapability? screen;

  Map<String, Object?> toJson() => {
    'device': device.toJson(),
    'projects': [for (final project in projects) project.toJson()],
    'sessions': [for (final session in sessions) session.toJson()],
    if (bots.isNotEmpty) 'bots': [for (final bot in bots) bot.toJson()],
    if (groups.isNotEmpty)
      'groups': [for (final group in groups) group.toJson()],
    if (screen case final screen?) 'screen': screen.toJson(),
  };
}

/// One of an agent's choices: its options and the one in effect.
class LinkChoice {
  const LinkChoice({required this.kind, required this.options, this.selected});

  factory LinkChoice.fromJson(Map<String, Object?> json) => LinkChoice(
    kind: json['kind'] as String? ?? '',
    selected: json['selected'] as String?,
    options: [
      for (final option in (json['options'] as List?) ?? const [])
        LinkOption.fromJson(_map(option)),
    ],
  );

  /// `model`, `mode`, `permission`, `effort` or `context`.
  final String kind;
  final List<LinkOption> options;
  final String? selected;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'selected': ?selected,
    'options': [for (final option in options) option.toJson()],
  };
}

class LinkOption {
  const LinkOption({
    required this.id,
    required this.label,
    this.description = '',
    this.group,
    this.groupLabel,
    this.caution = false,
  });

  factory LinkOption.fromJson(Map<String, Object?> json) => LinkOption(
    id: json['id'] as String? ?? '',
    label: json['label'] as String? ?? '',
    description: json['description'] as String? ?? '',
    group: json['group'] as String?,
    groupLabel: json['groupLabel'] as String?,
    caution: json['caution'] as bool? ?? false,
  );

  final String id;
  final String label;
  final String description;

  /// What it is listed under, e.g. a model's provider.
  final String? group;
  final String? groupLabel;
  final bool caution;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    if (description.isNotEmpty) 'description': description,
    'group': ?group,
    'groupLabel': ?groupLabel,
    if (caution) 'caution': true,
  };
}

/// What changed in a session followed: its items from [start] on (those
/// before are as sent already), and where it stands.
///
/// The items are the desktop's chat items as JSON (each app's
/// `chat_codec.dart`): this package does not know them.
class LinkSessionUpdate {
  const LinkSessionUpdate({
    required this.session,
    required this.start,
    required this.items,
    required this.count,
    this.live = false,
    this.interaction,
    this.choices = const [],
    this.changes = const [],
    this.tasks = const [],
    this.earlier,
    this.goal,
    this.context,
    this.quota,
    this.queued,
  });

  factory LinkSessionUpdate.fromJson(Map<String, Object?> json) =>
      LinkSessionUpdate(
        session: json['session'] as String? ?? '',
        start: json['start'] as int? ?? 0,
        count: json['count'] as int? ?? 0,
        items: [...?(json['items'] as List?)],
        live: json['live'] as bool? ?? false,
        interaction: switch (json['interaction']) {
          final Map<String, Object?> map => map,
          _ => null,
        },
        choices: [
          for (final choice in (json['choices'] as List?) ?? const [])
            LinkChoice.fromJson(_map(choice)),
        ],
        changes: [
          for (final change in (json['changes'] as List?) ?? const [])
            _map(change),
        ],
        tasks: [
          for (final task in (json['tasks'] as List?) ?? const [])
            LinkTask.fromJson(_map(task)),
        ],
        earlier: json['earlier'] as bool?,
        goal: switch (json['goal']) {
          final Map<String, Object?> map => map,
          _ => null,
        },
        context: switch (json['context']) {
          final Map<String, Object?> map => map,
          _ => null,
        },
        quota: switch (json['quota']) {
          final Map<String, Object?> map => map,
          _ => null,
        },
        queued: switch (json['queued']) {
          final List<Object?> list => [for (final entry in list) _map(entry)],
          _ => null,
        },
      );

  final String session;
  final int start;

  /// The items from [start] on, as JSON.
  final List<Object?> items;

  /// How many items there are in all.
  final int count;

  /// A turn is under way.
  final bool live;

  /// What the agent waits on the user for, as JSON, if anything.
  final Map<String, Object?>? interaction;
  final List<LinkChoice> choices;

  /// The files changed and not kept yet: `{"path", "added", "removed"}`.
  final List<Map<String, Object?>> changes;

  /// The tasks left running, and the commands' that ended (for their
  /// output).
  final List<LinkTask> tasks;

  /// Whether there is more before the first item, for a session followed
  /// with a window; null if not (the desktop does not page, or it is not
  /// asked to).
  final bool? earlier;

  /// The goal the agent works toward (Claude Code's `/goal`), as JSON,
  /// if any: `{"condition", "state", "checks", "reason", "setAt",
  /// "duration", "tokens"}`, its times in milliseconds.
  final Map<String, Object?>? goal;

  /// How full the agent's context is, if its kernel says: `{"window",
  /// "used", "parts": [{"part", "tokens"}], "compactAt"}`, a part by the
  /// desktop's key for it (`system`, `tools`, `mcp`, `memory`, `skills`,
  /// `messages`) or the kernel's own name, `compactAt` where it is
  /// compacted, in tokens.
  final Map<String, Object?>? context;

  /// How much quota is left, on a model of ChatGPT accounts: `{"provider",
  /// "back"?, "accounts": [{"name", "plan"?, "current"?, "off"?, "until"?,
  /// "error"?, "at"?, "windows": [{"minutes"?, "left", "resets"?}]}]}`.
  /// `back` is when the first of them can be used again, when none can
  /// now; an account's `until`, when it can; `at`, when its quota was
  /// learned; `left`, a percentage. Times in milliseconds since the epoch.
  final Map<String, Object?>? quota;

  /// The messages waiting in the desktop's queue for this session: each
  /// `{"id", "item", "held"?: true}` (`item` a `UserMessageItem` encoded by
  /// `chat_codec.dart`; `'held': true` when paused from auto-sending),
  /// the next first. Present (empty when none wait) when the desktop and this
  /// session's kernel support server-side queueing; null when they do not.
  final List<Map<String, Object?>>? queued;

  Map<String, Object?> toJson() => {
    'session': session,
    'start': start,
    'count': count,
    'items': items,
    'live': live,
    'interaction': ?interaction,
    'choices': [for (final choice in choices) choice.toJson()],
    'changes': changes,
    if (tasks.isNotEmpty) 'tasks': [for (final task in tasks) task.toJson()],
    'earlier': ?earlier,
    'goal': ?goal,
    'context': ?context,
    'quota': ?quota,
    'queued': ?queued,
  };
}

Map<String, Object?> _map(Object? json) =>
    json is Map<String, Object?> ? json : const {};
