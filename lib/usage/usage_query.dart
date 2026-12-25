import 'usage_ledger.dart';
import 'usage_prices.dart';
import 'usage_record.dart';

/// Which calls a view counts: those of a time, and of the upstreams,
/// models, kinds of request, conversation and agent picked (all where
/// none is).
class UsageFilter {
  const UsageFilter({
    this.from,
    this.until,
    this.providers = const {},
    this.models = const {},
    this.classes = const {},
    this.session,
    this.agents = const {},
    this.failedOnly = false,
  });

  final DateTime? from;
  final DateTime? until;
  final Set<String> providers;
  final Set<String> models;
  final Set<UsageClass> classes;
  final String? session;

  /// By [UsageCall.agentKey]: '' for the main agent.
  final Set<String> agents;
  final bool failedOnly;

  bool matches(UsageCall call) =>
      (from == null || !call.at.isBefore(from!)) &&
      (until == null || call.at.isBefore(until!)) &&
      (providers.isEmpty || providers.contains(call.provider)) &&
      (models.isEmpty || models.contains(call.model)) &&
      (classes.isEmpty || classes.contains(call.requestClass)) &&
      (session == null ||
          call.session == session ||
          call.parentSessionId == session ||
          (call.session != null &&
              UsageLedger.resolveParentSession(call.session!) == session)) &&
      (agents.isEmpty || agents.contains(call.agentKey)) &&
      (!failedOnly || call.failed);

  UsageFilter copyWith({
    DateTime? from,
    DateTime? until,
    bool clearTime = false,
    Set<String>? providers,
    Set<String>? models,
    Set<UsageClass>? classes,
    String? session,
    bool clearSession = false,
    Set<String>? agents,
    bool? failedOnly,
  }) => UsageFilter(
    from: clearTime ? from : from ?? this.from,
    until: clearTime ? until : until ?? this.until,
    providers: providers ?? this.providers,
    models: models ?? this.models,
    classes: classes ?? this.classes,
    session: clearSession ? session : session ?? this.session,
    agents: agents ?? this.agents,
    failedOnly: failedOnly ?? this.failedOnly,
  );

  /// Whether anything but the time is picked.
  bool get narrowed =>
      providers.isNotEmpty ||
      models.isNotEmpty ||
      classes.isNotEmpty ||
      agents.isNotEmpty ||
      failedOnly;
}

/// What some calls came to, together.
class UsageTotals {
  int calls = 0;
  int failed = 0;
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  int unclassified = 0;
  int _cachePrompt = 0;
  int reasoning = 0;
  int toolCalls = 0;
  int durationMs = 0;
  int _firstTokenMs = 0;
  int _firstTokens = 0;
  double _speed = 0;
  int _speeds = 0;
  int maxPrompt = 0;
  DateTime? first;
  DateTime? last;

  /// When the last of them to end ended.
  DateTime? ended;

  /// What they cost, at their models' prices.
  final UsageCost cost = UsageCost();

  /// Counts [call], at [price] (none: unpriced).
  ///
  /// [cacheReported]: whether [call]'s upstream and model are known to report
  /// cache counts (default: whether [call] itself has any cache read or
  /// write). Calls whose upstream and model never report cache counts stay
  /// out of [cacheHitRate]'s denominator so they are not counted as misses.
  void add(UsageCall call, [ModelPrice? price, bool? cacheReported]) {
    calls++;
    cost.addMeasured(call, price);
    if (call.failed) failed++;
    input += call.input;
    output += call.output;
    cacheRead += call.cacheRead;
    cacheWrite += call.cacheWrite;
    unclassified += call.unclassifiedTokens;
    if ((cacheReported ?? false) || call.cacheRead > 0 || call.cacheWrite > 0) {
      _cachePrompt += call.prompt;
    }
    reasoning += call.reasoning;
    durationMs += call.duration.inMilliseconds;
    for (final count in call.toolCalls.values) {
      toolCalls += count;
    }
    if (call.firstToken case final first?) {
      _firstTokenMs += first.inMilliseconds;
      _firstTokens++;
    }
    if (call.speed case final speed?) {
      _speed += speed;
      _speeds++;
    }
    if (call.prompt > maxPrompt) maxPrompt = call.prompt;
    if (first == null || call.at.isBefore(first!)) first = call.at;
    if (last == null || call.at.isAfter(last!)) last = call.at;
    final end = call.at.add(call.duration);
    if (ended == null || end.isAfter(ended!)) ended = end;
  }

