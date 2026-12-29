import 'dart:convert';

import '../kernel/kernel_types.dart';
import 'usage_capture.dart';
import 'usage_record.dart';
import 'usage_trace.dart';

typedef ClaudeQuotaReading = ({
  Map<String, double> utilization,
  Map<String, DateTime> resetsAt,
});

/// Claude Code's own calls (as it is logged in: a Claude plan, or
/// Anthropic's API), which go to Anthropic without the model proxy: each
/// read from what the CLI prints of it, for the [UsageLedger] as the
/// proxy's are.
///
/// A streamed one (`stream_event`s) is timed from when the CLI said it was
/// asking (`status: requesting`, else the turn's start or the last tool
/// results) to its `message_stop`; one only seen whole (an `assistant`
/// message, a subagent's) is counted, not timed, and kept at the turn's
/// `result`: its message tells its output only as it began, so the output
/// the CLI's running totals (`modelUsage`) have past those seen is theirs.
/// Calls the CLI makes beside the conversation (a title, a check) are not
/// printed: what else its totals have past those seen (input with it) is
/// kept as one auxiliary call.
///
/// The main agent's calls are told what filled their context by [makeup]
/// (the CLI's count at the turn's end), the conversation's share of it
/// made as large as the call's input: its request is not seen.
///
/// While [tracing], each call's answer is kept with it as the CLI printed
/// it (its events, else its message): its request is not seen.
///
/// One a process: the CLI's totals start over with it.
class ClaudeUsageMeter {
  ClaudeUsageMeter({
    required this.record,
    required this.session,
    this.parentSessionId,
    this.workerId,
    this.workerName,
    this.provider = 'claude-code',
    this.providerName,
    this.quota,
    this.tracing,
    this.makeup,
    this.underway,
    this.maxTraceBody = UsageTraceMessage.maxBody,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Character budget for a call's streamed/assistant trace buffer.
  final int maxTraceBody;

  final void Function(UsageCall call, {UsageTrace? trace}) record;

  /// A call is under way (what it is so far, as [progress] tells), or no
  /// longer is (null): the main agent's asking, and each call streaming.
  final void Function(Object key, UsageCall Function()? progress)? underway;

  /// Whether calls are kept whole (UsageLedger.trace): their answers.
  final bool Function()? tracing;

  /// What filled the main agent's context, as the CLI last counted it
  /// (`get_context_usage`).
  final ContextDetail? Function()? makeup;

  /// The conversation's id as it is now (the CLI tells it at start).
  final String? Function() session;

  /// Optional coordinator session id owning this worker session for immediate
  /// first-packet usage roll-up.
  final String? parentSessionId;

  /// Optional explicit orchestrator worker id and member name snapshot.
  final String? workerId;
  final String? workerName;

  /// Resolves the worker id stamped on recorded calls: explicit [workerId],
  /// else [currentSession] when distinct from [parentSessionId].
  String? effectiveWorkerIdFor(String? currentSession) {
    if (workerId case final id? when id.trim().isNotEmpty) return id.trim();
    final parent = parentSessionId?.trim();
    final self = currentSession?.trim();
    if (parent != null &&
        parent.isNotEmpty &&
        self != null &&
        self.isNotEmpty &&
        self != parent) {
      return self;
    }
    return null;
  }

  final String provider;

  /// The plan or the login it went as ("Claude Max").
  String? providerName;

  /// The plan's limits as last told, by window (`five_hour`: 0 to 1).
  final ClaudeQuotaReading Function()? quota;

  final DateTime Function() _clock;

  /// When the main agent's next request was asked.
  DateTime? _requestedAt;
  String? _model;
  bool _compacted = false;

  /// Calls under way, by their message's id.
  final Map<String, _Call> _open = {};

  /// Those kept, not to be kept twice (their messages' ids, the last few).
  final List<String> _kept = [];

  /// Those done but seen only whole, kept at the turn's end, their output
  /// made up then; with what they were then.
  final List<({_Call call, bool compacted, ClaudeQuotaReading? quota})> _held =
      [];

  /// The subagents started (the Agent tool's calls), by the call's id.
  final Map<String, ({String? type, String? task})> _agents = {};

  /// Of each kind, what the calls kept came to: what the CLI's totals have
  /// past it is its own calls'.
  final _Tokens _seen = _Tokens();

  /// The main agent is to ask: a prompt sent.
  void requested() {
    _requestedAt = _clock();
    _syncUnderway();
  }

  /// The main request whose usage fills the current context, kept after
  /// the call closes so a late duplicate cannot restore provisional usage.
  _Call? _contextCall;

  /// The request owning [mainContextTokens], for rejecting stale async replies.
  Object? get mainContextRequest => _contextCall;

  /// The main agent's latest usable request: its input and output as the
  /// merged usage tells them. A streamed request waits for its stop event,
  /// so a provisional snapshot cannot make the current context jump.
  int? get mainContextTokens {
    final call = _contextCall;
    if (call == null || call.usage.total == 0) return null;
    if (call.streamed && !call.usageFinal) return null;
    return call.usage.total;
  }

  /// Forgets the model's total after the context changes or the CLI's own
  /// completed count supersedes it. The next request starts a new snapshot.
  void clearContext() => _contextCall = null;

  void receive(Map<String, Object?> message) {
    final parent = message['parent_tool_use_id'] as String?;
    switch (message['type']) {
      case 'system':
        _system(message);
      case 'stream_event':
        _stream(_map(message['event']), parent);
      case 'assistant':
        _assistant(message, parent);
      case 'user':
        // Its calls answered: the next request is asked now, and the one
        // before is done.
        _closeLoose(parent);
        if (parent == null) _requestedAt = _clock();
      // The turn is over: what is open is done (cut off, if streaming),
      // and nothing more is asked.
      case 'result':
        _closeAll();
        _requestedAt = null;
        _reconcile(_map(message['modelUsage']));
    }
    _syncUnderway();
  }

  /// Keeps what is still open: the process ends.
  void close() {
    _closeAll();
    _keepHeld();
    _requestedAt = null;
    _syncUnderway();
  }

  /// The calls told [underway], by their keys.
  final Set<Object> _told = {};

  /// The main agent's asking, before its answer begins: its key.
  late final Object _asking = (this, '');

  /// Tells [underway] what is under way now, as against what it was told.
  void _syncUnderway() {
    final tell = underway;
    if (tell == null) return;
    final now = <Object>{
      if (_requestedAt != null && _streaming(null) == null) _asking,
      for (final call in _open.values)
        if (call.streamed) (this, call.id),
    };
    if (now.length == _told.length && _told.containsAll(now)) return;
    for (final key in _told.difference(now)) {
      tell(key, null);
    }
    for (final key in now.difference(_told)) {
      tell(key, switch (key) {
        (_, final String id) when id.isNotEmpty => () => _progress(_open[id]),
        _ => _askingProgress,
      });
    }
    _told
      ..clear()
      ..addAll(now);
  }

  /// The main agent's request asked, nothing of its answer yet.
  UsageCall _askingProgress() {
    final now = _clock();
    final at = _requestedAt ?? now;
    final currentSession = session();
    return UsageCall(
      at: at,
      duration: now.difference(at),
      status: 0,
      provider: provider,
      providerName: providerName,
      protocol: 'anthropic',
      model: _clean(_model ?? ''),
      session: currentSession,
      parentSessionId: parentSessionId,
      workerId: effectiveWorkerIdFor(currentSession),
      workerName: workerName,
    );
  }

  /// [call] streaming, what it is so far.
  UsageCall _progress(_Call? call) {
    if (call == null) return _askingProgress();
    final tokens = call.usage;
    final agent = call.parent == null ? null : _agents[call.parent];
    final currentSession = session();
    return UsageCall(
      at: call.at,
      duration: _clock().difference(call.at),
      headers: call.headers,
      firstToken: call.firstToken,
      status: 0,
      provider: provider,
      providerName: providerName,
      protocol: 'anthropic',
      model: _clean(call.model ?? ''),
      session: currentSession,
      parentSessionId: parentSessionId,
      workerId: effectiveWorkerIdFor(currentSession),
      workerName: workerName,
      requestClass: call.parent == null ? UsageClass.main : UsageClass.subagent,
      agentId: call.parent,
      agentType: agent?.type,
      task: agent?.task,
      input: tokens.input,
      output: tokens.output,
      cacheRead: tokens.cacheRead,
      cacheWrite: tokens.cacheWrite,
    );
  }

  void _closeAll() {
    for (final key in [..._open.keys]) {
      _close(key);
    }
  }

  /// Keeps the calls [_held], [output] more spread over them.
  void _keepHeld([int output = 0]) {
    final held = [..._held];
    _held.clear();
    for (final (i, (:call, :compacted, :quota)) in held.indexed) {
      final share = output ~/ held.length + (i < output % held.length ? 1 : 0);
      _keep(call, compacted: compacted, quota: quota, more: share);
    }
  }

  void _system(Map<String, Object?> message) {
    switch (message['subtype']) {
      case 'init':
        if (message['model'] case final String model) _model = model;
      case 'status' when message['status'] == 'requesting':
        _requestedAt = _clock();
      case 'compact_boundary':
        _compacted = true;
        clearContext();
      // A request that failed, to be tried again: kept as failed.
      case 'api_retry':
        final now = _clock();
        final at = _requestedAt ?? now;
        final currentSession = session();
        record(
          _stamp(
            UsageCall(
              at: at,
              duration: now.difference(at),
              status: _int(message['error_status']) ?? 0,
              error: '${message['error'] ?? 'error'}',
              provider: provider,
              providerName: providerName,
              protocol: 'anthropic',
              model: _clean(_model ?? ''),
              session: currentSession,
              parentSessionId: parentSessionId,
              workerId: effectiveWorkerIdFor(currentSession),
              workerName: workerName,
            ),
          ),
        );
        _requestedAt = now.add(
          Duration(milliseconds: _int(message['retry_delay_ms']) ?? 0),
        );
    }
  }

  void _stream(Map<String, Object?> event, String? parent) {
    switch (event['type']) {
      case 'message_start':
        final message = _map(event['message']);
        final id = message['id'] as String?;
        if (id == null || _kept.contains(id)) return;
        // Its agent's one before, cut off (an error, asked again): done.
        // Left open, it would take this one's events, and the context
        // shown would wait on it for the rest of the turn (#971).
        for (
          var stale = _streaming(parent);
          stale != null;
          stale = _streaming(parent)
        ) {
          _close(stale.id);
        }
        final now = _clock();
        // Its asking known for the main agent's only.
        final asked = parent == null ? _requestedAt : null;
        if (parent == null) _requestedAt = null;
        _open[id] =
            _Call(
                id,
                parent,
                at: asked ?? now,
                timed: asked != null,
                maxEventsBody: maxTraceBody,
              )
              ..streamed = true
              ..model = message['model'] as String? ?? _model
              ..headers = asked == null ? null : now.difference(asked)
              ..events = tracing?.call() ?? false ? StringBuffer() : null
              ..usage.take(_map(message['usage']))
              ..event(event);
        if (parent == null) _contextCall = _open[id];
      case 'content_block_start':
        final call = _streaming(parent)?..event(event);
        final block = _map(event['content_block']);
        if (call != null && block['type'] == 'tool_use') {
          call.tool(block['name'] as String?, block['id'] as String?);
        }
        _firstToken(call, event);
      case 'content_block_delta':
        _firstToken(_streaming(parent)?..event(event), event);
      case 'message_delta':
        final call = _streaming(parent)?..event(event);
        if (call == null) return;
        call.usage.take(_map(event['usage']));
        if (_map(event['delta'])['stop_reason'] case final String reason) {
          call.stopReason = reason;
          if (parent == null && identical(call, _contextCall)) {
            call.usageFinal = true;
          }
        }
      case 'content_block_stop':
        _streaming(parent)?.event(event);
      case 'message_stop':
        if (_streaming(parent) case final call?) {
          call.event(event);
          if (parent == null && identical(call, _contextCall)) {
            call.usageFinal = true;
          }
          _close(call.id);
        }
    }
  }

  /// [call]'s time to first token, where [event] is the first of its
  /// answer itself (not a block opened empty, a signature).
  void _firstToken(_Call? call, Map<String, Object?> event) {
    if (call == null || !call.timed || call.firstToken != null) return;
    if (bringsAnswer(event)) call.firstToken = _clock().difference(call.at);
  }

  /// The call [parent]'s agent is streaming.
  _Call? _streaming(String? parent) {
    for (final call in _open.values) {
      if (call.streamed && call.parent == parent) return call;
    }
    return null;
  }

  void _assistant(Map<String, Object?> message, String? parent) {
    final body = _map(message['message']);
    final blocks = [
      for (final block in body['content'] as List? ?? const [])
        if (block is Map && block['type'] == 'tool_use')
          block.cast<String, Object?>(),
    ];
    // A subagent started: its kind and task, for its calls.
    for (final block in blocks) {
      if ((block['name'], block['id']) case (
        'Agent' || 'Task',
        final String tool,
      )) {
        final input = _map(block['input']);
        _agents[tool] = (
          type: input['subagent_type'] as String?,
          task: (input['description'] ?? input['prompt']) as String?,
        );
      }
    }
    final id = body['id'] as String?;
    if (id == null) return;
    final usage = _map(body['usage']);
    if (_kept.contains(id)) {
      final call = _contextCall;
      if (parent != null || call == null || call.id != id) return;
      _takeAssistantUsage(call, usage, body['stop_reason'] as String?);
      return;
    }
    var call = _open[id];
    if (call == null) {
      // None at all: one of the CLI's own (an API error), not the model's.
      if (_Tokens.of(usage).total == 0) return;
      // Its agent's last one is done: this is the next.
      _closeLoose(parent);
      call = _open[id] =
          _Call(
              id,
              parent,
              at: _clock(),
              timed: false,
              maxEventsBody: maxTraceBody,
            )
            ..model = body['model'] as String? ?? _model
            ..events = tracing?.call() ?? false ? StringBuffer() : null;
    }
    if (parent == null) _contextCall = call;
    // Seen only whole: its messages (a block each) as they came.
    if (!call.streamed) call.assistantBody(body);
    _takeAssistantUsage(call, usage, body['stop_reason'] as String?);
    for (final block in blocks) {
      call.tool(block['name'] as String?, block['id'] as String?);
    }
  }

  /// A whole assistant message refines a call. Once the main request is
  /// final, only advancing usage fields refine its context: a stop reason
  /// says the message is complete, not that its usage is newer.
  void _takeAssistantUsage(
    _Call call,
    Map<String, Object?> usage,
    String? stopReason,
  ) {
    final context = identical(call, _contextCall);
    bool advances(String key, int was) => (_int(usage[key]) ?? 0) > was;
    if (!context ||
        !call.usageFinal ||
        advances('output_tokens', call.usage.output) ||
        advances('cache_read_input_tokens', call.usage.cacheRead) ||
        advances('cache_creation_input_tokens', call.usage.cacheWrite)) {
      call.usage.take(usage);
    }
    if (stopReason != null) {
      call.stopReason = stopReason;
      if (context) call.usageFinal = true;
    }
  }

  void _closeLoose(String? parent) {
    for (final call in [..._open.values]) {
      if (!call.streamed && call.parent == parent) _close(call.id);
    }
  }

  void _close(String id) {
    final call = _open.remove(id);
    if (call == null) return;
    _kept.add(id);
    if (_kept.length > 64) _kept.removeAt(0);
    final tokens = call.usage;
    if (tokens.total == 0) return;
    _seen.add(tokens);
    final compacted = call.parent == null && _compacted;
    if (call.parent == null) _compacted = false;
    if (call.streamed) {
      _keep(call, compacted: compacted, quota: quota?.call());
    } else {
      _held.add((call: call, compacted: compacted, quota: quota?.call()));
    }
  }

  /// Keeps [call], with its answer where it was followed.
  void _keep(
    _Call call, {
    required bool compacted,
    ClaudeQuotaReading? quota,
    int more = 0,
  }) {
    final events = call.events;
    final trace = events == null || events.isEmpty
        ? null
        : UsageTrace.answerOnly(
            UsageTrace.newId(call.at),
            at: call.at,
            duration: call.timed ? _clock().difference(call.at) : Duration.zero,
            body: events.toString(),
            truncated: call.eventsTruncated,
          );
    // Release the trace buffer immediately so `_contextCall` never retains it.
    call.events = null;
    record(
      _build(
        call,
        compacted: compacted,
        quota: quota,
        more: more,
        traceId: trace?.id,
      ),
      trace: trace,
    );
  }

  /// [call] as kept, [more] output on it.
  UsageCall _build(
    _Call call, {
    required bool compacted,
    ClaudeQuotaReading? quota,
    int more = 0,
    String? traceId,
  }) {
    final tokens = call.usage;
    final agent = call.parent == null ? null : _agents[call.parent];
    final currentSession = session();
    return UsageCall(
      at: call.at,
      duration: call.timed ? _clock().difference(call.at) : Duration.zero,
      headers: call.headers,
      firstToken: call.firstToken,
      status: 200,
      provider: provider,
      providerName: providerName,
      protocol: 'anthropic',
      model: _clean(call.model ?? ''),
      fast: tokens.fast,
      serviceTier: tokens.serviceTier,
      geo: tokens.geo,
      serverTools: tokens.serverTools,
      session: currentSession,
      parentSessionId: parentSessionId,
      workerId: effectiveWorkerIdFor(currentSession),
      workerName: workerName,
      requestClass: call.parent == null ? UsageClass.main : UsageClass.subagent,
      context: switch (call.parent == null ? makeup?.call() : null) {
        final detail? => usageContextOf(
          detail,
          prompt: tokens.input + tokens.cacheRead + tokens.cacheWrite,
        ),
        null => null,
      },
      agentId: call.parent,
      agentType: agent?.type,
      task: agent?.task,
      compacted: compacted,
      input: tokens.input,
      output: tokens.output + more,
      cacheRead: tokens.cacheRead,
      cacheWrite: tokens.cacheWrite,
      cacheWriteLong: tokens.cacheWriteLong,
      stopReason: call.stopReason,
      toolCalls: call.tools,
      quota: quota?.utilization ?? const {},
      quotaResetsAt: quota?.resetsAt ?? const {},
      traceId: traceId,
    );
  }

  /// [detail] (the CLI's count) as a request's context of [prompt] tokens:
  /// what stays the same as counted, the conversation's (the messages, the
  /// tools' results) grown or shrunk to the rest.
  static UsageContext usageContextOf(
    ContextDetail detail, {
    required int prompt,
  }) {
    int sum(Iterable<ContextItem> items) =>
        items.fold(0, (total, item) => total + item.tokens);
    final systemTools = [
      for (final tool in [...detail.systemTools, ...detail.deferredTools])
        if (tool.loaded) tool,
    ];
    final mcpTools = [
      for (final tool in detail.mcpTools)
        if (tool.loaded) tool,
    ];
    final system = sum(detail.systemPrompt);
    final tools = sum(systemTools) + sum(detail.agents);
    final mcp = sum(mcpTools);
    final memory = sum(detail.memoryFiles);
    final skills = sum(detail.skills);
    final talk = detail.messages;
    final rest = prompt - system - tools - mcp - memory - skills;
    final scale = talk == 0 || rest <= 0 ? 0.0 : rest / talk;
    int scaled(int tokens) => (tokens * scale).round();
    return UsageContext(
      system: system,
      tools: tools,
      mcp: mcp,
      memory: memory,
      skills: skills,
      user: scaled(detail.userMessages + detail.attachmentTokens),
      assistant: scaled(detail.assistantMessages),
      toolUse: scaled(detail.toolCalls),
      toolResult: scaled(detail.toolResults),
      detail: UsageContextDetail(
        shape: UsageShape(
          tools: {
            for (final tool in [...systemTools, ...detail.agents])
              tool.name: tool.tokens,
            for (final tool in mcpTools)
              tool.group == null
                      ? tool.name
                      : 'mcp__${tool.group}__${tool.name}':
                  tool.tokens,
          },
          skills: {for (final skill in detail.skills) skill.name: skill.tokens},
          memory: {
            for (final file in detail.memoryFiles) file.name: file.tokens,
          },
        ),
        results: {
          for (final use in detail.toolUses)
            if (use.results > 0) use.name: scaled(use.results),
        },
        uses: {
          for (final use in detail.toolUses)
            if (use.tokens > 0) use.name: scaled(use.tokens),
        },
      ),
    );
  }

  /// The CLI's running totals ([usage], by model) past the calls seen: its
  /// own, kept as one call. Compared as a whole, not by model, so a model
  /// named otherwise there than in its messages is not counted twice; put
  /// down to its Haiku where it used one, else its most used model.
  /// Totals that fell (a `/clear`) are taken as they are.
  void _reconcile(Map<String, Object?> usage) {
    if (usage.isEmpty) return _keepHeld();
    final total = _Tokens();
    String? most;
    var mostTokens = 0;
    for (final MapEntry(:key, :value) in usage.entries) {
      final tokens = _Tokens.ofTotals(_map(value));
      total.add(tokens);
      if (tokens.total > mostTokens) {
        most = key;
        mostTokens = tokens.total;
      }
    }
    final past = total.minus(_seen);
    if (past == null) {
      _seen
        ..clear()
        ..add(total);
      _keepHeld();
      return;
    }
    _seen.add(past);
    // Output alone, no request's input with it: the output of the calls
    // seen only whole, not told in full.
    if (past.input == 0 &&
        past.cacheRead == 0 &&
        past.cacheWrite == 0 &&
        _held.isNotEmpty) {
      _keepHeld(past.output);
      return;
    }
    _keepHeld();
    if (past.total == 0) return;
    final now = _clock();
    final currentSession = session();
    record(
      _stamp(
        UsageCall(
          at: now,
          duration: Duration.zero,
          status: 200,
          provider: provider,
          providerName: providerName,
          protocol: 'anthropic',
          model: _clean(_auxiliaryModel(usage) ?? most ?? _model ?? ''),
          session: currentSession,
          parentSessionId: parentSessionId,
          workerId: effectiveWorkerIdFor(currentSession),
          workerName: workerName,
          requestClass: UsageClass.auxiliary,
          input: past.input,
          output: past.output,
          cacheRead: past.cacheRead,
          cacheWrite: past.cacheWrite,
        ),
      ),
    );
  }

  /// A Haiku among [usage]'s models: the CLI's own calls are its.
  static String? _auxiliaryModel(Map<String, Object?> usage) {
    for (final model in usage.keys) {
      if (model.contains('haiku')) return model;
    }
    return null;
  }

  UsageCall _stamp(UsageCall call) => switch (quota?.call()) {
    final quota? when quota.utilization.isNotEmpty => call.withQuota(
      quota.utilization,
      quota.resetsAt,
    ),
    _ => call,
  };

  /// [model] without what the CLI puts after it (`[1m]`, a date).
  static String _clean(String model) => model
      .replaceFirst(RegExp(r'\[[^\]]*\]$'), '')
      .replaceFirst(RegExp(r'-\d{8}$'), '');

  static Map<String, Object?> _map(Object? value) =>
      value is Map ? value.cast<String, Object?>() : const {};

  static int? _int(Object? value) => switch (value) {
    final num n => n.toInt(),
    final String s => int.tryParse(s),
    _ => null,
  };
}

class _Call {
  _Call(
    this.id,
    this.parent, {
    required this.at,
    required this.timed,
    int maxEventsBody = UsageTraceMessage.maxBody,
  }) : maxEventsBody = maxEventsBody < 0 ? 0 : maxEventsBody;

  final String id;

  /// The subagent's (the Agent tool's call), null for the main agent.
  final String? parent;
  final DateTime at;

  /// Whether [at] is when it was asked: else when it was first seen.
  final bool timed;
  final int maxEventsBody;
  bool streamed = false;
  String? model;
  Duration? headers;
  Duration? firstToken;
  String? stopReason;

  /// Complete enough for the current context, not a provisional snapshot.
  bool usageFinal = false;
  final _Tokens usage = _Tokens();
  final Map<String, int> tools = {};

  /// Its answer as printed, while tracing: its events as an event stream.
  StringBuffer? events;
  bool eventsTruncated = false;

  void _appendEventText(String text) {
    final buffer = events;
    if (buffer == null || eventsTruncated || text.isEmpty) return;
    final room = maxEventsBody - buffer.length;
    if (text.length <= room) {
      buffer.write(text);
    } else {
      if (room > 0) {
        buffer.write(text.substring(0, room));
      }
      buffer.write(UsageTraceMessage.truncationMarker);
      eventsTruncated = true;
    }
  }

  void event(Map<String, Object?> event) {
    if (events == null || eventsTruncated) return;
    _appendEventText('event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n');
  }

  void assistantBody(Map<String, Object?> body) {
    if (events == null || eventsTruncated) return;
    _appendEventText('${jsonEncode(body)}\n');
  }

  final Set<String> _toolIds = {};

  void tool(String? name, String? id) {
    if (name == null || (id != null && !_toolIds.add(id))) return;
    tools[name] = (tools[name] ?? 0) + 1;
  }
}

/// Tokens of each kind, as Anthropic's `usage` tells them.
class _Tokens {
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;

  /// Of [cacheWrite], those kept an hour.
  int cacheWriteLong = 0;
  bool fast = false;
  String? serviceTier;
  String? geo;

  /// Anthropic's tools run (`web_search`…), by name.
  Map<String, int> serverTools = const {};

  int get total => input + output + cacheRead + cacheWrite;

  static _Tokens of(Map<String, Object?> usage) => _Tokens()..take(usage);

  /// The CLI's totals' (`modelUsage`'s) names.
  static _Tokens ofTotals(Map<String, Object?> usage) => _Tokens()
    ..input = ClaudeUsageMeter._int(usage['inputTokens']) ?? 0
    ..output = ClaudeUsageMeter._int(usage['outputTokens']) ?? 0
    ..cacheRead = ClaudeUsageMeter._int(usage['cacheReadInputTokens']) ?? 0
    ..cacheWrite =
        ClaudeUsageMeter._int(usage['cacheCreationInputTokens']) ?? 0;

  /// Takes the larger of each it tells: the same message's usage, told
  /// again as it went on. Input is the exception: a later complete count can
  /// replace an early full prompt with just the part not read from the cache.
  /// A 0 is some upstreams' placeholder, so it leaves the count told before,
  /// as the CLI and the proxy's capture (usage_capture.dart) leave it.
  void take(Map<String, Object?> usage) {
    int at(String key, int was) => switch (ClaudeUsageMeter._int(usage[key])) {
      final n? when n > was => n,
      _ => was,
    };
    if (ClaudeUsageMeter._int(usage['input_tokens']) case final n? when n > 0) {
      input = n;
    }
    output = at('output_tokens', output);
    cacheRead = at('cache_read_input_tokens', cacheRead);
    cacheWrite = at('cache_creation_input_tokens', cacheWrite);
    if (usage['cache_creation'] case final Map<Object?, Object?> creation) {
      final long = ClaudeUsageMeter._int(creation['ephemeral_1h_input_tokens']);
      if (long != null && long > cacheWriteLong) cacheWriteLong = long;
    }
    if (usage['speed'] == 'fast') fast = true;
    if (usage['service_tier'] case final String tier when tier.isNotEmpty) {
      serviceTier = tier;
    }
    if (usage['inference_geo'] case final String where when where.isNotEmpty) {
      geo = where;
    }
    final tools = usageServerTools(usage);
    if (tools.isNotEmpty) {
      serverTools = {
        ...serverTools,
        for (final MapEntry(:key, :value) in tools.entries)
          if (value > (serverTools[key] ?? 0)) key: value,
      };
    }
  }

  void add(_Tokens other) {
    input += other.input;
    output += other.output;
    cacheRead += other.cacheRead;
    cacheWrite += other.cacheWrite;
  }

  void clear() => input = output = cacheRead = cacheWrite = 0;

  /// What this has past [other], each kind; null when any is less (the
  /// totals started over).
  _Tokens? minus(_Tokens other) {
    if (input < other.input ||
        output < other.output ||
        cacheRead < other.cacheRead ||
        cacheWrite < other.cacheWrite) {
      return null;
    }
    return _Tokens()
      ..input = input - other.input
      ..output = output - other.output
      ..cacheRead = cacheRead - other.cacheRead
      ..cacheWrite = cacheWrite - other.cacheWrite;
  }
}
