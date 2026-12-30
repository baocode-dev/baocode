import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/blob.dart';

import '../chat/chat_models.dart';
import '../chat/reply_suggestions.dart';
import '../chat/session_links.dart' show isSessionTool, sessionIdsOf;

/// The history's items as JSON, for the phones paired with the desktop
/// (see `package:bao_link`). The phone has this file as it is (its
/// lib/link/chat_codec.dart), over its copy of chat_models.dart.
abstract final class ChatCodec {
  /// What a tool's or a command's output keeps, at most: the phone shows it
  /// on demand, and a build's log would weigh on every update.
  static const maxOutput = 64 * 1024;

  // --- Bots ------------------------------------------------------------------

  /// The tag the app's messages to a bot are wrapped in: what happened to
  /// the user's agents, for it to tell of. Not the user's words: shown as
  /// a note.
  static const botEventTag = 'bao-event';

  /// The bot's tool that sends a picture: a file's, which it answers with
  /// (the item's images), or one on the web (its input's `url`).
  static const botImageTool = 'bot_send_image';

  /// The bots' tool to send a message where they are not answering: to
  /// the user in private ([botToUser]), or to a group.
  static const botSendTool = 'bot_send';
  static const botToUser = 'private';

  /// What [item] sent the user in private, if it is a bot's message so
  /// ([botSendTool]), sent: its words; empty for pictures alone (in its
  /// images).
  static String? botSentToUser(ChatItem item) => switch (item) {
    ToolCallItem(
      tool: botSendTool,
      :final input,
      :final images,
      status: ToolStatus.succeeded,
    )
        when input['to'] == botToUser =>
      switch (input['text']) {
        final String text when text.trim().isNotEmpty => text.trim(),
        // Pictures alone.
        _ when images.isNotEmpty => '',
        _ => null,
      },
    _ => null,
  };

  /// The tag a bot wraps each message of its reply in: what it says to the
  /// user. What it writes outside them is not for the user.
  static const botSayTag = 'bot_say';

  /// The tag a bot wraps narration in: what it does or what goes on, told
  /// beside its messages, not said to the user.
  static const botNarrateTag = 'bot_narrate';

  /// The tag a bot wraps one of the user's agents' ids in, to show it in
  /// its chat as a card that opens it.
  static const botCardTag = 'bot_show_chat';

  /// The tag a bot that has a group's conversation wraps the name of the
  /// one it passes it to in.
  static const botNextTag = 'bot_next';

  /// Whom a bot's reply [text] passes a group's conversation to
  /// ([botNextTag]): the last it names, if it does.
  static String? botNext(String text) => switch (RegExp(
    '<$botNextTag>(.*?)</$botNextTag>',
    dotAll: true,
  ).allMatches(text).lastOrNull?[1]?.trim()) {
    final name? when name.isNotEmpty => name,
    _ => null,
  };

  /// The tag a bot wraps each of what the user might say next in, at the
  /// end of its reply, when they turned that on: a tap away from sent.
  static const botSuggestTag = 'bot_suggest';

  /// What the app told a bot in [item], if it is such a note.
  static String? botEvent(UserMessageItem item) {
    // The pictures that came with it referred to after it, if they are.
    final text = item.text.replaceAll(imageReferencePattern, '').trim();
    const open = '<$botEventTag>', close = '</$botEventTag>';
    if (!text.startsWith(open) || !text.endsWith(close)) return null;
    return text.substring(open.length, text.length - close.length).trim();
  }

  /// The group chat a note of the app's to a bot ([botEvent]) is from: its
  /// first line `[group <id>] …`. None for one of its own chat's.
  static String? botGroupOf(UserMessageItem item) => switch (botEvent(item)) {
    final event? => _botGroup.firstMatch(event)?.group(1),
    null => null,
  };

  static final _botGroup = RegExp(r'^\[group ([\w-]+)\]');

  /// The first line of a note of the app's to a bot from [group]'s chat.
  static String botGroupLine(String group) => '[group $group]';

  /// Where each of a bot's conversation's [items] is: its group chats' ids
  /// for those of a turn of theirs (from a note of a group's, till a
  /// message of the user's or a note of its own chat's), null for its own
  /// chat's. One bot, one conversation: what it says goes where the last
  /// it heard came from.
  static List<String?> botPlaces(Iterable<ChatItem> items) {
    String? place;
    return [
      for (final item in items)
        if (item is UserMessageItem)
          place = botGroupOf(item)
        // Sent the user from a group's turn: theirs.
        else if (botSentToUser(item) != null)
          null
        else
          place,
    ];
  }

