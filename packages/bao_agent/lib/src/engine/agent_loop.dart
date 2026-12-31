import 'dart:async';
import 'dart:math' as math;

import '../api/message_accumulator.dart';
import '../api/model_catalog.dart';
import '../api/model_client.dart';
import '../config/settings.dart';
import '../hooks/hooks.dart';
import '../permissions/decision.dart';
import '../prompts/system_prompt.dart';
import '../prompts/task_prompts.dart';
import '../tools/mcp_call_tool.dart';
import '../tools/mcp_tools.dart';
import '../tools/tool.dart';
import '../util/cancel.dart';
import '../util/ids.dart';
import '../util/json.dart';
import 'agent_run.dart';
import 'compaction.dart';
import 'context.dart';
import 'session.dart';
import 'session_store.dart';
import 'transcript.dart';

/// The tools an agent has: top-level eager [tools] (frozen for Prompt Cache
/// stability) and live-resolved [deferredTools] accessed via `ToolSearch` and
/// `McpCall`.
class ToolSet {
  ToolSet(this.tools, {this._resolveDeferred, this._resolveEagerMcp});

  final List<Tool> tools;
  final List<McpTool> Function()? _resolveDeferred;
  final List<McpTool> Function()? _resolveEagerMcp;

  /// Deferred MCP tools currently visible to this agent.
  List<McpTool> get deferredTools => _resolveDeferred?.call() ?? const [];

  bool get hasDeferredTools => deferredTools.isNotEmpty;

  List<McpTool> get _liveEagerMcp {
    if (_resolveEagerMcp case final resolve?) return resolve();
    return [
      for (final tool in tools)
        if (tool is McpTool && tool.server.connected)
          for (final def in tool.server.tools)
            if ('${def['name']}' == tool.toolName) McpTool(tool.server, def),
    ];
  }

  /// All connected MCP tools permitted for this agent (deferred + eager).
  List<McpTool> get allMcpTools {
    final deferred = deferredTools;
    final seen = {for (final t in deferred) t.name};
    return [
      ...deferred,
      for (final tool in _liveEagerMcp)
        if (seen.add(tool.name)) tool,
    ];
  }

  Tool? find(String name) {
    for (final tool in tools) {
      if (tool.name == name || tool.aliases.contains(name)) return tool;
    }
    return null;
  }

  /// Finds a permitted MCP tool by full name (`mcp__server__tool`), checking
  /// live deferred tools first and then connected eager MCP tools.
  McpTool? findMcp(String name) {
    for (final tool in deferredTools) {
      if (tool.name == name) return tool;
    }
    for (final tool in _liveEagerMcp) {
      if (tool.name == name) return tool;
    }
    return null;
  }

  List<Map<String, Object?>> toApi(AgentSession session) => [
    for (final tool in tools) tool.toApi(session),
  ];
}

/// How an agent's turn ended.
class LoopResult {
  const LoopResult({
    required this.reason,
    required this.lastText,
    required this.requests,
    required this.usage,
    required this.apiDuration,
    this.error,
    this.stopReason,
  });

  /// `end_turn`, `interrupted`, `error`, `max_turns`, `stopped`.
  final String reason;
  final String lastText;
  final int requests;

  /// The turn's tokens, all its requests together.
  final Map<String, Object?> usage;
  final Duration apiDuration;
  final String? error;
  final String? stopReason;

  bool get ok => reason == 'end_turn';
}

/// One call of a tool, as the model made it.
class _Call {
  _Call(this.id, this.name, this.input);

  final String id;
  final String name;
  Map<String, Object?> input;

  /// When [name] is `McpCall`, the resolved real MCP tool name and unpacked
  /// arguments (for hooks and auditing).
  String? resolvedName;
  Map<String, Object?>? resolvedInput;
  bool done = false;

  /// The result's content, as the model is sent it.
  Object? sent;
}

/// What a request to the model came to.
class _Answer {
  _Answer(
    this.blocks,
    this.stopReason,
    this.usage, {
    this.stopDetails,
    this.requestId,
    this.messageId,
  });

  final List<Map<String, Object?>> blocks;
  final String? stopReason;
  final Map<String, Object?>? stopDetails;
  final Map<String, Object?> usage;
  final String? requestId;
  final String? messageId;
}

/// An agent at work: the model asked, its tool calls weighed, run and
/// answered, until it ends its turn. The main agent's events stream to the
/// host; a subagent's messages go to the host under its call.
class AgentLoop {
  AgentLoop({
    required this.session,
    required this.run,
    required this.store,
    required this.tools,
    required this.prompt,
    required this.model,
    this.maxTurns,
    this.takeQueued,
  });

  final AgentSession session;
  final AgentRun run;
  final SessionStore store;
  final ToolSet tools;

  /// What the model is told besides the conversation: not kept in it.
  final AgentPrompt prompt;

  /// The model's id.
  String model;
  final int? maxTurns;

  /// The messages sent while the turn runs, to be taken up between its
  /// tool calls (the main agent's).
  final List<Map<String, Object?>> Function()? takeQueued;

  bool get isMain => run.isMain;

  String? get _parent => run.parentToolUseId;

  /// Sends [message] to the host, unless the run is a quiet one.
  void _emit(Map<String, Object?> message) {
    if (!run.quiet) session.emit(message);
  }

  /// What was found not to be taken by the model or its provider, and is
  /// not sent again.
  static final Set<String> _refusedThinking = {};
  static final Set<String> _refusedEffort = {};
  static final Set<String> _refusedDisplay = {};
  static final Set<String> _refusedContextEdits = {};
  static final Set<String> _refusedBetas = {};
  static final Map<String, int> _maxOutput = {};

  /// The betas asked for along with what they are for.
  static const _thinkingBeta = 'interleaved-thinking-2025-05-14';
  static const _contextBeta = 'context-management-2025-06-27';
  static const _effortBeta = 'effort-2025-11-24';

  /// What Anthropic's own API is asked for: system messages within the
  /// conversation among them.
  static const _firstPartyBetas = [
    _thinkingBeta,
    'thinking-token-count-2026-05-13',
    _contextBeta,
    'prompt-caching-scope-2026-01-05',
    'mid-conversation-system-2026-04-07',
    'per-turn-control-2026-07-01',
    'mid-conversation-tool-changes-2026-07-01',
    _effortBeta,
  ];

  final Map<String, Object?> _usage = {
    'input_tokens': 0,
    'cache_creation_input_tokens': 0,
    'cache_read_input_tokens': 0,
    'output_tokens': 0,
  };
  int _requests = 0;
  Duration _apiTime = Duration.zero;

  /// The calls refused, as the result reports them.
  final List<Map<String, Object?>> denials = [];
  String _lastText = '';

  /// A call the user said no to ends the turn once its batch is answered
  /// (see [Tool.endsTurnWhenDenied]).
  bool _endsTurn = false;

