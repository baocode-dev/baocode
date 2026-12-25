import '../kernel/plugins/plugin_model_ref.dart';
import 'claude_usage_meter.dart';
import 'usage_record.dart';

/// Turn-level usage meter for kernel plugins (Antigravity, other
/// `claude-stream` plugins, and `events`-mode ACP / custom CLI plugins) that
/// bypass BaoCode's local model proxy.
///
/// These plugins report what a turn took when it ends (`result`), rather than
/// per-API-call `assistant` / `stream_event` token snapshots, so each turn is
/// recorded as one [UsageCall] timed from prompt send (`requested`) to
/// `result`, with TTFT from the first `content_block_delta`.
class AgyUsageMeter extends ClaudeUsageMeter {
  AgyUsageMeter({
    required super.record,
    required super.session,
    super.parentSessionId,
    super.workerId,
    super.workerName,
    required super.provider,
    super.providerName,
    String? protocol,
    String? initialModel,
    String? fallbackModel,
    this.recordEmptyFailures = true,
    this.resumedSession = false,
    this._effort,
    super.clock,
  }) : _protocol = protocol ?? 'agy',
       _model = normalizeModel(initialModel),
       _fallbackModel = fallbackModel ?? 'antigravity',
       _now = clock ?? DateTime.now;

  /// The thinking level asked for (updated when `system.init` carries one).
  String? get effort => _effort;

  /// Whether failed (`is_error: true`) turns with zero tokens and no reported
  /// cost are still recorded (true for legacy Antigravity behavior; false for
  /// `events`-mode plugins so empty failed turns do not create bogus rows).
  final bool recordEmptyFailures;

  /// Whether this meter attached to a resumed session whose first reported
  /// `total_cost_usd` may include historical cost from before launch.
  final bool resumedSession;

  final String _protocol;
  final String _fallbackModel;
  final DateTime Function() _now;
  DateTime? _asked;
  DateTime? _first;
  String? _model;
  String? _effort;
  double? _lastTotalCostUsd;
  final Set<String> _seenSubagentSteps = {};

  /// Strips internal `@plugin:<id>/` routing prefixes, ignores placeholder ids,
  /// and trims Anthropic-style `[1m]` / `-YYYYMMDD` suffixes to match
  /// [UsagePrices] keys.
  static String? normalizeModel(String? raw) {
    if (raw == null) return null;
    var value = raw.trim();
    if (value.isEmpty) return null;
    if (parsePluginModelRef(value) case final parsed?) {
      value = parsed.modelId.trim();
    }
    if (value.isEmpty ||
        value == pluginDefaultModelId ||
        value == '<synthetic>') {
      return null;
    }
    return value
        .replaceFirst(RegExp(r'\[[^\]]*\]$'), '')
        .replaceFirst(RegExp(r'-\d{8}$'), '');
  }

  @override
  void requested() {
    _asked = _now();
    _first = null;
  }

  @override
  void receive(Map<String, Object?> message) {
    switch (message) {
      case {'type': 'system', 'subtype': 'init'}:
        if (message.containsKey('model')) {
          _model = switch (message['model']) {
            final String model => normalizeModel(model),
            _ => null,
          };
        }
        if (message.containsKey('effort')) {
          _effort = switch (message['effort']) {
            final String raw when raw.trim().isNotEmpty => raw.trim(),
            null || '' => null,
            _ => _effort,
          };
        }
      case {'type': 'system', 'subtype': 'agy_subagent_usage'}:
        _subagentStep(message);
      case {'type': 'stream_event', 'event': {'type': 'content_block_delta'}}
          when _first == null:
        _first = _now();
      case {'type': 'result'}:
        _turnEnded(message);
    }
  }

  void _subagentStep(Map<String, Object?> message) {
    int count(String key) => switch (message[key]) {
      final num n when n.isFinite && n > 0 => n.toInt(),
      _ => 0,
    };
    final input = count('input_tokens');
    final cacheRead = count('cache_read_tokens');
    final cacheWrite = count('cache_write_tokens');
    final output = count('output_tokens');
    final reasoning = count('reasoning_tokens');
    if (input == 0 &&
        output == 0 &&
        cacheRead == 0 &&
        cacheWrite == 0 &&
        reasoning == 0) {
      return;
    }

    final convId = '${message['conv_id'] ?? ''}';
    final stepIndex = (message['step_index'] as num?)?.toInt();
    if (convId.isNotEmpty && stepIndex != null) {
      if (!_seenSubagentSteps.add('$convId:$stepIndex')) return;
    }

    final rawAt = message['at'] as String?;
    final at =
        (rawAt != null ? DateTime.tryParse(rawAt)?.toLocal() : null) ?? _now();
    final model =
        switch (message['model']) {
          final String raw => normalizeModel(raw),
          _ => null,
        } ??
        _model ??
        _fallbackModel;
    final agentId = switch (message['agent_id']) {
      final String s when s.isNotEmpty => s,
      _ => convId.isNotEmpty ? convId : null,
    };
    final agentType = switch (message['agent_type']) {
      final String s when s.isNotEmpty => s,
      _ => null,
    };
    final task = switch (message['task']) {
      final String s when s.isNotEmpty => s,
      _ => null,
    };

    final currentSession = session();
    record(
      UsageCall(
        at: at,
        duration: Duration.zero,
        status: 200,
        provider: provider,
        providerName: providerName,
        protocol: _protocol,
        model: model,
        session: currentSession,
        parentSessionId: parentSessionId,
        workerId: effectiveWorkerIdFor(currentSession),
        workerName: workerName,
        requestClass: UsageClass.subagent,
        agentId: agentId,
        agentType: agentType,
        task: task,
        stopReason: 'end_turn',
        input: input,
        output: output,
        cacheRead: cacheRead,
        cacheWrite: cacheWrite,
        reasoning: reasoning,
      ),
    );
  }