  /// [text] (a message of the user's to a bot) without the app's notes
  /// in it: taken up with one, the two are one message.
  static String withoutBotEvents(String text) =>
      text.replaceAll(_botEvents, '').trim();

  static final _botEvents = RegExp(
    '<$botEventTag>.*?</$botEventTag>',
    dotAll: true,
  );

  /// The messages a bot's reply [text] has, in order: each `<bot_say>`'s,
  /// once closed (one still being written shows when it is whole), as
  /// they show ([withoutVoiceCues]).
  static List<String> botSays(String text) => [
    for (final (tag, said) in botParts(text))
      if (tag == botSayTag)
        if (withoutVoiceCues(said) case final shown when shown.isNotEmpty)
          shown,
  ];

  /// How a bot's words sound, where it said: `[whispers]`, `[laughs]`, in
  /// its messages and narration. For them read aloud; not shown.
  static final voiceCue = RegExp(r"\[[a-z][a-z ,'-]{0,30}\]");

  /// [text] (a bot's message, its narration) as it shows: without its
  /// [voiceCue]s.
  static String withoutVoiceCues(String text) => text
      .replaceAll(voiceCue, '')
      .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
      .trim();

  /// What a bot's reply [text] shows, in order, each once closed: its
  /// messages ([botSayTag]), its narration ([botNarrateTag]) and the
  /// agents it shows ([botCardTag], their ids). Its [voiceCue]s kept.
  static List<(String tag, String text)> botParts(String text) => [
    for (final (:tag, :text, ref: _) in botPartsOf(text)) (tag, text),
  ];

  /// [botParts], each with the message of its group's it answers, if it
  /// says: `<bot_say ref="74">` ([botRefAttribute]), its number.
  static List<({String tag, String text, int? ref})> botPartsOf(
    String text,
  ) => [
    for (final match in _botParts.allMatches(text))
      if (match[3]!.trim() case final part when part.isNotEmpty)
        (
          tag: match[1]!,
          text: part,
          ref: int.tryParse(_botRef.firstMatch(match[2] ?? '')?.group(1) ?? ''),
        ),
  ];

  /// What a bot's message in a group answers, its number there:
  /// `<bot_say ref="74">`.
  static const botRefAttribute = 'ref';

  static final _botParts = RegExp(
    '<($botSayTag|$botNarrateTag|$botCardTag)((?:\\s+[a-z]+="[^"]*")*)\\s*>'
    '(.*?)</\\1>',
    dotAll: true,
  );

  static final _botRef = RegExp('$botRefAttribute="\\s*#?(\\d+)\\s*"');

  /// What a bot's reply [text] suggests the user say next
  /// ([botSuggestTag]), each once closed: not among what it shows.
  static List<String> botSuggestions(String text) => [
    for (final match in _botSuggestions.allMatches(text))
      if (match[1]!.trim() case final said when said.isNotEmpty) said,
  ];

  static final _botSuggestions = RegExp(
    '<$botSuggestTag>(.*?)</$botSuggestTag>',
    dotAll: true,
  );

  /// Whether [item] is something a bot sent into its chat with its tools:
  /// a picture (one being made too). Its messages and cards are in its
  /// texts (see [botParts]).
  static bool botSent(ChatItem item) =>
      botSentToUser(item) != null ||
      item is ToolCallItem &&
          item.status != ToolStatus.failed &&
          (botImageUrl(item) != null ||
              item.kind == ToolKind.image ||
              item.images.isNotEmpty);

  /// The picture on the web [item] sent, if it is the bot's tool that did.
  static String? botImageUrl(ToolCallItem item) =>
      switch (_botInput(item, botImageTool, 'url')) {
        final String url
            when item.status != ToolStatus.failed &&
                (url.startsWith('https://') || url.startsWith('http://')) =>
          url,
        _ => null,
      };

  static String? _botInput(ToolCallItem item, String tool, String key) =>
      switch (item) {
        ToolCallItem(tool: final named, :final input) when named == tool =>
          switch (input[key]) {
            final String value when value.isNotEmpty => value,
            _ => null,
          },
        _ => null,
      };

  /// What the user's message says when it is a sticker: [id]'s (its
  /// picture goes with it).
  static String stickerText(String id) => '[Sticker: $id]';

  /// The sticker a message of the user's ([text], its pictures' references
  /// aside) is, if it is one.
  static String? sticker(String text) => _stickerText.firstMatch(
    text.replaceAll(imageReferencePattern, '').trim(),
  )?[1];