  /// Runs the agent until it ends its turn.
  Future<LoopResult> runTurn(CancelToken cancel) async {
    var stopHookActive = false;
    var compactedForLength = false;
    _endsTurn = false;
    while (true) {
      if (cancel.isCancelled) return _interrupted(during: false);
      if (maxTurns != null && _requests >= maxTurns!) {
        return _result('max_turns');
      }
      if (isMain && !compactedForLength) {
        try {
          await Compaction(session).autoCompactIfNeeded(store, cancel);
        } on Cancelled {
          return _interrupted(during: false);
        }
      }
      _noteBudget();
      final _Answer answer;
      try {
        answer = await _ask(cancel);
      } on Cancelled {
        return _interrupted(during: false);
      } on ApiError catch (error) {
        if (error.promptTooLong && isMain && !compactedForLength) {
          compactedForLength = true;
          try {
            if (await Compaction(
              session,
            ).compact(store, trigger: 'auto', tooLong: true, cancel: cancel)) {
              continue;
            }
          } on Cancelled {
            return _interrupted(during: false);
          }
        }
        return _failed(_describe(error));
      } on MissingCredentials {
        return _failed(MissingCredentials.message);
      }
      if (answer.stopReason == 'refusal') {
        return _failed(
          _describeRefusal(answer),
          stopReason: 'refusal',
          stopDetails: answer.stopDetails,
          requestId: answer.requestId,
        );
      }
      if (answer.stopReason == 'model_context_window_exceeded') {
        if (isMain && !compactedForLength) {
          final compaction = Compaction(session);
          if (compaction.autoEnabled) {
            compactedForLength = true;
            try {
              if (await compaction.compact(
                store,
                trigger: 'auto',
                tooLong: true,
                cancel: cancel,
              )) {
                continue;
              }
            } on Cancelled {
              return _interrupted(during: false);
            }
          }
        }
        return _failed(
          _describeContextWindowExceeded(answer),
          stopReason: 'model_context_window_exceeded',
          requestId: answer.requestId,
        );
      }
      compactedForLength = false;
      final calls = [
        for (final block in answer.blocks)
          if (block['type'] == 'tool_use')
            _Call('${block['id']}', '${block['name']}', asMap(block['input'])),
      ];
      if (calls.isEmpty) {
        if (answer.stopReason == 'max_tokens') {
          session.emitSystem('informational', {
            'level': 'warning',
            'content': 'The answer was cut off at the model\'s output limit.',
          });
        }
        final stop = await _stopHooks(stopHookActive, cancel);
        if (stop == null) return _interrupted(during: false);
        if (stop.stop) return _result('stopped');
        if (stop.blocked) {
          stopHookActive = true;
          _appendUser('Stop hook feedback:\n${stop.feedback}', meta: true);
          continue;
        }
        return _result('end_turn');
      }
      final stopped = await _runCalls(calls, cancel);
      if (cancel.isCancelled) return _interrupted(during: true, calls: calls);
      if (stopped) return _result('stopped');
      if (await _batchHooks(calls, cancel)) return _result('stopped');
      if (cancel.isCancelled) return _interrupted(during: false);
      if (_endsTurn) {
        _endsTurn = false;
        return _result('end_turn');
      }
      // Messages sent meanwhile join the turn here.
      for (final message
          in takeQueued?.call() ?? const <Map<String, Object?>>[]) {
        _appendQueued(message);
      }
    }
  }

  // --- Asking the model --------------------------------------------------------

  /// Whether the conversation holds system messages (the context, what is
  /// left of the budget): Anthropic's own API, which takes them.
  bool get _systemMessages {
    try {
      return session.client.firstParty && !_refusedBetas.contains(model);
    } on MissingCredentials {
      return false;
    }
  }

  /// Tells the model what is left of the turn's budget after what was
  /// added since its last answer (a prompt, results): kept in the
  /// conversation, so the cache holds.
  void _noteBudget() {
    if (!_systemMessages || store.chain.isEmpty) return;
    if (store.chain.last['type'] != 'user') return;
    final left = AgentPrompt.budget - (asInt(_usage['output_tokens']) ?? 0);
    store.append({
      'type': 'attachment',
      'attachment': {'type': 'total_tokens_reminder', 'text': budgetNote(left)},
      'renderedRole': 'system',
      if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
    });
  }

  /// The request as it stands: the conversation, the tools, the system
  /// prompt, the model's settings.
  ModelRequest buildRequest({List<Map<String, Object?>>? messages}) {
    final info = session.catalog.info(model);
    final inline = _systemMessages;
    final conversation =
        messages ?? toApiMessages(store.chain, systemNotes: inline);
    final cache = !_truthy(session.environment['DISABLE_PROMPT_CACHING']);
    final maxTokens = _maxTokens(info);
    final settings = _thinking(info, maxTokens);
    _addContext(
      conversation,
      inline: inline,
      settings: settings,
      firstIsCompactSummary: messages == null && _firstIsCompactSummary(),
    );
    final texts = [
      ...prompt.system,
      if (!inline) prompt.context,
    ].where((text) => text.trim().isNotEmpty).toList();
    final systemBlocks = [
      for (final (i, text) in texts.indexed)
        {
          'type': 'text',
          'text': text,
          if (cache && (inline || i == texts.length - 1))
            'cache_control': {'type': 'ephemeral'},
        },
    ];
    final toolList = tools.toApi(session);
    if (cache && !inline && toolList.isNotEmpty) {
      toolList[toolList.length - 1] = {
        ...toolList.last,
        'cache_control': {'type': 'ephemeral'},
      };
    }
    if (cache) _markCache(conversation, last: inline ? 1 : 2);
    _addPlanReminder(conversation);
    final body = <String, Object?>{
      'model': model,
      'messages': conversation,
      'system': systemBlocks,
      if (toolList.isNotEmpty) 'tools': toolList,
      'max_tokens': maxTokens,
      ...settings,
    };
    return ModelRequest(
      body,
      betas: _betas(info, body, inline: inline),
      headers: requestHints(
        session.environment,
        requestClass: isMain ? 'main' : 'subagent',
        agentId: run.agentId,
        agentType: run.agentType,
      ),
    );
  }

  static bool _truthy(String? value) =>
      value != null && value.isNotEmpty && value != '0' && value != 'false';

  int _maxTokens(ModelInfo info) {
    final env = asInt(session.environment['CLAUDE_CODE_MAX_OUTPUT_TOKENS']);
    final asked = env ?? info.defaultMaxTokens;
    final capped = _maxOutput[model];
    return capped != null && capped < asked ? capped : asked;
  }

  Map<String, Object?> _thinking(ModelInfo info, int maxTokens) {
    final out = <String, Object?>{};
    final chosen = run.effort ?? session.effectiveEffort;
    // None chosen: a known model's own, said (what the API takes for none
    // is higher than some models are best at).
    final effort = chosen ?? (info.known ? info.defaultEffort : null);
    final thinkingOn = session.settings.alwaysThinkingEnabled;
    if (!_refusedThinking.contains(model)) {
      switch (info.thinking) {
        case ThinkingStyle.adaptive:
          if ((thinkingOn == false || effort == 'none') &&
              info.canDisableThinking) {
            out['thinking'] = {'type': 'disabled'};
          } else if (thinkingOn != false) {
            out['thinking'] = {'type': 'adaptive'};
          }
        case ThinkingStyle.budget:
          // On unless turned off: all the output can spare, unless a
          // lower effort was chosen.
          if (thinkingOn != false && effort != 'none' && maxTokens > 1024) {
            final budget =
                asInt(session.environment['MAX_THINKING_TOKENS']) ??
                switch (chosen) {
                  'low' => 4000,
                  'medium' => 10000,
                  _ => 31999,
                };
            out['thinking'] = {
              'type': 'enabled',
              'budget_tokens': budget.clamp(1024, maxTokens - 1),
            };
          }
        case ThinkingStyle.none:
          // A provider's model: only what the user turned on.
          if (!info.known && thinkingOn == true && maxTokens > 1024) {
            out['thinking'] = {
              'type': 'enabled',
              'budget_tokens': (maxTokens ~/ 2).clamp(1024, 16000),
            };
          }
      }
    }
    final thinks = switch (out['thinking']) {
      {'type': final String type} => type != 'disabled',
      _ => false,
    };
    // Its thinking as the host asked to see it (summarized, or left out).
    if (session.options.thinkingDisplay case final display?
        when thinks && info.known && !_refusedDisplay.contains(model)) {
      out['thinking'] = {...asMap(out['thinking']), 'display': display};
    }
    // The thinking of earlier turns kept as it was: what was cached still
    // matches.
    if (thinks &&
        info.known &&
        !_refusedContextEdits.contains(model) &&
        !_refusedBetas.contains(model)) {
      out['context_management'] = {
        'edits': [
          {'type': 'clear_thinking_20251015', 'keep': 'all'},
        ],
      };
    }
    final alwaysEffort = _truthy(
      session.environment['CLAUDE_CODE_ALWAYS_ENABLE_EFFORT'],
    );
    if (effort != null &&
        effort != 'none' &&
        !_refusedEffort.contains(model) &&
        ((info.known && info.effortLevels.contains(effort)) || alwaysEffort)) {
      out['output_config'] = {'effort': effort};
    }
    return out;
  }

