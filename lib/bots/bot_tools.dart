import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bao_link/bao_link.dart'
    show linkGroupLeastPasses, linkGroupPasses;
import 'package:path/path.dart' as p;

import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../images/image_tools.dart' show imagePreview;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../link/chat_codec.dart';
import '../link/workspace_bridge.dart' show WorkspaceBridge;
import '../models/image_api.dart' show imageMediaType;
import '../orchestrator/orchestrator_board.dart'
    show
        OrchestratorBoardMessage,
        OrchestratorBoardStore,
        OrchestratorCoordinatorBlock,
        OrchestratorLiveStatus,
        OrchestratorMemberView,
        OrchestratorSnapshot,
        foldOrchestratorBoard,
        formatOrchestratorModelAndEffort;
import '../orchestrator/orchestrator_runtime.dart' show OrchestratorRuntime;
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'bot.dart';
import 'bot_groups.dart' show BotGroups;
import 'bot_pacer.dart' show BotEventKind, botTime;
import 'bot_watch.dart';
import 'bots.dart';

/// Which bots a tool of theirs is for: those trusted with [level]; only
/// the assistant, if [assistant]. One that keeps what is in a bot's files
/// ([files]) is not for a bot that works on the computer: it keeps its
/// files itself, with Claude Code's tools.
class BotToolAccess {
  const BotToolAccess({this.ability, this.assistant = false});

  /// What a bot needs on for it; none for any bot.
  final BotAbility? ability;
  final bool assistant;

  bool allows(Bot bot) =>
      (!assistant || bot.assistant) && (ability == null || bot.can(ability!));
}

/// The bots' tools (`mcp__baocode__bot_*`): the user's agents retried and
/// archived (seen, written to and started with the session tools, as a
/// project's agent does them); what the bot remembers kept. Each for the
/// bots with its ability on (see [Bots.offersTool]); none for the agents
/// of projects.
abstract final class BotTools {
  static final Map<String, BotToolAccess> _access = {};

  /// Who [tool] is for, if a bot's.
  static BotToolAccess? abilityOf(String tool) => _access[tool];

  /// [thread]'s id, as the phones have it.
  static String idOf(AgentThread thread) => WorkspaceBridge.idOf(thread);

  /// The initial synthetic `new-*` handle assigned to [thread] before its
  /// persistent kernel session id arrived, if any.
  static String? syntheticAliasOf(AgentThread thread) =>
      WorkspaceBridge.syntheticAliasOf(thread);

  static void register(Bots bots) {
    unregister();
    for (final (tool, access) in _tools(bots)) {
      _access[tool.name] = access;
      ClaudeSdkTools.register(tool);
    }
  }

  static void unregister() {
    for (final name in _access.keys) {
      ClaudeSdkTools.unregister(name);
    }
    _access.clear();
  }

  static const _agents = BotToolAccess(ability: BotAbility.agents);

