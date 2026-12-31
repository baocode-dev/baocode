import 'chat_models.dart';

/// What a fold holds.
enum StepFoldKind {
  /// A run of quick steps: thoughts, reads, searches, commands.
  steps,

  /// A finished turn's work, all before its answer.
  work,
}

/// Items [start] to [end] (exclusive) of a history, shown as one line that
/// opens to them.
class StepFold {
  const StepFold(
    this.kind,
    this.start,
    this.end, {
    this.worked,
    this.stopped = false,
  });

  final StepFoldKind kind;
  final int start;
  final int end;

  /// How long the turn worked, for [StepFoldKind.work].
  final Duration? worked;

  /// The user stopped the turn, for [StepFoldKind.work].
  final bool stopped;

  /// The same for as long as the fold stands: a run of steps grows at its
  /// end, never its start.
  (StepFoldKind, int) get key => (kind, start);
}

/// What one row of the history shows: the line of each fold it begins,
/// and its own item unless a closed fold hides it.
typedef StepRow = ({StepFold? work, StepFold? steps, bool item});

/// How a history folds: each run of quick steps into one line ("Read 3 files,
/// ran 2 commands"), and each finished turn's work into one line before its
/// answer ("Worked for 4m 32s"). Edits and the agent's words stand apart:
/// they break a run. A plan's card is never folded. Todo snapshots are hidden
/// from the stream (carried by the composer's top status bar).
///
/// Thoughts one after another, nothing between them, show as one (see
/// [mergeThoughts]): its row is the first's, the others show nothing.
class StepFolds {
  StepFolds._(
    this._steps,
    this._work,
    this._liveEnd,
    this._turnEnds,
    this._items,
    this._thoughtRuns,
    this._thoughtOf,
    this._supersededTodos,
    this._liveTodo,
    this._verbose,
  );

  /// Nothing folded.
  static final none = StepFolds._(
    const [],
    const [],
    null,
    const {},
    const [],
    const {},
    const [],
    const {},
    null,
    false,
  );