  static final _stickerText = RegExp(r'^\[Sticker: ([\w-]+)\]$');

  /// [item] for a phone; [session] gives a conversation's id as the phone
  /// knows it, for one that sent or was handed work ([SessionTools] ids).
  static Map<String, Object?> encode(
    ChatItem item, {
    String Function(String id) session = _same,
  }) => switch (item) {
    UserMessageItem() => {
      't': 'user',
      'text': item.text,
      if (item.queued) 'queued': true,
      if (item.images.isNotEmpty) 'images': _images(item.images),
      'worked': ?item.worked?.inMilliseconds,
      if (item.stopped) 'stopped': true,
      'at': ?item.sentAt?.millisecondsSinceEpoch,
      'finishedAt': ?item.finishedAt?.millisecondsSinceEpoch,
      'agent': ?item.fromAgent,
      'agentSession': ?switch (item.fromSession) {
        final id? => session(id),
        null => null,
      },
      if (item.usage case final usage?) 'usage': _encodeUsage(usage),
    },
    // Without the suggestions in it: a phone's app before them would show
    // their tags.
    AssistantTextItem(
      :final text,
      :final suggestions,
      :final at,
      :final finalReply,
      :final worked,
      :final usage,
    ) =>
      {
        't': 'text',
        'text': text,
        'at': ?at?.millisecondsSinceEpoch,
        if (suggestions.isNotEmpty) 'suggest': suggestions,
        if (finalReply) 'final': true,
        'worked': ?worked?.inMilliseconds,
        if (usage != null) 'usage': _encodeUsage(usage),
      },
    ThinkingItem() => {
      't': 'thinking',
      'text': item.text,
      // While streaming, tokens ticks alongside text and would defeat
      // LinkSessionSlimmer's single-string append patch on every chunk.
      'tokens': item.streaming ? 0 : item.tokens,
      'seconds': ?item.seconds,
      'startedAt': ?item.startedAt?.millisecondsSinceEpoch,
    },
    ToolCallItem() => {
      't': 'tool',
      'kind': item.kind.name,
      'target': item.target,
      'detail': ?item.detail,
      'path': ?item.path,
      if (item.results.isNotEmpty) 'results': item.results,
      'label': ?item.label,
      'status': item.status.name,
      'output': ?_head(item.output),
      'tool': ?item.tool,
      // The conversations a step of coordinating is about, and what was
      // handed them, for its line to name and open them.
      if (isSessionTool(item.tool)) ...{
        'sessions': [for (final id in sessionIdsOf(item)) session(id)],
        'handed': ?switch (item.input['text']) {
          final String text when text.trim().isNotEmpty => _head(text.trim()),
          _ => null,
        },
      },
      if (_isOutboundAgentMessageTool(item.tool))
        if ({
              'text': ?_nonEmptyHead(
                item.input['text'] ??
                    item.input['body'] ??
                    item.input['message'],
              ),
              'to': ?_nonEmptyString(
                item.input['to'] ??
                    item.input['recipient'] ??
                    item.input['name'],
              ),
            }
            case final agentMsg when agentMsg.isNotEmpty)
          'agentMsg': agentMsg,
      if (item.tool == 'orchestrator_control')
        if ({
              'action': ?_nonEmptyString(item.input['action']),
              'target': ?_nonEmptyString(
                item.input['target'] ?? item.input['name'],
              ),
              'title': ?_nonEmptyString(item.input['title']),
              'model': ?_nonEmptyString(item.input['model']),
              'effort': ?_nonEmptyString(item.input['effort']),
            }
            case final orchCtrl when orchCtrl.isNotEmpty)
          'orchCtrl': orchCtrl,
      'url': ?botImageUrl(item),
      'sent': ?botSentToUser(item),
      // What a browser's call does, for its line to say.
      if (item.kind == ToolKind.browser)
        'browse': {
          'action': ?(item.input['action'] as String?),
          if (item.input['url'] != null) 'url': true,
        },
      // Todo items written by TodoWrite, for the phone's badges and list.
      if (item.kind == ToolKind.todo && item.input['todos'] is List)
        'todos': [
          for (final todo in item.input['todos'] as List)
            if (todo is Map)
              {
                'content': '${todo['content'] ?? ''}',
                'status': '${todo['status'] ?? 'pending'}',
              },
        ],
      // What a task tool did to the plan (see todoBoardOf), for the phone to
      // keep it as the desktop does.
      if (item.kind == ToolKind.todo &&
          (item.tool == 'TaskCreate' || item.tool == 'TaskUpdate'))
        'task': {
          for (final key in const ['taskId', 'status', 'subject'])
            if (item.input[key] case final value? when '$value'.isNotEmpty)
              key: '$value',
        },
      // The pictures it returned (an image model's, a file read), but for
      // a failed call's.
      if (item.images.isNotEmpty && item.status != ToolStatus.failed)
        'images': _images(item.images),
      // Pictures under way: how many, and of what shape, for their places
      // to show as big as they will be; once its input has come.
      if (item.kind == ToolKind.image && item.input.containsKey('prompt'))
        'making': {
          'count': switch (item.input['count']) {
            final num count => count.toInt().clamp(1, 4),
            _ => 1,
          },
          'size': ?(item.input['size'] as String?),
          'aspect': ?(item.input['aspect_ratio'] as String?),
        },
    },
    AgentItem() => {
      't': 'agent',
      'description': item.description,
      'id': ?item.id,
      'agentType': ?item.agentType,
      'prompt': ?item.prompt,
      'status': item.status.name,
      'tokens': ?item.tokens,
      'toolUses': ?item.toolUses,
      'lastTool': ?item.lastTool,
      'activity': ?item.activity,
      'startedAt': ?item.startedAt?.millisecondsSinceEpoch,
      'duration': ?item.duration?.inMilliseconds,
      'ranBefore': ?item.ranBefore?.inMilliseconds,
      'model': ?item.model,
      if (item.children.isNotEmpty)
        'children': [
          for (final child in item.children) encode(child, session: session),
        ],
      'result': ?item.result,
      if (item.background) 'background': true,
    },
    NoticeItem(:final compaction) => {
      't': 'notice',
      'kind': item.kind.name,
      'text': item.text,
      if (compaction != null)
        'compaction': {
          if (compaction.auto) 'auto': true,
          if (compaction.tooLong) 'tooLong': true,
          'before': ?compaction.before,
          'after': ?compaction.after,
          'window': ?compaction.window,
        },
    },
    KernelSwitchItem() => {
      't': 'kernel_switch',
      'from': item.fromKernel,
      'to': item.toKernel,
      'fromName': ?item.fromName,
      'toName': ?item.toName,
      'account': ?item.account,
    },
    PlanItem() => {
      't': 'plan',
      'path': item.path,
      'round': item.round,
      'title': ?item.title,
      'text': ?item.text,
      'status': item.status.name,
      'writes': item.writes,
      'feedback': ?item.feedback,
    },
    TerminalItem() => {
      't': 'terminal',
      'command': item.command,
      'output': _tail(item.output),
      'description': ?item.description,
      'status': item.status.name,
      if (item.background) 'background': true,
      'startedAt': ?item.startedAt?.millisecondsSinceEpoch,
    },
    CodeDiffItem() => {
      't': 'diff',
      'fileName': item.fileName,
      'directory': item.directory,
      'lines': [
        for (final line in item.lines)
          [line.type.index, line.lineNumber, line.text],
      ],
      'added': item.added,
      'removed': item.removed,
    },
    LiveStatusItem() => {
      't': 'live',
      'label': item.label,
      if (item.whimsical) 'whimsical': true,
      if (!item.visible) 'visible': false,
      // For the phone's line of figures under it, as the footer's here.
      'startedAt': ?item.startedAt?.millisecondsSinceEpoch,
      'tokens': ?item.output?.tokens,
      'speed': ?item.output?.tokensPerSecond,
      'estimatedSpeed': ?item.output?.estimatedTokensPerSecond,
    },
  };