  List<String> _betas(
    ModelInfo info,
    Map<String, Object?> body, {
    required bool inline,
  }) {
    final betas = <String>[
      if (inline) ..._firstPartyBetas,
      for (final beta in (session.environment['ANTHROPIC_BETAS'] ?? '').split(
        ',',
      ))
        if (beta.trim().isNotEmpty) beta.trim(),
    ];
    // What the request uses of the API's betas, for a model known (one
    // not may be on a provider that knows none).
    if (!inline && info.known && !_refusedBetas.contains(model)) {
      if (body['thinking'] case {'type': final String type}
          when type != 'disabled') {
        betas.add(_thinkingBeta);
      }
      if (body.containsKey('context_management')) betas.add(_contextBeta);
      if (body.containsKey('output_config')) betas.add(_effortBeta);
    }
    // The million-token window of the 4.x models that need asking for it.
    if (session.longContext &&
        isMain &&
        info.known &&
        info.contextWindow <= 200000 &&
        info.family == 'sonnet') {
      betas.add('context-1m-2025-08-07');
    }
    return betas;
  }

  /// Whether the first API message in [store.chain] (after any compaction
  /// boundary) is a synthetic compact summary entry (`isCompactSummary == true`).
  bool _firstIsCompactSummary() {
    final chain = store.chain;
    var start = 0;
    for (var i = chain.length - 1; i >= 0; i--) {
      final entry = chain[i];
      if (entry['type'] == 'system' && entry['subtype'] == 'compact_boundary') {
        start = i + 1;
        break;
      }
    }
    for (final entry in chain.skip(start)) {
      final type = entry['type'];
      if (type != 'user' && type != 'assistant') continue;
      final message = asMap(entry['message']);
      if (type == 'assistant' && message['model'] == '<synthetic>') continue;
      final content = message['content'];
      final hasContent = switch (content) {
        final String text => text.trim().isNotEmpty,
        final List<Object?> list => list.any((raw) {
          final block = asMap(raw);
          return block['type'] != 'text' ||
              '${block['text'] ?? ''}'.trim().isNotEmpty;
        }),
        _ => false,
      };
      if (!hasContent) continue;
      return type == 'user' && entry['isCompactSummary'] == true;
    }
    return false;
  }

  /// Tells the model of its context: the reminders with the first
  /// message, and (when [inline]) where it works in a system message after
  /// it, with the turn's settings; system messages in a row made one.
  void _addContext(
    List<Map<String, Object?>> conversation, {
    required bool inline,
    required Map<String, Object?> settings,
    required bool firstIsCompactSummary,
  }) {
    if (conversation.isEmpty) return;
    final first = conversation.first;
    var firstBlocks = _asBlocks(first['content']);
    // Only block 0 of a real compact summary entry can contain a carried-over
    // deferred-tool reminder; never inspect or rewrite user-authored messages.
    final compactBlockText =
        firstIsCompactSummary &&
            firstBlocks.isNotEmpty &&
            firstBlocks.first['type'] == 'text'
        ? '${firstBlocks.first['text'] ?? ''}'
        : null;
    final compactMatches = compactBlockText == null
        ? const <RegExpMatch>[]
        : deferredToolsReminderPattern.allMatches(compactBlockText).toList();
    final compactHasDeferred = compactMatches.isNotEmpty;

    var firstModified = false;
    final reminders = <Map<String, Object?>>[];
    var promptHasDeferred = false;
    for (final text in prompt.reminders) {
      final trimmed = text.trim();
      if (trimmed.isEmpty) continue;
      if (deferredToolsReminderPattern.hasMatch(trimmed)) {
        promptHasDeferred = true;
        if (compactHasDeferred && compactBlockText != null) {
          if (compactMatches.length == 1 &&
              compactMatches.single.group(0) == trimmed) {
            continue;
          }
          // Refresh an outdated or duplicated carried-over block in-place.
          var replacedFirst = false;
          final updated = compactBlockText.replaceAllMapped(
            deferredToolsReminderPattern,
            (_) {
              if (!replacedFirst) {
                replacedFirst = true;
                return trimmed;
              }
              return '';
            },
          ).trim();
          if (replacedFirst) {
            firstBlocks = [
              if (updated.isNotEmpty) {...firstBlocks.first, 'text': updated},
              ...firstBlocks.skip(1),
            ];
            firstModified = true;
            continue;
          }
        }
      }
      reminders.add({'type': 'text', 'text': text});
    }
    if (!promptHasDeferred && compactHasDeferred && compactBlockText != null) {
      // Deferred servers were all disabled/removed after compaction: strip the
      // stale carried-over block and drop the block if it becomes empty.
      final stripped = compactBlockText
          .replaceAll(deferredToolsReminderPattern, '')
          .trim();
      firstBlocks = [
        if (stripped.isNotEmpty) {...firstBlocks.first, 'text': stripped},
        ...firstBlocks.skip(1),
      ];
      firstModified = true;
    }
    if (reminders.isNotEmpty || firstModified) {
      final combined = [...reminders, ...firstBlocks];
      conversation[0] = {
        ...first,
        'content': combined.isEmpty
            ? [
                {'type': 'text', 'text': '(compacted)'},
              ]
            : combined,
      };
    }
    if (inline && prompt.context.trim().isNotEmpty) {
      conversation.insert(1, {
        'role': 'system',
        'content': [
          {'type': 'text', 'text': prompt.context},
        ],
        'output_config': ?settings['output_config'],
      });
    }
    for (var i = conversation.length - 1; i > 0; i--) {
      final message = conversation[i];
      final before = conversation[i - 1];
      if (message['role'] != 'system' || before['role'] != 'system') continue;
      final text = [
        for (final m in [before, message])
          for (final block in _asBlocks(m['content'])) '${block['text']}',
      ].join('\n\n');
      conversation[i - 1] = {
        ...before,
        'content': [
          {'type': 'text', 'text': text},
        ],
      };
      conversation.removeAt(i);
    }
  }