  /// Folds the [count] items given by [itemAt]. While [live], the last turn
  /// is under way: it does not fold yet.
  ///
  /// When [verbose] is false (the default compact mode), runs fold from 1
  /// non-thinking action (`actions >= 1`), subagents fold into the run,
  /// collapsed live batches do not spawn a duplicate trailing row beneath them,
  /// and an outer `work` fold covering the exact same range as an inner `steps`
  /// fold suppresses the double-nested wrapper.
  ///
  /// When [mergeAgentMessages] is true (a conversation participating in an
  /// active/archived orchestration), peer `UserMessageItem(fromAgent: ...)`
  /// handoffs stay inside the surrounding turn instead of splitting it into
  /// separate finished turns with intermediate [TurnFooter]s. When
  /// [orchestrationLive] is true, the trailing orchestration turn stays
  /// unfolded even if an intermediate reply already carries `finalReply`.
  factory StepFolds.of(
    int count,
    ChatItem Function(int index) itemAt, {
    required bool live,
    bool mergeAgentMessages = false,
    bool orchestrationLive = false,
    bool verbose = false,
  }) {
    final items = [for (var i = 0; i < count; i++) itemAt(i)];
    final steps = List<StepFold?>.filled(count, null);
    final work = List<StepFold?>.filled(count, null);
    final turnEnds = <int, int>{};
    final thoughtRuns = <int, int>{};
    final thoughtOf = List<int?>.filled(count, null);
    final supersededTodos = <int>{};

    final firstHumanPrompt = items.indexWhere(
      (item) =>
          item is UserMessageItem && !item.queued && item.fromAgent == null,
    );
    final prompts = [
      for (var i = 0; i < count; i++)
        if (items[i] case UserMessageItem(queued: false, :final fromAgent)
            when fromAgent == null ||
                firstHumanPrompt < 0 ||
                i < firstHumanPrompt)
          i,
    ];
    final promptSet = prompts.toSet();
    bool isFoldableStep(int i) =>
        !promptSet.contains(i) && isQuickStep(items[i], verbose: verbose);

    // Within each turn (and before the first prompt, if any), track todo-list
    // calls for backwards compatibility (todos themselves are hidden from the
    // feed and carried by the composer's top status bar).
    int? liveTodo;
    int? partitionTodos(int start, int end) {
      int? latest;
      for (var i = start; i < end; i++) {
        if (!hasTodoList(items[i])) continue;
        if (latest != null) supersededTodos.add(latest);
        latest = i;
      }
      return latest;
    }

    if (prompts.isEmpty) {
      final latest = partitionTodos(0, count);
      if (live) liveTodo = latest;
    } else {
      if (prompts.first > 0) partitionTodos(0, prompts.first);
      for (var t = 0; t < prompts.length; t++) {
        final start = prompts[t] + 1;
        final end = t + 1 < prompts.length ? prompts[t + 1] : count;
        final latest = partitionTodos(start, end);
        if (live && t == prompts.length - 1) liveTodo = latest;
      }
    }

    for (var start = 0; start < count;) {
      if (items[start] is! ThinkingItem) {
        start++;
        continue;
      }
      var end = start + 1;
      while (end < count && items[end] is ThinkingItem) {
        end++;
      }
      if (end - start >= 2) {
        thoughtRuns[start] = end;
        thoughtOf.fillRange(start + 1, end, start);
      }
      start = end;
    }

    for (var start = 0; start < count;) {
      if (!isFoldableStep(start)) {
        start++;
        continue;
      }
      var end = start;
      var actions = 0;
      var hasThinking = false;
      while (end < count && isFoldableStep(end)) {
        final cur = items[end];
        if (cur is ThinkingItem) {
          hasThinking = true;
        } else if (!isEmptyAssistantText(cur) && !isHiddenTodo(cur)) {
          actions++;
        }
        end++;
      }
      // In compact mode, collapse whenever at least 2 actions occur OR 1 action
      // is paired with thinking (eliminating Thinking + Tool + Thinking stacks
      // without wrapping a lone standalone step in a redundant 1-item fold).
      if (actions >= 2 || (!verbose && actions == 1 && hasThinking)) {
        final fold = StepFold(StepFoldKind.steps, start, end);
        steps.fillRange(start, end, fold);
      }
      start = end;
    }

    for (var t = 0; t < prompts.length; t++) {
      final prompt = prompts[t];
      final message = items[prompt] as UserMessageItem;
      var last = t + 1 < prompts.length ? prompts[t + 1] - 1 : count - 1;
      while (last > prompt &&
          switch (items[last]) {
            LiveStatusItem() ||
            UserMessageItem(queued: true) ||
            UserMessageItem(fromAgent: null) => true,
            final item =>
              _isDivider(item) ||
                  isHiddenTodo(item) ||
                  isEmptyAssistantText(item),
          }) {
        last--;
      }
      // If a finished reply was already delivered to the user before later
      // unprompted work (e.g. a queued teammate message or background task
      // notification), end this turn at that reply so later work never folds
      // the completed summary back into the turn's work.
      final replyEnd = _firstFinalReplyEnd(
        items,
        prompt,
        last,
        mergeAgentMessages: mergeAgentMessages,
      );
      // While the orchestration itself has not stopped, keep its trailing
      // turn completely open — no work summary fold and no turn footer.
      if (orchestrationLive && t == prompts.length - 1) break;
      // The turn under way, and any queued after it, are not done — unless
      // its own finished reply already landed and later unprompted work is
      // what is currently live.
      if (live && t == prompts.length - 1 && replyEnd == null) break;
      Duration? worked = message.worked;
      if (message.fromAgent == null || mergeAgentMessages) {
        for (var i = prompt + 1; i <= last; i++) {
          if (items[i] case UserMessageItem(
            queued: false,
            fromAgent: != null,
            worked: final extra?,
          )) {
            worked = (worked ?? Duration.zero) + extra;
          }
        }
      }
      if (worked == null) continue;
      if (replyEnd != null) last = replyEnd;
      // Ending in thoughts, it ends at the row they show in.
      if (last > prompt) turnEnds[thoughtOf[last] ?? last] = prompt;
      if (last <= prompt) continue;
      // The answer: the words after its last step, thoughts among them.
      // Stopped with none, all of it folds but what was said of why (an
      // error); ended so on its own, it shows as it is.
      var answer = last + 1;
      if (items[last] case final AssistantTextItem tail) {
        for (var i = last; i > prompt; i--) {
          if (items[i] case final AssistantTextItem text) {
            if (isEmptyAssistantText(text)) continue;
            // An earlier intermediate message whose finalReply was cleared
            // (e.g. before a background task_notification) stays folded.
            if (tail.finalReply && !text.finalReply) break;
            answer = i;
          } else if (items[i] is! ThinkingItem && !isHiddenTodo(items[i])) {
            break;
          }
        }
      } else if (message.stopped) {
        while (answer - 1 > prompt &&
            (items[answer - 1] is NoticeItem ||
                isHiddenTodo(items[answer - 1]) ||
                isEmptyAssistantText(items[answer - 1]))) {
          answer--;
        }
      } else {
        continue;
      }
      // A plan's card stands out of it: the work folded is what came
      // after the last (carrying it out, once approved); the planning
      // before stays as it is.
      var start = prompt + 1;
      for (var i = answer - 1; i > prompt; i--) {
        if (items[i] is PlanItem) {
          start = i + 1;
          break;
        }
      }
      final hasWork = items
          .sublist(start, answer)
          .any(
            (item) =>
                !standsOutOfWork(item) &&
                !isHiddenTodo(item) &&
                !isEmptyAssistantText(item),
          );
      if (!hasWork) continue;
      final fold = StepFold(
        StepFoldKind.work,
        start,
        answer,
        worked: worked,
        stopped: message.stopped,
      );
      work.fillRange(start, answer, fold);
      // Avoid double-nested fold when the outer work fold covers the exact same
      // range as an inner steps fold in compact mode.
      if (!verbose) {
        final inner = steps[start];
        if (inner != null && inner.start == start && inner.end == answer) {
          steps.fillRange(start, answer, null);
        }
      }
    }

    var liveEnd = count;
    if (count > 0 && items[count - 1] is LiveStatusItem) liveEnd--;
    return StepFolds._(
      steps,
      work,
      live ? liveEnd : null,
      turnEnds,
      items,
      thoughtRuns,
      thoughtOf,
      supersededTodos,
      liveTodo,
      verbose,
    );
  }

