import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bao_link/bao_link.dart' show LinkBotNotice;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../images/image_tools.dart' show ImageTools;
import '../kernel/agent_kernel.dart';
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/kernel_registry.dart';
import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/queued_messages.dart';
import '../link/chat_codec.dart';
import '../link/link_platform.dart';
import '../orchestrator/orchestrator_board.dart'
    show
        OrchestratorCoordinatorBlock,
        OrchestratorCoordinatorBlockKind,
        OrchestratorStallAlert;
import '../orchestrator/orchestrator_runtime.dart' show OrchestratorRuntime;
import '../orchestrator/orchestrator_tools.dart' show OrchestratorTools;
import '../workspace/preference_store.dart';
import '../workspace/workspace.dart';
import 'bot.dart';
import 'bot_files.dart';
import 'bot_folders.dart';
import 'bot_groups.dart';
import 'bot_life.dart';
import 'bot_pacer.dart';
import 'bot_permissions.dart';
import 'bot_prompt.dart';
import '../workspace/session_tools.dart';
import 'bot_tools.dart';
import 'bot_watch.dart';

/// A bot's picture: its bytes, and their media type.
typedef BotAvatarImage = ({Uint8List bytes, String type});

class _Wake {
  _Wake(this.turnId, this.events, this.due, {this.requeue = false});

  final String turnId;
  final List<BotEvent> events;
  final List<BotLater> due;
  final bool requeue;

  _Wake requeued(String id) => _Wake(id, events, due, requeue: true);
}

/// The user's bots: agents of their own making that chat as a person does
/// (see bot.dart), each a conversation in a folder of its own, which the
/// sidebar does not list. Their tools are theirs ([ClaudeSdkGate]): those
/// of the abilities the user turned on; and they write first of what
/// happens to the agents, paced ([BotPacer]).
class Bots extends ChangeNotifier implements ClaudeSdkGate, SessionToolsBots {
  Bots({
    required this.workspace,
    BotFolders? folders,
    this.store,
    DateTime Function()? clock,
    this.chinese = false,
    this.longRun = const Duration(minutes: 30),
    Future<String?> Function()? computer,
  }) : folders = folders ?? BotFolders.data(),
       _clock = clock ?? DateTime.now,
       _computerName = computer ?? _thisComputer;

  final Workspace workspace;
  final BotFolders folders;

  /// The user's group chats with them: each bot's, in its one
  /// conversation with its chat with the user.
  late final BotGroups groups = BotGroups(this);

  /// Where what the app keeps of them besides their files is: the agents
  /// each is told of.
  final PreferenceStore? store;
  final DateTime Function() _clock;

  /// Whether the assistant made at first is named and told in Chinese.
  final bool chinese;

  /// How long an agent runs before the bots are told it does.
  final Duration longRun;

  final Future<String?> Function() _computerName;

  /// The computer the bots live on, as the user named it: for them to know.
  String? computer;

  /// Whether a phone is paired: the bots are the phone's, and with none
  /// they are told of nothing nor come back to anything (each a turn of
  /// the model's, paid for), until one is ([phonesChanged]). Unset, one is.
  bool Function()? hasPhone;

  bool get _hasPhone => hasPhone?.call() ?? true;

  /// Whether a phone is paired now ([hasPhone]).
  bool get hasPhoneNow => _hasPhone;

  /// A phone was paired or unpaired: what is due, delivered, or held.
  void phonesChanged() {
    if (_started && !_disposed) _schedule();
  }

  static Future<String?> _thisComputer() async =>
      (await LinkPlatform.current()?.device())?.name;

  /// The settings its agent runs with: full access, nothing asked (see
  /// [BotPermissions]); and works as an agent, not in Plan.
  static const settings = {'mode': 'agent', 'permission': 'bypassPermissions'};

  List<Bot> _bots = [];
  List<Bot> get bots => List.unmodifiable(_bots);

  final Map<String, BotPacer> _pacers = {};
  final Map<String, _Wake> _wakeInFlight = {};
  Timer? _timer;

  /// The most a bot may have waiting to come back to.
  static const maxLaters = 5;

  /// The agents each bot started or wrote to, by its id: those it is
  /// told of, the assistant aside (told of all).
  final Map<String, List<String>> _watching = {};

  /// The most agents a bot is told of for having started or written to.
  static const maxWatching = 40;

  /// Who the user is, as they put it on their phone.
  BotUser _me = const BotUser();

  /// The bots to start again once they stop answering: changed meanwhile.
  final Set<String> _restartWhenIdle = {};

  /// Where the user has read each bot's chat to, by its id: the index then,
  /// and how many items its history had put before the others by then
  /// ([ChatSession.prependedCount]), which move it on.
  final Map<String, (int, int)> _seen = {};

  /// How each agent stood when last looked at, to tell what changed.
  final Map<AgentThread, ThreadStatus> _statuses = {};

  /// Since when each agent at work has run; and those told of already.
  final Map<AgentThread, DateTime> _runningSince = {};
  final Set<AgentThread> _toldRunning = {};
  final Map<AgentThread, int> _toldStallSeq = {};
  final Map<AgentThread, (OrchestratorCoordinatorBlockKind, String, DateTime)>
  _toldCoordinatorBlock = {};
  Timer? _runningTimer;

  bool _started = false;

  /// Each bot's conversation followed, for the phones to hear of each of
  /// its messages (not only of its turns' ends): what it was at last.
  final Map<ChatSession, VoidCallback> _followed = {};

  /// Live orchestrator runtimes watched directly so structural changes
  /// (worker waitingOnUser, stallAlert, coordinatorBlock) trigger [_watch]
  /// even when [Workspace]'s sidebar snapshot does not change.
  final Map<OrchestratorRuntime, VoidCallback> _watchedOrchestrators = {};

  Future<void> start() async {
    final root = folders.root;
    if (root == null || _started) return;
    _started = true;
    // Every folder under it is the app's own, listed nowhere: even one
    // whose bot is gone (a stale folder left behind). Set before anything
    // is waited for, so the sidebar's first frame lists none of them.
    workspace.appFolderRoot = root;
    try {
      computer = await _computerName();
    } on Object catch (error) {
      debugPrint('bots: no computer name: $error');
    }
    final kept = await store?.read() ?? const {};
    if (kept['watching'] case final Map<String, Object?> watching) {
      for (final MapEntry(:key, :value) in watching.entries) {
        _watching[key] = [
          for (final id in value is List ? value : const []) ?id as String?,
        ];
      }
    }
    _me = _readMe();
    _bots = _readBots();
    if (!_bots.any((bot) => bot.assistant)) {
      _bots.insert(0, _newAssistant(root));
    }
    for (final bot in _bots) {
      folders.make(bot.folder);
    }
    workspace.agentSetup = _setup;
    ClaudeSdkTools.gate = this;
    BotTools.register(this);
    SessionTools.register(workspace, bots: this);
    // The conversations kept from the last run listed first: else each
    // bot, finding none yet, would start another and go on in that.
    if (workspace.loading) await workspace.loaded;
    if (_disposed) return;
    // Each with its conversation, for the phones to open from the first.
    _bots.forEach(threadFor);
    groups.start();
    _dropWorld(root);
    workspace.addListener(_watch);
    _watch();
    _schedule();
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    groups.dispose();
    if (_started) {
      workspace.removeListener(_watch);
      if (identical(ClaudeSdkTools.gate, this)) ClaudeSdkTools.gate = null;
      BotTools.unregister();
      SessionTools.unregister();
      workspace.agentSetup = null;
      if (workspace.appFolderRoot == folders.root) {
        workspace.appFolderRoot = null;
      }
    }
    for (final MapEntry(key: session, value: listener) in _followed.entries) {
      session.removeListener(listener);
    }
    _followed.clear();
    for (final MapEntry(key: runtime, value: listener)
        in _watchedOrchestrators.entries) {
      runtime.removeListener(listener);
    }
    _watchedOrchestrators.clear();
    _wakeInFlight.clear();
    _timer?.cancel();
    _runningTimer?.cancel();
    super.dispose();
  }

  void _save() => unawaited(
    store
        ?.write({
          'watching': {
            for (final MapEntry(:key, :value) in _watching.entries)
              if (value.isNotEmpty) key: value,
          },
        })
        .catchError((Object error) {
          debugPrint('Bot preferences not kept: $error');
        }),
  );

  // --- Their files ------------------------------------------------------

  String _readText(String path) => switch (folders.readFile(path)) {
    final bytes? => utf8.decode(bytes, allowMalformed: true),
    null => '',
  };

  /// [text] at [path], a line's end last, as text files have; none for
  /// nothing.
  void _writeText(String path, String text) {
    if (text.trim().isEmpty) {
      folders.deleteFile(path);
    } else {
      final lines = '${text.trimRight()}\n';
      folders.writeFile(path, Uint8List.fromList(utf8.encode(lines)));
    }
  }

  /// The bots their folders hold, the assistant first, then as they were
  /// made.
  List<Bot> _readBots() {
    final bots = [for (final folder in folders.folders()) ?_readBot(folder)];
    final assistant = bots.where((bot) => bot.assistant).firstOrNull;
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return [
      ?assistant,
      ...bots.where((bot) => bot != assistant).toList()
        ..sort((a, b) => (a.created ?? epoch).compareTo(b.created ?? epoch)),
    ];
  }