  int get prompt => input + cacheRead + cacheWrite;
  int get total => prompt + output + unclassified;

  /// Prompt tokens of calls whose upstream and model report cache counts:
  /// the denominator of [cacheHitRate].
  int get cachePrompt => _cachePrompt;

  /// Of the input from calls that report cache counts, how much was read
  /// from the cache; null when none of them report cache or their prompt is
  /// empty.
  double? get cacheHitRate =>
      _cachePrompt == 0 ? null : cacheRead / _cachePrompt;
  double get errorRate => calls == 0 ? 0 : failed / calls;

  Duration? get averageFirstToken => _firstTokens == 0
      ? null
      : Duration(milliseconds: _firstTokenMs ~/ _firstTokens);

  Duration? get averageDuration =>
      calls == 0 ? null : Duration(milliseconds: durationMs ~/ calls);

  /// Output tokens a second, on average over the calls that tell it.
  double? get averageSpeed => _speeds == 0 ? null : _speed / _speeds;
}

/// A stretch of time on a chart, and what its calls came to.
class UsageBucket {
  UsageBucket(this.start, this.end);

  final DateTime start;
  final DateTime end;
  final UsageTotals totals = UsageTotals();
}

/// How long a bucket is.
enum UsageStep { minute, hour, day, week }

/// One group of calls (a model, an upstream, a conversation…), its totals.
class UsageGroup {
  UsageGroup(this.key, {this.label, this.detail, this.provider});

  final String key;
  String? label;
  String? detail;

  /// A model's upstream (its first call's): whose icon it shows where its
  /// maker is not known.
  final String? provider;
  final UsageTotals totals = UsageTotals();
}

/// A tool, what its calls cost.
class UsageToolTotals {
  UsageToolTotals(this.name);

  final String name;

  /// How many times the model called it.
  int calls = 0;

  /// What its results brought into the context, in tokens.
  int resultTokens = 0;

  /// How long its calls ran.
  int timeMs = 0;
}

/// A request of a conversation, on its context's chart.
typedef UsageContextPoint = ({
  DateTime at,
  int prompt,
  int output,
  UsageClass requestClass,
  String agent,
  UsageCall call,
});

/// Calls together: their totals, over time, and by each thing they are
/// counted by.
class UsageSummary {
  UsageSummary._(this.calls, this.step);

  /// The calls counted, oldest first.
  final List<UsageCall> calls;
  final UsageStep step;
  final UsageTotals totals = UsageTotals();
  final List<UsageBucket> buckets = [];
  final Map<String, UsageGroup> byModel = {};
  final Map<String, UsageGroup> byProvider = {};
  final Map<UsageClass, UsageTotals> byClass = {};
  final Map<String, UsageGroup> bySession = {};

  /// By [UsageCall.agentKey]: '' the main agent.
  final Map<String, UsageGroup> byAgent = {};
  final Map<String, UsageToolTotals> byTool = {};

  /// By the user's message each call answers ([UsageCall.promptId]).
  final Map<String, UsageGroup> byPrompt = {};

  /// The upstreams and models among all the calls, for the filters.
  final Map<String, String> providers = {};
  final Set<String> models = {};

  /// `(provider, model)` pairs observed reporting non-zero cache tokens
  /// among all calls passed to [of].
  final Set<(String, String)> _cacheReported = {};

  /// Whether [call]'s upstream and model have been seen reporting cache
  /// counts, or [call] itself reports them.
  bool reportsCache(UsageCall call) =>
      call.cacheRead > 0 ||
      call.cacheWrite > 0 ||
      _cacheReported.contains((call.provider, call.model));

  /// [call]'s cache hit rate, or null when its prompt is empty or its
  /// upstream and model are not known to report cache counts.
  double? cacheHitRateOf(UsageCall call) =>
      call.prompt == 0 || !reportsCache(call)
      ? null
      : call.cacheRead / call.prompt;

  /// Groups of [map], the largest (by tokens) first.
  static List<UsageGroup> ranked(Map<String, UsageGroup> map) =>
      map.values.toList()
        ..sort((a, b) => b.totals.total.compareTo(a.totals.total));

  List<UsageToolTotals> get tools => byTool.values.toList()
    ..sort(
      (a, b) => (b.resultTokens + b.calls * 50).compareTo(
        a.resultTokens + a.calls * 50,
      ),
    );