  /// The item [json] is; null for one of a kind this side does not know
  /// (a newer desktop's).
  static ChatItem? decode(Object? json) {
    if (json is! Map<String, Object?>) return null;
    String text(String key) => json[key] as String? ?? '';
    String? optional(String key) => json[key] as String?;
    int? number(String key) => (json[key] as num?)?.toInt();
    DateTime? time(String key) => switch (number(key)) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
      null => null,
    };
    Duration? duration(String key) => switch (number(key)) {
      final ms? => Duration(milliseconds: ms),
      null => null,
    };
    T named<T extends Enum>(List<T> values, String key, T fallback) =>
        values.asNameMap()[json[key]] ?? fallback;
    return switch (json['t']) {
      'user' => UserMessageItem(
        text: text('text'),
        queued: json['queued'] == true,
        images: _decodeImages(json['images']),
        worked: duration('worked'),
        stopped: json['stopped'] == true,
        sentAt: time('at'),
        finishedAt: time('finishedAt'),
        fromAgent: json['agent'] as String?,
        fromSession: json['agentSession'] as String?,
        usage: _decodeUsage(json['usage']),
      ),
      'text' => AssistantTextItem(
        ReplySuggestions.write(text('text'), [
          for (final said in json['suggest'] as List? ?? const [])
            if (said is String) said,
        ]),
        at: time('at'),
        finalReply: json['final'] == true,
        worked: duration('worked'),
        usage: _decodeUsage(json['usage']),
      ),
      'thinking' => ThinkingItem(
        text: text('text'),
        tokens: number('tokens') ?? 0,
        seconds: number('seconds'),
        startedAt: time('startedAt'),
      ),
      'tool' => ToolCallItem(
        kind: named(ToolKind.values, 'kind', ToolKind.other),
        target: text('target'),
        detail: optional('detail'),
        path: optional('path'),
        results: [...?(json['results'] as List?)?.whereType<String>()],
        label: optional('label'),
        status: named(ToolStatus.values, 'status', ToolStatus.succeeded),
        output: optional('output'),
        tool: optional('tool'),
        images: _decodeImages(json['images']),
        input: switch ((json['making'], json['browse'])) {
          _ when json['todos'] is List => {
            'todos': [
              for (final todo in json['todos'] as List)
                if (todo is Map)
                  {
                    'content': '${todo['content'] ?? ''}',
                    'status': '${todo['status'] ?? 'pending'}',
                  },
            ],
          },
          _ when json['task'] is Map => {
            for (final key in const ['taskId', 'status', 'subject'])
              if ((json['task'] as Map)[key] case final String value)
                key: value,
          },
          _ when json['sticker'] is String => {'sticker': json['sticker']},
          _ when json['url'] is String => {'url': json['url']},
          _ when json['sent'] is String => {
            'to': botToUser,
            'text': json['sent'],
          },
          _ when json['agentMsg'] is Map => {
            for (final key in const ['text', 'to'])
              if ((json['agentMsg'] as Map)[key] case final String value
                  when value.isNotEmpty)
                key: value,
          },
          _ when json['orchCtrl'] is Map => {
            for (final key in const [
              'action',
              'target',
              'title',
              'model',
              'effort',
            ])
              if ((json['orchCtrl'] as Map)[key] case final String value
                  when value.isNotEmpty)
                key: value,
          },
          (final Map<String, Object?> making, _) => {
            'prompt': '',
            'count': ?making['count'],
            'size': ?making['size'],
            'aspect_ratio': ?making['aspect'],
          },
          (_, final Map<String, Object?> browse) => {
            'action': ?browse['action'],
            if (browse['url'] == true) 'url': '',
          },
          _ => const {},
        },
      ),
      'agent' => AgentItem(
        description: text('description'),
        id: optional('id'),
        agentType: optional('agentType'),
        prompt: optional('prompt'),
        status: named(CommandStatus.values, 'status', CommandStatus.running),
        tokens: number('tokens'),
        toolUses: number('toolUses'),
        lastTool: optional('lastTool'),
        activity: optional('activity'),
        startedAt: time('startedAt'),
        duration: duration('duration'),
        model: optional('model'),
        children: [
          for (final child in (json['children'] as List?) ?? const [])
            ?decode(child),
        ],
        result: optional('result'),
        background: json['background'] == true,
        ranBefore: duration('ranBefore'),
      ),
      'notice' => NoticeItem(
        named(NoticeKind.values, 'kind', NoticeKind.info),
        text('text'),
        compaction: switch (json['compaction']) {
          final Map<String, Object?> note => CompactionNote(
            auto: note['auto'] == true,
            tooLong: note['tooLong'] == true,
            before: (note['before'] as num?)?.toInt(),
            after: (note['after'] as num?)?.toInt(),
            window: (note['window'] as num?)?.toInt(),
          ),
          _ => null,
        },
      ),
      'kernel_switch' => KernelSwitchItem(
        fromKernel: text('from'),
        toKernel: text('to'),
        fromName: optional('fromName'),
        toName: optional('toName'),
        account: optional('account'),
      ),
      'plan' => PlanItem(
        path: text('path'),
        round: number('round') ?? 1,
        title: optional('title'),
        text: optional('text'),
        status: named(PlanStatus.values, 'status', PlanStatus.drafting),
        writes: number('writes') ?? 0,
        feedback: optional('feedback'),
      ),
      'terminal' => TerminalItem(
        command: text('command'),
        output: text('output'),
        description: optional('description'),
        status: named(CommandStatus.values, 'status', CommandStatus.succeeded),
        background: json['background'] == true,
        startedAt: time('startedAt'),
      ),
      'diff' => CodeDiffItem(
        fileName: text('fileName'),
        directory: text('directory'),
        lines: [
          for (final line in (json['lines'] as List?) ?? const [])
            if (line case [final int type, final int number, final String text]
                when type >= 0 && type < DiffLineType.values.length)
              DiffLine(DiffLineType.values[type], number, text),
        ],
        added: number('added'),
        removed: number('removed'),
      ),
      'live' => LiveStatusItem(
        text('label'),
        whimsical: json['whimsical'] == true,
        visible: json['visible'] != false,
        startedAt: time('startedAt'),
        output: switch (json['tokens']) {
          final num tokens => TurnOutput(
            tokens: tokens.toInt(),
            tokensPerSecond: (json['speed'] as num?)?.toDouble(),
            estimatedTokensPerSecond: (json['estimatedSpeed'] as num?)
                ?.toDouble(),
          ),
          _ => null,
        },
      ),
      _ => null,
    };
  }

  static List<Map<String, Object?>> _images(List<ImageAttachment> images) => [
    for (final image in images)
      {
        'data': base64.encode(image.bytes),
        'type': image.mediaType,
        'name': ?image.name,
        'n': ?image.number,
      },
  ];

  static List<ImageAttachment> _decodeImages(Object? json) => [
    for (final image in (json as List?) ?? const [])
      if (image case {'data': final String data, 'type': final String type})
        ImageAttachment(
          bytes: base64.decode(data),
          mediaType: type,
          name: image['name'] as String?,
          number: (image['n'] as num?)?.toInt(),
        ),
  ];

  static Map<String, Object?> _encodeUsage(TurnUsage usage) => {
    'in': ?usage.inputTokens,
    'out': ?usage.outputTokens,
    'speed': ?usage.tokensPerSecond,
    'cost': ?usage.costUsd,
  };

  static TurnUsage? _decodeUsage(Object? raw) => switch (raw) {
    final Map<String, Object?> usage => TurnUsage(
      inputTokens: (usage['in'] as num?)?.toInt(),
      outputTokens: (usage['out'] as num?)?.toInt(),
      tokensPerSecond: (usage['speed'] as num?)?.toDouble(),
      costUsd: (usage['cost'] as num?)?.toDouble(),
    ),
    _ => null,
  };

  static const _outboundAgentMessageTools = {
    'board_post',
    'SendMessage',
    'send_message',
    'post_message',
  };

  static bool _isOutboundAgentMessageTool(String? tool) =>
      tool != null && _outboundAgentMessageTools.contains(tool);

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _nonEmptyHead(Object? raw) => switch (_nonEmptyString(raw)) {
    final text? => _head(text),
    null => null,
  };

  static String _same(String id) => id;

  static String? _head(String? text) => text == null || text.length <= maxOutput
      ? text
      : '${text.substring(0, maxOutput)}\n…';

  static String _tail(String text) => text.length <= maxOutput
      ? text
      : '…\n${text.substring(text.length - maxOutput)}';

  /// Protocol v3 slim encoder delegating to [ChatCodecV3.encodeItem].
  static Future<Map<String, Object?>> encodeItemV3(
    ChatItem item, {
    CasBlobStore? blobStore,
    String Function(String id) session = _same,
    int textOffloadThresholdBytes =
        BlobSummaryExtractor.textOffloadThresholdBytes,
    int diffOffloadThresholdLines =
        BlobSummaryExtractor.diffOffloadThresholdLines,
    int diffPreviewLines = BlobSummaryExtractor.diffPreviewLines,
    int maxInlineAgentDepth = ChatCodecV3.defaultMaxInlineAgentDepth,
    void Function(BlobRef ref)? onBlob,
  }) => ChatCodecV3.encodeItem(
    item,
    blobStore: blobStore,
    session: session,
    textOffloadThresholdBytes: textOffloadThresholdBytes,
    diffOffloadThresholdLines: diffOffloadThresholdLines,
    diffPreviewLines: diffPreviewLines,
    maxInlineAgentDepth: maxInlineAgentDepth,
    onBlob: onBlob,
  );
}

