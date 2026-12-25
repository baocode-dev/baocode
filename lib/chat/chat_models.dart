import 'dart:typed_data';

import '../orchestrator/orchestrator_events.dart';
import 'reply_suggestions.dart';

/// UI-only view models for the conversation history.
sealed class ChatItem {
  const ChatItem();
}

/// What the user sent, as text: mentions and commands are echoed in it
/// (`@lib/main.dart`, `/plan`), not kept as structure.
class UserMessageItem extends ChatItem {
  const UserMessageItem({
    required this.text,
    this.queued = false,
    this.images = const [],
    this.worked,
    this.usage,
    this.stopped = false,
    this.sentAt,
    this.finishedAt,
    this.fromAgent,
    this.fromSession,
  });

  final String text;

  /// Sent by a subagent (SendMessage), not typed: what it was given to do,
  /// else its id. Shown as its, and not to be edited.
  final String? fromAgent;

  /// Sent by another conversation of the user's (session_send, a report
  /// back): its session's id, to open it by; with [fromAgent] its title.
  final String? fromSession;

  /// Pictures sent with it (screenshots, mockups…).
  final List<ImageAttachment> images;

  /// When it was sent, where known: a chat app's times between messages.
  final DateTime? sentAt;

  /// When the assistant's turn replying to this message finished, where known.
  final DateTime? finishedAt;

  /// Sent while the agent was busy: waits for its turn, and can be taken
  /// back until then.
  final bool queued;

  /// How long the agent worked on it, once its turn ended: the work before
  /// its answer folds into that.
  final Duration? worked;

  /// What its turn spent, kept with [worked], when the kernel said.
  final TurnUsage? usage;

  /// The user stopped its turn, [worked] in: all its work folds, an answer
  /// or not.
  final bool stopped;

  UserMessageItem copyWith({
    Duration? worked,
    TurnUsage? usage,
    bool? stopped,
    DateTime? finishedAt,
  }) => UserMessageItem(
    text: text,
    queued: queued,
    images: images,
    worked: worked ?? this.worked,
    usage: usage ?? this.usage,
    stopped: stopped ?? this.stopped,
    sentAt: sentAt,
    finishedAt: finishedAt ?? this.finishedAt,
    fromAgent: fromAgent,
    fromSession: fromSession,
  );
}

/// What a turn spent, as its kernel reported at its end.
class TurnUsage {
  const TurnUsage({
    this.inputTokens,
    this.outputTokens,
    this.cacheReadTokens,
    this.cacheCreationTokens,
    this.reasoningTokens,
    this._totalTokens,
    this.tokensPerSecond,
    this.costUsd,
    this.model,
  });

  /// Tokens the model read, all its requests together, the prompt cache's
  /// among them (or uncached input alone when [cacheReadTokens] /
  /// [cacheCreationTokens] are reported separately by a plugin).
  final int? inputTokens;

  /// Tokens it wrote, all its requests together (including [reasoningTokens]).
  final int? outputTokens;

  /// Prompt tokens read from the cache, when reported separately.
  final int? cacheReadTokens;

  /// Prompt tokens written to the cache, when reported separately.
  final int? cacheCreationTokens;

  /// Of [outputTokens], the reasoning/thought tokens, when reported.
  final int? reasoningTokens;

  final int? _totalTokens;

  /// How fast it wrote, while it did.
  final double? tokensPerSecond;

  /// What the turn cost, in dollars.
  final double? costUsd;

  /// Model id that served the turn, when reported.
  final String? model;

  /// Read and written, when any token count is known.
  int? get totalTokens =>
      _totalTokens ??
      (inputTokens == null &&
              outputTokens == null &&
              cacheReadTokens == null &&
              cacheCreationTokens == null
          ? null
          : (inputTokens ?? 0) +
                (cacheReadTokens ?? 0) +
                (cacheCreationTokens ?? 0) +
                (outputTokens ?? 0));

  static int? _sumInt(int? a, int? b) =>
      a == null && b == null ? null : (a ?? 0) + (b ?? 0);