  /// The main agent's and subagents' requests, in order, for the context
  /// chart; compactions among them.
  List<UsageContextPoint> get context => [
    for (final call in calls)
      if (!call.failed && !call.cancelled && call.prompt > 0)
        (
          at: call.at,
          prompt: call.prompt,
          output: call.output,
          requestClass: call.requestClass,
          agent: call.agentKey,
          call: call,
        ),
  ];

  /// The step that gives about 24 to 60 buckets over [span].
  static UsageStep stepFor(Duration span) {
    if (span <= const Duration(hours: 2)) return UsageStep.minute;
    if (span <= const Duration(days: 3)) return UsageStep.hour;
    if (span <= const Duration(days: 120)) return UsageStep.day;
    return UsageStep.week;
  }

  static DateTime _floor(DateTime time, UsageStep step) => switch (step) {
    UsageStep.minute => DateTime(
      time.year,
      time.month,
      time.day,
      time.hour,
      time.minute - time.minute % 5,
    ),
    UsageStep.hour => DateTime(time.year, time.month, time.day, time.hour),
    UsageStep.day => DateTime(time.year, time.month, time.day),
    UsageStep.week => DateTime(
      time.year,
      time.month,
      time.day - (time.weekday - 1),
    ),
  };

  static DateTime _next(DateTime time, UsageStep step) => switch (step) {
    UsageStep.minute => time.add(const Duration(minutes: 5)),
    UsageStep.hour => DateTime(time.year, time.month, time.day, time.hour + 1),
    UsageStep.day => DateTime(time.year, time.month, time.day + 1),
    UsageStep.week => DateTime(time.year, time.month, time.day + 7),
  };

  /// [all] counted as [filter] picks, bucketed from [filter]'s start (or
  /// the first call) to its end (or [now]); their costs at [prices] (the
  /// app's by default).
  static UsageSummary of(
    List<UsageCall> all,
    UsageFilter filter, {
    DateTime? now,
    UsageStep? step,
    UsagePrices? prices,
  }) {
    final priced = prices ?? UsagePrices.current;
    final calls = [
      for (final rawCall in all)
        if (filter.matches(rawCall))
          switch ((rawCall.parentSessionId, rawCall.session)) {
            (null, final String sid) =>
              switch (UsageLedger.resolveParentSession(sid)) {
                final String resolved when resolved != sid =>
                  rawCall.withAttribution(
                    parentSessionId: resolved,
                    workerId: rawCall.workerId ?? sid,
                  ),
                _ => rawCall,
              },
            _ => rawCall,
          },
    ]..sort((a, b) => a.at.compareTo(b.at));
    final end = filter.until ?? now ?? DateTime.now();
    final start =
        filter.from ??
        (calls.isEmpty
            ? end.subtract(const Duration(days: 1))
            : calls.first.at);
    final chosen = step ?? stepFor(end.difference(start));
    final summary = UsageSummary._(calls, chosen);
    for (final call in all) {
      if (call.cacheRead > 0 || call.cacheWrite > 0) {
        summary._cacheReported.add((call.provider, call.model));
      }
      if ((filter.from == null || !call.at.isBefore(filter.from!)) &&
          (filter.until == null || call.at.isBefore(filter.until!))) {
        summary.providers[call.provider] =
            call.providerName ??
            summary.providers[call.provider] ??
            call.provider;
        if (call.model.isNotEmpty) summary.models.add(call.model);
      }
    }
    // Buckets over the whole time, those with nothing too.
    var at = _floor(start, chosen);
    final buckets = summary.buckets;
    while (at.isBefore(end) && buckets.length < 400) {
      final next = _next(at, chosen);
      buckets.add(UsageBucket(at, next));
      at = next;
    }
    var bucket = 0;
    for (final call in calls) {
      final price = priced.priceOf(call);
      final cacheReported = summary.reportsCache(call);
      summary.totals.add(call, price, cacheReported);
      while (bucket < buckets.length - 1 &&
          !call.at.isBefore(buckets[bucket].end)) {
        bucket++;
      }
      if (buckets.isNotEmpty &&
          !call.at.isBefore(buckets[bucket].start) &&
          call.at.isBefore(buckets[bucket].end)) {
        buckets[bucket].totals.add(call, price, cacheReported);
      }
      final upstream = call.providerName ?? call.provider;
      final model = summary.byModel[call.model] ??= UsageGroup(
        call.model,
        detail: upstream,
        provider: call.provider,
      );
      // Through each of its upstreams, named in turn.
      final named = model.detail ?? '';
      if (named.isEmpty) {
        model.detail = upstream;
      } else if (upstream.isNotEmpty &&
          !named.split(' · ').contains(upstream)) {
        model.detail = '$named · $upstream';
      }
      model.totals.add(call, price, cacheReported);
      (summary.byProvider[call.provider] ??= UsageGroup(
        call.provider,
        label: call.providerName,
      )).totals.add(call, price, cacheReported);
      (summary.byClass[call.requestClass] ??= UsageTotals()).add(
        call,
        price,
        cacheReported,
      );
      if ((call.parentSessionId ?? call.session) case final session?) {
        final group = summary.bySession[session] ??= UsageGroup(session);
        // As last named: it may have been renamed, or named only after
        // its first requests (kept as 'New Chat' by older versions).
        // Do not let a rolled-up child worker's title overwrite the
        // coordinator conversation's title.
        if (call.parentSessionId == null &&
            call.sessionTitle != null &&
            call.sessionTitle != 'New Chat') {
          group.label = call.sessionTitle;
        }
        group.detail ??= call.project;
        group.totals.add(call, price, cacheReported);
      }
      final agent = summary.byAgent[call.agentKey] ??= UsageGroup(
        call.agentKey,
      );
      if (call.isOrchestratorWorker) {
        agent.label ??= call.effectiveWorkerName;
        agent.detail ??= call.agentType ?? call.task;
      } else {
        agent.label ??= call.agentType;
        agent.detail ??= call.task;
      }
      agent.totals.add(call, price, cacheReported);
      if (call.promptId case final prompt?) {
        (summary.byPrompt[prompt] ??= UsageGroup(
          prompt,
        )).totals.add(call, price, cacheReported);
      }
      for (final MapEntry(:key, :value) in call.toolCalls.entries) {
        (summary.byTool[key] ??= UsageToolTotals(key)).calls += value;
      }
      for (final MapEntry(:key, :value) in call.toolResults.entries) {
        (summary.byTool[key] ??= UsageToolTotals(key)).resultTokens += value;
      }
      for (final MapEntry(:key, :value) in call.toolTimes.entries) {
        (summary.byTool[key] ??= UsageToolTotals(key)).timeMs += value;
      }
    }
    return summary;
  }
}