  final List<StepFold?> _steps;
  final List<StepFold?> _work;
  final List<ChatItem> _items;
  final bool _verbose;

  /// Where each run of thoughts shown as one ends, by where it starts.
  final Map<int, int> _thoughtRuns;

  /// For each thought shown in an earlier one's row, where that run starts.
  final List<int?> _thoughtOf;

  /// Indices of earlier todo-list calls superseded by a newer one in the same
  /// turn: hidden from the chat stream so repeated TodoWrite calls do not stack.
  final Set<int> _supersededTodos;

  /// Index of the latest todo-list call of the live turn, if any.
  final int? _liveTodo;

  /// Whether row [index] is an earlier todo-list call superseded by a newer one
  /// in the same turn.
  bool isSupersededTodo(int index) => _supersededTodos.contains(index);

  /// Whether row [index] is the active todo-list call of a live turn.
  bool isLiveTodo(int index) => _liveTodo == index;

  /// The runs of thoughts as one, as asked for.
  final Map<int, ThinkingItem> _merged = {};

  /// What row [index] shows of [item], the item there: the thoughts of the
  /// run it starts as one, else [item] itself.
  ChatItem shownAt(int index, ChatItem item) {
    final end = _thoughtRuns[index];
    if (end == null) return item;
    return _merged[index] ??= mergeThoughts([
      for (var i = index; i < end; i++) _items[i] as ThinkingItem,
    ]);
  }