  /// Combines two usage summaries from sequential sub-turns of the same prompt.
  static TurnUsage? merge(TurnUsage? first, TurnUsage? second) {
    if (first == null) return second;
    if (second == null) return first;
    return TurnUsage(
      inputTokens: _sumInt(first.inputTokens, second.inputTokens),
      outputTokens: _sumInt(first.outputTokens, second.outputTokens),
      cacheReadTokens: _sumInt(first.cacheReadTokens, second.cacheReadTokens),
      cacheCreationTokens: _sumInt(
        first.cacheCreationTokens,
        second.cacheCreationTokens,
      ),
      reasoningTokens: _sumInt(first.reasoningTokens, second.reasoningTokens),
      totalTokens: first._totalTokens == null && second._totalTokens == null
          ? null
          : _sumInt(first.totalTokens, second.totalTokens),
      tokensPerSecond: second.tokensPerSecond ?? first.tokensPerSecond,
      costUsd: first.costUsd == null && second.costUsd == null
          ? null
          : (first.costUsd ?? 0) + (second.costUsd ?? 0),
      model: second.model ?? first.model,
    );
  }
}

/// What the model has written so far in the turn under way, and how fast it
/// writes (now while it does, else on average so far; null before it has
/// written long enough to say).
class TurnOutput {
  const TurnOutput({
    required this.tokens,
    this.tokensPerSecond,
    this.estimatedTokensPerSecond,
  });

  final int tokens;
  final double? tokensPerSecond;

  /// Fallback estimated speed (shown as `~X tok/s`) before [tokensPerSecond]
  /// has enough timed streaming span to sample.
  final double? estimatedTokensPerSecond;
}

/// A picture sent with a message.
class ImageAttachment {
  const ImageAttachment({
    required this.bytes,
    required this.mediaType,
    this.name,
    this.number,
  });

  final Uint8List bytes;

  /// `image/png`, `image/jpeg`, `image/gif` or `image/webp`.
  final String mediaType;

  /// The file it came from, if any.
  final String? name;

  /// Its number in the conversation, as its message's text refers to it
  /// (`[Image #3]`): counted on from the last one, never reused. Null for
  /// one sent before images were numbered.
  final int? number;

  ImageAttachment withNumber(int number) => ImageAttachment(
    bytes: bytes,
    mediaType: mediaType,
    name: name,
    number: number,
  );
}

/// How a message's text refers to its image [number], as Claude Code
/// writes it: `[Image #3]`.
String imageReference(int number) => '[Image #$number]';

/// Every `[Image #N]` in a text.
final imageReferencePattern = RegExp(r'\[Image #(\d+)\]');

/// Plain assistant prose. Supports `inline code` and `- ` bullet lines.
class AssistantTextItem extends ChatItem {
  const AssistantTextItem(
    this.raw, {
    this.at,
    this.finalReply = false,
    this.worked,
    this.usage,
  });

  /// All of it, as the agent wrote it.
  final String raw;

  /// When this assistant message was recorded or completed, where known.
  final DateTime? at;

  /// Whether this text was a finished reply to the user (rather than mid-turn
  /// commentary before a tool call): later unprompted work, such as a queued
  /// teammate message or background task notification, must not fold it into
  /// the turn's work.
  final bool finalReply;

  /// How long an unprompted turn (one with no [UserMessageItem] of its own,
  /// e.g. a background task notification follow-up) took to produce this
  /// reply, when known.
  final Duration? worked;

  /// What that unprompted turn spent, kept with [worked], when known.
  final TurnUsage? usage;

  AssistantTextItem copyWith({
    String? raw,
    DateTime? at,
    bool? finalReply,
    Duration? worked,
    TurnUsage? usage,
  }) => AssistantTextItem(
    raw ?? this.raw,
    at: at ?? this.at,
    finalReply: finalReply ?? this.finalReply,
    worked: worked ?? this.worked,
    usage: usage ?? this.usage,
  );