/// A turn's start (when the user sent its message) and how long it ran, for
/// attributing a session's [UsageCall]s to the turn they ran in.
typedef TurnSpan = ({DateTime? sentAt, Duration? worked});

/// Same-source token and cost aggregation for a single rendered turn (used by
/// `TurnFooter` so cost and token counts always come from the exact same calls
/// in `UsageLedger`).
class TurnUsageSummary {
  int calls = 0;
  int workerCalls = 0;
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  int reasoning = 0;
  int unclassified = 0;
  int coordinatorTokens = 0;
  int workerTokens = 0;
  final UsageCost cost = UsageCost();
  final UsageCost coordinatorCost = UsageCost();
  final UsageCost workerCost = UsageCost();
  final Set<String> unpricedModels = {};

  int get prompt => input + cacheRead + cacheWrite;
  int get total => prompt + output + unclassified;

  void add(UsageCall call, ModelPrice? price) {
    calls++;
    input += call.input;
    output += call.output;
    cacheRead += call.cacheRead;
    cacheWrite += call.cacheWrite;
    reasoning += call.reasoning;
    unclassified += call.unclassifiedTokens;
    final hasPrice = (call.costUsd ?? 0) > 0 || price != null;
    cost.addMeasured(call, price);
    if (!hasPrice && call.total > 0 && call.model.isNotEmpty) {
      unpricedModels.add(call.model);
    }
    if (call.isOrchestratorWorker) {
      workerCalls++;
      workerTokens += call.total;
      workerCost.addMeasured(call, price);
    } else {
      coordinatorTokens += call.total;
      coordinatorCost.addMeasured(call, price);
    }
  }