/// Protocol v3 item encoder that offloads heavy payloads into a [CasBlobStore]
/// and replaces them with compact [BlobRef] handles (~120 B JSON).
///
/// Legacy v2 [ChatCodec.encode] / [ChatCodec.decode] remain completely
/// unchanged.
abstract final class ChatCodecV3 {
  /// Default nesting depth at which [AgentItem.children] are spilled into a
  /// lazy-fetched CAS blob.
  static const int defaultMaxInlineAgentDepth = 1;

  /// Encodes [item] using v3 blob-offloading rules when [blobStore] is set.
  ///
  /// Offload rules:
  /// - Inline images -> [BlobPool.chatMedia] + `BlobRef` (no base64 data).
  /// - Tool/terminal output > 4 KiB UTF-8 -> [BlobPool.chatMedia] + truncated
  ///   preview + compact `BlobRef`.
  /// - Diffs > 80 lines -> [BlobPool.chatMedia] + leading preview lines +
  ///   summary + compact `BlobRef`.
  /// - Subagent histories at `depth >= maxInlineAgentDepth` ->
  ///   [BlobPool.chatMedia] + compact `BlobRef` for lazy fetch.
  static Future<Map<String, Object?>> encodeItem(
    ChatItem item, {
    CasBlobStore? blobStore,
    String Function(String id) session = _identity,
    int textOffloadThresholdBytes =
        BlobSummaryExtractor.textOffloadThresholdBytes,
    int diffOffloadThresholdLines =
        BlobSummaryExtractor.diffOffloadThresholdLines,
    int diffPreviewLines = BlobSummaryExtractor.diffPreviewLines,
    int maxInlineAgentDepth = defaultMaxInlineAgentDepth,
    void Function(BlobRef ref)? onBlob,
    int depth = 0,
  }) async {
    final map = ChatCodec.encode(item, session: session);
    if (blobStore == null) {
      return map;
    }

    switch (item) {
      case UserMessageItem(:final images):
        if (images.isNotEmpty) {
          map['images'] = await _offloadImages(
            images,
            blobStore: blobStore,
            onBlob: onBlob,
          );
        }
      case ToolCallItem(:final output, :final images, :final status):
        if (output != null &&
            BlobSummaryExtractor.shouldOffloadText(
              output,
              thresholdBytes: textOffloadThresholdBytes,
            )) {
          final ref = await _storeTextBlob(
            blobStore,
            output,
            mime: 'text/plain',
            filename: _safeFilename(item.tool ?? 'tool-output', '.txt'),
            onBlob: onBlob,
          );
          final excerpt = BlobSummaryExtractor.extractTextPreview(output);
          map['output'] = excerpt.text;
          map['outputBlob'] = ref.toJson();
          map['outputTruncated'] = true;
        }
        if (images.isNotEmpty && status != ToolStatus.failed) {
          map['images'] = await _offloadImages(
            images,
            blobStore: blobStore,
            onBlob: onBlob,
          );
        }
      case TerminalItem(:final output):
        if (BlobSummaryExtractor.shouldOffloadText(
          output,
          thresholdBytes: textOffloadThresholdBytes,
        )) {
          final ref = await _storeTextBlob(
            blobStore,
            output,
            mime: 'text/plain',
            filename: 'terminal-output.txt',
            onBlob: onBlob,
          );
          final excerpt = BlobSummaryExtractor.extractTextPreview(
            output,
            headBytes: 256,
            tailBytes: 1024,
          );
          map['output'] = excerpt.text;
          map['outputBlob'] = ref.toJson();
          map['outputTruncated'] = true;
        }
      case CodeDiffItem(:final lines, :final fileName):
        if (lines.length > diffOffloadThresholdLines) {
          final fullJsonLines = [
            for (final line in lines)
              [line.type.index, line.lineNumber, line.text],
          ];
          final fullBytes = Uint8List.fromList(
            utf8.encode(jsonEncode(fullJsonLines)),
          );
          final committed = await blobStore.putLocal(
            fullBytes,
            mime: 'text/x-diff',
            pool: BlobPool.chatMedia,
          );
          final ref = BlobRef(
            sha256: committed.sha256,
            size: committed.size,
            mime: 'text/x-diff',
            filename: fileName.isEmpty ? null : fileName,
            pool: BlobPool.chatMedia,
            lineCount: lines.length,
            truncated: true,
          );
          onBlob?.call(ref);
          final previewCount = diffPreviewLines < lines.length
              ? diffPreviewLines
              : lines.length;
          map['lines'] = fullJsonLines.sublist(0, previewCount);
          map['diffBlob'] = ref.toJson();
          map['lineCount'] = lines.length;
          map['truncated'] = true;
        }
      case AgentItem(:final children):
        if (children.isNotEmpty) {
          final encodedChildren = <Map<String, Object?>>[
            for (final child in children)
              await encodeItem(
                child,
                blobStore: blobStore,
                session: session,
                textOffloadThresholdBytes: textOffloadThresholdBytes,
                diffOffloadThresholdLines: diffOffloadThresholdLines,
                diffPreviewLines: diffPreviewLines,
                maxInlineAgentDepth: maxInlineAgentDepth,
                onBlob: onBlob,
                depth: depth + 1,
              ),
          ];
          if (depth >= maxInlineAgentDepth) {
            final bytes = Uint8List.fromList(
              utf8.encode(jsonEncode(encodedChildren)),
            );
            final committed = await blobStore.putLocal(
              bytes,
              mime: 'application/json',
              pool: BlobPool.chatMedia,
            );
            final ref = BlobRef(
              sha256: committed.sha256,
              size: committed.size,
              mime: 'application/json',
              pool: BlobPool.chatMedia,
              truncated: true,
            );
            onBlob?.call(ref);
            map.remove('children');
            map['childrenBlob'] = ref.toJson();
            map['childCount'] = children.length;
          } else {
            map['children'] = encodedChildren;
          }
        }
      case AssistantTextItem():
      case ThinkingItem():
      case NoticeItem():
      case KernelSwitchItem():
      case PlanItem():
      case LiveStatusItem():
        break;
    }
    return map;
  }