  /// Whether item [index] is a thought shown in an earlier one's row.
  bool _mergedAway(int index) =>
      index < _thoughtOf.length && _thoughtOf[index] != null;

  /// The last item row [index] shows: of a run of thoughts it starts, the
  /// run's last.
  int _rowEnd(int index) => switch (_thoughtRuns[index]) {
    final end? => end - 1,
    null => index,
  };

  /// For the last item of each finished turn timed, its prompt's index.
  final Map<int, int> _turnEnds;

  /// The prompt of the finished turn item [index] ends, if it ends one.
  int? turnEndingAt(int index) => _turnEnds[index];

  /// Where the live turn's items end (before its status row); null when
  /// no turn is under way.
  final int? _liveEnd;

  /// The run of steps item [index] is in, if folded.
  StepFold? stepsAt(int index) => index < _steps.length ? _steps[index] : null;

  /// The turn's work item [index] is in, if folded.
  StepFold? workAt(int index) => index < _work.length ? _work[index] : null;

  /// What row [index] (holding [item]) shows, with the folds [isOpen]
  /// says are open.
  StepRow rowAt(int index, ChatItem item, bool Function(StepFold) isOpen) {
    final work = workAt(index);
    final workLine = work?.start == index ? work : null;
    if (work != null && !isOpen(work)) {
      // Pictures made stand out of it, as the answer would show them.
      return (work: workLine, steps: null, item: standsOutOfWork(item));
    }
    final own =
        !_mergedAway(index) &&
        !isEmptyAssistantText(item) &&
        !isHiddenTodo(item);
    final steps = stepsAt(index);
    // Avoid double-nested fold when the outer work fold covers the exact same
    // range: opening the finished turn fold directly reveals its steps.
    if (steps == null ||
        (!_verbose &&
            work != null &&
            work.start == steps.start &&
            work.end == steps.end)) {
      return (work: workLine, steps: null, item: own);
    }
    final stepsLine = steps.start == index ? steps : null;
    // In compact mode (default), a collapsed batch never renders a duplicate
    // trailing step underneath it (the fixed live slot carries the active step).
    // In verbose mode, keep showing the running trailing step under way.
    final shown =
        own &&
        (isOpen(steps) ||
            (_verbose &&
                _rowEnd(index) == steps.end - 1 &&
                steps.end == _liveEnd &&
                isUnderWay(shownAt(index, item))));
    return (work: workLine, steps: stepsLine, item: shown);
  }
}

/// Whether [item] is a non-failed todo tool call (`TodoWrite`, `TaskList`,
/// `TaskCreate`, `TaskUpdate`), hidden from the chat feed because the
/// composer's top status bar displays live task progress instead.
bool isHiddenTodo(ChatItem item) =>
    item is ToolCallItem &&
    item.kind == ToolKind.todo &&
    item.status != ToolStatus.failed &&
    item.status != ToolStatus.denied;

/// Whether [item] is a whitespace-only assistant text block, transparent inside
/// process runs and omitted from rendering.
bool isEmptyAssistantText(ChatItem item) =>
    item is AssistantTextItem && item.text.trim().isEmpty;

/// Whether [item] is a non-failed todo call that carries a full todo list
/// (`TodoWrite` or `TaskList` with parsed items).
bool hasTodoList(ChatItem item) {
  if (item is! ToolCallItem ||
      item.kind != ToolKind.todo ||
      item.status == ToolStatus.failed) {
    return false;
  }
  return switch (item.tool) {
    'TodoWrite' => switch (item.input['todos']) {
      final List todos => todos.any((e) => e is Map),
      _ => false,
    },
    'TaskList' => _taskLinePattern.hasMatch(item.output ?? ''),
    _ => false,
  };
}