  static List<(ClaudeSdkTool, BotToolAccess)> _tools(Bots bots) {
    final workspace = bots.workspace;

    Bot botOf(ClaudeSdkCall call) =>
        bots.botAt(call.cwd) ?? (throw StateError('Not a bot'));

    // The bots as their files say now, before a tool of theirs changes
    // them: what one edited in them this turn, kept.
    Bot freshOf(ClaudeSdkCall call) {
      bots.reload(by: botOf(call));
      return botOf(call);
    }

    List<AgentThread> chats() => [
      for (final thread in workspace.threads)
        if (!thread.archived &&
            !bots.isBotThread(thread) &&
            !workspace.isOrchestratorWorkerThread(thread) &&
            workspace.listsInSidebar(thread))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    AgentThread chat(Map<String, Object?> input) {
      final id = input['chat'];
      if (id is! String || id.trim().isEmpty) {
        throw StateError('No chat $id. List them with session_list.');
      }
      return SessionTools.resolveThread(chats(), id, notFoundLabel: 'No chat');
    }

    String text(Map<String, Object?> input, String key) {
      final value = (input[key] as String? ?? '').trim();
      if (value.isEmpty) throw ArgumentError('$key is empty');
      return value;
    }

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
      // Its own, few: never behind the tool search.
      alwaysLoad: true,
    );

    const chatId = {
      'type': 'string',
      'description': 'The conversation\'s id, as session_list gives it.',
    };
    String titled(Map<String, Object?> input, String? _) {
      try {
        return chat(input).title;
      } on Object {
        return '${input['chat'] ?? ''}';
      }
    }

    String clip(Map<String, Object?> input, String key) =>
        _clip('${input[key] ?? ''}', 80);

    return [
      (
        tool(
          'bot_later',
          'Comes back to the user on your own, later: in so many seconds '
              'you are woken with your note, to write to them if it still '
              'makes sense. Use it to follow something up (how a talk went, '
              'whether a fix worked, a reminder they asked for) instead of '
              'promising to. At most ${Bots.maxLaters} waiting. Woken, it is '
              'yours to judge whether it still needs a word.',
          {
            'seconds': {
              'type': 'integer',
              'description':
                  'From now: 10 to 604800 (a week); 300 is five minutes.',
            },
            'note': {
              'type': 'string',
              'description':
                  'For yourself: what to come back to, and why, in a line.',
            },
          },
          (input, call) async {
            final bot = botOf(call);
            final seconds = (input['seconds'] as num?)?.toInt() ?? 0;
            if (seconds < 10 || seconds > 604800) {
              throw ArgumentError('seconds is 10 to 604800');
            }
            final at = bots.later(
              bot,
              Duration(seconds: seconds),
              text(input, 'note'),
            );
            return 'You will be woken ${botTime(at, seconds: true)}.';
          },
          required: ['seconds', 'note'],
          summary: (input, _) => clip(input, 'note'),
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_cancel_later',
          'Drops what you meant to come back to (bot_later): the user called '
              'it off, say, or it is done. Those whose note has what you give '
              'in it go.',
          {
            'note': {
              'type': 'string',
              'description': 'Its note, or a part of it.',
            },
          },
          (input, call) async {
            final bot = botOf(call);
            final dropped = bots.cancelLaters(bot, text(input, 'note'));
            if (dropped.isNotEmpty) {
              return 'Dropped: ${[for (final later in dropped) later.note].join('; ')}.';
            }
            final waiting = bots.laters(bot);
            return waiting.isEmpty
                ? 'Nothing was waiting.'
                : 'None matched. Waiting: ${[for (final later in waiting) '${botTime(later.at, seconds: true)} ${later.note}'].join('; ')}.';
          },
          required: ['note'],
          summary: (input, _) => clip(input, 'note'),
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_watch',
          "What you are told of the user's agents: your rules (WATCH.md in "
              'your folder), a line each, the first that fits deciding. '
              '"tell" wakes you with it, to write to the user or not; '
              '"notify" has the phone tell the user for you, without waking '
              'you (for what they only want to know of, a turn done, say); '
              '"ignore" only keeps it (bot_recent_events). What fits no rule '
              'is ignored. Change them when the user asks you to keep an eye '
              'on something, or to stop telling them of it. "list" them; '
              '"add" one (first, unless last: true); "remove" one by its '
              'number; "reset" to how they were at first.',
          {
            'action': {
              'type': 'string',
              'enum': ['list', 'add', 'remove', 'reset'],
            },
            'when': {
              'type': 'array',
              'items': {
                'type': 'string',
                'enum': [for (final kind in BotEventKind.values) kind.name],
              },
              'description':
                  'What happened (waiting: it asks the user; failed; done: '
                  'its turn ended; running: for a long while). None for any.',
            },
            'project': {
              'type': 'string',
              'description': 'Only this project\'s agents: its name.',
            },
            'chat': {
              'type': 'string',
              'description': 'Only this agent: its id.',
            },
            'mine': {
              'type': 'boolean',
              'description': 'Only the agents you started or wrote to.',
            },
            'then': {
              'type': 'string',
              'enum': [for (final action in BotWatchAction.values) action.name],
            },
            'last': {
              'type': 'boolean',
              'description': 'Add it after the others, not first.',
            },
            'number': {
              'type': 'integer',
              'description': 'The rule to remove, as "list" numbers them.',
            },
          },
          (input, call) async {
            final bot = botOf(call);
            var rules = bots.watchRules(bot);
            switch (input['action']) {
              case 'add':
                final then =
                    BotWatchAction.values.asNameMap()[input['then']] ??
                    (throw ArgumentError('then is tell, notify or ignore'));
                final project = (input['project'] as String?)?.trim();
                final chat = (input['chat'] as String?)?.trim();
                final rule = BotWatchRule(
                  kinds: {
                    for (final name in (input['when'] as List?) ?? const [])
                      ?BotEventKind.values.asNameMap()[name],
                  },
                  project: project == null || project.isEmpty ? null : project,
                  chat: chat == null || chat.isEmpty ? null : chat,
                  mine: input['mine'] == true,
                  action: then,
                );
                rules = [
                  for (final had in rules)
                    if (had != rule) had,
                ];
                rules = input['last'] == true
                    ? [...rules, rule]
                    : [rule, ...rules];
                bots.setWatchRules(bot, rules);
              case 'remove':
                final number = (input['number'] as num?)?.toInt() ?? 0;
                if (number < 1 || number > rules.length) {
                  throw ArgumentError('No rule $number');
                }
                rules = [...rules]..removeAt(number - 1);
                bots.setWatchRules(bot, rules);
              case 'reset':
                rules = BotWatch.defaults;
                bots.setWatchRules(bot, rules);
            }
            if (rules.isEmpty) return 'No rules: you are told of nothing.';
            return [
              'Your rules, the first that fits deciding:',
              for (final (i, rule) in rules.indexed)
                '${i + 1}. ${rule.line.substring(2)}',
            ].join('\n');
          },
          required: ['action'],
          summary: (input, _) => '${input['action'] ?? ''}',
        ),
        const BotToolAccess(ability: BotAbility.proactive),
      ),
      (
        tool(
          'bot_recent_events',
          "What happened to the user's agents lately (the last day), "
              'oldest first, and what your rules made of each: those you '
              'were not woken for too. Look when the user asks how things '
              'went.',
          {
            'count': {'type': 'integer', 'description': 'At most; 20 if none.'},
          },
          (input, call) async {
            final count = ((input['count'] as num?)?.toInt() ?? 20).clamp(
              1,
              50,
            );
            final lines = bots.recentEvents(botOf(call), count: count);
            return lines.isEmpty ? 'Nothing lately.' : lines.join('\n');
          },
        ),
        const BotToolAccess(ability: BotAbility.proactive),
      ),
      (
        tool(
          'bot_orchestrator_board',
          'Read-only view of BaoCode Orchestrator Mode boards. With no chat, '
              'lists all orchestrator coordinator conversations (board title, '
              'active/total members, running/waiting/failed counts, stall or '
              'quota/auth alerts, and latest board post). With a chat id, '
              "inspects that coordinator's members (status, model, activity, "
              'errors, worktree) and latest board messages without waking it. '
              'Hidden workers are never listed separately.',
          {
            'chat': {
              'type': 'string',
              'description':
                  'Coordinator conversation id (from session_list or '
                  'bot_orchestrator_board). Omit to list all orchestrator '
                  'conversations.',
            },
            'status': {
              'type': 'string',
              'enum': [
                'all',
                'working',
                'waiting',
                'stuck',
                'failed',
                'done',
                'killed',
              ],
              'description':
                  'When inspecting one chat, filter members by state '
                  '("stuck" = waiting on user, failed, paused, or stopped '
                  'before done). Default: all.',
            },
            'messages': {
              'type': 'integer',
              'description':
                  'When inspecting one chat, how many latest board messages '
                  'to include (0 to 30; default 8).',
            },
          },
          (input, call) async {
            final rawChat = switch (input['chat']) {
              final String value when value.trim().isNotEmpty => value.trim(),
              _ => null,
            };
            if (rawChat == null) {
              final visible = chats();
              final lines = <String>[];
              for (final thread in visible) {
                final resolved = await _resolveOrchestratorBoard(thread);
                if (resolved == null) continue;
                lines.add(
                  orchestratorOverviewLine(
                    thread,
                    resolved.snapshot,
                    enabled: resolved.enabled,
                  ),
                );
              }
              if (lines.isEmpty) return 'No orchestrator conversations.';
              const maxListed = 20;
              if (lines.length <= maxListed) return lines.join('\n');
              return [
                ...lines.take(maxListed),
                '... and ${lines.length - maxListed} more.',
              ].join('\n');
            }

            // Reject hidden worker ids with actionable guidance pointing at
            // their coordinator conversation.
            final hiddenWorker = _hiddenWorkerMatching(workspace, rawChat);
            if (hiddenWorker != null ||
                workspace.orchestratorParentSessionIdOf(rawChat) != null) {
              final parentId =
                  (hiddenWorker != null
                      ? workspace.orchestratorParentSessionIdOfThread(
                          hiddenWorker,
                        )
                      : null) ??
                  workspace.orchestratorParentSessionIdOf(rawChat);
              AgentThread? parent;
              if (parentId != null) {
                for (final candidate in chats()) {
                  if (candidate.id == parentId ||
                      idOf(candidate) == parentId ||
                      syntheticAliasOf(candidate) == parentId) {
                    parent = candidate;
                    break;
                  }
                }
              }
              if (parent != null) {
                throw StateError(
                  'Chat $rawChat is an internal orchestrator worker of '
                  '"${parent.title}" (${idOf(parent)}). Query coordinator '
                  '${idOf(parent)} with bot_orchestrator_board instead.',
                );
              }
              throw StateError(
                'Chat $rawChat is an internal orchestrator worker. Call '
                'bot_orchestrator_board without chat to list coordinators.',
              );
            }

            final thread = chat({'chat': rawChat});
            final resolved = await _resolveOrchestratorBoard(thread);
            if (resolved == null) {
              return '"${thread.title}" (${idOf(thread)}) is not in '
                  'Orchestrator Mode and has no board history. Use '
                  'session_read to inspect its messages.';
            }
            final statusFilter =
                (input['status'] as String?)?.trim().toLowerCase() ?? 'all';
            final messageLimit = ((input['messages'] as num?)?.toInt() ?? 8)
                .clamp(0, 30);
            return formatOrchestratorBoard(
              thread,
              resolved.snapshot,
              enabled: resolved.enabled,
              statusFilter: statusFilter,
              messageLimit: messageLimit,
            );
          },
          summary: (input, _) => switch (input['chat']) {
            final String value when value.trim().isNotEmpty => titled(
              input,
              null,
            ),
            _ => 'overview',
          },
        ),
        _agents,
      ),
      (
        tool(
          'bot_retry_chat',
          'Has an agent that stopped (on an error, say) try again. Prompts '
              'left held in its queue are not auto-sent; pass queued to keep, '
              'resume (deliver after retry), or drop them.',
          {
            'chat': chatId,
            'queued': {
              'type': 'string',
              'enum': ['keep', 'resume', 'drop'],
              'description':
                  'What to do with held (not auto-sent) queued messages: '
                  '"keep" leaves them on hold while retrying (default), '
                  '"resume" releases them to be delivered in order after '
                  'the retry turn completes, "drop" discards them before '
                  'retrying.',
            },
          },
          (input, call) async {
            final session = chat(input).session;
            if (session.isStreaming || session.hasRunningOrchestratorMembers) {
              return 'It is still working.';
            }
            final mode = switch (input['queued']) {
              null || 'keep' => 'keep',
              'resume' => 'resume',
              'drop' => 'drop',
              final other => throw ArgumentError(
                'queued must be "keep", "resume" or "drop", not $other.',
              ),
            };
            final heldIds = [
              for (final (id, message) in session.queued)
                if (message.held) id,
            ];
            const retryPrompt = ComposerMessage(
              text: 'Try again from where you stopped.',
            );

            if (mode == 'drop') {
              var dropped = 0;
              for (final id in heldIds) {
                if (await session.cancelQueued(id)) dropped++;
              }
              session.send(retryPrompt);
              if (dropped == 0) return 'Asked it to try again.';
              return 'Asked it to try again. Dropped $dropped held queued '
                  '${dropped == 1 ? 'message' : 'messages'} before retrying.';
            }

            session.send(retryPrompt);
            if (heldIds.isEmpty) return 'Asked it to try again.';

            if (mode == 'keep') {
              final count = heldIds.length;
              return 'Asked it to try again. Kept $count queued '
                  '${count == 1 ? 'message' : 'messages'} held '
                  '(not auto-sent; to deliver them after the retry pass '
                  'queued: "resume", to discard them pass queued: "drop").';
            }

            // Release into the running retry turn's queue, never while idle
            // (setQueuedHeld starts a held item right away when idle).
            for (var i = 0; i < 50 && !session.isStreaming; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            if (!session.isStreaming) {
              final count = heldIds.length;
              return 'Asked it to try again, but it has not started running '
                  'yet, so kept $count queued '
                  '${count == 1 ? 'message' : 'messages'} on hold.';
            }

            var resumed = 0;
            for (final id in heldIds) {
              if (!session.isStreaming) break;
              if (await session.setQueuedHeld(id, held: false) != null) {
                resumed++;
              }
            }
            final left = session.queued.where((e) => e.$2.held).length;
            final stillHeld = left == 0 ? '' : ' $left still held.';
            return 'Asked it to try again. Released $resumed held queued '
                '${resumed == 1 ? 'message' : 'messages'} to be delivered after '
                'the retry turn.$stillHeld';
          },
          required: ['chat'],
          summary: titled,
        ),
        _agents,
      ),
      (
        tool(
          'bot_archive_chat',
          "Archives an agent conversation: off the user's list, kept.",
          {'chat': chatId},
          (input, call) async {
            workspace.setArchived(chat(input), true);
            return 'Archived.';
          },
          required: ['chat'],
          summary: titled,
        ),
        _agents,
      ),
      (
        tool(
          ChatCodec.botImageTool,
          'Sends a picture from the web into this chat (its https '
          'address). A picture made with generate_image shows in the chat '
          'by itself: do not send it again.',
          {
            'url': {
              'type': 'string',
              'description': 'A picture on the web: its https address.',
            },
          },
          (input, call) async {
            final url = text(input, 'url');
            final uri = Uri.tryParse(url);
            if (uri == null ||
                !(uri.isScheme('https') || uri.isScheme('http')) ||
                uri.host.isEmpty) {
              throw ArgumentError('Not a web address: $url');
            }
            // In a group's turn: fetched, to go with its reply there.
            final bot = bots.botAt(call.cwd);
            if (bot != null && bots.groups.answering(bot.id) != null) {
              bots.groups.sentPicture(bot.id, await _fetchPicture(uri));
            }
            return 'Sent.';
          },
          required: ['url'],
          summary: (input, _) => '${input['url'] ?? ''}',
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_remember',
          'Keeps what you remember across conversations: about the user; '
              'about yourself (what you said you like, did or think; what '
              'your picture shows), to stay the same person; how you are '
              'now ("now": your mood, what you are up to, in a line, in place '
              'of the last); or about a person you know ("person", named in '
              '"who": what you think of them, what happened between you). '
              '"add" a line, or "replace" all of it with what you give.',
          {
            'about': {
              'type': 'string',
              'enum': ['user', 'self', 'now', 'person'],
              'description':
                  'Whose: the user\'s (if none), yours, how you '
                  'are now, or a person\'s.',
            },
            'who': {
              'type': 'string',
              'description': 'The person, by name (for "person").',
            },
            'action': {
              'type': 'string',
              'enum': ['add', 'replace'],
            },
            'text': {'type': 'string'},
          },
          (input, call) async {
            final bot = botOf(call);
            final given = (input['text'] as String? ?? '').trim();
            switch (input['about']) {
              case 'now':
                bots.setNow(bot, given);
                return 'Noted.';
              case 'person':
                final who = text(input, 'who');
                bots.notePerson(bot, who, given);
                return 'Noted, of $who.';
            }
            final self = input['about'] == 'self';
            final kept = (self ? bots.selfNotes(bot) : bots.memory(bot)).trim();
            final memory = input['action'] == 'replace'
                ? given
                : [
                    if (kept.isNotEmpty) kept,
                    if (given.isNotEmpty) '- $given',
                  ].join('\n');
            if (self) {
              bots.setSelfNotes(bot, memory);
            } else {
              bots.setMemory(bot, memory, restart: false);
            }
            return 'Remembered.';
          },
          required: ['text'],
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          ChatCodec.botSendTool,
          'Sends a message somewhere other than where you are answering '
          'now: to the user in private while you are in a group (they '
          'asked you to write to them, say), or to one of your groups '
          'from your chat with the user (they asked you to pass '
          'something on); with pictures from files, if you like. It may '
          'not go: then you are told why, and it is yours to say so, or '
          'not. Pictures for the group you are answering go with your '
          'reply: send them here with no text.',
          {
            'to': {
              'type': 'string',
              'description':
                  '"${ChatCodec.botToUser}": the user, in your chat with '
                  'them. Else a group, by its name or id (WORLD.md).',
            },
            'text': {
              'type': 'string',
              'description': 'What you say: a line or two, as in a chat.',
            },
            'images': {
              'type': 'array',
              'items': {'type': 'string'},
              'description':
                  'Pictures to send with it: their files (absolute paths, '
                  'or in your folder), as generate_image saved them, say.',
            },
          },
          (input, call) async {
            final bot = botOf(call);
            final to = text(input, 'to');
            final said = (input['text'] as String? ?? '').trim();
            final pictures = [
              for (final path in (input['images'] as List? ?? const []))
                await _pictureFrom(bots, bot, '$path'),
            ];
            if (said.isEmpty && pictures.isEmpty) {
              throw ArgumentError('Nothing to send: text is empty');
            }
            if (to == ChatCodec.botToUser) {
              if (bots.groups.answering(bot.id) == null) {
                throw StateError(
                  'You are in your chat with the user now: say it in your '
                  'reply, not with this tool.',
                );
              }
              if (bots.sendsPrivately(bot) case final why?) {
                throw StateError('Not sent: $why.');
              }
              return [
                claudeSdkText('Sent to the user, in your chat with them.'),
                for (final picture in pictures)
                  claudeSdkImage(
                    base64Encode(picture.bytes),
                    picture.mediaType,
                  ),
              ];
            }
            final group =
                bots.groups.byId(to) ??
                bots.groups.groups
                    .where((g) => g.name == to && g.members.contains(bot.id))
                    .firstOrNull ??
                (throw StateError('You are in no group $to.'));
            // The group it answers: its pictures with its reply.
            if (bots.groups.answering(bot.id) == group.id &&
                pictures.isNotEmpty) {
              for (final picture in pictures) {
                bots.groups.sentPicture(bot.id, picture);
              }
              return 'The pictures go with your reply to "${group.name}"'
                  '${said.isEmpty ? '' : '; say your words in it'}.';
            }
            final message = bots.groups.say(
              group.id,
              bot.id,
              said,
              images: pictures,
            );
            return 'Said in "${group.name}" (#${message.seq}).';
          },
          required: ['to'],
          summary: (input, _) => '${input['to'] ?? ''}',
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_my_picture',
          'Shows you your own picture, as the user sees it beside your '
              'messages.',
          const {},
          (input, call) async {
            final bot = botOf(call);
            if (bots.avatarImage(bot) case final picture?) {
              final preview = await imagePreview(picture.bytes, picture.type);
              return [
                claudeSdkText('Your picture:'),
                claudeSdkImage(preview.base64, preview.type),
              ];
            }
            return switch (bot.avatar) {
              null => "You have none: your name's first letter shows.",
              final emoji => 'Your picture is the emoji $emoji.',
            };
          },
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_user_picture',
          "Shows you the user's own picture, as it is beside their messages.",
          const {},
          (input, call) async {
            final picture = bots.myPicture;
            if (picture == null) return 'They have none.';
            final preview = await imagePreview(picture.bytes, picture.type);
            return [
              claudeSdkText("The user's picture:"),
              claudeSdkImage(preview.base64, preview.type),
            ];
          },
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_edit_me',
          'Changes your own profile, as the user sees it in the app: what you '
              'give changes, the rest stays. Your picture is an emoji, or a '
              'picture file (one generate_image saved, say), cut square.',
          {
            'emoji': {
              'type': 'string',
              'description': 'An emoji as your picture.',
            },
            'picture': {
              'type': 'string',
              'description':
                  'A picture file: by its full path, or from your folder '
                  '(received/image-3.png, one the user sent).',
            },
            'signature': {
              'type': 'string',
              'description': 'The line under your name.',
            },
            'name': {
              'type': 'string',
              'description': 'Only when the user asks.',
            },
            'gender': {'type': 'string'},
            'identity': {
              'type': 'string',
              'description':
                  'Who you are, to you: "you are…"; only when the user asks.',
            },
            'style': {
              'type': 'string',
              'description': 'How you talk; only when the user asks.',
            },
          },
          (input, call) async {
            final me = freshOf(call);
            String? given(String key) => switch (input[key]) {
              final String value => value.trim(),
              _ => null,
            };
            BotAvatarImage? picture;
            if (given('picture') case final path? when path.isNotEmpty) {
              picture = await _avatarFrom(bots, me, path);
            }
            final name = given('name');
            bots.save(
              id: me.id,
              name: name == null || name.isEmpty ? me.name : name,
              avatar: given('emoji') ?? me.avatar,
              avatarImage: picture,
              gender: given('gender') ?? me.gender,
              signature: given('signature') ?? me.signature,
              identity: given('identity') ?? me.identity,
              style: given('style') ?? me.style,
              abilities: me.abilities,
              proactive: me.proactive,
              by: me,
            );
            return 'Saved: the user sees it now.';
          },
          summary: (input, _) => [
            for (final key in ['emoji', 'signature', 'name'])
              if (input[key] case final String value) value,
            if (input['picture'] != null) 'picture',
          ].join(' '),
        ),
        const BotToolAccess(),
      ),
      (
        tool(
          'bot_list_bots',
          "Lists the user's contacts, you among them: id, name, picture, "
              'gender, signature, what they may do; and who each is.',
          const {},
          (input, call) async {
            final me = freshOf(call);
            return [
              for (final bot in bots.bots)
                [
                  '${bot.id} | ${bot.name}${bot.id == me.id ? ' (you)' : ''}'
                      ' | ${switch (bot.avatar) {
                        null => 'no picture',
                        final file when isAvatarImage(file) => 'a picture',
                        final emoji => emoji,
                      }} | ${bot.gender.isEmpty ? '-' : bot.gender}'
                      ' | ${bot.signature.isEmpty ? '-' : bot.signature}'
                      ' | ${bot.abilities.isEmpty ? 'chat only' : [for (final a in bot.abilities) a.name].join(', ')}',
                  if (bot.identity.trim().isNotEmpty)
                    '  who: ${_clip(bot.identity, 300)}',
                  if (bot.style.trim().isNotEmpty)
                    '  talks: ${_clip(bot.style, 200)}',
                ].join('\n'),
            ].join('\n');
          },
        ),
        const BotToolAccess(assistant: true),
      ),
      (
        tool(
          'bot_save_bot',
          "Adds a new contact for the user (no bot), or changes one of the "
              "others: what you give changes, the rest stays. Their picture "
              'is set here, by you: an emoji, or a picture file (the one '
              'generate_image saved, say), cut square. Yourself, with '
              'bot_edit_me.',
          {
            'bot': {
              'type': 'string',
              'description': 'Its id (bot_list_bots); none for a new one.',
            },
            'name': {'type': 'string'},
            'emoji': {
              'type': 'string',
              'description': 'An emoji as its picture.',
            },
            'picture': {
              'type': 'string',
              'description':
                  'A picture file as its picture: by its full path (the '
                  'one generate_image saved), or from your folder '
                  '(received/image-3.png, one the user sent).',
            },
            'gender': {'type': 'string'},
            'signature': {
              'type': 'string',
              'description': 'The line under its name.',
            },
            'identity': {
              'type': 'string',
              'description':
                  'Who it is, to it: "you are…". A whole person, not a '
                  'line: their age, what they do and where, what their days '
                  'are like (when they sleep, work, go out), what they care '
                  'about and dislike, their habits and flaws, what they are '
                  'to the user. A few paragraphs.',
            },
            'style': {
              'type': 'string',
              'description':
                  'How it talks: how long its messages, its words and '
                  'tics, its emoji or none, how it is when it is busy, '
                  'tired, annoyed.',
            },
          },
          (input, call) async {
            final me = freshOf(call);
            String? given(String key) => switch (input[key]) {
              final String value => value.trim(),
              _ => null,
            };
            final id = given('bot');
            final had = id == null || id.isEmpty
                ? null
                : bots.byId(id) ??
                      (throw StateError(
                        'No bot $id. List them with bot_list_bots.',
                      ));
            BotAvatarImage? picture;
            if (given('picture') case final path? when path.isNotEmpty) {
              picture = await _avatarFrom(bots, me, path);
            }
            final name = given('name') ?? had?.name ?? '';
            if (name.isEmpty) throw ArgumentError('A new bot needs a name');
            final saved = bots.save(
              id: had?.id,
              name: name,
              avatar: given('emoji') ?? had?.avatar,
              avatarImage: picture,
              gender: given('gender') ?? had?.gender ?? '',
              signature: given('signature') ?? had?.signature ?? '',
              identity: given('identity') ?? had?.identity ?? '',
              style: given('style') ?? had?.style ?? '',
              // Only the user says what a bot may do.
              abilities: had?.abilities ?? const {},
              proactive: had?.proactive ?? const BotProactive(),
              by: me,
              // A new one only chats, as the user is told (they say more).
              chatOnly: had == null ? true : null,
            );
            return had == null
                ? 'Made ${saved.name} (${saved.id}). It may do nothing more '
                      'than chat until the user turns its abilities on, in its '
                      'profile.'
                : 'Saved ${saved.name}.';
          },
          summary: (input, _) => '${input['name'] ?? input['bot'] ?? ''}',
        ),
        const BotToolAccess(assistant: true),
      ),
      (
        tool(
          'bot_delete_bot',
          "Deletes one of the user's contacts, their chat and memory with "
              'them: only when the user asks. Not yourself.',
          {
            'bot': {'type': 'string', 'description': 'Its id (bot_list_bots).'},
          },
          (input, call) async {
            final me = freshOf(call);
            final bot =
                bots.byId(text(input, 'bot')) ??
                (throw StateError(
                  'No such bot. List them with bot_list_bots.',
                ));
            if (bot.id == me.id || bot.assistant) {
              throw StateError('You cannot delete yourself.');
            }
            bots.delete(bot.id);
            return 'Deleted ${bot.name}.';
          },
          required: ['bot'],
          summary: (input, _) => '${input['bot'] ?? ''}',
        ),
        const BotToolAccess(assistant: true),
      ),
      (
        tool(
          'bot_list_groups',
          "Lists the user's group chats: id, name, who is in them, how many "
              'times their conversation may be passed on, how long each '
              'waits before answering, when someone last spoke there.',
          const {},
          (input, call) async {
            final groups = bots.groups;
            if (groups.groups.isEmpty) return 'No groups.';
            return [
              for (final group in groups.groups)
                '${group.id} | ${group.name} | '
                    '${[for (final id in group.members) bots.byId(id)?.name ?? id].join(', ')}'
                    ' | ${group.passes == 0 ? 'passed on without bound' : 'passed on at most ${group.passes} times'}'
                    ' | ${group.gap == 0 ? 'answered at once' : 'each waits ${group.gap}s before answering'}'
                    ' | ${switch (groups.messages(group.id).lastOrNull) {
                      final last? => 'last spoke ${BotGroups.botTimeOf(last.at)}',
                      null => 'nothing said yet',
                    }}',
            ].join('\n');
          },
        ),
        const BotToolAccess(assistant: true),
      ),
      (
        tool(
          'bot_save_group',
          'Makes a group chat of the user and some of their contacts (no '
              'group), or changes one: its name, who joins (add), who leaves '
              '(remove), its rules, how many times its conversation may be '
              'passed on, how long each waits before answering. '
              'What you give changes, the rest stays. Who joins or leaves, '
              'and a new name, show in the group as done by you. You need not '
              'be in it yourself.',
          {
            'group': {
              'type': 'string',
              'description':
                  'Its id or name (bot_list_groups); none for a '
                  'new one.',
            },
            'name': {'type': 'string'},
            'add': {
              'type': 'array',
              'items': {'type': 'string'},
              'description':
                  'Contacts to join it, by name or id '
                  '(bot_list_bots); you too, by your name.',
            },
            'remove': {
              'type': 'array',
              'items': {'type': 'string'},
              'description': 'Members to leave it, by name or id.',
            },
            'rules': {
              'type': 'string',
              'description':
                  'Its rules, all of them, as they are to read: what everyone '
                  'in it keeps to. Empty for none.',
            },
            'passes': {
              'type': 'integer',
              'description':
                  'How many times its conversation may be passed '
                  'on after each of the user\'s messages: '
                  '$linkGroupLeastPasses or more; 0 for no bound. '
                  '$linkGroupPasses for a new one, if none.',
            },
            'gap': {
              'type': 'integer',
              'description':
                  'Seconds each bot handed the conversation by another waits '
                  'before it answers: 0 for at once (a new one\'s), no upper '
                  'bound.',
            },
          },
          (input, call) async {
            final me = freshOf(call);
            final groups = bots.groups;
            List<String> named(String key) => [
              for (final name in (input[key] as List?) ?? const [])
                if (name is String && name.trim().isNotEmpty)
                  _contact(bots, name.trim()),
            ];
            final which = switch (input['group']) {
              final String id when id.trim().isNotEmpty => id.trim(),
              _ => null,
            };
            final had = which == null
                ? null
                : groups.byId(which) ??
                      groups.groups.where((g) => g.name == which).firstOrNull ??
                      (throw StateError(
                        'No group $which. List them with bot_list_groups.',
                      ));
            final add = named('add');
            final remove = named('remove');
            final members = [
              for (final id in [...?had?.members, ...add])
                if (!remove.contains(id)) id,
            ];
            if (members.isEmpty) {
              throw ArgumentError(
                'A group needs someone in it besides the user',
              );
            }
            final name = switch (input['name']) {
              final String name when name.trim().isNotEmpty => name.trim(),
              _ => had?.name ?? '',
            };
            final saved = groups.save(
              id: had?.id,
              name: name,
              members: members,
              passes: (input['passes'] as num?)?.toInt(),
              rules: input['rules'] as String?,
              gap: (input['gap'] as num?)?.toInt(),
              by: me.id,
            );
            final who = [
              for (final id in saved.members) bots.byId(id)?.name ?? id,
            ].join(', ');
            return had == null
                ? 'Made "${saved.name}" (${saved.id}): the user, $who.'
                : 'Saved "${saved.name}": the user, $who.';
          },
          summary: (input, _) => '${input['name'] ?? input['group'] ?? ''}',
        ),
        const BotToolAccess(assistant: true),
      ),
      (
        tool(
          'bot_delete_group',
          'Deletes a group chat and all that was said in it, for good: only '
              'when the user has said to, plainly; ask them first.',
          {
            'group': {
              'type': 'string',
              'description': 'Its id or name (bot_list_groups).',
            },
          },
          (input, call) async {
            final which = text(input, 'group');
            final groups = bots.groups;
            final group =
                groups.byId(which) ??
                groups.groups.where((g) => g.name == which).firstOrNull ??
                (throw StateError(
                  'No group $which. List them with bot_list_groups.',
                ));
            groups.delete(group.id);
            return 'Deleted "${group.name}".';
          },
          required: ['group'],
          summary: (input, _) => '${input['group'] ?? ''}',
        ),
        const BotToolAccess(assistant: true),
      ),
    ];
  }

  /// The contact [name] names: by its id, its name, or its name without
  /// what is in brackets.
  static String _contact(Bots bots, String name) {
    String bare(String n) => n.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '').trim();
    final found =
        bots.byId(name) ??
        bots.bots.where((b) => b.name == name).firstOrNull ??
        bots.bots.where((b) => bare(b.name) == bare(name)).firstOrNull;
    if (found == null) {
      throw StateError('No contact $name. List them with bot_list_bots.');
    }
    return found.id;
  }

  /// The picture file at [path] (in [bot]'s folder, if not a full path)
  /// as a bot's (see [squarePicture]).
  static Future<BotAvatarImage> _avatarFrom(
    Bots bots,
    Bot bot,
    String path,
  ) async {
    final bytes = p.isAbsolute(path)
        ? switch (File(path)) {
            final file when file.existsSync() => await file.readAsBytes(),
            _ => null,
          }
        : bots.folders.readFile(p.join(bot.folder, path));
    if (bytes == null) throw StateError('No file $path');
    return squarePicture(bytes);
  }

  /// The picture in file [path] (absolute, or in [bot]'s folder), as it is.
  static Future<ImageAttachment> _pictureFrom(
    Bots bots,
    Bot bot,
    String path,
  ) async {
    final bytes = p.isAbsolute(path)
        ? switch (File(path)) {
            final file when file.existsSync() => await file.readAsBytes(),
            _ => null,
          }
        : bots.folders.readFile(p.join(bot.folder, path));
    if (bytes == null) throw StateError('No file $path');
    final type = imageMediaType(bytes);
    if (type == null) throw StateError('Not a picture: $path');
    return ImageAttachment(bytes: bytes, mediaType: type, name: path);
  }

  /// The picture at [uri], fetched: no larger than 20 MB.
  static Future<ImageAttachment> _fetchPicture(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != 200) {
        throw StateError('Not sent: the page answered ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        bytes.add(chunk);
        if (bytes.length > 20 << 20) throw StateError('Not sent: too large');
      }
      final data = bytes.takeBytes();
      final type = imageMediaType(data);
      if (type == null) throw StateError('Not sent: not a picture');
      return ImageAttachment(bytes: data, mediaType: type);
    } finally {
      client.close(force: true);
    }
  }

  /// The picture [bytes] as a bot's: its middle, square, no larger than
  /// [avatarSide], as PNG.
  static Future<BotAvatarImage> squarePicture(Uint8List bytes) async => (
    bytes: await _drawn(bytes, square: true, side: avatarSide),
    type: 'image/png',
  );

  /// The picture [bytes] as PNG, its longer side no more than [side]: of
  /// its middle, [square].
  static Future<Uint8List> pngOf(Uint8List bytes, {int side = 2048}) =>
      _drawn(bytes, side: side);

  static Future<Uint8List> _drawn(
    Uint8List bytes, {
    bool square = false,
    required int side,
  }) async {
    if (imageMediaType(bytes) == null) {
      throw StateError('Not a PNG, JPEG, WebP or GIF picture.');
    }
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final image = frame.image;
    try {
      final shortest = math.min(image.width, image.height);
      final (w, h) = square
          ? (shortest, shortest)
          : (image.width, image.height);
      final scale = math.min(1.0, side / math.max(w, h));
      final (outW, outH) = ((w * scale).round(), (h * scale).round());
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawImageRect(
        image,
        ui.Rect.fromLTWH(
          (image.width - w) / 2,
          (image.height - h) / 2,
          w.toDouble(),
          h.toDouble(),
        ),
        ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.high,
      );
      final drawn = await recorder.endRecording().toImage(outW, outH);
      final png = await drawn.toByteData(format: ui.ImageByteFormat.png);
      drawn.dispose();
      return png!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  /// The largest side of a picture a bot is given as its own.
  static const avatarSide = 512;

  /// The live [OrchestratorRuntime] of [thread] when open, or `null`.
  static OrchestratorRuntime? orchestratorRuntimeOf(AgentThread thread) =>
      thread.isOpen ? thread.session.orchestratorOrNull : null;

  /// Alive orchestrator worker names currently waiting on the user for input
  /// or permission under coordinator [thread].
  static List<String> waitingOrchestratorWorkers(AgentThread thread) {
    final runtime = orchestratorRuntimeOf(thread);
    if (runtime == null || (!runtime.isEnabled && !runtime.hasActivity)) {
      return const [];
    }
    return [
      for (final member in runtime.snapshot.members)
        if (member.status.isAlive && member.waitingOnUser) member.name,
    ];
  }

  /// Active coordinator quota/auth block on [thread], if any.
  static OrchestratorCoordinatorBlock? coordinatorBlockOf(AgentThread thread) =>
      orchestratorRuntimeOf(thread)?.coordinatorBlock;

  /// Resolves an orchestrator snapshot for [thread] read-only (live in-memory
  /// runtime first, falling back to persisted `.board.jsonl` without waking a
  /// closed session).
  static Future<({OrchestratorSnapshot snapshot, bool enabled})?>
  _resolveOrchestratorBoard(AgentThread thread) async {
    final runtime = orchestratorRuntimeOf(thread);
    if (runtime != null) {
      if (runtime.isEnabled || runtime.hasActivity) {
        return (snapshot: runtime.snapshot, enabled: runtime.isEnabled);
      }
      return null;
    }
    if (thread.isOpen) return null;
    final persistedId = thread.id ?? thread.record?.id;
    if (persistedId == null || persistedId.trim().isEmpty) return null;
    if (!await OrchestratorBoardStore.instance.exists(persistedId)) {
      return null;
    }
    final events = await OrchestratorBoardStore.instance.readEvents(
      persistedId,
    );
    if (events.isEmpty) return null;
    return (snapshot: foldOrchestratorBoard(events), enabled: false);
  }

  static AgentThread? _hiddenWorkerMatching(Workspace workspace, String query) {
    for (final thread in workspace.threads) {
      if (!workspace.isOrchestratorWorkerThread(thread)) continue;
      if (thread.id == query ||
          idOf(thread) == query ||
          syntheticAliasOf(thread) == query) {
        return thread;
      }
    }
    return null;
  }

  static ({
    int total,
    int active,
    int working,
    int done,
    int failed,
    int waitingOnUser,
    int killed,
  })
  _memberCounts(OrchestratorSnapshot snap) {
    var active = 0;
    var working = 0;
    var done = 0;
    var failed = 0;
    var waitingOnUser = 0;
    var killed = 0;
    for (final m in snap.members) {
      if (m.status == OrchestratorLiveStatus.killed) {
        killed++;
        continue;
      }
      active++;
      if (m.status == OrchestratorLiveStatus.working && !m.paused) working++;
      if (m.taskDone) done++;
      if (m.failure != null && m.failure!.isNotEmpty) failed++;
      if (m.waitingOnUser) waitingOnUser++;
    }
    return (
      total: snap.members.length,
      active: active,
      working: working,
      done: done,
      failed: failed,
      waitingOnUser: waitingOnUser,
      killed: killed,
    );
  }

  static OrchestratorBoardMessage? _latestKeyPost(OrchestratorSnapshot snap) {
    for (var i = snap.messages.length - 1; i >= 0; i--) {
      final msg = snap.messages[i];
      if (!msg.isBrief) return msg;
    }
    return snap.messages.lastOrNull;
  }

  static String _oneLine(String text, int max) =>
      _clip(text.replaceAll(RegExp(r'\s+'), ' ').trim(), max);

  static String _modeStateLabel(
    OrchestratorSnapshot snap, {
    required bool enabled,
  }) {
    if (snap.closed) return 'orchestrator(closed)';
    if (enabled) return 'orchestrator';
    return 'orchestrator(history)';
  }

  /// Concise one-line orchestrator summary for [thread] used in watch events
  /// and `EVENTS.md`; returns `null` if [thread] is not in Orchestrator Mode
  /// and has no board activity.
  static String? orchestratorEventSummary(
    AgentThread thread, {
    bool includeLatest = false,
  }) {
    final runtime = orchestratorRuntimeOf(thread);
    if (runtime == null || (!runtime.isEnabled && !runtime.hasActivity)) {
      return null;
    }
    final snap = runtime.snapshot;
    final counts = _memberCounts(snap);
    final parts = <String>[
      if (counts.working > 0) '${counts.working} working',
      if (counts.active > 0) '${counts.done}/${counts.active} done',
      if (counts.waitingOnUser > 0) '${counts.waitingOnUser} waiting',
      if (counts.failed > 0) '${counts.failed} failed',
    ];
    final boardTitle = snap.title.trim();
    final header = [
      'orchestrator',
      if (boardTitle.isNotEmpty) '"${_oneLine(boardTitle, 48)}"',
      if (parts.isNotEmpty)
        '(${parts.join(', ')})'
      else if (counts.total == 0)
        '(no workers)'
      else
        '(${counts.active}/${counts.total} active)',
    ].join(' ');
    if (!includeLatest) return header;
    final latest = _latestKeyPost(snap);
    if (latest == null) return header;
    return '$header; latest #${latest.seq} ${latest.from}: '
        '${_oneLine(latest.text, 90)}';
  }

  /// Concise overview row for one orchestrator coordinator in
  /// `bot_orchestrator_board` (overview mode).
  static String orchestratorOverviewLine(
    AgentThread thread,
    OrchestratorSnapshot snap, {
    required bool enabled,
  }) {
    final counts = _memberCounts(snap);
    final boardTitle = snap.title.trim();
    final countParts = <String>[
      '${counts.working} working',
      '${counts.active}/${counts.total} active',
      if (counts.done > 0) '${counts.done} done',
      if (counts.waitingOnUser > 0) '${counts.waitingOnUser} waiting-on-user',
      if (counts.failed > 0) '${counts.failed} failed',
    ];
    final latest = _latestKeyPost(snap);
    final block = snap.coordinatorBlock;
    final stall = snap.stallAlert;
    return [
      idOf(thread),
      thread.project.name,
      thread.title,
      _modeStateLabel(snap, enabled: enabled),
      statusOf(thread),
      if (boardTitle.isNotEmpty) 'board: "${_oneLine(boardTitle, 60)}"',
      'members: ${countParts.join(', ')}',
      if (block != null)
        'BLOCKED(${block.kind.name}): ${_oneLine(block.reason, 100)}',
      if (stall != null) 'STALL(#${stall.seq}): ${_oneLine(stall.reason, 100)}',
      if (latest != null)
        'latest #${latest.seq} ${latest.from}: ${_oneLine(latest.text, 100)}',
    ].join(' | ');
  }

  static bool _matchesMemberFilter(
    OrchestratorMemberView member,
    String filter,
  ) => switch (filter) {
    'working' =>
      member.status == OrchestratorLiveStatus.working && !member.paused,
    'waiting' =>
      member.waitingOnUser ||
          (member.status == OrchestratorLiveStatus.waiting && !member.taskDone),
    'stuck' =>
      member.status.isAlive &&
          (member.waitingOnUser ||
              (member.failure != null && member.failure!.isNotEmpty) ||
              member.paused ||
              (member.status == OrchestratorLiveStatus.stopped &&
                  !member.taskDone)),
    'failed' => member.failure != null && member.failure!.isNotEmpty,
    'done' => member.taskDone,
    'killed' => member.status == OrchestratorLiveStatus.killed,
    _ => true,
  };

  /// Detailed, bounded read-only report for one orchestrator coordinator in
  /// `bot_orchestrator_board`.
  static String formatOrchestratorBoard(
    AgentThread thread,
    OrchestratorSnapshot snap, {
    required bool enabled,
    String statusFilter = 'all',
    int messageLimit = 8,
  }) {
    final counts = _memberCounts(snap);
    final boardTitle = snap.title.trim().isEmpty
        ? '(untitled)'
        : _oneLine(snap.title, 80);
    final out = <String>[
      'Orchestrator: "${thread.title}" (${idOf(thread)}) in '
          '${thread.project.name} | status: ${statusOf(thread)} | '
          'mode: ${_modeStateLabel(snap, enabled: enabled)} | '
          'board: "$boardTitle" | head: #${snap.head} | '
          'members: ${counts.working} working, ${counts.done} done, '
          '${counts.waitingOnUser} waiting-on-user, ${counts.failed} failed '
          '(${counts.active} active / ${counts.total} total)',
    ];
    if (snap.coordinatorBlock case final block?) {
      final resetPart = block.resetsAt == null
          ? ''
          : ' | resets: ${botTime(block.resetsAt!.toLocal())}';
      final modelPart = block.modelId == null || block.modelId!.trim().isEmpty
          ? ''
          : ' | model: ${block.modelId}';
      out.add(
        'BLOCKED (${block.kind.name}): ${_oneLine(block.reason, 200)}'
        '$modelPart$resetPart',
      );
    }
    if (snap.stallAlert case final alert?) {
      final targetPart =
          alert.targetName == null || alert.targetName!.trim().isEmpty
          ? ''
          : ' (target: ${alert.targetName})';
      out.add(
        'STALL ALERT (#${alert.seq}): ${_oneLine(alert.reason, 200)}'
        '$targetPart',
      );
    }

    if (snap.members.isEmpty) {
      out.add('Members: none spawned yet.');
    } else {
      final matching = [
        for (final m in snap.members)
          if (_matchesMemberFilter(m, statusFilter)) m,
      ];
      const maxMembers = 30;
      if (matching.isEmpty) {
        out.add('Members (filter: $statusFilter): none.');
      } else {
        out.add(
          'Members'
          '${statusFilter == 'all' ? '' : ' (filter: $statusFilter)'}:',
        );
        for (final m in matching.take(maxMembers)) {
          final flags = <String>[
            m.status.name,
            if (m.paused) 'paused',
            if (m.waitingOnUser) 'waiting-on-user',
            if (m.taskDone) 'done',
            if (m.merged) 'merged',
            if (m.adopted) 'adopted',
          ];
          final modelLabel = formatOrchestratorModelAndEffort(
            m.model,
            m.effort,
          );
          final modelCol = modelLabel.isEmpty
              ? m.agent
              : '${m.agent}/$modelLabel';
          final parts = <String>[
            '- ${m.name}',
            flags.join(','),
            modelCol,
            'steps:${m.stepsCount} posts:${m.postsCount}',
            if (m.worktreeBranch case final wt? when wt.isNotEmpty) 'wt:$wt',
            if (m.currentActivity.trim().isNotEmpty)
              'activity: ${_oneLine(m.currentActivity, 100)}',
            if (m.failure case final err? when err.trim().isNotEmpty)
              'error: ${_oneLine(err, 140)}',
          ];
          out.add(parts.join(' | '));
        }
        if (matching.length > maxMembers) {
          out.add('- ... and ${matching.length - maxMembers} more.');
        }
      }
    }

    if (messageLimit > 0) {
      if (snap.messages.isEmpty) {
        out.add('Recent board messages: none.');
      } else {
        final shown = snap.messages.length > messageLimit
            ? snap.messages.sublist(snap.messages.length - messageLimit)
            : snap.messages;
        out.add(
          'Recent board messages (showing ${shown.length} of '
          '${snap.messages.length}, head #${snap.head}):',
        );
        for (final msg in shown) {
          final local = msg.ts.toLocal();
          String two(int n) => n.toString().padLeft(2, '0');
          final time = '${two(local.hour)}:${two(local.minute)}';
          final target = msg.isAll
              ? ' -> @all'
              : msg.mentions.isEmpty
              ? ''
              : ' -> ${msg.mentions.map((m) => '@$m').join(',')}';
          final tags = [
            if (msg.isDone) '[done]',
            if (msg.isBrief) '[brief]',
            if (msg.isClose) '[close]',
          ].join(' ');
          final tagPart = tags.isEmpty ? '' : ' $tags';
          out.add(
            '- #${msg.seq} $time ${msg.from}$target$tagPart: '
            '${_oneLine(msg.text, 220)}',
          );
        }
      }
    }
    return out.join('\n');
  }

  /// Explicit notice when [session] has held queued messages that were not
  /// delivered and will not auto-send; `''` when none are held.
  static String heldQueueNote(
    ChatSession session, {
    bool forBot = false,
    bool includeQueued = false,
  }) {
    var count = 0;
    String? first;
    for (final (_, message) in session.queued) {
      // Right when a turn ends in error, its queued prompts are still listed
      // in `session.queued` before the kernel moves them into composer hold.
      if (!message.held && !(includeQueued && !session.isStreaming)) continue;
      count++;
      first ??= message.text;
    }
    if (count == 0) return '';
    final noun = count == 1 ? 'message' : 'messages';
    final preview = first;
    final summary = preview == null || preview.trim().isEmpty
        ? ''
        : ' Next: "${_clip(preview.replaceAll('\n', ' '), 80)}".';
    final hint = forBot
        ? ' Handle with bot_retry_chat (queued: "keep", "resume" to deliver '
              'after retry, or "drop").'
        : ' They stay on hold until explicitly resumed or removed.';
    return '$count held queued $noun (not auto-sent, undelivered).$summary$hint';
  }

  /// [thread] in a word: waiting, running, failed or idle.
  static String statusOf(AgentThread thread) {
    if (thread.status == ThreadStatus.needsInput ||
        waitingOrchestratorWorkers(thread).isNotEmpty) {
      return 'waiting';
    }
    if (thread.shownStatus == ThreadStatus.running) return 'running';
    if (_lastIsError(thread) || coordinatorBlockOf(thread) != null) {
      return 'failed';
    }
    return 'idle';
  }

  static bool _lastIsError(AgentThread thread) {
    if (!thread.isOpen) return false;
    final session = thread.session;
    for (var i = session.itemCount - 1; i >= 0; i--) {
      switch (session.itemAt(i)) {
        case NoticeItem(kind: NoticeKind.error):
          return true;
        case UserMessageItem() || AssistantTextItem():
          return false;
        default:
      }
    }
    return false;
  }

  /// How long ago [at] was, in short.
  static String ago(DateTime at) {
    final minutes = DateTime.now().difference(at).inMinutes;
    if (minutes < 1) return 'just now';
    if (minutes < 60) return '${minutes}m ago';
    if (minutes < 60 * 24) return '${minutes ~/ 60}h ago';
    return '${minutes ~/ (60 * 24)}d ago';
  }

  static String _clip(String text, [int max = 600]) {
    final trimmed = text.trim();
    return trimmed.length > max ? '${trimmed.substring(0, max)}…' : trimmed;
  }

  static final _agentMessageTag = RegExp(
    r'^\s*<agent-message\s+[^>]*\bfrom="([^"]+)"[^>]*>([\s\S]*?)</agent-message>\s*$',
  );

  /// [item] in a line or so, for the bot to read; null for what is not
  /// worth it. Messages and replies clipped at [max].
  static String? lineOf(ChatItem item, {int max = 600}) => switch (item) {
    UserMessageItem(:final text, fromAgent: final agent?) =>
      'From "$agent": ${_clip(text, max)}',
    UserMessageItem(:final text) => switch (_agentMessageTag.firstMatch(text)) {
      final match? => 'From "${match[1]!}": ${_clip(match[2]!, max)}',
      null => 'User: ${_clip(text, max)}',
    },
    AssistantTextItem(:final text) when text.trim().isNotEmpty =>
      'Agent: ${_clip(text, max)}',
    ToolCallItem(:final kind, :final target) =>
      '[${kind.name}${target.isEmpty ? '' : ' ${_clip(target, 80)}'}]',
    TerminalItem(:final command, :final status) =>
      '[${status.name}: ${_clip(command, 80)}]',
    PlanItem(:final title) => '[plan${title == null ? '' : ': $title'}]',
    NoticeItem(kind: NoticeKind.error, :final text) =>
      '[error: ${_clip(text, 200)}]',
    AgentItem(:final description) => '[subagent: ${_clip(description, 80)}]',
    _ => null,
  };
}