  /// Tells the model of plan mode (or that it just left plan mode) with the
  /// last message. Added after the cache is marked: the reminder is gone from
  /// it next turn, and a cache ending on it would never be read.
  void _addPlanReminder(List<Map<String, Object?>> conversation) {
    if (conversation.isEmpty || !isMain) return;
    final last = conversation.last;
    if (last['role'] == 'assistant') return;
    final String? reminder;
    if (session.permissionMode == 'plan') {
      reminder = planModeReminder(
        planFile: session.planFilePath,
        exists: session.planExists,
      );
    } else if (session.wasInPlan) {
      reminder = planExitedReminder(session.planFilePath);
    } else {
      reminder = null;
    }
    if (reminder == null) return;
    conversation[conversation.length - 1] = {
      ...last,
      'content': [
        ..._asBlocks(last['content']),
        {'type': 'text', 'text': reminder},
      ],
    };
  }

  static List<Map<String, Object?>> _asBlocks(Object? content) =>
      switch (content) {
        final String text => [
          {'type': 'text', 'text': text},
        ],
        final List<Object?> blocks => [for (final b in blocks) asMap(b)],
        _ => const [],
      };

  /// Marks where the cache ends: the last message, and (for [last] 2) the
  /// user's message before it, so the next turn reads what this one wrote.
  static void _markCache(
    List<Map<String, Object?>> conversation, {
    required int last,
  }) {
    var marked = 0;
    for (var i = conversation.length - 1; i >= 0 && marked < last; i--) {
      final message = conversation[i];
      if (i != conversation.length - 1 && message['role'] != 'user') continue;
      final blocks = _asBlocks(message['content']);
      if (blocks.isEmpty) continue;
      final lastIndex = blocks.lastIndexWhere(
        (b) => b['type'] != 'thinking' && b['type'] != 'redacted_thinking',
      );
      if (lastIndex < 0) continue;
      blocks[lastIndex] = {
        ...blocks[lastIndex],
        'cache_control': {'type': 'ephemeral'},
      };
      conversation[i] = {...message, 'content': blocks};
      marked++;
    }
  }

  Future<_Answer> _ask(CancelToken cancel) async {
    var attempts = 0;
    while (true) {
      attempts++;
      final injectPlanExited =
          isMain && session.permissionMode != 'plan' && session.wasInPlan;
      final request = buildRequest();
      try {
        final answer = await _stream(request, cancel);
        if (injectPlanExited) session.wasInPlan = false;
        return answer;
      } on ApiError catch (error) {
        // A model the provider does not have (a subagent's `haiku`): the
        // session's own.
        if (error.status == 404 &&
            model != session.resolvedModel &&
            attempts <= 3) {
          model = session.resolvedModel;
          continue;
        }
        if (attempts > 3 || error.status != 400) {
          if (error.authentication &&
              session.settings.apiKeyHelper != null &&
              attempts == 1) {
            session.resetClient();
            continue;
          }
          rethrow;
        }
        // What this model or provider does not take: asked again without.
        final message = error.message.toLowerCase();
        if (message.contains('beta') &&
            request.betas.any(
              (beta) => const [
                _thinkingBeta,
                _contextBeta,
                _effortBeta,
              ].contains(beta),
            ) &&
            !_refusedBetas.contains(model)) {
          _refusedBetas.add(model);
          continue;
        }
        // System messages within the conversation not taken: the layout
        // of other providers from now on.
        if (_systemMessages &&
            message.contains('system') &&
            (message.contains('role') || message.contains('message'))) {
          _refusedBetas.add(model);
          continue;
        }
        if ((message.contains('context_management') ||
                message.contains('clear_thinking')) &&
            request.body.containsKey('context_management')) {
          _refusedContextEdits.add(model);
          continue;
        }
        if (message.contains('display') &&
            asMap(request.body['thinking']).containsKey('display')) {
          _refusedDisplay.add(model);
          continue;
        }
        if (message.contains('thinking') && !_refusedThinking.contains(model)) {
          _refusedThinking.add(model);
          continue;
        }
        if ((message.contains('effort') || message.contains('output_config')) &&
            !_refusedEffort.contains(model)) {
          _refusedEffort.add(model);
          continue;
        }
        if (message.contains('max_tokens') &&
            (_maxOutput[model] ?? 1 << 30) > 8192) {
          final limit = RegExp(r'(\d{4,6})')
              .allMatches(error.message)
              .map((m) => int.parse(m[1]!))
              .where(
                (n) => n >= 1024 && n < (request.body['max_tokens'] as int),
              )
              .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
          _maxOutput[model] = limit ?? 8192;
          continue;
        }
        rethrow;
      }
    }
  }

  Future<_Answer> _stream(ModelRequest request, CancelToken cancel) async {
    if (isMain) session.emitSystem('status', {'status': 'requesting'});
    final started = DateTime.now();
    var accumulator = MessageAccumulator();
    final pending =
        <
          ({
            String uuid,
            Map<String, Object?> entry,
            Map<String, Object?> shownMessage,
            bool isToolUse,
            String? toolName,
          })
        >[];
    final blocks = <Map<String, Object?>>[];

    void abandonAttempt({bool keepNonTool = false}) {
      if (isMain && accumulator.openBlocks.isNotEmpty) {
        final from = accumulator.openBlocks.reduce(math.min);
        _emit({
          'type': 'stream_event',
          'event': const {'type': 'message_stop'},
          'abandoned_blocks': {
            'api_message_id': accumulator.id,
            'from_block_index': from,
          },
          'parent_tool_use_id': null,
          'uuid': newUuid(),
        });
      }
      for (final item in pending) {
        if (keepNonTool && !item.isToolUse) {
          store.append(item.entry);
          continue;
        }
        if (isMain) {
          _emit({
            'type': 'tombstone',
            'message': {'uuid': item.uuid, 'message': item.shownMessage},
          });
        }
      }
      pending.clear();
      blocks.clear();
      accumulator = MessageAccumulator();
    }

    try {
      await for (final event in session.client.stream(
        request,
        cancel: cancel,
        onRetry: (info) => session.emitSystem('api_retry', {
          'attempt': info.attempt,
          'max_retries': info.maxRetries,
          'retry_delay_ms': info.delay.inMilliseconds,
          'error_status': ?info.status,
          'error': ?info.message,
        }),
      )) {
        if (event['type'] == 'stream_restart') {
          // What was streamed of the answer cut off is abandoned before retry
          // so no orphan tool_use blocks remain in JSONL or UI.
          abandonAttempt();
          continue;
        }
        if (isMain) {
          _emit({
            'type': 'stream_event',
            'event': event,
            'parent_tool_use_id': null,
            'uuid': newUuid(),
          });
        }
        final finished = accumulator.add(event);
        if (finished != null) {
          blocks.add(finished.block);
          pending.add(_stageBlock(accumulator, finished.block));
        }
      }
    } on Cancelled {
      _countUsage(accumulator, started);
      abandonAttempt(keepNonTool: true);
      rethrow;
    } on Object {
      abandonAttempt();
      rethrow;
    }
    // Commit all blocks of the completed message to JSONL in order only after
    // `message_stop` confirms the answer did not truncate mid-stream.
    for (final item in pending) {
      store.append(item.entry);
      if (item.isToolUse && item.toolName != null) {
        run.toolUses++;
        run.lastTool = item.toolName;
        run.onToolUse?.call(item.toolName!);
      }
    }
    _countUsage(accumulator, started);
    if (isMain) {
      session.lastUsage = {...accumulator.usage};
      session.requested = true;
    }
    for (final block in blocks) {
      if (block['type'] == 'text') {
        final text = '${block['text'] ?? ''}'.trim();
        if (text.isNotEmpty) _lastText = text;
      }
    }
    return _Answer(
      blocks,
      accumulator.stopReason,
      accumulator.usage,
      stopDetails: accumulator.stopDetails,
      requestId: accumulator.requestId,
      messageId: accumulator.id,
    );
  }