  double? _turnCost(Map<String, Object?> result) {
    // Keep cumulative session cost baseline synced whenever reported.
    final hadBaseline = _lastTotalCostUsd != null;
    double? totalDelta;
    if (result['total_cost_usd'] case final num rawTotal
        when rawTotal.isFinite && rawTotal >= 0) {
      final total = rawTotal.toDouble();
      final before = _lastTotalCostUsd ?? 0;
      _lastTotalCostUsd = total;
      // On the first turn of a resumed session without an explicit per-turn
      // cost, treat total_cost_usd as the historical baseline instead of
      // attributing the entire prior session cost to this single turn.
      if (hadBaseline || !resumedSession) {
        totalDelta = total >= before ? total - before : total;
      }
    }
    // Prefer explicit per-turn cost from PluginClaudeTransport so resumed
    // sessions or out-of-band stats updates cannot skew a single turn's cost.
    if (result['turn_cost_usd'] case final num rawTurn
        when rawTurn.isFinite && rawTurn >= 0) {
      return rawTurn.toDouble();
    }
    if (totalDelta != null && totalDelta > 0) return totalDelta;
    return null;
  }

  String _resolveModel(Map<String, Object?> result) {
    if (result['model'] case final String raw) {
      if (normalizeModel(raw) case final model?) return model;
    }
    if (result['modelUsage'] case final Map<Object?, Object?> models
        when models.isNotEmpty) {
      for (final key in models.keys) {
        if (key is String) {
          if (normalizeModel(key) case final model?) return model;
        }
      }
    }
    return _model ?? _fallbackModel;
  }

  void _turnEnded(Map<String, Object?> result) {
    final asked = _asked;
    _asked = null;
    final first = _first;
    _first = null;
    final costUsd = _turnCost(result);
    if (asked == null) return;
    final failed = result['is_error'] == true;
    final cancelled = !failed && result['subtype'] == 'error_during_execution';
    // For Antigravity (recordEmptyFailures), a failed turn's tokens reflect
    // what its context holds, not what it took.
    final usage = switch (failed && recordEmptyFailures
        ? null
        : result['usage']) {
      final Map<Object?, Object?> map => map,
      _ => const <Object?, Object?>{},
    };
    int count(String key) => switch (usage[key]) {
      final num n when n.isFinite && n > 0 => n.toInt(),
      _ => 0,
    };
    final input = count('input_tokens');
    final output = count('output_tokens');
    final cacheRead = count('cache_read_input_tokens');
    final cacheWrite = count('cache_creation_input_tokens');
    final reasoning = count('reasoning_tokens');
    final hasBreakdown =
        input > 0 ||
        output > 0 ||
        cacheRead > 0 ||
        cacheWrite > 0 ||
        reasoning > 0;
    // Preserve `total_tokens`-only payloads as unclassifiedTokens so counts
    // match TurnFooter without mis-attributing or mis-pricing them as `input`.
    final unclassified = hasBreakdown ? 0 : count('total_tokens');
    final hasTokens = hasBreakdown || unclassified > 0;
    final hasCost = costUsd != null && costUsd > 0;
    if (!hasTokens && !hasCost && !(failed && recordEmptyFailures)) return;

    final elapsed = _now().difference(asked);
    final duration = switch (result['duration_ms']) {
      final num ms when elapsed <= Duration.zero && ms.isFinite && ms > 0 =>
        Duration(milliseconds: ms.round()),
      _ => elapsed.isNegative ? Duration.zero : elapsed,
    };
    final currentSession = session();
    record(
      UsageCall(
        at: asked,
        duration: duration,
        firstToken: first?.difference(asked),
        status: failed
            ? 0
            : cancelled
            ? UsageCall.cancelledStatus
            : 200,
        error: failed ? '${result['result'] ?? 'error'}' : null,
        provider: provider,
        providerName: providerName,
        protocol: _protocol,
        model: _resolveModel(result),
        effort: _effort,
        session: currentSession,
        parentSessionId: parentSessionId,
        workerId: effectiveWorkerIdFor(currentSession),
        workerName: workerName,
        stopReason: failed || cancelled ? null : 'end_turn',
        input: input,
        output: output,
        cacheRead: cacheRead,
        cacheWrite: cacheWrite,
        reasoning: reasoning,
        unclassifiedTokens: unclassified,
        costUsd: hasCost ? costUsd : null,
      ),
    );
  }

  @override
  int? get mainContextTokens => null;

  @override
  void close() {
    _asked = null;
    _first = null;
  }
}