  /// Stores avatar or project icon [bytes] into [BlobPool.avatarsIcons] and
  /// returns its compact [BlobRef] so catalog/state frames never resend raw
  /// image bytes.
  static Future<BlobRef> storeAvatarOrIcon(
    CasBlobStore store,
    Uint8List bytes, {
    required String mime,
    int? width,
    int? height,
    Uint8List? thumb,
    String? filename,
    void Function(BlobRef ref)? onBlob,
  }) async {
    final committed = await store.putLocal(
      bytes,
      mime: mime,
      pool: BlobPool.avatarsIcons,
    );
    final safeThumb =
        (thumb != null &&
            thumb.length <= BlobSummaryExtractor.maxInlineThumbBytes)
        ? thumb
        : null;
    final ref = BlobRef(
      sha256: committed.sha256,
      size: committed.size,
      mime: mime,
      width: width,
      height: height,
      thumb: safeThumb,
      filename: filename,
      pool: BlobPool.avatarsIcons,
    );
    onBlob?.call(ref);
    return ref;
  }

  /// Decodes a [BlobRef] map stored under a v3 item field, or returns `null`.
  static BlobRef? parseBlobRef(Object? raw) {
    if (raw is! Map) return null;
    final normalized = <String, Object?>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
    try {
      return BlobRef.fromJson(normalized);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static Future<List<Map<String, Object?>>> _offloadImages(
    List<ImageAttachment> images, {
    required CasBlobStore blobStore,
    void Function(BlobRef ref)? onBlob,
  }) async {
    final out = <Map<String, Object?>>[];
    for (final image in images) {
      final committed = await blobStore.putLocal(
        image.bytes,
        mime: image.mediaType,
        pool: BlobPool.chatMedia,
      );
      final ref = BlobRef(
        sha256: committed.sha256,
        size: committed.size,
        mime: image.mediaType,
        filename: image.name,
        pool: BlobPool.chatMedia,
      );
      onBlob?.call(ref);
      out.add({
        'ref': ref.toJson(),
        if (image.number != null) 'n': image.number,
      });
    }
    return out;
  }

  static Future<BlobRef> _storeTextBlob(
    CasBlobStore blobStore,
    String text, {
    required String mime,
    String? filename,
    void Function(BlobRef ref)? onBlob,
  }) async {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final committed = await blobStore.putLocal(
      bytes,
      mime: mime,
      pool: BlobPool.chatMedia,
    );
    final ref = BlobRef(
      sha256: committed.sha256,
      size: committed.size,
      mime: mime,
      filename: filename,
      pool: BlobPool.chatMedia,
      lineCount: BlobSummaryExtractor.countLines(text),
      truncated: true,
    );
    onBlob?.call(ref);
    return ref;
  }

  static String _safeFilename(String base, String ext) {
    final cleaned = base.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'output$ext' : '$cleaned$ext';
  }

  static String _identity(String id) => id;
}