  Bot? _readBot(String folder) {
    final card = folders.readFile(p.join(folder, BotFiles.card));
    if (card == null) return null;
    return BotFiles.read(
      folder,
      utf8.decode(card, allowMalformed: true),
      style: _readText(p.join(folder, BotFiles.style)),
    );
  }

  void _writeBot(Bot bot) {
    folders.make(bot.folder);
    _writeText(p.join(bot.folder, BotFiles.card), BotFiles.cardText(bot));
    _writeText(
      p.join(bot.folder, BotFiles.style),
      bot.style.isEmpty ? '' : '${bot.style}\n',
    );
  }

  /// Whether [a] and [b] are the same as their files say.
  static bool _same(Bot a, Bot b) =>
      a.style == b.style && BotFiles.cardText(a) == BotFiles.cardText(b);

  BotUser _readMe() => switch (folders.root) {
    final root? => BotFiles.readUser(_readText(p.join(root, BotFiles.user))),
    null => const BotUser(),
  };

  /// The bots, and the user, as their files say now: what a bot changed
  /// itself ([by]), with Claude Code's tools, or the user by hand. A bot
  /// changed starts again on it, told (but by itself); one made is added;
  /// one whose folder is gone is gone, its conversation too (the
  /// assistant, as new). What a bot may do is the
  /// user's to set: as it was, a bot changing it. A picture file its card
  /// names (anywhere) is taken as its picture, cut square ([_takePicture]).
  void reload({Bot? by}) {
    final root = folders.root;
    if (root == null || !_started) return;
    var changed = false;
    final next = <Bot>[];
    final taking = <(String, String)>[];
    for (var bot in _readBots()) {
      final had = byId(bot.id);
      if (by != null) {
        final kept = Bot(
          id: bot.id,
          name: bot.name,
          folder: bot.folder,
          avatar: bot.avatar,
          gender: bot.gender,
          signature: bot.signature,
          identity: bot.identity,
          style: bot.style,
          abilities: had?.abilities ?? const {},
          proactive: had?.proactive ?? const BotProactive(),
          model: bot.model,
          assistant: had?.assistant ?? false,
          created: bot.created ?? had?.created ?? _clock(),
          chatOnly: had?.chatOnly ?? false,
          writesFirst: had?.writesFirst ?? true,
        );
        if (!_same(kept, bot)) _writeBot(kept);
        bot = kept;
      }
      if (_pictureToTake(bot) case final path?) {
        // As it was, till the picture is taken.
        bot = bot.copyWith(
          avatar: had?.avatar,
          clearAvatar: had?.avatar == null,
        );
        _writeBot(bot);
        taking.add((bot.id, path));
      }
      next.add(bot);
      if (had == null) {
        changed = true;
        continue;
      }
      if (_same(had, bot)) continue;
      changed = true;
      _restart(bot);
      if (by?.id != bot.id) {
        _tellChanged(
          had,
          bot,
          had.avatar == bot.avatar ? null : avatarImage(bot),
          by: by,
        );
      }
    }
    for (final had in [..._bots]) {
      if (next.any((bot) => bot.id == had.id)) continue;
      _forget(had);
      changed = true;
      // The assistant's gone: as new, its conversation with it.
      if (had.assistant && !next.any((bot) => bot.assistant)) {
        next.insert(0, _newAssistant(root));
      }
    }
    final added = [
      for (final bot in next)
        if (byId(bot.id) == null) bot,
    ];
    _bots = next;
    added.forEach(threadFor);
    for (final (id, path) in taking) {
      unawaited(_takePicture(id, path, by: by));
    }
    final me = _readMe();
    if (me != _me) {
      _me = me;
      _bots.forEach(_restart);
      changed = true;
    }
    _schedule();
    if (changed) notifyListeners();
  }

  /// The picture file [bot]'s card names, to be taken as its picture: one
  /// not taken yet (not named as [_avatar] names them), in its folder or
  /// by its full path.
  static String? _pictureToTake(Bot bot) {
    final avatar = bot.avatar;
    if (avatar == null || !_pictureFile.hasMatch(avatar)) return null;
    if (_takenPicture.hasMatch(avatar)) return null;
    return p.isAbsolute(avatar) ? avatar : p.join(bot.folder, avatar);
  }

  static final _pictureFile = RegExp(
    r'\.(png|jpe?g|webp|gif)$',
    caseSensitive: false,
  );
  static final _takenPicture = RegExp(
    r'^avatar-[0-9a-f]{12}\.(png|jpg|webp|gif)$',
  );

  /// The picture at [path] as bot [id]'s, cut square and kept in its
  /// folder, by its name; the file it was gone, if one of its folder's. If
  /// it cannot be, the bot is told so.
  Future<void> _takePicture(String id, String path, {Bot? by}) async {
    BotAvatarImage? picture;
    Object? failed;
    try {
      final bytes =
          folders.readFile(path) ??
          (await File(path).exists() ? await File(path).readAsBytes() : null);
      if (bytes == null) throw StateError('there is no such file');
      picture = await BotTools.squarePicture(bytes);
    } on Object catch (error) {
      failed = error;
    }
    final bot = byId(id);
    if (bot == null || _disposed) return;
    if (picture == null) {
      _note(
        bot,
        'Your picture: $path could not be used ($failed). It is as it was.',
      );
      return;
    }
    save(
      id: bot.id,
      name: bot.name,
      gender: bot.gender,
      signature: bot.signature,
      identity: bot.identity,
      style: bot.style,
      abilities: bot.abilities,
      proactive: bot.proactive,
      avatarImage: picture,
      by: by,
    );
    if (p.isWithin(bot.folder, path)) folders.deleteFile(path);
  }

  /// Where the picture the user sent [bot] as `[Image #number]` is kept,
  /// from its folder: as PNG, for its tools to take.
  static String receivedPicture(int number) =>
      p.join('received', 'image-$number.png');

  Future<void> _keepReceived(Bot bot, ImageAttachment image) async {
    final number = image.number;
    if (number == null) return;
    try {
      final png = await BotTools.pngOf(image.bytes);
      folders.writeFile(p.join(bot.folder, receivedPicture(number)), png);
    } on Object catch (error) {
      debugPrint('bots: picture #$number not kept: $error');
    }
  }