  void _countUsage(MessageAccumulator accumulator, DateTime started) {
    if (!accumulator.started) return;
    _requests++;
    _apiTime += DateTime.now().difference(started);
    final usage = accumulator.usage;
    for (final key in _usage.keys) {
      _usage[key] = (asInt(_usage[key]) ?? 0) + (asInt(usage[key]) ?? 0);
    }
    session.addUsage(accumulator.model ?? model, usage);
    run.tokens +=
        (asInt(usage['input_tokens']) ?? 0) +
        (asInt(usage['cache_read_input_tokens']) ?? 0) +
        (asInt(usage['cache_creation_input_tokens']) ?? 0) +
        (asInt(usage['output_tokens']) ?? 0);
  }

  /// Stages [block] of the streaming answer and tells the host live; the
  /// persisted JSONL entry is appended only once the message finishes so a
  /// mid-stream disconnect/retry never leaves orphan `tool_use` branches on
  /// disk.
  ({
    String uuid,
    Map<String, Object?> entry,
    Map<String, Object?> shownMessage,
    bool isToolUse,
    String? toolName,
  })
  _stageBlock(MessageAccumulator accumulator, Map<String, Object?> block) {
    Map<String, Object?> messageOf(Map<String, Object?> block) => {
      'id': accumulator.id,
      'type': 'message',
      'role': 'assistant',
      'model': accumulator.model ?? model,
      'content': [block],
      'stop_reason': null,
      'stop_sequence': null,
      'usage': {...accumulator.usage},
    };
    final uuid = newUuid();
    final entry = <String, Object?>{
      'type': 'assistant',
      'message': messageOf(block),
      'uuid': uuid,
      'requestId': ?accumulator.requestId,
      if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
    };
    var shown = block;
    final isToolUse = block['type'] == 'tool_use';
    final rawToolName = isToolUse ? '${block['name']}' : null;
    var reportedToolName = rawToolName;
    if (isToolUse) {
      if (rawToolName == McpCallTool.toolName) {
        reportedToolName =
            McpCallTool.targetNameFromInput(asMap(block['input'])) ??
            rawToolName;
      } else if (tools.find('$rawToolName') case final tool?) {
        final input = _safelyMap(
          () => tool.observableInput(asMap(block['input']), session),
        );
        if (input != null) shown = {...block, 'input': input};
      }
    }
    final shownMessage = messageOf(shown);
    _emit({
      'type': 'assistant',
      'message': shownMessage,
      'parent_tool_use_id': _parent,
      'uuid': uuid,
    });
    return (
      uuid: uuid,
      entry: entry,
      shownMessage: shownMessage,
      isToolUse: isToolUse,
      toolName: reportedToolName,
    );
  }

  /// Ends the turn with what went wrong said, as the model would say it.
  LoopResult _failed(
    String error, {
    String? stopReason,
    Map<String, Object?>? stopDetails,
    String? requestId,
  }) {
    if (isMain) {
      session.hooks.notify(HookEvent.stopFailure, {
        ..._who,
        'error': error,
        'last_assistant_message': _lastText,
      });
    }
    final message = {
      'id': 'msg_${randomId(20)}',
      'type': 'message',
      'role': 'assistant',
      'model': '<synthetic>',
      'content': [
        {'type': 'text', 'text': error},
      ],
      'stop_reason': stopReason ?? 'stop_sequence',
      'stop_sequence': '',
      'stop_details': ?stopDetails,
      'usage': const {'input_tokens': 0, 'output_tokens': 0},
    };
    final entry = store.append({
      'type': 'assistant',
      'message': message,
      'isApiErrorMessage': true,
      'requestId': ?requestId,
      if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
    });
    // The main agent's error is the result's to tell.
    if (!isMain) {
      _emit({
        'type': 'assistant',
        'message': message,
        'parent_tool_use_id': _parent,
        'uuid': entry['uuid'],
        'error': 'api_error',
      });
    }
    return _result('error', error: error, stopReason: stopReason);
  }

  static String _describe(ApiError error) {
    if (error.authentication) {
      return 'API Error: ${error.status ?? ''} ${error.message} · Check the '
              'API key (or the provider set up in BaoCode)'
          .replaceAll('  ', ' ');
    }
    if (error.promptTooLong) return 'Prompt is too long';
    return error.toString();
  }

  static String _describeRefusal(_Answer answer) {
    final category = '${answer.stopDetails?['category'] ?? ''}'.trim();
    final explanation = '${answer.stopDetails?['explanation'] ?? ''}'.trim();
    final String text;
    if (explanation.isNotEmpty) {
      text =
          category.isNotEmpty &&
              !explanation.toLowerCase().contains(category.toLowerCase())
          ? 'The model declined to answer ($category): $explanation'
          : 'The model declined to answer: $explanation';
    } else if (category.isNotEmpty) {
      text =
          'The model declined to answer because its safety filters flagged '
          'this request (category: $category). Try rephrasing your message, '
          'switching models, or starting a new session.';
    } else {
      text =
          'The model declined to answer this request because of its safety '
          'filters. Try rephrasing your message, switching models, or '
          'starting a new session.';
    }
    return _withAnswerIds(text, answer);
  }

  static String _describeContextWindowExceeded(_Answer answer) =>
      _withAnswerIds(
        'The model stopped because the conversation reached its context window '
        'limit. Use /compact or start a new session to continue.',
        answer,
      );

  static String _withAnswerIds(String text, _Answer answer) {
    final ids = [
      if (answer.requestId case final id? when id.isNotEmpty) 'Request ID: $id',
      if (answer.messageId case final id? when id.isNotEmpty) 'Message ID: $id',
    ];
    return ids.isEmpty ? text : '$text\n${ids.join(' · ')}';
  }

  LoopResult _result(String reason, {String? error, String? stopReason}) =>
      LoopResult(
        reason: reason,
        lastText: _lastText,
        requests: _requests,
        usage: {..._usage},
        apiDuration: _apiTime,
        error: error,
        stopReason: stopReason,
      );

  /// The turn was stopped: the calls left unanswered are answered as
  /// stopped, and the model told.
  LoopResult _interrupted({
    required bool during,
    List<_Call> calls = const [],
  }) {
    for (final call in calls) {
      if (call.done) continue;
      call.done = true;
      _appendResult(
        call,
        const ToolOutput('The user interrupted this tool call.', isError: true),
        emitResult: false,
      );
    }
    _appendUser(
      during
          ? '[Request interrupted by user for tool use]'
          : '[Request interrupted by user]',
      emitIt: false,
    );
    return _result('interrupted');
  }

  // --- Messages kept --------------------------------------------------------------

  Map<String, Object?> _appendUser(
    String text, {
    bool meta = false,
    bool emitIt = true,
  }) {
    final entry = store.append({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
      if (meta) 'isMeta': true,
      if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
    });
    if (emitIt) {
      _emit({
        'type': 'user',
        'message': entry['message'],
        'parent_tool_use_id': _parent,
        'uuid': entry['uuid'],
        if (meta) 'isMeta': true,
      });
    }
    return entry;
  }