final _taskLinePattern = RegExp(r'^#\S+ \[\w+\] .+', multiLine: true);

/// Whether [item] is a quick step, folded with others like it: a thought,
/// a tool call that looks around, runs something, or coordinates teammates/
/// swarm boards, an intra-turn peer agent message, a transparent hidden todo
/// or blank text, or (in compact mode) a subagent call. Not a file edit
/// (shown per `EditDetail` so code changes stay visible), a question to the
/// user, a goal proposed, pictures made, a refused call, nor a command left
/// running in the background.
bool isQuickStep(ChatItem item, {bool verbose = false}) => switch (item) {
  ThinkingItem() => true,
  AssistantTextItem() => isEmptyAssistantText(item),
  ToolCallItem(:final kind, :final status) =>
    isHiddenTodo(item) ||
        (status != ToolStatus.denied &&
            switch (kind) {
              ToolKind.edit ||
              ToolKind.question ||
              ToolKind.goal ||
              ToolKind.image => false,
              _ => true,
            }),
  TerminalItem(:final background) => !background,
  AgentItem() => !verbose,
  UserMessageItem(queued: false, fromAgent: != null) => true,
  _ => false,
};

/// Index of the last item of the first finished reply in `(prompt, last]`,
/// or null if none is marked [AssistantTextItem.finalReply].
///
/// Consecutive assistant text items (with only thoughts between them) remain
/// part of that reply; any intervening step (tool call, subagent, edit, etc.)
/// ends it so later unprompted work does not fold the finished reply.
int? _firstFinalReplyEnd(
  List<ChatItem> items,
  int prompt,
  int last, {
  bool mergeAgentMessages = false,
}) {
  var cursor = prompt + 1;
  while (cursor <= last) {
    int? first;
    for (var i = cursor; i <= last; i++) {
      if (items[i] case AssistantTextItem(finalReply: true)) {
        first = i;
        break;
      }
    }
    if (first == null) return null;
    var end = first;
    for (var i = first + 1; i <= last; i++) {
      if (items[i] case AssistantTextItem(worked: null)) {
        end = i;
      } else if (items[i] is! ThinkingItem) {
        break;
      }
    }
    // An intermediate coordinator status message ("左搏已出动...") or worker
    // round followed by further orchestrator steps or peer messages belongs
    // to the same ongoing turn — do not terminate the turn early or render a
    // duplicate TurnFooter there.
    var continuesOrchestration = false;
    for (var i = end + 1; i <= last; i++) {
      final after = items[i];
      if (mergeAgentMessages &&
          after is UserMessageItem &&
          after.fromAgent != null) {
        continuesOrchestration = true;
        break;
      }
    }
    if (!continuesOrchestration) return end;
    cursor = end + 1;
  }
  return null;
}

/// Whether [item] is a conversation divider (a kernel handoff or compaction
/// boundary) rather than part of a turn's output.
bool _isDivider(ChatItem item) => switch (item) {
  KernelSwitchItem() || NoticeItem(kind: NoticeKind.compaction) => true,
  _ => false,
};

/// Whether [item] shows though its turn's work is folded: pictures an
/// image model made, which are what the user asked for; questions the user
/// answered, and what they said.
bool standsOutOfWork(ChatItem item) => switch (item) {
  KernelSwitchItem() || NoticeItem(kind: NoticeKind.compaction) => true,
  ToolCallItem(
    kind: ToolKind.image,
    :final status,
    :final images,
    :final imageFiles,
  ) =>
    status == ToolStatus.succeeded &&
        (images.isNotEmpty || imageFiles.isNotEmpty),
  ToolCallItem(kind: ToolKind.question, :final status) =>
    status == ToolStatus.succeeded,
  _ => false,
};

/// Whether [item] is still going: a thought streaming, a call or command
/// running.
bool isUnderWay(ChatItem item) => switch (item) {
  ThinkingItem(:final streaming) => streaming,
  ToolCallItem(:final status) => status == ToolStatus.running,
  TerminalItem(:final status, :final background) =>
    status == CommandStatus.running && !background,
  _ => false,
};