  /// A note of the app's to [bot], in its conversation.
  void _note(Bot bot, String text, {List<ImageAttachment> images = const []}) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return;
    thread.session.send(
      ComposerMessage(text: botEventMessage(text), images: images),
    );
  }

  /// The assistant as the app starts it, in [root]: its files written.
  Bot _newAssistant(String root) {
    final defaults = assistantDefaults(chinese: chinese);
    final assistant = Bot(
      id: 'assistant',
      name: defaults.name,
      folder: p.join(root, 'assistant'),
      identity: defaults.identity,
      abilities: BotFiles.assistantAbilities,
      assistant: true,
      created: _clock(),
    );
    _writeBot(assistant);
    return assistant;
  }

  /// The time, as the bots have it.
  DateTime get now => _clock();

  Bot? byId(String id) => _bots.where((bot) => bot.id == id).firstOrNull;

  /// The bot whose folder [cwd] is: its conversation's, or one of a group
  /// chat's it had before its groups came to it there
  /// ([BotGroups.memberFolder]).
  Bot? botAt(String cwd) {
    if (_bots.isEmpty) return null;
    for (final bot in _bots) {
      if (bot.folder == cwd) return bot;
    }
    if (!cwd.contains('/${BotGroups.folder}/') &&
        !cwd.contains('\\${BotGroups.folder}\\')) {
      return null;
    }
    final member = BotGroups.groupAt(cwd) == null
        ? null
        : p.dirname(p.dirname(cwd));
    if (member == null) return null;
    for (final bot in _bots) {
      if (bot.folder == member) return bot;
    }
    return null;
  }

  AgentSetup? _setup(String path) => switch (botAt(path)) {
    final bot? => AgentSetup(
      workspace: () => KernelWorkspace(
        folders: const [],
        instructions: [
          botInstructions(
            bot,
            user: _me,
            memory: memory(bot),
            self: selfNotes(bot),
            people: people(bot),
            life: _life(bot),
            computer: computer,
            now: _clock(),
            imageModel:
                ClaudeSdkTools.called(
                  'mcp__${ClaudeSdkTools.server}__${ImageTools.name}',
                ) !=
                null,
          ),
        ].join('\n\n'),
        // Told only who it is and how it talks: no coding agent's prompt.
        ownPrompt: true,
        // An agent's, but for what waits on someone at the computer
        // (BotPermissions), and its own; only the web's and its own when
        // it only chats (with the tool search, for the browser's, which
        // are deferred). All of it unasked: the user is on their phone,
        // not at the computer.
        // Its files and its groups' chats read with Read, even one that
        // only chats.
        tools: [...BotPermissions.tools(bot), if (bot.chatOnly) 'Read'],
        // An agent's has the user's MCP servers, as an agent does.
        userServers: !bot.chatOnly,
        approvesAll: true,
        // What the user writes while it talks, taken up as it does: as a
        // person hears what is said meanwhile; and shown where they wrote
        // it.
        queuedMessages: QueuedMessages.duringTurn,
        queuedInPlace: true,
      ),
      settings: {...settings, 'model': ?bot.model},
      kernel: KernelRegistry.claudeCode.id,
    ),
    null => null,
  };

  // --- What a bot is offered -------------------------------------------------

  @override
  bool offersTool(String cwd, String tool) {
    final ability = BotTools.abilityOf(tool);
    final bot = botAt(cwd);
    // A project agent's as well, for one looking after the agents.
    if (SessionTools.names.contains(tool)) {
      return bot == null || bot.can(BotAbility.agents);
    }
    if (bot == null) return ability == null;
    // Bots observe orchestrator boards read-only via bot_orchestrator_board
    // and never run coordinator/worker board mutation tools.
    if (OrchestratorTools.names.contains(tool)) return false;
    if (ability != null) return ability.allows(bot);
    // The app's other tools: pictures made; the browser's, if it may use
    // it; the rest, as an agent's, unless it only chats.
    if (tool == ImageTools.name) return true;
    final browser =
        ClaudeSdkTools.called('mcp__${ClaudeSdkTools.server}__$tool')?.kind ==
        ToolKind.browser;
    if (browser) return bot.can(BotAbility.browser);
    return !bot.chatOnly;
  }

  // --- The session tools, a bot's ---------------------------------------------

  @override
  String? botNameAt(String cwd) => botAt(cwd)?.name;

  @override
  void handed(String cwd, AgentThread thread) {
    if (botAt(cwd) case final bot?) watch(bot, thread);
  }

  @override
  Set<AgentThread> handedBy(String cwd) => switch (botAt(cwd)) {
    final bot? => {
      for (final id in watching(bot)) ?SessionTools.threadOf(workspace, id),
    },
    null => const {},
  };

  @override
  String toldOf(String cwd) => switch (botAt(cwd)) {
    final bot? when bot.can(BotAbility.proactive) && _hasPhone =>
      'You are told when it is done or needs the user, as your rules say '
          '(bot_watch).',
    _ => 'You are not told of it: look (session_read) when the user asks.',
  };

  /// The session tools, a bot's own as its bot_* are: never behind the
  /// tool search, which one that only chats may not have.
  @override
  bool loadsTool(String cwd, String tool) =>
      SessionTools.names.contains(tool) && botAt(cwd) != null;

  /// Not a bot's: there is no one at the computer to ask, its user on the
  /// phone.
  @override
  bool asksUser(String cwd) => botAt(cwd) == null;

  @override
  bool tellsFeature(String cwd, String feature) => switch (botAt(cwd)) {
    null => true,
    final bot => feature == 'browser' && bot.can(BotAbility.browser),
  };

  // --- Its conversation --------------------------------------------------

  /// Where each of [session]'s items is: a group's id, for those of a
  /// group's turn; null for [bot]'s chat with the user's.
  static List<String?> _places(ChatSession session) => ChatCodec.botPlaces([
    for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
  ]);

  /// [bot]'s conversation, if it has one.
  AgentThread? threadOf(Bot bot) {
    AgentThread? latest;
    for (final thread in workspace.threads) {
      if (thread.project.path != bot.folder || thread.archived) continue;
      if (latest == null || thread.updatedAt.isAfter(latest.updatedAt)) {
        latest = thread;
      }
    }
    return latest;
  }

  /// What each bot was last told of reply suggestions, by its id, this
  /// run: on or off (see [BotSuggestions]).
  final Map<String, bool> _suggestionsTold = {};

  /// What [bot] is told of reply suggestions with the user's message, as
  /// they want them or not ([wanted], the phone's switch): notes for
  /// [ChatSession.send].
  List<String> suggestionNotes(Bot bot, {required bool wanted}) {
    final notes = BotSuggestions.notes(
      wanted: wanted,
      told: _suggestionsTold[bot.id],
      suggested: _lastSuggested(bot),
    );
    if (notes.isNotEmpty) _suggestionsTold[bot.id] = wanted;
    return notes;
  }

  /// Whether [bot]'s last reply suggests what the user say next.
  bool _lastSuggested(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return false;
    final session = thread.session;
    final places = _places(session);
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (places[i] != null) continue;
      switch (session.itemAt(i)) {
        case AssistantTextItem(:final text):
          if (ChatCodec.botSuggestions(text).isNotEmpty) return true;
        case UserMessageItem():
          return false;
        default:
      }
    }
    return false;
  }

  /// [bot]'s conversation, started if it has none.
  AgentThread threadFor(Bot bot) {
    final thread =
        threadOf(bot) ??
        (() {
          folders.make(bot.folder);
          return workspace.startAgent(workspace.projectAt(bot.folder));
        })();
    // Followed from now: what is sent it, seen.
    thread.session;
    _follow();
    return thread;
  }

  /// Has [bot]'s agent start again on its conversation, to be told what
  /// changed (its identity, abilities, memory) from its next message.
  void _restart(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return;
    final session = thread.session;
    if (session.isStreaming) {
      // Once it is done answering.
      _restartWhenIdle.add(bot.id);
    } else if (session.sessionId != null) {
      session.restart();
    }
  }

  /// A single-pass summary of [bot]'s chat state, avoiding repeated scans of
  /// its session transcript when serializing [LinkState].
  ({
    AgentThread? thread,
    String? model,
    bool typing,
    int unread,
    String? lastLine,
    DateTime? chattedAt,
  })
  summary(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) {
      return (
        thread: thread,
        model: bot.model,
        typing: thread?.status == ThreadStatus.running,
        unread: 0,
        lastLine: null,
        chattedAt: null,
      );
    }
    final session = thread.session;
    final model = session.models?.selected.label ?? bot.model;
    final count = session.itemCount;
    final loadingHistory = session.loadingHistory;
    final (at, before) = loadingHistory
        ? (0, 0)
        : (_seen[bot.id] ??= (count, session.prependedCount));
    final seen = loadingHistory
        ? count
        : (at + session.prependedCount - before).clamp(0, count);

    String? place;
    String? lastPlace;
    DateTime? lastSentAt;
    var unread = 0;
    String? lastLine;
    DateTime? chattedAt;

    for (var i = 0; i < count; i++) {
      final item = session.itemAt(i);
      final String? itemPlace;
      if (item is UserMessageItem) {
        place = ChatCodec.botGroupOf(item);
        itemPlace = place;
        if (item.sentAt != null) lastSentAt = item.sentAt;
      } else if (ChatCodec.botSentToUser(item) != null) {
        itemPlace = null;
      } else {
        itemPlace = place;
      }
      lastPlace = itemPlace;
      if (itemPlace != null) continue;

      if (!loadingHistory && i >= seen) {
        unread += _shown(item);
      }

      var said = false;
      switch (item) {
        case AssistantTextItem(:final text):
          final says = ChatCodec.botSays(text);
          if (says.isNotEmpty) {
            said = true;
            if (_firstLine(says.last) case final line?) {
              lastLine = line;
            }
          }
        case final ToolCallItem tool when ChatCodec.botSentToUser(tool) != null:
          said = true;
          lastLine =
              _firstLine(ChatCodec.botSentToUser(tool)!) ??
              (chinese ? '[图片]' : '[Picture]');
        case final ToolCallItem tool
            when tool.status != ToolStatus.failed &&
                (tool.images.isNotEmpty || ChatCodec.botImageUrl(tool) != null):
          said = true;
          lastLine = chinese ? '[图片]' : '[Picture]';
        case final UserMessageItem user:
          said = !user.queued && ChatCodec.botEvent(user) == null;
        default:
      }
      if (said) {
        chattedAt = lastSentAt ?? thread.updatedAt;
      }
    }

    return (
      thread: thread,
      model: model,
      typing:
          thread.status == ThreadStatus.running &&
          (count == 0 || lastPlace == null),
      unread: unread,
      lastLine: lastLine,
      chattedAt: chattedAt,
    );
  }

  static String? _firstLine(String text) {
    final line = text
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    if (line.isEmpty) return null;
    return line.length > 120 ? '${line.substring(0, 120)}…' : line;
  }

  /// How many messages [bot] sent since the user last read it: each of
  /// its messages, stickers, cards and pictures, as a chat app counts; in
  /// its chat with them, not its groups'.
  int unread(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return 0;
    final session = thread.session;
    // Its history being read (as the app starts): none of it new.
    if (session.loadingHistory) return 0;
    final count = session.itemCount;
    final (at, before) = _seen[bot.id] ??= (count, session.prependedCount);
    final seen = (at + session.prependedCount - before).clamp(0, count);
    final places = _places(session);
    var unread = 0;
    for (var i = seen; i < count; i++) {
      if (places[i] == null) unread += _shown(session.itemAt(i));
    }
    return unread;
  }

  /// The user has read all [bot] said.
  void seen(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return;
    final session = thread.session;
    _seen[bot.id] = (session.itemCount, session.prependedCount);
    notifyListeners();
  }

  /// How many of a bot's messages [item] shows as in its chat: those of its
  /// reply and the agents it shows there (see [ChatCodec.botParts]); what
  /// it sent with its tools.
  static int _shown(ChatItem item) => switch (item) {
    AssistantTextItem(:final text) => [
      for (final (tag, _) in ChatCodec.botParts(text))
        if (tag != ChatCodec.botNarrateTag) tag,
    ].length,
    _ => ChatCodec.botSent(item) ? 1 : 0,
  };

  /// Whether [bot] is at work in its chat with the user: whatever comes
  /// of it, as it is; not while at a group's.
  bool typing(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || thread.status != ThreadStatus.running) return false;
    if (!thread.isOpen) return true;
    return _places(thread.session).lastOrNull == null;
  }

  /// Where [bot] is at work now ([group]'s, or null for its chat with the
  /// user), since its turn was sent; none when it is not.
  ({String? group, DateTime? since})? atWork(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || thread.status != ThreadStatus.running) return null;
    if (!thread.isOpen) return (group: null, since: null);
    final session = thread.session;
    DateTime? since;
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (session.itemAt(i) case UserMessageItem(
        :final sentAt,
        queued: false,
      )) {
        since = sentAt;
        break;
      }
    }
    return (group: _places(session).lastOrNull, since: since);
  }

  /// The last [bot] said: its first line; a picture or a sticker, as a
  /// chat app's list says it.
  String? lastLine(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return null;
    final session = thread.session;
    final places = _places(session);
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (places[i] != null) continue;
      switch (session.itemAt(i)) {
        case AssistantTextItem(:final text):
          if (ChatCodec.botSays(text).lastOrNull case final said?) {
            if (_firstLine(said) case final line?) return line;
          }
        case final ToolCallItem item when ChatCodec.botSentToUser(item) != null:
          if (_firstLine(ChatCodec.botSentToUser(item)!) case final line?) {
            return line;
          }
          return chinese ? '[图片]' : '[Picture]';
        case final ToolCallItem item
            when item.status != ToolStatus.failed &&
                (item.images.isNotEmpty || ChatCodec.botImageUrl(item) != null):
          return chinese ? '[图片]' : '[Picture]';
        default:
      }
    }
    return null;
  }

  /// When [bot]'s chat with the user last went on: what either said there
  /// (or the bot sent there from a group), as its turn was sent; none if
  /// nothing was. Not its groups': the phone's chat list has its chat by it.
  DateTime? chattedAt(Bot bot) {
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return null;
    final session = thread.session;
    final places = _places(session);
    for (var i = session.itemCount - 1; i >= 0; i--) {
      if (places[i] != null) continue;
      final said = switch (session.itemAt(i)) {
        AssistantTextItem(:final text) => ChatCodec.botSays(text).isNotEmpty,
        final ToolCallItem item =>
          ChatCodec.botSentToUser(item) != null ||
              item.status != ToolStatus.failed &&
                  (item.images.isNotEmpty ||
                      ChatCodec.botImageUrl(item) != null),
        final UserMessageItem item =>
          !item.queued && ChatCodec.botEvent(item) == null,
        _ => false,
      };
      if (!said) continue;
      for (var j = i; j >= 0; j--) {
        if (session.itemAt(j) case UserMessageItem(:final sentAt?)) {
          return sentAt;
        }
      }
      return thread.updatedAt;
    }
    return null;
  }

  // --- Made, changed, deleted -----------------------------------------------

  /// The models a new bot runs on, the first the computer offers: those
  /// [newBotModel] fits (DeepSeek's), by id or name.
  static final newBotModel = RegExp('deepseek', caseSensitive: false);

  /// Of [options], the model a new bot runs on ([newBotModel]); none.
  @visibleForTesting
  static String? newBotModelOf(Iterable<KernelOption> options) => options
      .where((o) => newBotModel.hasMatch(o.id) || newBotModel.hasMatch(o.label))
      .firstOrNull
      ?.id;

  /// What a new bot runs on, of the models the bots' conversations offer
  /// ([newBotModelOf]); none fits, the app's.
  String? _newBotModel() {
    for (final bot in _bots) {
      final thread = threadOf(bot);
      if (thread == null || !thread.isOpen) continue;
      if (thread.session.models?.options case final options?) {
        if (newBotModelOf(options) case final model?) return model;
      }
    }
    return null;
  }

  /// [id]'s bot changed as given, or a new one (no [id]).
  Bot save({
    String? id,
    required String name,
    String? avatar,
    String gender = '',
    String signature = '',
    required String identity,
    String style = '',
    required Set<BotAbility> abilities,
    BotProactive proactive = const BotProactive(),
    BotAvatarImage? avatarImage,
    Bot? by,
    bool? chatOnly,
    bool? writesFirst,
  }) {
    final root = folders.root;
    if (root == null) throw StateError('No bots here');
    name = name.trim();
    if (name.isEmpty) throw ArgumentError('A bot needs a name');
    final Bot bot;
    if (id == null) {
      final newId = _newId();
      final folder = p.join(root, newId);
      bot = Bot(
        id: newId,
        name: name,
        folder: folder,
        avatar: _avatar(folder, avatar, avatarImage),
        gender: gender.trim(),
        signature: signature.trim(),
        identity: identity.trim(),
        style: style.trim(),
        abilities: abilities,
        proactive: proactive,
        created: _clock(),
        chatOnly: chatOnly ?? false,
        writesFirst: writesFirst ?? true,
        model: _newBotModel(),
      );
      _writeBot(bot);
      _bots.add(bot);
      if (_started) threadFor(bot);
      notifyListeners();
      return bot;
    }
    final index = _bots.indexWhere((b) => b.id == id);
    if (index < 0) throw StateError('No bot $id');
    final had = _bots[index];
    final picked = _avatar(had.folder, avatar, avatarImage, had: had.avatar);
    if (had.avatarFile case final file? when picked != had.avatar) {
      folders.deleteFile(file);
    }
    bot = _bots[index] = had.copyWith(
      name: name,
      avatar: picked,
      clearAvatar: picked == null,
      gender: gender.trim(),
      signature: signature.trim(),
      identity: identity.trim(),
      style: style.trim(),
      abilities: abilities,
      proactive: proactive,
      chatOnly: chatOnly,
      writesFirst: writesFirst,
    );
    // What it was to be told, dropped with being told of the agents.
    if (had.can(BotAbility.proactive) && !bot.can(BotAbility.proactive)) {
      _pacers.remove(bot.id);
      _wakeInFlight.remove(bot.id);
    }
    _writeBot(bot);
    _restart(bot);
    // Changed by itself, it knows.
    if (by?.id != bot.id) _tellChanged(had, bot, avatarImage, by: by);
    notifyListeners();
    return bot;
  }

  /// Tells [bot] what the user (or the bot [by]) changed of it ([had]
  /// before): who it is now, its new picture with it to see. Its to react
  /// to, or not.
  void _tellChanged(Bot had, Bot bot, BotAvatarImage? picture, {Bot? by}) {
    String quoted(String text) => text.isEmpty ? '(none)' : '"$text"';
    final lines = [
      if (had.name != bot.name) '- Your name: now ${quoted(bot.name)}.',
      if (picture != null)
        '- Your picture: a new one chosen for you, here. Look at '
            'it, and keep in a line what it shows '
            '(bot_remember, about self).'
      else if (had.avatar != bot.avatar)
        switch (bot.avatar) {
          null => "- Your picture: none now, your name's first letter.",
          final emoji => '- Your picture: now the emoji $emoji.',
        },
      if (had.gender != bot.gender) '- Your gender: now ${quoted(bot.gender)}.',
      if (had.signature != bot.signature)
        '- The line under your name: now ${quoted(bot.signature)}.',
      if (had.identity != bot.identity)
        '- Who you are, in their words, now:\n${bot.identity}',
      if (had.style != bot.style)
        '- How you talk, in their words, now:\n${bot.style}',
      for (final ability in BotAbility.values)
        if (bot.can(ability) != had.can(ability))
          '- ${bot.can(ability) ? 'You may now' : 'You may no longer'}: '
              '${ability.name}.',
    ];
    if (lines.isEmpty) return;
    final thread = threadOf(bot);
    if (thread == null || !thread.isOpen) return;
    thread.session.send(
      ComposerMessage(
        text: botEventMessage(
          [
            by == null
                ? 'The user changed your profile:'
                : '${by.name} (${by.assistant ? 'the assistant, who looks after '
                                "the user's contacts" : 'another contact'}) '
                      'changed your profile:',
            ...lines,
            'Now: ${botTime(_clock())}.',
          ].join('\n'),
        ),
        images: [
          if (picture != null)
            ImageAttachment(bytes: picture.bytes, mediaType: picture.type),
        ],
      ),
    );
  }

  /// What [bot] keeps of itself: what it said it likes, has done, thinks;
  /// to be the same one each time. Empty for nothing.
  String selfNotes(Bot bot) =>
      _readText(p.join(bot.folder, BotFiles.self)).trim();

  /// [bot]'s notes of itself now [text]: by itself, as it goes; else the
  /// user's, which it is told from its next message ([restart]).
  void setSelfNotes(Bot bot, String text, {bool restart = false}) {
    _writeText(p.join(bot.folder, BotFiles.self), text);
    if (!restart) return;
    _restart(bot);
    notifyListeners();
  }

  /// The avatar a bot in [folder] is saved with: [image], kept there as
  /// a file named after what it shows; else [asked], an emoji, or the
  /// picture it [had].
  String? _avatar(
    String folder,
    String? asked,
    BotAvatarImage? image, {
    String? had,
  }) {
    if (image != null) {
      final hash = sha1.convert(image.bytes).toString().substring(0, 12);
      final name = 'avatar-$hash${_extensions[image.type] ?? '.png'}';
      folders.writeFile(p.join(folder, name), image.bytes);
      return name;
    }
    final avatar = asked?.trim();
    if (avatar == null || avatar.isEmpty) return null;
    // A picture only by the name of the one it has.
    if (isAvatarImage(avatar)) return avatar == had ? avatar : null;
    return avatar;
  }

  static const _extensions = {
    'image/png': '.png',
    'image/jpeg': '.jpg',
    'image/webp': '.webp',
    'image/gif': '.gif',
  };

  /// [bot]'s picture, if it has one there.
  BotAvatarImage? avatarImage(Bot bot) {
    final file = bot.avatarFile;
    if (file == null) return null;
    final bytes = folders.readFile(file);
    if (bytes == null) return null;
    return (bytes: bytes, type: _typeOf(file));
  }

  static String _typeOf(String file) =>
      switch (p.extension(file).toLowerCase()) {
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.webp' => 'image/webp',
        '.gif' => 'image/gif',
        _ => 'image/png',
      };

  String _newId() {
    final now = _clock().microsecondsSinceEpoch.toRadixString(36);
    var id = 'b$now';
    for (var n = 2; byId(id) != null; n++) {
      id = 'b$now-$n';
    }
    return id;
  }

  /// Where the bots' world had its conversation, when there was one to
  /// say who answers in a group: what is left of it gone.
  void _dropWorld(String root) {
    final path = p.join(root, 'world');
    final threads = [
      for (final thread in workspace.threads)
        if (thread.project.path == path) thread,
    ];
    if (threads.isEmpty && !folders.folders().contains(path)) return;
    if (threads.isNotEmpty) workspace.deleteAll(threads);
    folders.delete(path);
    unawaited(forgetSessions(path));
  }

  /// Deletes [id]'s bot, its conversation and memory: not the assistant's.
  /// Nothing of it left: its folder, and every session the kernels kept
  /// of it ([forgetSessions]).
  void delete(String id) {
    final bot = byId(id);
    if (bot == null) return;
    if (bot.assistant) throw StateError('The assistant stays');
    folders.delete(bot.folder);
    _forget(bot);
    unawaited(forgetSessions(bot.folder));
    notifyListeners();
  }

  /// How long a conversation deleted is given to stop before what its
  /// kernel kept of it goes: else it might write its last lines after.
  @visibleForTesting
  static Duration stopping = const Duration(seconds: 3);

  /// Deletes every session the kernels keep of a conversation in [folder]
  /// or under it, but those open now: not only the ones its threads are
  /// on (one a restart left behind, an older one), so nothing of what was
  /// said there is left for anyone to read.
  Future<void> forgetSessions(String folder) async {
    Set<String> open() => {
      for (final thread in workspace.threads) ?thread.record?.id,
      for (final thread in workspace.threads)
        if (thread.isOpen) ?thread.session.sessionId,
    };
    final wasOpen = open();
    final gone = <(SessionCatalog, String)>[];
    for (final kernel in workspace.kernels) {
      final catalog = kernel.catalog;
      if (catalog == null) continue;
      try {
        for (final project in await catalog.projects()) {
          if (project.path != folder && !p.isWithin(folder, project.path)) {
            continue;
          }
          for (final session in project.sessions) {
            if (!wasOpen.contains(session.id)) {
              gone.add((catalog, session.id));
            }
          }
        }
      } on Object catch (error) {
        debugPrint('bots: sessions of $folder not listed: $error');
      }
    }
    if (gone.isEmpty) return;
    await Future<void>.delayed(stopping);
    // One started meanwhile, on a session listed: kept.
    final nowOpen = open();
    for (final (catalog, id) in gone) {
      if (nowOpen.contains(id)) continue;
      try {
        await catalog.delete(id);
      } on Object catch (error) {
        debugPrint('bots: session $id not deleted: $error');
      }
    }
  }

  /// [bot]'s conversation deleted, and a new one started: it chats again
  /// from nothing said, who it is and what it remembers (MEMORY.md,
  /// SELF.md) kept. What it meant to come back to, and was to be told of,
  /// was of that conversation: gone with it; so are its timeline's lines
  /// of it (its groups' kept), and what it was up to (SELF.md's `Now:`),
  /// else it would read them back.
  void clearChat(Bot bot) {
    workspace.deleteAll([
      for (final thread in workspace.threads)
        if (thread.project.path == bot.folder) thread,
    ]);
    // Those its threads were not on too; not the one it starts now.
    unawaited(forgetSessions(bot.folder));
    _forgetPrivate(bot);
    final self = selfNotes(bot);
    final now = BotLife.withoutNow(self);
    if (now != self) setSelfNotes(bot, now);
    _followed.removeWhere((session, _) => !_sessionOf(session));
    _pacers.remove(bot.id);
    _wakeInFlight.remove(bot.id);
    _restartWhenIdle.remove(bot.id);
    _seen.remove(bot.id);
    _writeLaters(bot, const []);
    threadFor(bot);
    _save();
    _schedule();
    notifyListeners();
  }

  /// [bot]'s chat with the user gone from its timeline, every day of it:
  /// in either language's name of the place, the app's might have changed.
  void _forgetPrivate(Bot bot) {
    final folder = p.join(bot.folder, BotLife.timeline);
    for (final path in folders.filesIn(folder)) {
      if (p.extension(path) != '.md') continue;
      if (BotLife.withoutPlaces(_readText(path), const {'私聊', 'private'})
          case final left?) {
        _writeText(path, left);
      }
    }
  }

  /// Whether [session] is a bot's conversation's still.
  bool _sessionOf(ChatSession session) => workspace.threads.any(
    (thread) => thread.isOpen && identical(thread.session, session),
  );

  /// [bot], its folder gone: its conversation deleted, nothing kept of it.
  void _forget(Bot bot) {
    workspace.deleteAll([
      for (final thread in workspace.threads)
        if (thread.project.path == bot.folder) thread,
    ]);
    _bots.removeWhere((b) => b.id == bot.id);
    _pacers.remove(bot.id);
    _wakeInFlight.remove(bot.id);
    _watching.remove(bot.id);
    _seen.remove(bot.id);
    _save();
  }

  /// [bot] runs on [model] from now on: picked on its conversation, for
  /// the next it starts to run on it too.
  void setModel(Bot bot, String model) {
    final index = _bots.indexWhere((b) => b.id == bot.id);
    if (index < 0 || _bots[index].model == model) return;
    _writeBot(_bots[index] = _bots[index].copyWith(model: model));
    notifyListeners();
  }

  /// The model [bot]'s conversation runs on, as the picker names it.
  String? modelOf(Bot bot) {
    final thread = threadOf(bot);
    if (thread != null && thread.isOpen) {
      if (thread.session.models?.selected case final model?) {
        return model.label;
      }
    }
    return bot.model;
  }

  String memory(Bot bot) =>
      _readText(p.join(bot.folder, BotFiles.memory)).trim();

  // --- Its life -----------------------------------------------------------

  /// What [bot] thinks of the people it knows: its PEOPLE.md.
  String people(Bot bot) =>
      _readText(p.join(bot.folder, BotLife.people)).trim();

  /// [bot]'s note [note] of [who], kept: by itself, as it goes.
  void notePerson(Bot bot, String who, String note) {
    final path = p.join(bot.folder, BotLife.people);
    _writeText(path, BotLife.withPersonNote(_readText(path), who, note));
  }

  /// [bot] is [now]: its mood, what it is up to, SELF.md's first line.
  void setNow(Bot bot, String now) =>
      setSelfNotes(bot, BotLife.withNow(selfNotes(bot), now));

  /// Where [bot]'s timeline of today is, in full.
  String timelineFile(Bot bot) => p.join(bot.folder, BotLife.dayFile(_clock()));

  /// The last [count] lines of [bot]'s timeline today, and how many it
  /// has.
  ({List<String> lines, int count}) timeline(Bot bot, {int count = 12}) {
    final lines = [
      for (final line in _readText(timelineFile(bot)).split('\n'))
        if (line.startsWith('- ')) line,
    ];
    return (
      lines: lines.skip(math.max(0, lines.length - count)).toList(),
      count: lines.length,
    );
  }

  /// What [bot] heard or said: in [place], by [who] (itself, if [mine]),
  /// [text]; a line of its timeline.
  void live(
    Bot bot, {
    required String place,
    required String who,
    required String text,
    bool mine = false,
  }) {
    if (text.trim().isEmpty) return;
    final path = timelineFile(bot);
    final had = _readText(path);
    final line = BotLife.line(
      _clock(),
      place,
      mine ? (chinese ? '我' : 'me') : who,
      text,
      max: mine ? BotLife.said : BotLife.heard,
    );
    _writeText(
      path,
      had.trim().isEmpty
          ? '# ${p.basenameWithoutExtension(path)}\n\n$line'
          : '${had.trimRight()}\n$line',
    );
  }

  /// The name the bots know the user by.
  String get userName =>
      _me.name.isEmpty ? (chinese ? '用户' : 'the user') : _me.name;

  /// Where [bot]'s chat with the user is, as its timeline says.
  String get privatePlace => chinese ? '私聊' : 'private';

  /// What [bot] is told of its one life, its files and its timeline.
  String? _life(Bot bot) {
    final root = folders.root;
    if (root == null) return null;
    final today = timeline(bot);
    return botLife(
      bot,
      folder: bot.folder,
      world: p.join(root, BotLife.world),
      timelineFile: timelineFile(bot),
      lines: today.count,
      timeline: today.lines,
    );
  }

  /// [session]'s items from [from] on, of [bot]'s chat with the user, kept
  /// in its timeline: the user's words, its messages. Up to what is still
  /// to be taken up (a message queued); where it got to.
  int _livePrivate(Bot bot, ChatSession session, int from) {
    final count = session.itemCount;
    final items = [for (var i = 0; i < count; i++) session.itemAt(i)];
    final places = ChatCodec.botPlaces(items);
    for (var i = from.clamp(0, count); i < count; i++) {
      if (places[i] != null) continue;
      switch (items[i]) {
        case UserMessageItem(queued: true):
          return i;
        case final UserMessageItem item when ChatCodec.botEvent(item) == null:
          final words = ChatCodec.withoutBotEvents(
            item.text.replaceAll(imageReferencePattern, ''),
          );
          final text = [
            if (words.isNotEmpty) words,
            if (item.images.isNotEmpty) chinese ? '[图片]' : '[picture]',
          ].join(' ');
          live(bot, place: privatePlace, who: userName, text: text);
          heardUser();
        case AssistantTextItem(:final text):
          final says = BotLife.saysOf(text);
          live(bot, place: privatePlace, who: bot.name, text: says, mine: true);
        // Sent from a group's turn.
        case final ToolCallItem item when ChatCodec.botSentToUser(item) != null:
          final says = [
            ChatCodec.botSentToUser(item)!,
            if (item.images.isNotEmpty) chinese ? '[图片]' : '[picture]',
          ].where((t) => t.isNotEmpty).join(' ');
          live(bot, place: privatePlace, who: bot.name, text: says, mine: true);
        default:
      }
    }
    return count;
  }

  /// When the user last said something, in a group or in private.
  DateTime? _userSaidAt;

  /// The user said something: what they asked for (a word in private) is
  /// theirs for a while ([askedWithin]).
  void heardUser() => _userSaidAt = now;

  /// How long after the user last spoke a bot may write to them in
  /// private as they asked, whatever it may of writing first.
  static const askedWithin = Duration(minutes: 10);

  /// Why [bot] may not write to the user in private now, from a group's
  /// turn ([ChatCodec.botSendTool]); none when it may: as they asked (they
  /// spoke lately), or first, unless they turned that off
  /// ([Bot.writesFirst]).
  String? sendsPrivately(Bot bot) {
    final said = _userSaidAt;
    if (said != null && now.difference(said) <= askedWithin) return null;
    return bot.writesFirst
        ? null
        : 'the user turned off ${bot.name} writing to them first';
  }

  // --- The user ---------------------------------------------------------

  /// Who the user is, as they put it on their phone: for the bots to know.
  BotUser get me => _me;

  /// The user's own picture, as their phone sent it; none for none.
  BotAvatarImage? get myPicture {
    final root = folders.root;
    final file = _me.picture;
    if (root == null || file == null) return null;
    final bytes = folders.readFile(p.join(root, file));
    return bytes == null ? null : (bytes: bytes, type: _typeOf(file));
  }

  /// Who the user is now [me], their picture [picture] (none for none):
  /// told the bots from their next message, if it changed.
  void setMe(BotUser me, BotAvatarImage? picture) {
    final root = folders.root;
    if (root == null) return;
    String? file;
    if (picture != null) {
      final hash = sha1.convert(picture.bytes).toString().substring(0, 12);
      file = 'me-$hash${_extensions[picture.type] ?? '.png'}';
      if (file != _me.picture) {
        folders.writeFile(p.join(root, file), picture.bytes);
      }
    }
    final now = me.withPicture(file);
    if (now == _me) return;
    if (_me.picture case final old? when old != file) {
      folders.deleteFile(p.join(root, old));
    }
    _me = now;
    _writeText(p.join(root, BotFiles.user), BotFiles.userText(now));
    _bots.forEach(_restart);
    notifyListeners();
  }

  /// [bot]'s memory of the user now [text]: the user's, which it is told
  /// from its next message; else by itself, as it goes ([restart] false).
  /// Cleared by the user, what it thinks of them (PEOPLE.md) goes too.
  void setMemory(Bot bot, String text, {bool restart = true}) {
    _writeText(p.join(bot.folder, BotFiles.memory), text);
    if (!restart) return;
    if (text.trim().isEmpty) {
      final path = p.join(bot.folder, BotLife.people);
      final had = _readText(path);
      final left = BotLife.withoutPeople(had, {
        userName,
        if (_me.name.isNotEmpty) _me.name,
        '用户',
        'the user',
        'user',
      });
      if (left != had) _writeText(path, left);
    }
    _restart(bot);
    notifyListeners();
  }

  // --- Writing first ------------------------------------------------------

  /// What changed for the agents the sidebar lists, told the bots that
  /// write first.
  void _watch() {
    _follow();
    final gone = {..._statuses.keys};
    final liveOrchestrators = <OrchestratorRuntime>{};
    final events = <BotEvent>[];
    for (final thread in workspace.threads) {
      if (thread.archived ||
          isBotThread(thread) ||
          workspace.isOrchestratorWorkerThread(thread)) {
        continue;
      }
      if (!workspace.listsInSidebar(thread)) continue;
      gone.remove(thread);
      if (BotTools.orchestratorRuntimeOf(thread) case final runtime?) {
        liveOrchestrators.add(runtime);
        _watchOrchestrator(runtime);
      }
      final waitingWorkers = BotTools.waitingOrchestratorWorkers(thread);
      final now =
          thread.status == ThreadStatus.needsInput || waitingWorkers.isNotEmpty
          ? ThreadStatus.needsInput
          : thread.shownStatus;
      final was = _statuses[thread];
      _statuses[thread] = now;
      if (now == ThreadStatus.running) {
        _runningSince[thread] ??= _clock();
      } else {
        _runningSince.remove(thread);
        _toldRunning.remove(thread);
      }
      final block = BotTools.coordinatorBlockOf(thread);
      final blockKey = block == null
          ? null
          : (block.kind, block.reason, block.detectedAt);
      final stall = BotTools.orchestratorRuntimeOf(thread)?.stallAlert;
      if (was == null) {
        if (blockKey != null) _toldCoordinatorBlock[thread] = blockKey;
        if (stall != null) _toldStallSeq[thread] = stall.seq;
        continue;
      }
      var emittedFailed = false;
      if (was != now) {
        final kind = switch ((was, now)) {
          (_, ThreadStatus.needsInput) => BotEventKind.waiting,
          (ThreadStatus.running, ThreadStatus.idle || ThreadStatus.unread)
              when _failed(thread) =>
            BotEventKind.failed,
          (ThreadStatus.running, ThreadStatus.idle || ThreadStatus.unread) =>
            BotEventKind.done,
          _ => null,
        };
        if (kind != null) {
          if (kind == BotEventKind.failed) {
            emittedFailed = true;
            if (blockKey != null) _toldCoordinatorBlock[thread] = blockKey;
          }
          events.add(
            _event(
              thread,
              kind,
              detail: switch (kind) {
                BotEventKind.waiting => _waitingDetail(thread, waitingWorkers),
                BotEventKind.failed => _failureDetail(thread, block),
                BotEventKind.done => BotTools.orchestratorEventSummary(
                  thread,
                  includeLatest: true,
                ),
                BotEventKind.running => null,
              },
            ),
          );
        }
      }
      if (blockKey == null) {
        _toldCoordinatorBlock.remove(thread);
      } else if (_toldCoordinatorBlock[thread] != blockKey) {
        _toldCoordinatorBlock[thread] = blockKey;
        if (!emittedFailed) {
          emittedFailed = true;
          events.add(
            _event(
              thread,
              BotEventKind.failed,
              detail: _coordinatorBlockDetail(thread, block!),
            ),
          );
        }
      }
      if (stall == null) {
        _toldStallSeq.remove(thread);
      } else if (_toldStallSeq[thread] != stall.seq) {
        _toldStallSeq[thread] = stall.seq;
        if (!emittedFailed) {
          events.add(
            _event(
              thread,
              BotEventKind.failed,
              detail: _stallAlertDetail(thread, stall),
            ),
          );
        }
      }
    }
    for (final thread in gone) {
      _statuses.remove(thread);
      _runningSince.remove(thread);
      _toldRunning.remove(thread);
      _toldStallSeq.remove(thread);
      _toldCoordinatorBlock.remove(thread);
    }
    final staleOrchestrators = [
      for (final runtime in _watchedOrchestrators.keys)
        if (!liveOrchestrators.contains(runtime)) runtime,
    ];
    for (final runtime in staleOrchestrators) {
      final listener = _watchedOrchestrators.remove(runtime);
      if (listener != null) runtime.removeListener(listener);
    }
    _tell(events);
    _checkRunning();
  }

  void _watchOrchestrator(OrchestratorRuntime runtime) {
    if (_watchedOrchestrators.containsKey(runtime)) return;
    var lastRev = runtime.structureRevision;
    void listener() {
      if (_disposed) return;
      final rev = runtime.structureRevision;
      if (rev == lastRev) return;
      lastRev = rev;
      _watch();
    }

    _watchedOrchestrators[runtime] = listener;
    runtime.addListener(listener);
  }

  static String? _waitingDetail(
    AgentThread thread,
    List<String> waitingWorkers,
  ) {
    final orch = BotTools.orchestratorEventSummary(thread);
    if (waitingWorkers.isEmpty) return orch;
    final who = waitingWorkers.length == 1
        ? 'worker ${waitingWorkers.single}'
        : 'workers ${waitingWorkers.join(', ')}';
    return orch == null
        ? '$who waiting on user'
        : '$who waiting on user; $orch';
  }

  static String? _failureDetail(
    AgentThread thread,
    OrchestratorCoordinatorBlock? block,
  ) {
    if (block != null) return _coordinatorBlockDetail(thread, block);
    final err = _error(thread);
    final orch = BotTools.orchestratorEventSummary(thread);
    if (orch == null) return err;
    return err == null ? orch : '$err; $orch';
  }

  static String _coordinatorBlockDetail(
    AgentThread thread,
    OrchestratorCoordinatorBlock block,
  ) {
    final reason = block.reason.split('\n').first.trim();
    final base = 'orchestrator ${block.kind.name} blocked: $reason';
    final orch = BotTools.orchestratorEventSummary(thread);
    return orch == null ? base : '$base ($orch)';
  }

  static String _stallAlertDetail(
    AgentThread thread,
    OrchestratorStallAlert alert,
  ) {
    final target = alert.targetName == null || alert.targetName!.trim().isEmpty
        ? ''
        : ' (target: ${alert.targetName})';
    final reason = alert.reason.split('\n').first.trim();
    final base = 'orchestrator stalled (#${alert.seq}): $reason$target';
    final orch = BotTools.orchestratorEventSummary(thread);
    return orch == null ? base : '$base; $orch';
  }

  BotEvent _event(AgentThread thread, BotEventKind kind, {String? detail}) =>
      BotEvent(
        chat: BotTools.idOf(thread),
        title: thread.title,
        project: thread.project.name,
        projectPath: thread.project.path,
        kind: kind,
        at: _clock(),
        detail: detail,
      );

  /// Follows each bot's conversation open: tells, as it changes, when a
  /// message comes or it starts or stops writing ([typing]).
  void _follow() {
    for (final bot in _bots) {
      final thread = threadOf(bot);
      if (thread == null || !thread.isOpen) continue;
      final session = thread.session;
      if (_followed.containsKey(session)) continue;
      Object? was;
      var streaming = session.isStreaming;
      var endSeq = session.lastTurnEndSeq;
      // The pictures the user sent it, as files for its tools: by their
      // numbers, those it has had already not again.
      final received = <int>{
        for (var i = 0; i < session.itemCount; i++)
          if (session.itemAt(i) case UserMessageItem(:final images))
            for (final image in images) ?image.number,
      };
      var count = session.itemCount;
      // Its timeline kept from here: not what came before, nor the history
      // its conversation reads meanwhile, nor what is read of it earlier.
      var lived = count;
      var loading = session.loadingHistory;
      var prepended = session.prependedCount;
      void listener() {
        if (session.prependedCount != prepended) {
          lived += session.prependedCount - prepended;
          prepended = session.prependedCount;
        }
        if (loading || session.loadingHistory) lived = session.itemCount;
        loading = session.loadingHistory;
        if (session.itemCount != count) {
          count = session.itemCount;
          // A message comes in near the end (before what it shows of the
          // turn), not always last.
          for (var i = math.max(0, count - 4); i < count; i++) {
            if (session.itemAt(i) case UserMessageItem(:final images)) {
              for (final image in images) {
                if (image.number case final number? when received.add(number)) {
                  unawaited(_keepReceived(bot, image));
                }
              }
            }
          }
        }
        var settled = false;
        if (session.lastTurnEndSeq != endSeq) {
          endSeq = session.lastTurnEndSeq;
          settled = true;
          _settleWake(bot.id, session);
        }
        // Its turn done: what it changed of its files, taken up; what was
        // said with the user, in its timeline.
        if (streaming && !session.isStreaming) {
          if (!settled) _settleWake(bot.id, session);
          scheduleMicrotask(() => reload(by: byId(bot.id) ?? bot));
          lived = _livePrivate(byId(bot.id) ?? bot, session, lived);
        }
        streaming = session.isStreaming;
        if (!session.isStreaming && _restartWhenIdle.remove(bot.id)) {
          // Not while its session tells of the turn's end.
          scheduleMicrotask(() => _restart(byId(bot.id) ?? bot));
        }
        var last = session.itemCount - 1;
        while (last >= 0 && session.itemAt(last) is LiveStatusItem) {
          last--;
        }
        final now = (
          session.itemCount,
          session.isStreaming,
          // Each of its messages, narration and cards, as its reply's tags
          // close.
          last >= 0 && session.itemAt(last) is AssistantTextItem
              ? ChatCodec.botParts(
                  (session.itemAt(last) as AssistantTextItem).text,
                ).length
              : null,
        );
        if (now == was) return;
        was = now;
        notifyListeners();
      }

      _followed[session] = listener;
      session.addListener(listener);
    }
  }

  /// [events] for the bots the user lets be told of the agents
  /// ([BotAbility.proactive]), as each one's rules say (its WATCH.md): told
  /// when it is time, those to tell of; notified of on the phone in its
  /// name, those to notify of; and each kept in its EVENTS.md, for it to
  /// look at. None for the others, not even of the agents they started or
  /// wrote to (off is off), nor without a phone to write to.
  void _tell(List<BotEvent> events) {
    _settleWatching();
    if (events.isEmpty || !_hasPhone) return;
    var notified = false;
    for (final bot in _bots) {
      if (!bot.can(BotAbility.proactive)) continue;
      final rules = watchRules(bot);
      // As kept, and as its events name them this run (one new then, by
      // the id it went by before its session's).
      final mine = {
        for (final id in _watching[bot.id] ?? const <String>[]) ...[
          id,
          if (SessionTools.threadOf(workspace, id) case final thread?)
            BotTools.idOf(thread),
        ],
      };
      final kept = <(BotEvent, BotWatchAction)>[];
      for (final event in events) {
        final action = BotWatch.actionFor(
          rules,
          event,
          mine: mine.contains(event.chat),
        );
        kept.add((event, action));
        switch (action) {
          case BotWatchAction.tell:
            (_pacers[bot.id] ??= BotPacer()).add(event);
          case BotWatchAction.notify:
            _notice(bot, event);
            notified = true;
          case BotWatchAction.ignore:
        }
      }
      final path = p.join(bot.folder, BotFiles.events);
      _writeText(path, BotEvents.withEvents(_readText(path), kept, _clock()));
    }
    _schedule();
    if (notified) notifyListeners();
  }

  /// What [bot] is told of: its WATCH.md's rules; [BotWatch.defaults]
  /// while it has none.
  List<BotWatchRule> watchRules(Bot bot) {
    final text = _readText(p.join(bot.folder, BotFiles.watch));
    return text.trim().isEmpty ? BotWatch.defaults : BotWatch.read(text);
  }

  /// [bot] told of what [rules] say from now; its own lines in WATCH.md
  /// kept.
  void setWatchRules(Bot bot, List<BotWatchRule> rules) {
    final path = p.join(bot.folder, BotFiles.watch);
    _writeText(path, BotWatch.withRules(_readText(path), rules));
  }

  /// What happened to the agents lately, as [bot]'s EVENTS.md keeps it:
  /// the latest [count], oldest first, and what came of each.
  List<String> recentEvents(Bot bot, {int count = 20}) =>
      BotEvents.latest(_readText(p.join(bot.folder, BotFiles.events)), count);

  /// What each bot had the phone tell the user lately, by its id.
  final Map<String, List<LinkBotNotice>> _notices = {};

  /// The most notices a bot's are kept, for a phone that missed a few.
  static const maxNotices = 5;

  int _lastNotice = 0;

  /// What [bot] had the phone tell the user lately, the latest last.
  List<LinkBotNotice> notices(Bot bot) =>
      List.unmodifiable(_notices[bot.id] ?? const <LinkBotNotice>[]);

  /// [event], for the phone to notify of in [bot]'s name: [bot] not woken.
  void _notice(Bot bot, BotEvent event) {
    // Rising across runs: by the time, past the last if that is not.
    _lastNotice = math.max(_lastNotice + 1, _clock().microsecondsSinceEpoch);
    final notices = _notices[bot.id] ??= [];
    notices.add(
      LinkBotNotice(
        id: _lastNotice,
        kind: event.kind.name,
        chat: event.chat,
        title: event.title,
        project: event.project,
        detail: event.detail,
      ),
    );
    if (notices.length > maxNotices) {
      notices.removeRange(0, notices.length - maxNotices);
    }
  }

  /// Those watched by the id a new agent goes by until its session starts
  /// (`new-…`, this run's alone), kept by its session's once it has one:
  /// known again in the next run.
  void _settleWatching() {
    var changed = false;
    for (final watching in _watching.values) {
      for (var i = 0; i < watching.length; i++) {
        if (!watching[i].startsWith('new-')) continue;
        final id = switch (SessionTools.threadOf(workspace, watching[i])) {
          AgentThread(id: final id?) => id,
          _ => null,
        };
        if (id == null) continue;
        watching[i] = id;
        changed = true;
      }
    }
    if (changed) _save();
  }

  /// [bot] started [thread], or wrote to it: told what becomes of it.
  void watch(Bot bot, AgentThread thread) {
    final id = SessionTools.idOf(thread);
    final watching = _watching[bot.id] ??= [];
    watching
      ..remove(id)
      ..add(id);
    if (watching.length > maxWatching) {
      watching.removeRange(0, watching.length - maxWatching);
    }
    _save();
  }

  /// The agents [bot] is told of for having started or written to them.
  List<String> watching(Bot bot) => List.unmodifiable(_watching[bot.id] ?? []);

  /// The agents at work for [longRun] and more, told of once a run; and
  /// a look again when the next of them will be.
  @visibleForTesting
  void checkRunning() => _checkRunning();

  void _checkRunning() {
    _runningTimer?.cancel();
    _runningTimer = null;
    final now = _clock();
    final events = <BotEvent>[];
    DateTime? next;
    for (final MapEntry(key: thread, value: since) in _runningSince.entries) {
      if (_toldRunning.contains(thread)) continue;
      final due = since.add(longRun);
      if (!due.isAfter(now)) {
        _toldRunning.add(thread);
        final base =
            'running for ${(now.difference(since).inSeconds / 60).round()} min';
        final orch = BotTools.orchestratorEventSummary(thread);
        events.add(
          _event(
            thread,
            BotEventKind.running,
            detail: orch == null ? base : '$base; $orch',
          ),
        );
      } else if (next == null || due.isBefore(next)) {
        next = due;
      }
    }
    _tell(events);
    if (next != null) {
      _runningTimer = Timer(next.difference(now), _checkRunning);
    }
  }

  bool isBotThread(AgentThread thread) => botAt(thread.project.path) != null;

  static bool _failed(AgentThread thread) =>
      _error(thread) != null || BotTools.coordinatorBlockOf(thread) != null;

  static String? _error(AgentThread thread) {
    if (!thread.isOpen) return null;
    final session = thread.session;
    for (var i = session.itemCount - 1; i >= 0; i--) {
      switch (session.itemAt(i)) {
        case NoticeItem(kind: NoticeKind.error, :final text):
          return text.split('\n').first;
        case UserMessageItem() || AssistantTextItem():
          return null;
        default:
      }
    }
    return null;
  }

  /// [bot] comes back, on its own, to [note] [after] from now: when.
  DateTime later(Bot bot, Duration after, String note) {
    // To the second, as its file has it.
    final now = _clock().add(after);
    final at = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute,
      now.second,
    );
    final laters = [...this.laters(bot), BotLater(at: at, note: note.trim())]
      ..sort((a, b) => a.at.compareTo(b.at));
    // The latest dropped, past the most it may have.
    if (laters.length > maxLaters) laters.removeRange(maxLaters, laters.length);
    _writeLaters(bot, laters);
    _schedule();
    return at;
  }

  /// What [bot] meant to come back to, soonest first: its LATER.md.
  List<BotLater> laters(Bot bot) =>
      BotFiles.readLaters(_readText(p.join(bot.folder, BotFiles.later)));

  void _writeLaters(Bot bot, List<BotLater> laters) => _writeText(
    p.join(bot.folder, BotFiles.later),
    BotFiles.laterText(laters),
  );

  /// [bot] no longer comes back to what its notes say [which] of (a part
  /// of one, any case): those it dropped.
  List<BotLater> cancelLaters(Bot bot, String which) {
    final part = which.trim().toLowerCase();
    final laters = this.laters(bot);
    if (part.isEmpty) return const [];
    final dropped = [
      for (final later in laters)
        if (later.note.toLowerCase().contains(part)) later,
    ];
    if (dropped.isEmpty) return const [];
    final path = p.join(bot.folder, BotFiles.later);
    _writeText(path, BotFiles.withoutLaters(_readText(path), dropped));
    _schedule();
    return dropped;
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    // Held, with no phone to write to: until one is paired.
    if (!_hasPhone) return;
    final now = _clock();
    DateTime? next;
    for (final bot in _bots) {
      var due = _pacers[bot.id]?.dueAt(now);
      if (laters(bot).firstOrNull case final later?) {
        final at = later.at.isBefore(now) ? now : later.at;
        if (due == null || at.isBefore(due)) due = at;
      }
      if (due != null && (next == null || due.isBefore(next))) next = due;
    }
    if (next == null) return;
    _timer = Timer(next.difference(now), deliver);
  }

  /// Tells each bot what is due: a message of the app's in its
  /// conversation, which it answers as it writes first.
  @visibleForTesting
  void deliver() {
    if (!_hasPhone) return;
    final now = _clock();
    var busy = false;
    for (final bot in _bots) {
      final pacer = _pacers[bot.id];
      final waiting = laters(bot);
      if (pacer == null && waiting.isEmpty) continue;
      final thread = threadFor(bot);
      // Not while it is answering: after.
      if (thread.isOpen && thread.session.isStreaming) {
        busy = true;
        continue;
      }
      final events = pacer?.take(now) ?? const <BotEvent>[];
      final due = [
        for (final later in waiting)
          if (!later.at.isAfter(now)) later,
      ];
      if (events.isEmpty && due.isEmpty) continue;
      if (due.isNotEmpty) {
        // Its lines taken out: what else it wrote there stays.
        final path = p.join(bot.folder, BotFiles.later);
        _writeText(path, BotFiles.withoutLaters(_readText(path), due));
      }
      final turnId = thread.session.send(
        ComposerMessage(
          text: botEventMessage(botWakeText(now, events: events, laters: due)),
        ),
      );
      if (turnId != null) {
        _wakeInFlight[bot.id] = _Wake(turnId, events, due);
      } else {
        _putWakeBack(bot, _Wake('', events, due));
      }
    }
    if (busy || _pacers.values.any((p) => p.hasPending)) {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 30), _schedule);
    } else {
      _schedule();
    }
  }

  static bool _isClearCommand(String raw) {
    final t = raw.trim();
    return t == '/clear' ||
        t == '/new' ||
        t == '/compact' ||
        RegExp(r'^/compact\s').hasMatch(t);
  }

  void _putWakeBack(Bot bot, _Wake wake) {
    if (wake.events.isNotEmpty) {
      final pacer = _pacers[bot.id] ??= BotPacer();
      for (final e in wake.events) {
        pacer.add(e, keepNewer: true);
      }
    }
    if (wake.due.isNotEmpty) {
      final path = p.join(bot.folder, BotFiles.later);
      final have = laters(bot);
      final merged = [
        ...have,
        for (final due in wake.due)
          if (!have.any((l) => l.at == due.at && l.note == due.note)) due,
      ]..sort((a, b) => a.at.compareTo(b.at));
      final kept = merged.take(maxLaters).toList();
      final over = [
        for (final l in have)
          if (!kept.any((k) => k.at == l.at && k.note == l.note)) l,
      ];
      var out = BotFiles.withoutLaters(_readText(path), over);
      for (final l in kept) {
        if (have.any((h) => h.at == l.at && h.note == l.note)) continue;
        out += '${BotFiles.laterLine(l)}\n';
      }
      _writeText(path, out);
    }
  }

  void _settleWake(String botId, ChatSession session) {
    final wake = _wakeInFlight.remove(botId);
    if (wake == null) return;
    if (session.lastTurnInterrupted || wake.requeue) {
      for (var i = session.itemCount - 1; i >= 0; i--) {
        final id = session.itemIdAt(i);
        if (id == wake.turnId) break;
        if (id == null) continue;
        if (session.itemAt(i) case UserMessageItem(:final text)) {
          if (_isClearCommand(text)) {
            _wakeInFlight[botId] = wake.requeued(id);
            return;
          }
        }
      }
    }
    if (wake.requeue) {
      if (byId(botId) case final current?) {
        _putWakeBack(current, wake);
        _schedule();
      }
    }
  }
}