  /// A message sent while the turn ran, taken up now.
  void _appendQueued(Map<String, Object?> message) {
    if (!isMain) {
      final entry = store.append({
        'type': 'user',
        'message': asMap(message['message']),
        'agentId': run.agentId,
        'isSidechain': true,
      });
      _emit({
        'type': 'user',
        'message': entry['message'],
        'parent_tool_use_id': _parent,
        'uuid': entry['uuid'],
      });
      return;
    }
    final uuid = asString(message['uuid']) ?? newUuid();
    _emit({
      'type': 'command_lifecycle',
      'command_uuid': uuid,
      'state': 'started',
    });
    final entry = store.append({
      'type': 'user',
      'message': asMap(message['message']),
      'uuid': uuid,
    });
    session.checkpoints.begin(uuid);
    _emit({
      'type': 'user',
      'message': entry['message'],
      'parent_tool_use_id': null,
      'uuid': uuid,
      'isReplay': true,
      'timestamp': entry['timestamp'],
    });
  }

  void _appendResult(_Call call, ToolOutput output, {bool emitResult = true}) {
    final content = output.content;
    final block = <String, Object?>{
      'type': 'tool_result',
      'tool_use_id': call.id,
      'content': content is String && content.isEmpty ? '(no output)' : content,
      if (output.isError) 'is_error': true,
    };
    call.sent = block['content'];
    final entry = store.append({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [block],
      },
      'toolUseResult': ?output.result,
      if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
    });
    if (emitResult) {
      _emit({
        'type': 'user',
        'message': entry['message'],
        'parent_tool_use_id': _parent,
        'uuid': entry['uuid'],
        'tool_use_result': ?output.result,
      });
    }
    for (final followUp in output.followUp) {
      final extra = store.append({
        'type': 'user',
        'message': {'role': 'user', 'content': followUp['content']},
        if (followUp['isMeta'] == true) 'isMeta': true,
        if (!isMain) ...{'agentId': run.agentId, 'isSidechain': true},
      });
      _emit({
        'type': 'user',
        'message': extra['message'],
        'parent_tool_use_id': _parent,
        'uuid': extra['uuid'],
        if (followUp['isMeta'] == true) 'isMeta': true,
      });
    }
  }

  // --- Tool calls -------------------------------------------------------------------

  /// Runs [calls]: those that may run together at once, the others in
  /// turn. Returns whether a hook stopped the turn.
  Future<bool> _runCalls(List<_Call> calls, CancelToken cancel) async {
    final groups = <List<_Call>>[];
    var groupSafe = false;
    for (final call in calls) {
      final tool = tools.find(call.name);
      final bool safe;
      if (tool is McpCallTool) {
        safe = switch (McpCallTool.resolve(call.input, tools)) {
          McpCallResolved(:final target, :final arguments) => _safely(
            () => target.isConcurrencySafe(arguments),
          ),
          McpCallInvalid() => false,
        };
      } else {
        safe =
            tool != null && _safely(() => tool.isConcurrencySafe(call.input));
      }
      if (safe && groupSafe && groups.isNotEmpty) {
        groups.last.add(call);
      } else {
        groups.add([call]);
      }
      groupSafe = safe;
    }
    var stopped = false;
    for (final group in groups) {
      if (cancel.isCancelled) break;
      if (group.length == 1) {
        if (await _runCall(group.single, cancel)) stopped = true;
      } else {
        final results = await Future.wait([
          for (final call in group) _runCall(call, cancel),
        ]);
        if (results.any((r) => r)) stopped = true;
      }
      if (stopped) break;
    }
    return stopped;
  }

  static Map<String, Object?>? _safelyMap(
    Map<String, Object?> Function() make,
  ) {
    try {
      return make();
    } on Object {
      return null;
    }
  }

  static bool _safely(bool Function() test) {
    try {
      return test();
    } on Object {
      return false;
    }
  }

  /// Runs one call, from its checks to its answer. Returns whether a hook
  /// stopped the turn.
  Future<bool> _runCall(_Call call, CancelToken cancel) async {
    final tool = tools.find(call.name);
    final context = ToolContext(
      session: session,
      run: run,
      toolUseId: call.id,
      cancel: CancelToken(cancel),
    );
    ToolOutput output;
    var stop = false;
    try {
      if (tool == null) {
        if (tools.findMcp(call.name) != null) {
          output = ToolOutput.error(
            '<tool_use_error>Tool "${call.name}" is a deferred MCP tool and '
            'cannot be called directly. Call ToolSearch(query: '
            '"select:${call.name}") to inspect its input_schema, then invoke '
            'it via McpCall(name: "${call.name}", arguments: {...}).'
            '</tool_use_error>',
          );
        } else {
          output = ToolOutput.error(
            '<tool_use_error>There is no tool named ${call.name}.</tool_use_error>',
          );
        }
      } else if (call.input.containsKey('_unparsed')) {
        output = ToolOutput.error(
          '<tool_use_error>The input was not valid JSON.</tool_use_error>',
        );
      } else {
        Tool? effectiveTool;
        Map<String, Object?>? effectiveInput;
        String? invalid;
        if (tool is McpCallTool) {
          await session.mcp.waitForPendingRefresh();
          switch (McpCallTool.resolve(call.input, tools)) {
            case McpCallInvalid(:final message):
              invalid = message;
            case McpCallResolved(:final target, :final arguments):
              final observed =
                  _safelyMap(
                    () => target.observableInput(arguments, session),
                  ) ??
                  arguments;
              final targetInvalid = await target.validate(observed, context);
              if (targetInvalid != null) {
                invalid =
                    'Invalid arguments for ${target.name}: $targetInvalid.\n'
                    'Expected input_schema: '
                    '${McpCallTool.compactSchema(target.inputSchema)}';
              } else {
                effectiveTool = target;
                effectiveInput = observed;
                call.resolvedName = target.name;
                call.resolvedInput = observed;
              }
          }
        } else {
          var input = coerceInput(tool.inputSchema, call.input);
          input =
              _safelyMap(() => tool.observableInput(input, session)) ?? input;
          invalid =
              validateSchema(tool.inputSchema, input) ??
              await tool.validate(input, context);
          effectiveTool = tool;
          effectiveInput = input;
        }
        if (invalid != null ||
            effectiveTool == null ||
            effectiveInput == null) {
          output = ToolOutput.error(
            '<tool_use_error>${invalid ?? 'Invalid tool call.'}</tool_use_error>',
          );
        } else {
          final targetTool = effectiveTool;
          var input = effectiveInput;
          final verdict = await _authorize(targetTool, input, context);
          switch (verdict) {
            case PermissionAllow(:final updatedInput):
              input = updatedInput ?? input;
              if (tool is McpCallTool) {
                call.resolvedInput = input;
              } else {
                call.input = input;
              }
              output = await _execute(targetTool, input, context);
            case PermissionDeny(:final message, :final interrupt):
              denials.add({
                'tool_name': targetTool.name,
                'tool_use_id': call.id,
                'tool_input': input,
              });
              session.hooks.notify(HookEvent.permissionDenied, {
                ..._who,
                'tool_name': targetTool.name,
                'tool_input': input,
                'tool_use_id': call.id,
                'reason': message,
                'mcp_server': ?_mcpServer(targetTool),
              }, query: targetTool.name);
              session.emitSystem('permission_denied', {
                'tool_use_id': call.id,
                'tool_name': targetTool.name,
                'message': message,
              });
              output = ToolOutput(message, isError: true);
              if (interrupt) cancel.cancel('denied');
              if (targetTool.endsTurnWhenDenied &&
                  verdict.reasonType == 'user') {
                _endsTurn = true;
              }
            default:
              output = ToolOutput.error('Permission was not granted.');
          }
          if (verdict is PermissionDeny && verdict.reasonType == 'hookStop') {
            stop = true;
          }
        }
      }
    } on Cancelled {
      return false;
    }
    if (cancel.isCancelled && !call.done) {
      // Answered as stopped by [_interrupted].
      return false;
    }
    call.done = true;
    _appendResult(call, output);
    return stop;
  }

  Future<ToolOutput> _execute(
    Tool tool,
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    ToolOutput output;
    final took = Stopwatch()..start();
    try {
      output = await tool.call(input, context);
    } on ToolFailure catch (failure) {
      output = ToolOutput.error(failure.message, result: failure.result);
    } on Cancelled {
      rethrow;
    } on Object catch (error) {
      output = ToolOutput.error('Error: $error');
    }
    final event = output.isError
        ? HookEvent.postToolUseFailure
        : HookEvent.postToolUse;
    if (session.hooks.has(event)) {
      final post = await session.hooks.run(
        event,
        {
          ..._who,
          'tool_name': tool.name,
          'tool_input': input,
          if (!output.isError) 'tool_response': output.result ?? output.text,
          'tool_use_id': context.toolUseId,
          if (output.isError) ...{
            'error': output.text,
            'is_interrupt': context.cancel.isCancelled,
          },
          'duration_ms': took.elapsedMilliseconds,
          'mcp_server': ?_mcpServer(tool),
        },
        query: tool.name,
        cancel: context.cancel,
      );
      _notifyHookMessages(post);
      final notes = [
        if (post.blocked) '$event hook feedback:\n${post.blockReason}',
        ...post.additionalContext,
      ];
      if (notes.isNotEmpty) {
        output = ToolOutput(
          [
            ..._contentBlocks(output.content),
            for (final note in notes)
              {
                'type': 'text',
                'text': '<system-reminder>\n$note\n</system-reminder>',
              },
          ],
          isError: output.isError,
          result: output.result,
          followUp: output.followUp,
        );
      }
    }
    return output;
  }

  static List<Map<String, Object?>> _contentBlocks(Object content) =>
      switch (content) {
        final String text => [
          if (text.isNotEmpty) {'type': 'text', 'text': text},
        ],
        final List<Object?> blocks => [for (final b in blocks) asMap(b)],
        _ => [
          {'type': 'text', 'text': '$content'},
        ],
      };

  void _notifyHookMessages(HookOutcome outcome) {
    for (final message in [...outcome.systemMessages, ...outcome.errors]) {
      session.emitSystem('informational', {
        'level': outcome.errors.contains(message) ? 'warning' : 'notice',
        'content': message,
      });
    }
  }

  /// Whether [tool] may run with [input]: hooks, rules, the mode, the
  /// classifier, the user.
  Future<PermissionDecision> _authorize(
    Tool tool,
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    var current = input;
    PermissionDecision? decided;
    if (session.hooks.has(HookEvent.preToolUse)) {
      final pre = await session.hooks.run(
        HookEvent.preToolUse,
        {
          ..._who,
          'tool_name': tool.name,
          'tool_input': input,
          'tool_use_id': context.toolUseId,
          'mcp_server': ?_mcpServer(tool),
        },
        query: tool.name,
        cancel: context.cancel,
      );
      _notifyHookMessages(pre);
      if (pre.stop) {
        return PermissionDeny(
          pre.stopReason ?? 'A hook stopped the turn.',
          reasonType: 'hookStop',
        );
      }
      current = pre.updatedInput ?? input;
      if (pre.blocked || pre.decision == 'deny') {
        return PermissionDeny(
          pre.decisionReason ??
              pre.blockReason.trim().nullIfEmpty ??
              'Blocked by a PreToolUse hook',
          reasonType: 'hook',
        );
      }
      if (pre.decision == 'allow') {
        return PermissionAllow(updatedInput: current, reason: 'hook');
      }
      if (pre.decision == 'ask') {
        decided = PermissionAsk(
          message: pre.decisionReason,
          reasonType: 'hook',
        );
      }
    }
    final decision =
        decided ?? await session.permissions.check(tool, current, context);
    switch (decision) {
      case PermissionAllow(:final updatedInput, :final reason):
        return PermissionAllow(
          updatedInput: updatedInput ?? current,
          reason: reason,
        );
      case PermissionDeny():
        return decision;
      case PermissionAsk():
        return _askUser(tool, current, context, decision);
      case PermissionPassthrough(:final suggestions):
        return _askUser(
          tool,
          current,
          context,
          PermissionAsk(suggestions: suggestions),
        );
    }
  }

  Future<PermissionDecision> _askUser(
    Tool tool,
    Map<String, Object?> input,
    ToolContext context,
    PermissionAsk ask,
  ) async {
    final mode = run.permissionMode;
    final userOnly =
        ask.requiresUserInteraction || tool.requiresUserInteraction;
    if (mode == 'dontAsk' && !userOnly) {
      return PermissionDeny(
        'Permission to use ${tool.name} has not been granted, and the session '
        'does not ask (don\'t-ask mode).',
        reasonType: 'mode',
      );
    }
    final classifies =
        mode == 'auto' ||
        (mode == 'plan' && session.settings.useAutoModeDuringPlan == true);
    if (classifies &&
        !userOnly &&
        ask.classifierApprovable &&
        ask.matchedAskRule == null) {
      final verdict = await _classify(
        tool,
        input,
        context,
        plan: mode == 'plan',
      );
      if (verdict != null) return verdict;
    }
    if (session.hooks.has(HookEvent.permissionRequest)) {
      final hook = await session.hooks.run(
        HookEvent.permissionRequest,
        {
          ..._who,
          'tool_name': tool.name,
          'tool_input': input,
          'permission_suggestions': ask.suggestions,
          'mcp_server': ?_mcpServer(tool),
        },
        query: tool.name,
        cancel: context.cancel,
      );
      if (hook.permissionRequest case final answer?) {
        if (answer['behavior'] == 'allow') {
          return PermissionAllow(
            updatedInput: switch (answer['updatedInput']) {
              final Map<Object?, Object?> updated =>
                updated.cast<String, Object?>(),
              _ => input,
            },
            reason: 'hook',
          );
        }
        if (answer['behavior'] == 'deny') {
          return PermissionDeny(
            asString(answer['message']) ?? 'Denied by a PermissionRequest hook',
            reasonType: 'hook',
            interrupt: answer['interrupt'] == true,
          );
        }
      }
    }
    final Map<String, Object?> response;
    try {
      response = await context.cancel.guard(
        session.hostRequest('can_use_tool', {
          'tool_name': tool.name,
          'display_name': tool.name,
          'input': input,
          'tool_use_id': context.toolUseId,
          'permission_suggestions': ask.suggestions,
          'description': ?tool.describe(input),
          'decision_reason': ?ask.message,
          'decision_reason_type': ?ask.reasonType,
          'matched_ask_rule': ?ask.matchedAskRule,
          'classifier_approvable': ask.classifierApprovable,
          'requires_user_interaction': userOnly,
          'blocked_path': ?ask.blockedPath,
          if (!isMain) 'agent_id': run.agentId,
        }, cancel: context.cancel),
      );
    } on Cancelled {
      rethrow;
    } on Object catch (error) {
      return PermissionDeny(
        'Permission could not be asked for: $error',
        reasonType: 'other',
      );
    }
    if (response['behavior'] == 'allow') {
      _applyUpdates(asList(response['updatedPermissions']));
      return PermissionAllow(
        updatedInput: switch (response['updatedInput']) {
          final Map<Object?, Object?> updated when updated.isNotEmpty =>
            updated.cast<String, Object?>(),
          _ => input,
        },
        reason: 'user',
      );
    }
    final message = asText(response['message']);
    return PermissionDeny(
      message ??
          'The user said no to this call, so it was not made (an edit, say, '
              'was not written). Stop here, and wait for the user to say how '
              'to go on.',
      reasonType: 'user',
      interrupt: response['interrupt'] == true,
    );
  }

  /// Applies what the user allowed from now on.
  void _applyUpdates(List<Object?> updates) {
    for (final raw in updates) {
      final update = asMap(raw);
      final destination =
          SettingsSource.parse(update['destination']) ?? SettingsSource.session;
      switch (update['type']) {
        case 'addRules' || 'replaceRules':
          final rules = [
            for (final rule in asList(update['rules'])) ruleString(asMap(rule)),
          ];
          final behavior = asString(update['behavior']) ?? 'allow';
          session.settings.addRules(rules, behavior, destination);
          session.reloadSettings();
        case 'setMode':
          if (asString(update['mode']) case final mode?) {
            session.setPermissionMode(mode);
          }
        case 'addDirectories':
          final dirs = [...asList(update['directories']).whereType<String>()];
          session.sessionDirectories.addAll(dirs);
          for (final dir in dirs) {
            session.hooks.notify(HookEvent.directoryAdded, {
              'directory': dir,
              'destination': destination.wire,
            });
          }
          if (destination != SettingsSource.session) {
            session.settings.addDirectories(dirs, destination);
            session.reloadSettings();
          }
      }
    }
  }

  /// Auto mode's classifier on a call: allowed, refused, or null to ask
  /// the user (it could not tell).
  Future<PermissionDecision?> _classify(
    Tool tool,
    Map<String, Object?> input,
    ToolContext context, {
    required bool plan,
  }) async {
    try {
      final transcript = transcriptText(store.apiMessages(), maxChars: 12000);
      final action =
          '${tool.name}: ${_actionText(input)}'
          '${plan ? '\n(The session is in plan mode: only actions that change nothing may be allowed.)' : ''}';
      final answer = await session.quickQuery(
        system: classifierSystem,
        prompt: classifierPrompt(transcript, action),
        model: session.resolvedModel,
        cancel: context.cancel,
        maxTokens: 400,
      );
      final json = extractJson(answer);
      switch (json['decision']) {
        case 'allow':
          return PermissionAllow(updatedInput: input, reason: 'classifier');
        case 'block':
          return PermissionDeny(
            'Blocked by auto mode: ${asText(json['reason']) ?? 'this action could be risky'}. '
            'Find a safer way, or ask the user to run it themselves.',
            reasonType: 'classifier',
          );
      }
    } on Cancelled {
      rethrow;
    } on Object {
      // Asked of the user instead.
    }
    return null;
  }

  static String _actionText(Map<String, Object?> input) {
    final text = input.entries
        .where((e) => e.key != 'content' || '${e.value}'.length < 2000)
        .map((e) => '${e.key}: ${e.value}')
        .join('\n');
    return text.length > 4000 ? '${text.substring(0, 4000)}…' : text;
  }

  /// Which subagent a hook fires in: nothing for the main agent.
  Map<String, Object?> get _who => isMain
      ? const {}
      : {'agent_id': run.agentId, 'agent_type': run.agentType ?? ''};

  /// The server of an MCP tool, as hooks are told it.
  static Map<String, Object?>? _mcpServer(Tool tool) => tool is McpTool
      ? {
          'name': tool.server.name,
          'source': tool.server.scope == 'flag' ? 'dynamic' : tool.server.scope,
        }
      : null;

  /// The work in the background that will wake the session, for the Stop
  /// hooks to tell a session done from one waiting.
  List<Map<String, Object?>> _backgroundTasks() => [
    for (final task in session.tasks.running)
      if (task.backgrounded)
        {
          'id': task.id,
          'type': task.isShell ? 'shell' : 'subagent',
          'status': task.status.name,
          'description': _clip(task.description),
          if (task.command case final command?) 'command': _clip(command),
          if (!task.isShell) 'agent_type': ?task.agentType,
        },
  ];

  /// The session's own scheduled prompts (not those kept on disk).
  List<Map<String, Object?>> _sessionCrons() {
    final scheduler = session.scheduler;
    return [
      for (final job in scheduler.jobs.values)
        if (!job.durable)
          {
            'id': job.id,
            'schedule': job.cron,
            'recurring': job.recurring,
            'prompt': _clip(job.prompt),
          },
      if (scheduler.wakeup case final wakeup?)
        {
          'id': 'wakeup',
          'schedule':
              '${wakeup.at.minute} ${wakeup.at.hour} ${wakeup.at.day} '
              '${wakeup.at.month} *',
          'recurring': false,
          'prompt': _clip(wakeup.prompt),
        },
    ];
  }

  /// The PostToolBatch hooks, once all the calls of an answer have run:
  /// what they add goes to the model with the results. Returns whether
  /// one stopped the turn.
  Future<bool> _batchHooks(List<_Call> calls, CancelToken cancel) async {
    if (!session.hooks.has(HookEvent.postToolBatch)) return false;
    final HookOutcome outcome;
    try {
      outcome = await session.hooks.run(HookEvent.postToolBatch, {
        ..._who,
        'tool_calls': [
          for (final call in calls)
            {
              'tool_name': call.resolvedName ?? call.name,
              'tool_input': call.resolvedInput ?? call.input,
              'tool_use_id': call.id,
              'tool_response': ?call.sent,
            },
        ],
      }, cancel: cancel);
    } on Cancelled {
      return false;
    }
    _notifyHookMessages(outcome);
    if (outcome.stop) return true;
    final notes = [
      if (outcome.blocked)
        'PostToolBatch hook feedback:\n${outcome.blockReason}',
      ...outcome.additionalContext,
    ];
    if (notes.isNotEmpty) _appendUser(notes.join('\n\n'), meta: true);
    return false;
  }

  // --- Stopping ---------------------------------------------------------------------

  /// The Stop (or SubagentStop) hooks' say on ending the turn; null when
  /// the turn was stopped meanwhile.
  Future<HookOutcome?> _stopHooks(bool active, CancelToken cancel) async {
    final event = isMain ? HookEvent.stop : HookEvent.subagentStop;
    if (!session.hooks.has(event)) return HookOutcome.empty;
    try {
      final outcome = await session.hooks.run(
        event,
        {
          ..._who,
          'stop_hook_active': active,
          if (!isMain) 'agent_transcript_path': ?store.file,
          'last_assistant_message': _lastText,
          'background_tasks': _backgroundTasks(),
          'session_crons': _sessionCrons(),
        },
        query: isMain ? null : run.agentType,
        cancel: cancel,
      );
      _notifyHookMessages(outcome);
      return outcome;
    } on Cancelled {
      return null;
    }
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

/// [text], clipped at 1000 characters as hooks are told long values.
String _clip(String text) => text.length <= 1000
    ? text
    : '${text.substring(0, 1000)}… [+${text.length - 1000} chars]';