  /// What it said: without what it suggests the user send next, at its end
  /// ([suggestions]).
  String get text => ReplySuggestions.strip(raw);

  /// What it suggests the user send next (see [ReplySuggestions]).
  List<String> get suggestions => ReplySuggestions.of(raw);
}

/// [text] (what an agent said, or asks) on one line, its markup's marks
/// dropped, at most [max] characters: for a notification, a card.
String oneLineExcerpt(String text, {int max = 140}) {
  final line = text
      .replaceAll(RegExp(r'[`*_#>]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (line.length <= max) return line;
  return '${line.substring(0, max - 1).trimRight()}…';
}

class ThinkingItem extends ChatItem {
  const ThinkingItem({
    required this.text,
    required this.tokens,
    this.seconds,
    this.startedAt,
  });

  final String text;

  /// Tokens thought so far (all of them, once done).
  final int tokens;

  /// How long the thought took; null while it is still streaming.
  final int? seconds;

  /// When it began, while it streams: its time so far shows live.
  final DateTime? startedAt;

  bool get streaming => seconds == null;
}

enum ToolKind {
  read,
  grep,
  listDir,
  search,
  edit,
  command,
  web,
  agent,
  mcp,
  todo,

  /// A message to another agent.
  message,

  /// A question for the user.
  question,

  /// A goal proposed for the session (its condition the item's output).
  goal,

  /// Something done in the user's browser (see lib/browser): its [tool]
  /// says what.
  browser,

  /// Pictures an image model made (see lib/images): shown as they come.
  image,
  other,
}

enum ToolStatus { running, succeeded, failed, denied }

class ToolCallItem extends ChatItem {
  const ToolCallItem({
    required this.kind,
    required this.target,
    this.detail,
    this.path,
    this.results = const [],
    this.label,
    this.status = ToolStatus.succeeded,
    this.output,
    this.tool,
    this.callId,
    this.input = const {},
    this.images = const [],
    this.imageFiles = const [],
  });

  final ToolKind kind;
  final String target;
  final String? detail;

  /// Full path of the file read, when [target] is its name.
  final String? path;

  /// Matches found (`path:line`), for searches.
  final List<String> results;

  /// What it did, when not said by [kind] (e.g. an MCP tool's name).
  final String? label;
  final ToolStatus status;

  /// What it returned, shown on demand.
  final String? output;

  /// The tool's own name (an MCP tool's, without its server's), for a
  /// kind each of whose tools shows its own way.
  final String? tool;

  /// Its tool use's id, for one of the app's own tools (see
  /// claude_sdk_tools.dart): what the call under way is known by, to answer
  /// what it asks of the user.
  final String? callId;

  /// What it was called with, for those.
  final Map<String, Object?> input;

  /// The pictures it returned (a screenshot, say).
  final List<ImageAttachment> images;

  /// Where they were saved (absolute, on the project's host), as the CLI
  /// told the agent: files of the session, which its text may link to.
  final List<String> imageFiles;
}

/// A subagent at work: its own conversation, one card in the history that
/// opens to it.
class AgentItem extends ChatItem {
  const AgentItem({
    required this.description,
    this.id,
    this.agentType,
    this.prompt,
    this.status = CommandStatus.running,
    this.tokens,
    this.toolUses,
    this.lastTool,
    this.activity,
    this.startedAt,
    this.duration,
    this.model,
    this.children = const [],
    this.result,
    this.background = false,
    this.ranBefore,
  });

  final String description;

  /// The tool call that started it, to find it again and act on it.
  final String? id;
  final String? agentType;

  /// What the agent that started it asked of it.
  final String? prompt;
  final CommandStatus status;
  final int? tokens;
  final int? toolUses;
  final String? lastTool;

  /// What it is doing now, e.g. "Reading a.txt".
  final String? activity;

  /// When it started, while it runs (live sessions only).
  final DateTime? startedAt;

  /// How long it took, once done: this time it ran (see [ranBefore]).
  final Duration? duration;

  /// How long it ran the times before, continued once it had ended (sent
  /// a message, SendMessage): null for none.
  final Duration? ranBefore;
  final String? model;
  final List<ChatItem> children;

  /// Its final report.
  final String? result;

  /// Left to run on its own while the agent goes on: it reports when done.
  final bool background;

  AgentItem copyWith({
    String? description,
    String? agentType,
    String? prompt,
    CommandStatus? status,
    int? tokens,
    int? toolUses,
    String? lastTool,
    String? activity,
    Duration? duration,
    String? model,
    List<ChatItem>? children,
    String? result,
    bool? background,
  }) => AgentItem(
    description: description ?? this.description,
    id: id,
    agentType: agentType ?? this.agentType,
    prompt: prompt ?? this.prompt,
    status: status ?? this.status,
    tokens: tokens ?? this.tokens,
    toolUses: toolUses ?? this.toolUses,
    lastTool: lastTool ?? this.lastTool,
    activity: activity ?? this.activity,
    startedAt: startedAt,
    duration: duration ?? this.duration,
    model: model ?? this.model,
    children: children ?? this.children,
    result: result ?? this.result,
    background: background ?? this.background,
    ranBefore: ranBefore,
  );

  /// At work again from [at], continued once it had ended: how long it
  /// ran so far kept in [ranBefore].
  AgentItem continuedAt(DateTime at) => AgentItem(
    description: description,
    id: id,
    agentType: agentType,
    prompt: prompt,
    tokens: tokens,
    toolUses: toolUses,
    lastTool: lastTool,
    activity: activity,
    startedAt: at,
    model: model,
    children: children,
    result: result,
    background: background,
    ranBefore: switch ((ranBefore, duration)) {
      (final before?, final ran?) => before + ran,
      (final before, final ran) => before ?? ran,
    },
  );
}

enum NoticeKind {
  /// The conversation was summarized to free the context.
  compaction,

  /// A request failed and will be retried.
  retry,
  error,
  info,
  warning,

  /// Output of a command run in the session (e.g. `/context`), markdown.
  command,
}

/// Where a round of planning stands.
enum PlanStatus {
  /// Being written.
  drafting,

  /// Put to the user, who has not answered yet.
  awaiting,
  approved,

  /// The user wants it changed: another round follows.
  sentBack,
}

/// A round of planning, as one card: the plan the agent wrote in its file
/// (written once or many times) and what became of it. A plan sent back and
/// written again is a new round, and a new card.
class PlanItem extends ChatItem {
  const PlanItem({
    required this.path,
    required this.round,
    this.title,
    this.text,
    this.status = PlanStatus.drafting,
    this.writes = 0,
    this.feedback,
  });

  /// The plan's file; empty when the plan was sent rather than written.
  final String path;

  /// Which round of the conversation's planning it is, from 1.
  final int round;

  /// The plan's first heading, when it has one.
  final String? title;

  /// The plan as written last (markdown), when known: a session resumed
  /// may only have the edits made to it.
  final String? text;
  final PlanStatus status;

  /// How many times the agent wrote its file this round.
  final int writes;

  /// What the user said should change, when they sent it back.
  final String? feedback;

  /// Its name: [title], else its file's.
  String get name => title ?? path.split(RegExp(r'[/\\]')).last;

  PlanItem copyWith({
    String? title,
    String? text,
    PlanStatus? status,
    int? writes,
    String? feedback,
  }) => PlanItem(
    path: path,
    round: round,
    title: title ?? this.title,
    text: text ?? this.text,
    status: status ?? this.status,
    writes: writes ?? this.writes,
    feedback: feedback ?? this.feedback,
  );

  /// The first `# heading` of [markdown], if any.
  static String? titleOf(String? markdown) {
    if (markdown == null) return null;
    for (final line in markdown.split('\n')) {
      if (RegExp(r'^#{1,2}\s+(.+?)\s*#*\s*$').firstMatch(line) case final m?) {
        return m.group(1);
      }
    }
    return null;
  }
}

/// A line from the runtime, not the agent: shown apart from its messages.
class NoticeItem extends ChatItem {
  const NoticeItem(this.kind, this.text, {this.compaction});

  final NoticeKind kind;

  /// In English: what is copied, sent on, and shown without [compaction].
  final String text;

  /// What a compaction divider tells, to be said in the app's language.
  final CompactionNote? compaction;
}

/// Inline interactive `.scheduler` canvas card emitted whenever the agent
/// writes or edits a `.scheduler` blueprint file in Orchestrator mode.
///
/// Extends [NoticeItem] so unrelated exhaustive switches on [ChatItem]
/// (minimap, remote codec, bot tools, plugin transport) retain a readable
/// plain-text summary without modification.
class SchedulerItem extends NoticeItem {
  SchedulerItem({
    required this.path,
    this.round = 1,
    this.writes = 0,
    String? text,
  }) : rawText = text,
       super(
         NoticeKind.info,
         text ?? path.split(RegExp(r'[/\\]')).last,
       );

  /// Path to the `.scheduler` JSON file on disk.
  final String path;

  /// Which round of `.scheduler` drafting this card represents, from 1.
  final int round;

  /// Monotonic revision count bumped on every `Write` / `Edit` / `MultiEdit`
  /// and completion so the inline canvas card reloads cleanly from disk.
  final int writes;

  /// Inline `.scheduler` JSON text when known (e.g. from `Write` or reconstructed
  /// edits); null when only partial diffs exist and the canvas reads from disk.
  final String? rawText;

  /// Short filename derived from [path].
  String get name => path.split(RegExp(r'[/\\]')).last;

  SchedulerItem copyWith({
    String? path,
    int? round,
    int? writes,
    String? text,
  }) => SchedulerItem(
    path: path ?? this.path,
    round: round ?? this.round,
    writes: writes ?? this.writes,
    text: text ?? rawText,
  );
}

/// Structured in-chat card for BaoCode's Orchestrator Mode (conversational
/// blueprint designer + war-room collaboration stream).
///
/// Extends [NoticeItem] so unrelated exhaustive switches on [ChatItem]
/// (minimap, remote codec, plugin transport) retain a readable plain-text
/// summary without modification.
sealed class OrchestratorChatItem extends NoticeItem {
  const OrchestratorChatItem({required String summary})
    : super(NoticeKind.info, summary);
}

/// Wraps any [OrchestratorTimelineItem] emitted by `OrchestratorRuntime`.
class OrchestratorTimelineChatItem extends OrchestratorChatItem {
  OrchestratorTimelineChatItem(this.entry)
    : super(summary: orchestratorTimelineSummary(entry));

  final OrchestratorTimelineItem entry;
}

/// Coalesces two or more consecutive [OrchestratorBoardPost] peer messages
/// into a single collapsible plain-text "团队通信 N 条" summary row (Scheme B),
/// mirroring BaoCode's folded step groups so multi-round team debates never
/// flood the main conversation stream.
class OrchestratorPeerMessageGroupChatItem extends OrchestratorChatItem {
  OrchestratorPeerMessageGroupChatItem(this.posts)
    : super(
        summary: posts
            .map((p) => '#${p.seq} ${p.from} → ${p.to}: ${p.body}')
            .join('\n'),
      );

  final List<OrchestratorBoardPost> posts;
}

/// Single collapsible live activity row for an active orchestration member.
class OrchestratorMemberActivityChatItem extends OrchestratorChatItem {
  OrchestratorMemberActivityChatItem(this.member)
    : super(summary: _memberSummary(member));

  final OrchestratorMemberState member;

  static String _memberSummary(OrchestratorMemberState m) => [
    m.name,
    if (m.model.isEmpty) m.agentLabel else '${m.agentLabel} · ${m.model}',
    if (m.currentActivity.isNotEmpty) m.currentActivity,
  ].join(' · ');
}

/// Compact vertical stack of live activity rows for active orchestration
/// members.
class OrchestratorMemberActivityStackChatItem extends OrchestratorChatItem {
  OrchestratorMemberActivityStackChatItem(this.members)
    : super(
        summary: members
            .map(OrchestratorMemberActivityChatItem._memberSummary)
            .join('\n'),
      );

  final List<OrchestratorMemberState> members;
}

/// Plain-text summary of [entry] for copy-text, minimap, and fallback codecs.
String orchestratorTimelineSummary(OrchestratorTimelineItem entry) =>
    switch (entry) {
      OrchestratorDesignGreetingItem(:final message) => message,
      OrchestratorDesignUserItem(:final text) => text,
      OrchestratorBlueprintItem(:final draft, :final commentary) => [
        if (commentary != null && commentary.isNotEmpty) commentary,
        '${draft.mode.name}: ${draft.mode.description}',
      ].join('\n'),
      OrchestratorContractItem(:final contract) => [
        contract.title,
        for (final row in contract.entries)
          '${row.roleName} (${row.agentLabel} · ${row.model}): ${row.scopeSummary}',
      ].join('\n'),
      OrchestratorPeerMessageItem(:final post) =>
        '${post.from} → ${post.to}: ${post.body}',
      OrchestratorAutoHealItem(:final event) =>
        '自动替补已接力 · ${event.memberName}: ${event.fromModel} → ${event.toAgent}/${event.toModel}',
      OrchestratorDecisionItem(:final request) => [
        request.title,
        request.question,
        if (request.isResolved) '已拍板：${request.resolvedAnswer}',
      ].join('\n'),
      OrchestratorDeliveryItem(:final summary) => [
        summary.headline,
        for (final h in summary.highlights) '• $h',
      ].join('\n'),
    };

/// Shown between turns when the conversation hands off context from one
/// kernel runtime to another (e.g. Claude Code ↔ Antigravity ACP), or switches
/// accounts within the same kernel (e.g. Antigravity SSH account switch).
class KernelSwitchItem extends ChatItem {
  const KernelSwitchItem({
    required this.fromKernel,
    required this.toKernel,
    this.fromName,
    this.toName,
    this.account,
  });

  /// Stable identifier of the kernel handing off (e.g. `'claude-code'`).
  final String fromKernel;

  /// Stable identifier of the kernel taking over (e.g. `'antigravity-acp'`).
  final String toKernel;

  /// Optional display names for custom or future kernels not in the built-in
  /// endpoint registry.
  final String? fromName;
  final String? toName;

  /// Masked account identifier (e.g. `al***th@gmail.com`) when this item marks
  /// an account switch within the same kernel.
  final String? account;

  /// Whether this item marks an account switch within the same kernel rather
  /// than a cross-kernel handoff.
  bool get isAccountSwitch => fromKernel == toKernel;
}

/// A compaction: why, and how far the context came down.
class CompactionNote {
  const CompactionNote({
    this.auto = false,
    this.tooLong = false,
    this.before,
    this.after,
    this.window,
  });

  /// Done by the agent, not asked for.
  final bool auto;

  /// Forced by the API refusing the conversation as longer than the model
  /// takes, before [window] was full.
  final bool tooLong;

  /// The tokens before and after it, as known.
  final int? before;
  final int? after;

  /// The context set when it happened.
  final int? window;
}

enum CommandStatus { running, succeeded, failed }

class TerminalItem extends ChatItem {
  const TerminalItem({
    required this.command,
    required this.output,
    this.description,
    this.status = CommandStatus.succeeded,
    this.background = false,
    this.startedAt,
  });

  final String command;

  /// What it is for, in words (e.g. "Check the Flutter version"), when the
  /// agent said.
  final String? description;
  final String output;
  final CommandStatus status;

  /// Left running after its turn: shown as a background task too.
  final bool background;
  final DateTime? startedAt;

  bool get succeeded => status != CommandStatus.failed;
}

enum DiffLineType { added, removed, context }

class DiffLine {
  const DiffLine(this.type, this.lineNumber, this.text);

  final DiffLineType type;
  final int lineNumber;
  final String text;
}

class CodeDiffItem extends ChatItem {
  const CodeDiffItem({
    required this.fileName,
    required this.directory,
    required this.lines,
    this._added,
    this._removed,
  });

  final String fileName;
  final String directory;

  /// The file's path, as the agent gave it.
  String get path => directory.isEmpty ? fileName : '$directory/$fileName';

  /// The first line added or removed, numbered as in the file now.
  int? get firstChangedLine {
    for (final line in lines) {
      if (line.type != DiffLineType.context) return line.lineNumber;
    }
    return null;
  }

  /// The changed lines, perhaps only the first of them.
  final List<DiffLine> lines;
  final int? _added;
  final int? _removed;

  /// Lines added and removed in all, [lines] shown or not.
  int get added =>
      _added ?? lines.where((l) => l.type == DiffLineType.added).length;
  int get removed =>
      _removed ?? lines.where((l) => l.type == DiffLineType.removed).length;
}

/// Row at the end of a live turn, all through it: the agent at work, e.g.
/// "Planning next move", or "Compacting conversation". Hidden at times.
class LiveStatusItem extends ChatItem {
  const LiveStatusItem(
    this.label, {
    this.whimsical = false,
    this.visible = true,
    this.output,
    this.startedAt,
    this.cue,
  });

  final String label;

  /// Whether the wait has nothing to name (the model yet to answer, not a
  /// chore like compacting): the row may muse rather than say [label].
  final bool whimsical;

  /// Whether it shows now: it stays through the turn, and comes and goes.
  final bool visible;

  /// What the model has written so far, shown where the turn's footer
  /// will be; null before it has written anything.
  final TurnOutput? output;

  /// When the turn began, for the time it has taken so far.
  final DateTime? startedAt;

  /// What the agent did last, for a [whimsical] row to muse on as well.
  final MusingCue? cue;
}

/// The kinds of step done that a status row muses on (see [MusingCue]).
enum MusingTopic {
  command,
  commandFailed,
  read,
  edit,
  search,
  folder,
  web,
  agent,
  mcp,
  browser,
  image,
  denied,
}

/// A step the agent has done, as a status row muses on it: what kind, and
/// what it was done to ("flutter test", "chat_session.dart", "12"), short.
class MusingCue {
  const MusingCue(this.topic, [this.name = '']);

  final MusingTopic topic;
  final String name;

  /// The cue of [item], when a step done: none for one under way, which
  /// the model is not yet mulling over, nor for others.
  static MusingCue? after(ChatItem? item) => switch (item) {
    TerminalItem(:final command, :final status, background: false)
        when status != CommandStatus.running =>
      switch (commandName(command)) {
        '' => null,
        final name => MusingCue(
          status == CommandStatus.failed
              ? MusingTopic.commandFailed
              : MusingTopic.command,
          name,
        ),
      },
    CodeDiffItem(:final fileName) => MusingCue(
      MusingTopic.edit,
      _short(fileName),
    ),
    AgentItem(:final agentType?, :final status, background: false)
        when status != CommandStatus.running =>
      MusingCue(MusingTopic.agent, _short(agentType)),
    ToolCallItem(status: ToolStatus.denied) => const MusingCue(
      MusingTopic.denied,
    ),
    ToolCallItem(
      :final kind,
      :final target,
      :final label,
      :final status,
      :final results,
    )
        when status == ToolStatus.succeeded =>
      switch (kind) {
        ToolKind.read when target.isNotEmpty => MusingCue(
          MusingTopic.read,
          _short(target),
        ),
        ToolKind.edit when target.isNotEmpty => MusingCue(
          MusingTopic.edit,
          _short(target),
        ),
        ToolKind.grep || ToolKind.search when results.isNotEmpty => MusingCue(
          MusingTopic.search,
          '${results.length}',
        ),
        ToolKind.listDir when target.isNotEmpty => MusingCue(
          MusingTopic.folder,
          _short(target),
        ),
        ToolKind.web => switch (Uri.tryParse(target)?.host) {
          final host? when host.isNotEmpty => MusingCue(
            MusingTopic.web,
            _short(host.startsWith('www.') ? host.substring(4) : host),
          ),
          _ => null,
        },
        ToolKind.mcp => switch (label) {
          final label? => MusingCue(
            MusingTopic.mcp,
            _short(label.split(' · ').last),
          ),
          null => null,
        },
        ToolKind.browser => const MusingCue(MusingTopic.browser),
        ToolKind.image => const MusingCue(MusingTopic.image),
        _ => null,
      },
    _ => null,
  };

  /// What [command] runs, in a word or two: the last of its chained
  /// commands but a `cd`, before any pipe, its program's name and a
  /// subcommand if it has one ("flutter test", "git commit").
  static String commandName(String command) {
    final line = command.trimLeft().split('\n').first;
    final chained = [
      for (final part in line.split(RegExp(r'&&|\|\||;')))
        if (part.trim().isNotEmpty && !part.trim().startsWith('cd ')) part,
    ];
    if (chained.isEmpty) return '';
    final words = [
      for (final word
          in chained.last.split('|').first.trim().split(RegExp(r'\s+')))
        if (word.isNotEmpty) word,
    ].skipWhile((word) => word.contains('=') || word == 'sudo').toList();
    if (words.isEmpty) return '';
    final program = words.first.split('/').last;
    final sub = words.length > 1 ? words[1] : null;
    return _short(
      sub != null && RegExp(r'^[a-z][a-z-]{1,11}$').hasMatch(sub)
          ? '$program $sub'
          : program,
    );
  }

  /// [name], cut to fit in the row's line.
  static String _short(String name) =>
      name.length <= 24 ? name : '${name.substring(0, 23)}…';
}

enum FileChangeKind { added, modified, deleted }

/// What a file was before an edit, as the agent tells it: what Undo puts
/// back.
sealed class FileOriginal {
  const FileOriginal();
}

/// Its text; null where there was no file.
final class OriginalText extends FileOriginal {
  const OriginalText(this.text);

  final String? text;
}

/// The edit as a unified diff: taken back out of the file as it left it.
final class OriginalByPatch extends FileOriginal {
  const OriginalByPatch(this.diff);

  final String diff;
}

/// The edits made, in order, each a text put in place of another once (an
/// Edit's, a MultiEdit's, as their input tells them): taken back out of the
/// file as they left it, the last first, where each text put in is there
/// once (else what it was is not known).
final class OriginalByEdits extends FileOriginal {
  const OriginalByEdits(this.edits);

  final List<({String before, String after})> edits;

  /// The text before them, from [text] as they left it; null where it
  /// cannot be told.
  String? undo(String text) {
    for (final edit in edits.reversed) {
      if (edit.after.isEmpty) return null;
      final at = text.indexOf(edit.after);
      if (at < 0 || text.indexOf(edit.after, at + 1) >= 0) return null;
      text = text.replaceRange(at, at + edit.after.length, edit.before);
    }
    return text;
  }
}

/// A file an agent changed, with its line counts.
class FileChange {
  const FileChange({
    required this.path,
    required this.added,
    required this.removed,
    this.kind = FileChangeKind.modified,
    this.binary = false,
    this.tracked = true,
    this.conflict = false,
  });

  final String path;
  final int added;
  final int removed;
  final FileChangeKind kind;

  /// No line counts: a binary file.
  final bool binary;

  /// Whether what it was before is known, to be undone; not when it was
  /// too large to keep and the agent did not tell.
  final bool tracked;

  /// It changed again since the agent left it, and Undo could not carry
  /// that over.
  final bool conflict;

  String get fileName => path.split(RegExp(r'[/\\]')).last;
  String get directory {
    final index = path.lastIndexOf(RegExp(r'[/\\]'));
    return index < 0 ? '' : path.substring(0, index);
  }
}