/// [thoughts], one after another, as one: their words a blank line apart,
/// their times added up. A model may think in many parts in one reply
/// (each kept apart, to be sent back as it was), most without words: one
/// thought to the user, as long as they all took. Still streaming while
/// one of them is, its time counting on from where the others' ends.
ThinkingItem mergeThoughts(List<ThinkingItem> thoughts) {
  final took = thoughts.fold(0, (sum, thought) => sum + (thought.seconds ?? 0));
  final streaming = thoughts.where((thought) => thought.streaming).lastOrNull;
  return ThinkingItem(
    text: [
      for (final thought in thoughts)
        if (thought.text.trim() case final text when text.isNotEmpty) text,
    ].join('\n\n'),
    tokens: thoughts.fold(0, (sum, thought) => sum + thought.tokens),
    seconds: streaming == null ? took : null,
    startedAt: streaming?.startedAt?.subtract(Duration(seconds: took)),
  );
}

/// What a quick step did, as a run's line counts it.
enum StepAction { read, search, list, fetch, run, agent, browse, use, message }

/// The steps of a run, counted by what they did.
class StepTally {
  StepTally([Iterable<ChatItem> items = const []]) {
    for (final item in items) {
      add(item);
    }
  }

  /// Counts [item] when it is a quick step.
  void add(ChatItem item) {
    if (!isQuickStep(item) ||
        isHiddenTodo(item) ||
        isEmptyAssistantText(item)) {
      return;
    }
    final action = switch (item) {
      ToolCallItem(:final kind, :final tool) => switch (kind) {
        ToolKind.read when tool == 'board_read' => StepAction.use,
        ToolKind.read => StepAction.read,
        ToolKind.grep || ToolKind.search => StepAction.search,
        ToolKind.listDir => StepAction.list,
        ToolKind.web => StepAction.fetch,
        ToolKind.command => StepAction.run,
        ToolKind.agent => StepAction.agent,
        ToolKind.browser => StepAction.browse,
        ToolKind.message when tool != 'SwarmBoard' => StepAction.message,
        _ => StepAction.use,
      },
      TerminalItem(:final command) => commandAction(command),
      AgentItem() => StepAction.agent,
      UserMessageItem(queued: false, fromAgent: != null) => StepAction.message,
      _ => null,
    };
    if (action != null) counts[action] = (counts[action] ?? 0) + 1;
    if (item case ThinkingItem(:final seconds?)) thought += seconds;
  }

  /// By action, in the order the line says them.
  final Map<StepAction, int> counts = {};

  /// Seconds spent thinking, all thoughts together.
  int thought = 0;

  /// Whether nothing was counted.
  bool get isEmpty => counts.isEmpty && thought == 0;
}

/// What a shell command does, as far as its words tell: one that only
/// prints files reads, one that looks for something searches. Anything
/// else (chained, redirected, editing in place) runs.
StepAction commandAction(String command) {
  var line = command.trim();
  // Where it runs says nothing of what it does.
  line = line.replaceFirst(RegExp(r'^cd\s+[^;&|]+&&\s*'), '');
  // Nor does where its errors go.
  line = line.replaceAll(RegExp(r'\s2>(&1|/dev/null)'), '');
  if (line.contains(RegExp(r'[\n;>]|&&|\|\|'))) return StepAction.run;
  final words = line.split('|').first.trim().split(RegExp(r'\s+'));
  return switch (words.first) {
    'cat' || 'head' || 'tail' || 'nl' || 'bat' || 'less' => StepAction.read,
    'sed' when words.contains('-n') && !words.any((w) => w.startsWith('-i')) =>
      StepAction.read,
    'grep' || 'egrep' || 'rg' || 'ag' || 'find' || 'fd' => StepAction.search,
    'ls' || 'tree' => StepAction.list,
    _ => StepAction.run,
  };
}