  void addSummary(TurnUsageSummary other) {
    calls += other.calls;
    workerCalls += other.workerCalls;
    input += other.input;
    output += other.output;
    cacheRead += other.cacheRead;
    cacheWrite += other.cacheWrite;
    reasoning += other.reasoning;
    unclassified += other.unclassified;
    coordinatorTokens += other.coordinatorTokens;
    workerTokens += other.workerTokens;
    cost.addAll(other.cost);
    coordinatorCost.addAll(other.coordinatorCost);
    workerCost.addAll(other.workerCost);
    unpricedModels.addAll(other.unpricedModels);
  }
}

/// Attributes [calls] to [turns] with unified token + cost totals.
///
/// Calls earlier than the first turn's `sentAt - 500ms` jitter remain
/// unassigned (still counted in session totals) rather than inflating turn 0.
/// When [boundFinishedTurns] is true, calls arriving after a turn's
/// `effectiveStart + worked + 500ms` are excluded rather than absorbed by the
/// last finished turn.
List<TurnUsageSummary?> turnUsageOf(
  List<UsageCall> calls,
  List<TurnSpan> turns, {
  UsagePrices? prices,
  bool boundFinishedTurns = false,
  List<DateTime?>? turnEnds,
}) {
  final result = List<TurnUsageSummary?>.filled(turns.length, null);
  if (calls.isEmpty || turns.isEmpty) return result;
  final priced = prices ?? UsagePrices.current;

  // Effective start (and optional end) of each turn with a timestamp: a
  // message queued while the turn before was still running only takes calls
  // once that turn ends.
  final starts = <(int, DateTime, DateTime?)>[];
  DateTime? prevEnd;
  for (var i = 0; i < turns.length; i++) {
    final sent = turns[i].sentAt;
    if (sent == null) {
      prevEnd = null;
      continue;
    }
    final start = prevEnd != null && sent.isBefore(prevEnd) ? prevEnd : sent;
    final end = switch (turns[i].worked) {
      final worked? => start.add(worked),
      null => null,
    };
    starts.add((i, start, end));
    prevEnd = end;
  }
  if (starts.isEmpty) return result;

  // Small tolerance around turn boundaries for clock jitter between the UI
  // recording sentAt/worked and the proxy timestamping requests.
  const jitter = Duration(milliseconds: 500);
  final earliest = starts.first.$2.subtract(jitter);
  var alreadySorted = true;
  for (var i = 1; i < calls.length; i++) {
    if (calls[i].at.isBefore(calls[i - 1].at)) {
      alreadySorted = false;
      break;
    }
  }
  final sorted = alreadySorted
      ? calls
      : (List.of(calls)..sort((a, b) => a.at.compareTo(b.at)));
  final priceCache = <(String, String), ModelPrice?>{};
  final timeVariant = <(String, String)>{};
  var cursor = 0;
  for (final call in sorted) {
    if (call.at.isBefore(earliest)) continue;
    while (cursor + 1 < starts.length &&
        !call.at.isBefore(starts[cursor + 1].$2)) {
      cursor++;
    }
    final (turnIndex, _, workedEnd) = starts[cursor];
    final explicitEnd = turnEnds != null && turnIndex < turnEnds.length
        ? turnEnds[turnIndex]
        : null;
    final boundEnd = explicitEnd ?? (boundFinishedTurns ? workedEnd : null);
    if (boundEnd != null && call.at.isAfter(boundEnd.add(jitter))) {
      continue;
    }
    final key = (call.provider, call.model);
    final ModelPrice? price;
    if (timeVariant.contains(key)) {
      price = priced.priceOf(call);
    } else if (priceCache.containsKey(key)) {
      price = priceCache[key];
    } else if (priced.isTimeInvariant(call.provider, call.model)) {
      price = priceCache[key] = priced.priceOf(call);
    } else {
      timeVariant.add(key);
      price = priced.priceOf(call);
    }
    if ((call.costUsd ?? 0) > 0 || price != null || call.total > 0) {
      (result[turnIndex] ??= TurnUsageSummary()).add(call, price);
    }
  }
  return result;
}

/// What each turn in [turns] cost at [prices], from a session's [calls].
///
/// Each turn takes the calls from its [TurnSpan.sentAt] (pushed to the
/// previous turn's end when queued while it ran) up to the next turn's start.
/// A turn without [TurnSpan.sentAt], or with no matching calls, has null.
List<UsageCost?> turnCostsOf(
  List<UsageCall> calls,
  List<TurnSpan> turns, {
  UsagePrices? prices,
}) => [
  for (final summary in turnUsageOf(calls, turns, prices: prices))
    summary?.cost,
];
