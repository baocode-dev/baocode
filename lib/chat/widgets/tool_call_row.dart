import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../icons/site_icons.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../chat_models.dart';
import '../floating/hover_tooltip.dart';
import '../side_panel/file_link.dart';
import '../side_panel/file_link_menu.dart';
import '../side_panel/file_open.dart';
import '../todo_board.dart' show isTodoResolved;
import '../verbose_steps.dart';
import 'agent_message_block.dart';
import 'code_citation.dart' show MarkdownSnapshotScope;
import 'content_image.dart';
import 'hover_builder.dart';
import 'step_header.dart';
import 'todo_step_icons.dart';
import 'web_step_icons.dart';

export 'todo_step_icons.dart'
    show
        TodoMilestoneRow,
        TodoNumberedList,
        TodoProgressRing,
        TodoStepLeading,
        todoInitial;

/// A message to another agent's icon (Remix Icon's speak-ai-line).
const speakIcon = 'assets/icons/speak-ai-line.svg';

/// An MCP tool call's icon (Simple Icons' modelcontextprotocol).
const mcpIcon = 'assets/icons/mcp.svg';

/// Structured tool step icons (Phosphor regular).
const defineSubagentIcon = 'assets/icons/ph-sparkle.svg';
const subagentsIcon = 'assets/icons/ph-users-three.svg';
const stopTaskIcon = 'assets/icons/ph-stop-circle.svg';
const backgroundTaskIcon = 'assets/icons/ph-terminal-window.svg';
const taskInputIcon = 'assets/icons/ph-arrow-elbow-down-right.svg';
const scheduleCronIcon = 'assets/icons/ph-clock-clockwise.svg';
const scheduleTimerIcon = 'assets/icons/ph-hourglass-simple.svg';
const boardReadIcon = 'assets/icons/chat-3-line.svg';

/// A todo's mark by its status (Remix Icon's): done, in progress, to do.
const todoDoneIcon = 'assets/icons/checkbox-circle-fill.svg';
const todoDoingIcon = 'assets/icons/progress-4-line.svg';
const todoOpenIcon = 'assets/icons/checkbox-blank-circle-line.svg';

/// One tool call as a step, e.g. "Read main.dart L1-562"; opens to what it
/// found or returned, when there is anything.
class ToolCallRow extends StatelessWidget {
  const ToolCallRow({
    super.key,
    required this.kind,
    required this.target,
    this.detail,
    this.path,
    this.results = const [],
    this.label,
    this.tool,
    this.input = const {},
    this.status = ToolStatus.succeeded,
    this.output,
    this.images = const [],
    this.imageFiles = const [],
    this.expanded = false,
    this.historicalTodo = false,
    this.liveTodo = false,
    this.onToggle,
    this.onSetGoal,
  });

  final ToolKind kind;
  final String target;
  final String? detail;
  final String? path;
  final List<String> results;
  final String? label;

  /// The tool's own name and what it was called with, for a kind each of
  /// whose tools says its own way (see [todoStep]).
  final String? tool;
  final Map<String, Object?> input;
  final ToolStatus status;
  final String? output;

  /// The pictures it returned (an image file read, a screenshot), shown
  /// under what it said as they are.
  final List<ImageAttachment> images;

  /// Where the CLI saved them (see [ToolCallItem.imageFiles]).
  final List<String> imageFiles;

  List<ChatImage> get _images => status == ToolStatus.failed
      ? const []
      : chatImagesOf(images, imageFilesOf(kind, path, imageFiles));
  final bool expanded;

  /// Whether this is an earlier todo-list snapshot superseded by a newer one
  /// in the same turn: renders as an ultra-light [TodoMilestoneRow] without
  /// the `Todos x/y` prefix. The latest is a step like any other: the plan
  /// itself is docked over the composer (see `TodoDock`).
  final bool historicalTodo;

  /// Whether this is the latest todo-list call of a live turn (spins its ring
  /// while items remain).
  final bool liveTodo;
  final VoidCallback? onToggle;

  /// Sets a proposed goal ([ToolKind.goal]; its condition the output).
  final ValueChanged<String>? onSetGoal;

  bool get _running => status == ToolStatus.running;

  String? get _shown => switch (output?.trimRight()) {
    final text? when text.isNotEmpty => text,
    _ => null,
  };

  bool get _opens =>
      _answered == null &&
      (_todos != null ||
          results.isNotEmpty ||
          _shown != null ||
          images.isNotEmpty);

  /// The questions asked and what the user answered, once they have
  /// (AskUserQuestion): shown under it as they are, not folded in what it
  /// returned.
  List<({String question, String answer})>? get _answered {
    if (kind != ToolKind.question || status != ToolStatus.succeeded) {
      return null;
    }
    final answers = input['answers'];
    if (answers is! Map || answers.isEmpty) return null;
    final asked = [
      for (final question in input['questions'] as List? ?? const [])
        if (question is Map && question['question'] is String)
          question['question'] as String,
    ];
    final pairs = [
      for (final question in asked)
        if (answers[question] case final answer?)
          (question: question, answer: '$answer'),
      // Answers to questions not in the list, as they came.
      for (final MapEntry(:key, :value) in answers.entries)
        if (!asked.contains(key) && value != null)
          (question: '$key', answer: '$value'),
    ];
    return pairs.isEmpty ? null : pairs;
  }

  /// The list written or read, each item marked by its status (its
  /// output says it as text).
  List<TodoItem>? get _todos => status == ToolStatus.failed
      ? null
      : switch (todoItems(tool, input, output)) {
          final todos? when todos.isNotEmpty => todos,
          _ => null,
        };

  /// The file read or written, where the chat's files open (see
  /// [FileOpenScope]) and it is in the project.
  FileOpenRequest? _file(FileOpenScope? files) {
    final path = this.path;
    if (files == null || path == null) return null;
    if (kind != ToolKind.read && kind != ToolKind.edit) return null;
    final full = files.resolve(path);
    if (full == null) return null;
    return FileOpenRequest(
      full,
      range: kind == ToolKind.read ? FileLineRange.parseDetail(detail) : null,
      diff: kind == ToolKind.edit && status == ToolStatus.succeeded,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (kind == ToolKind.message && tool != 'SwarmBoard') {
      return _buildOutboundMessageBlock(context);
    }
    if (kind == ToolKind.todo) {
      if (_todos case final todos?) {
        if (historicalTodo) {
          return TodoMilestoneRow(
            todos: todos,
            expanded: expanded,
            target: target,
            onToggle: onToggle,
          );
        }
      }
    }
    final files = FileOpenScope.maybeOf(context);
    final file = _file(files);
    final todo = kind == ToolKind.todo
        ? todoStep(tool, input, target, output: output, l10n: context.l10n)
        : null;
    final localized = todo == null
        ? localizedToolStep(
            tool,
            input,
            target,
            status: status,
            l10n: context.l10n,
          )
        : null;
    final isWebSearch =
        kind == ToolKind.web && isWebSearchTool(tool: tool, target: target);
    final fetchSite = kind == ToolKind.web && !isWebSearch
        ? webFetchSite(target)
        : null;
    final searchIcons = isWebSearch && status != ToolStatus.failed
        ? [
            for (final site in webSearchResultSites(output))
              FoldWebSiteIcon(site),
          ]
        : const <FoldWebIcon>[];
    final hasWebTrailing = isWebSearch && status != ToolStatus.failed;
    final fileImages =
        status != ToolStatus.failed && images.isEmpty && files != null
        ? toolImageFilePaths(imageFilesOf(kind, path, imageFiles), files)
        : const <String>[];
    final hasImages =
        (images.isNotEmpty || fileImages.isNotEmpty) &&
        status != ToolStatus.failed;
    final opens = _opens || fileImages.isNotEmpty;
    final trailing = !hasWebTrailing && !hasImages
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasWebTrailing)
                StepWebIcons(icons: searchIcons, shown: !expanded),
              if (images.isNotEmpty && status != ToolStatus.failed)
                StepThumbnails(images: _images, shown: !expanded)
              else if (fileImages.isNotEmpty)
                StepFileThumbnails(files: fileImages, shown: !expanded),
            ],
          );
    final stepDetail =
        todo?.detail ?? _toolStepDetail(tool, input, target, detail);
    Widget buildHeader(Widget? icon) => StepHeader(
      verb:
          localized?.verb ??
          todo?.verb ??
          label ??
          toolVerb(kind, status: status, l10n: context.l10n),
      object: localized?.object ?? todo?.object ?? target,
      detail: stepDetail,
      running: _running,
      quiet: !ChatVerboseSteps.enabled.value,
      expanded: expanded,
      onToggle: opens ? onToggle : null,
      onOpen: file == null ? null : () => files!.onOpen(file),
      openTooltip: file == null ? null : context.l10n.sidePanelOpenFile,
      icon: icon,
      trailingGap: 0,
      trailing: trailing,
      action: switch ((kind, _shown, onSetGoal)) {
        (ToolKind.goal, final condition?, final set?) when !_running =>
          _SetGoalButton(onTap: () => set(condition)),
        _ => null,
      },
    );
    Widget header = fetchSite != null
        ? ListenableBuilder(
            listenable: SiteIcons.current,
            builder: (context, _) {
              final siteIcon = SiteIcons.current.of(fetchSite);
              return buildHeader(
                webIconSwitcher(
                  child: siteIcon == null
                      ? KeyedSubtree(
                          key: const ValueKey('globe'),
                          child: webSearchGlobe(),
                        )
                      : KeyedSubtree(
                          key: const ValueKey('favicon'),
                          child: webSiteFaviconBadge(siteIcon),
                        ),
                ),
              );
            },
          )
        : buildHeader(switch (kind) {
            // SwarmBoard uses its own modern muted icon via _toolStepIcon
            // (never legacy bright amber speakIcon).
            ToolKind.message when tool == 'SwarmBoard' => _toolStepIcon(
              tool,
              input,
            ),
            // A message to another agent: someone speaking, standing out.
            ToolKind.message => SvgPicture.asset(
              speakIcon,
              width: 14,
              height: 14,
              colorFilter: ColorFilter.mode(_amber, BlendMode.srcIn),
            ),
            ToolKind.goal => Icon(Icons.flag_outlined, size: 15, color: _amber),
            ToolKind.todo => TodoStepLeading(
              todos: _todos,
              expanded: expanded,
              live: liveTodo || _running,
            ),
            ToolKind.web => webSearchGlobe(),
            // Claude Code's ToolSearch loads tools' definitions, MCP tools'
            // mostly: it wears their mark too.
            ToolKind.mcp || ToolKind.search || ToolKind.read
                when kind == ToolKind.mcp ||
                    tool == 'ToolSearch' ||
                    tool == 'McpResource' =>
              SvgPicture.asset(
                mcpIcon,
                width: 13,
                height: 13,
                colorFilter: ColorFilter.mode(
                  AppColors.textMuted,
                  BlendMode.srcIn,
                ),
              ),
            ToolKind.edit when status == ToolStatus.failed => Icon(
              Icons.error_outline_rounded,
              size: 14,
              color: themeColors['testing.iconFailed'],
            ),
            ToolKind.edit when status == ToolStatus.denied => Icon(
              Icons.block_rounded,
              size: 14,
              color: themeColors['editorWarning.foreground'],
            ),
            _ => _toolStepIcon(tool, input),
          });
    // A file read or edit shows only its name: the whole path on hover.
    if ((kind == ToolKind.read || kind == ToolKind.edit) && path != null) {
      header = HoverTooltip(content: _pathTooltip, child: header);
    }
    if (file != null) {
      header = FileLinkMenuRegion(
        menu: files!.menuFor(
          file.path,
          () => files.onOpen(file),
          context: context,
        ),
        child: header,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        if (_answered case final answered?)
          StepBody(child: _QuestionAnswers(answered: answered))
        else if (_todos case final todos? when expanded)
          StepBody(child: TodoNumberedList(todos: todos))
        else if (expanded && (results.isNotEmpty || _shown != null))
          StepBody(
            child: results.isNotEmpty && files != null
                ? _Results(results: results, files: files)
                : Text(
                    results.isNotEmpty ? results.join('\n') : _shown!,
                    style: stepMono,
                  ),
          ),
        if (expanded && images.isNotEmpty)
          ToolImages(images: _images)
        else if (expanded && fileImages.isNotEmpty)
          ToolFileImages(files: fileImages, showMissing: false),
      ],
    );
  }

  /// Renders any outbound inter-agent message (`SendMessage`,
  /// `board_post`, `send_message`, `post_message`) as a plain-text collapsible
  /// step row (`发出信息 [内核icon] 名称 ↗`, no leading icon, zero bubble).
  Widget _buildOutboundMessageBlock(BuildContext context) {
    String? nonEmpty(Object? raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawBody =
        nonEmpty(input['text']) ??
        nonEmpty(input['body']) ??
        nonEmpty(input['message']) ??
        (status == ToolStatus.failed ? null : _shown) ??
        target;
    final preview = extractMessagePreview(
      rawBody.isNotEmpty ? rawBody : target,
    );
    final fullText = switch ((status == ToolStatus.failed, _shown, rawBody)) {
      (true, final err?, _) => err,
      (_, _, final body) when body.isNotEmpty => body,
      (_, final out?, _) => out,
      _ => null,
    };

    final rawRecipient =
        nonEmpty(input['to']) ??
        nonEmpty(input['recipient']) ??
        nonEmpty(input['name']);
    String? peerName;
    String? singleMentionKey;
    if (rawRecipient != null) {
      peerName = rawRecipient.toLowerCase() == 'all' ? '全员' : rawRecipient;
      if (rawRecipient.toLowerCase() != 'all') {
        singleMentionKey = rawRecipient;
      }
    } else if (rawBody.isNotEmpty) {
      final mentions = _extractLeadingMentions(rawBody);
      if (mentions.isNotEmpty) {
        if (mentions.any((m) => m.toLowerCase() == 'all')) {
          peerName = '全员';
        } else {
          final sep = Localizations.maybeLocaleOf(context)?.languageCode == 'zh'
              ? '、'
              : ', ';
          peerName = mentions.join(sep);
          if (mentions.length == 1) singleMentionKey = mentions.single;
        }
      }
    }

    final peerKernel = singleMentionKey != null
        ? ChatKernelScope.maybePeerKernelOf(context, singleMentionKey)
        : (peerName == '全员' ? 'all' : null);
    final peerModel = singleMentionKey == null
        ? null
        : ChatKernelScope.maybePeerModelOf(context, singleMentionKey);
    final modelBadge = peerModel ?? ChatKernelScope.maybeModelBadgeOf(context);

    return AgentMessageBlock(
      direction: AgentMessageDirection.outbound,
      peerName: peerName,
      kernelId: peerKernel,
      modelBadge: modelBadge,
      preview: preview.isNotEmpty ? preview : target,
      running: _running,
      expanded: onToggle != null || MarkdownSnapshotScope.active(context)
          ? expanded
          : null,
      onToggle: onToggle,
      bodyBuilder: fullText != null && fullText.isNotEmpty
          ? (_) => Text(
              fullText,
              style: TextStyle(
                color: status == ToolStatus.failed
                    ? themeColors['errorForeground']
                    : AppColors.text,
                fontSize: 13,
                height: 1.55,
              ),
            )
          : null,
    );
  }

  static final RegExp _leadingMentionToken = RegExp(
    r'^@([\p{L}\p{N}_-]+)(?:[\s,:：，]+|$)',
    unicode: true,
  );

  static List<String> _extractLeadingMentions(String text) {
    var rest = text.trimLeft();
    final out = <String>[];
    final seen = <String>{};
    while (rest.isNotEmpty) {
      final match = _leadingMentionToken.firstMatch(rest);
      if (match == null) break;
      final name = match.group(1)!;
      if (seen.add(name.toLowerCase())) out.add(name);
      rest = rest.substring(match.end);
    }
    return out;
  }

  /// The theme's for an event: warm, standing out without the warning's
  /// mustard.
  static Color get _amber => themeColors['symbolIcon.eventForeground'];

  static String? _toolStepDetail(
    String? tool,
    Map<String, Object?> input,
    String target,
    String? detail,
  ) {
    if (detail != null && detail.isNotEmpty) return detail;
    switch (tool) {
      case 'SwarmBoard':
        final since = input['since'];
        if (since != null && '$since'.trim().isNotEmpty) {
          return '#${'$since'.trim()}+';
        }
        final trimmed = target.trim();
        if (_swarmSeqDetailPattern.hasMatch(trimmed)) return trimmed;
        return null;
      case 'board_read':
        if (input['status'] == true) return null;
        final sinceRaw = input['since'];
        final sinceNum = sinceRaw is num
            ? sinceRaw.toInt()
            : int.tryParse('${sinceRaw ?? ''}'.trim());
        if (sinceNum != null && sinceNum > 0) {
          return '#$sinceNum+';
        }
        final trimmed = target.trim();
        if (trimmed.startsWith('since #')) {
          final parsed = int.tryParse(trimmed.substring('since #'.length));
          if (parsed != null && parsed > 0) return '#$parsed+';
        }
        return null;
      default:
        return detail;
    }
  }

  static final _swarmSeqDetailPattern = RegExp(r'^#\d+\+$');

  static Widget? _toolStepIcon(String? tool, Map<String, Object?> input) {
    if (tool == 'orchestrator_control') {
      final action = (input['action'] as String?)?.trim().toLowerCase() ?? '';
      if (action == 'resume') {
        return Icon(Codicons.play, size: 14, color: AppColors.textMuted);
      }
    }
    final asset = switch (tool) {
      'DefineSubagent' => defineSubagentIcon,
      'ManageSubagents' => switch (input['action']) {
        'kill' || 'kill_all' => stopTaskIcon,
        _ => subagentsIcon,
      },
      'Swarm' => switch ((input['action'] as String?)?.trim().toLowerCase()) {
        'kill' => stopTaskIcon,
        'model' => defineSubagentIcon,
        _ => subagentsIcon,
      },
      'SwarmBoard' => switch ((
        (input['action'] as String?)?.trim().toLowerCase(),
        input['status'] == true,
      )) {
        ('wait', _) => scheduleTimerIcon,
        (_, true) => subagentsIcon,
        _ => boardReadIcon,
      },
      'board_read' => input['status'] == true ? subagentsIcon : boardReadIcon,
      'orchestrator_control' => switch ((input['action'] as String?)
          ?.trim()
          .toLowerCase()) {
        'kill' || 'pause' => stopTaskIcon,
        'model' => defineSubagentIcon,
        _ => subagentsIcon,
      },
      'BashOutput' || 'TaskOutput' => backgroundTaskIcon,
      'KillShell' || 'KillBash' || 'TaskStop' => stopTaskIcon,
      'ManageTask' => switch (input['action']) {
        'send_input' => taskInputIcon,
        _ => backgroundTaskIcon,
      },
      'Schedule' =>
        (input['cron'] is String && (input['cron'] as String).trim().isNotEmpty)
            ? scheduleCronIcon
            : (input['duration_seconds'] != null
                  ? scheduleTimerIcon
                  : scheduleCronIcon),
      _ => null,
    };
    if (asset == null) return null;
    return SvgPicture.asset(
      asset,
      width: 14,
      height: 14,
      colorFilter: ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
    );
  }

  Widget _pathTooltip(BuildContext context) {
    final lines = switch (detail) {
      final detail? when detail.startsWith('L') => context.l10n.toolLines(
        detail.substring(1).replaceAll('-', '–'),
      ),
      final detail => detail?.replaceAll('-', '–'),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          path!,
          style: TextStyle(
            fontFamily: AppFonts.mono,
            fontFamilyFallback: AppFonts.monoFallbacks,
            fontSize: 12,
          ),
        ),
        if (lines != null)
          Text(
            lines,
            style: TextStyle(color: AppColors.textMuted, fontSize: 11.5),
          ),
      ],
    );
  }
}

/// Each question asked, and under it what the user answered.
class _QuestionAnswers extends StatelessWidget {
  const _QuestionAnswers({required this.answered});

  final List<({String question, String answer})> answered;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, (:question, :answer)) in answered.indexed) ...[
          if (i > 0) const SizedBox(height: 8),
          Text(
            question,
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 3, right: 6),
                child: Icon(
                  Icons.subdirectory_arrow_right_rounded,
                  size: 14,
                  color: AppColors.textFaint,
                ),
              ),
              Expanded(
                child: Text(
                  answer,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// A search's matches (`path`, `path:line`), each opening its file where
/// it is in the project.
class _Results extends StatelessWidget {
  const _Results({required this.results, required this.files});

  final List<String> results;
  final FileOpenScope files;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final result in results) _result(result)],
    );
  }

  Widget _result(String result) {
    final link = FileLink.parseText(result, blanks: true);
    final path = link == null ? null : files.resolve(link.path);
    final text = Text(result, style: stepMono);
    if (link == null || path == null) return text;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => files.openLink(link),
        child: Text(
          result,
          style: stepMono.copyWith(
            color: hovered ? AppColors.text : null,
            decoration: hovered ? TextDecoration.underline : null,
          ),
        ),
      ),
    );
  }
}

/// An item of a todo list, and its status: `pending`, `in_progress` or
/// `completed`.
typedef TodoItem = ({String content, String status});

/// The items of the todo list a call wrote (TodoWrite) or read (TaskList,
/// from the lines it returned: `#1 [completed] Ship it`); null for another
/// call.
List<TodoItem>? todoItems(
  String? tool,
  Map<String, Object?> input,
  String? output,
) => switch (tool) {
  'TodoWrite' => [
    for (final todo in input['todos'] as List? ?? const [])
      if (todo is Map)
        (
          content: '${todo['content'] ?? ''}',
          status: '${todo['status'] ?? 'pending'}',
        ),
  ],
  'TaskList' => [
    for (final line in const LineSplitter().convert(output ?? ''))
      if (_taskLine.firstMatch(line) case final match?)
        (content: match[2]!, status: match[1]!),
  ],
  _ => null,
};

final _taskLine = RegExp(r'^#\S+ \[(\w+)\] (.+)$');

/// What a call of a todo tool ([ToolKind.todo]) did to the list, as
/// [tool], its [input] and [output] say, and what about: "Todos 1/3" and
/// the item in progress (the call's [target]), "Added todo" and the item,
/// "Checked todos", the item in progress and "1/3"; null for another tool,
/// or a list not written yet. In [l10n]'s language (English when null).
({String verb, String object, String? detail})? todoStep(
  String? tool,
  Map<String, Object?> input,
  String target, {
  String? output,
  AppLocalizations? l10n,
}) {
  final s = l10n ?? englishLocalizations;
  final todos = todoItems(tool, input, output);
  final done = todos?.where((todo) => isTodoResolved(todo.status)).length;
  switch (tool) {
    case 'TodoWrite':
      if (todos == null || todos.isEmpty) return null;
      final object = target.isNotEmpty
          ? target
          : done == todos.length
          ? s.todoAllDone
          : todos
                    .where((todo) => todo.status == 'failed')
                    .firstOrNull
                    ?.content ??
                '';
      return (
        verb: s.todoCount(done!, todos.length),
        object: object,
        detail: null,
      );
    // Read: what is in progress, and how far the list is.
    case 'TaskList':
      if (todos == null || todos.isEmpty) {
        return (
          verb: s.todoChecked,
          object: output == null ? '' : s.todoNone,
          detail: null,
        );
      }
      return (
        verb: s.todoChecked,
        object:
            todos
                .where((todo) => todo.status == 'in_progress')
                .firstOrNull
                ?.content ??
            (done == todos.length ? s.todoAllDone : ''),
        detail: '$done/${todos.length}',
      );
  }
  final verb = switch (tool) {
    'TaskCreate' => s.todoAdded,
    'TaskUpdate' => switch (input['status']) {
      'in_progress' => s.todoStarted,
      'completed' => s.todoCompleted,
      'deleted' => s.todoRemoved,
      _ => s.todoUpdated,
    },
    'TaskGet' => s.todoChecked,
    _ => null,
  };
  return verb == null ? null : (verb: verb, object: target, detail: null);
}

/// Localized verb & object for structured tools whose labels come from
/// [ClaudeTranslator] (keeping English defaults in the kernel while adapting
/// to [l10n] in the UI).
({String verb, String object})? localizedToolStep(
  String? tool,
  Map<String, Object?> input,
  String target, {
  required ToolStatus status,
  AppLocalizations? l10n,
}) {
  if (tool == null) return null;
  final s = l10n ?? englishLocalizations;
  final running = status == ToolStatus.running;
  switch (tool) {
    case 'Write':
      return (
        verb: running
            ? s.toolWriting
            : status == ToolStatus.succeeded
            ? s.toolWrote
            : status == ToolStatus.denied
            ? s.toolWriteDenied
            : s.toolWriteFailed,
        object: target,
      );
    case 'Edit' || 'MultiEdit' || 'NotebookEdit':
      return (
        verb: running
            ? s.toolEditing
            : status == ToolStatus.succeeded
            ? s.toolEdited
            : status == ToolStatus.denied
            ? s.toolEditDenied
            : s.toolEditFailed,
        object: target,
      );
    case 'BashOutput' || 'TaskOutput':
      return (
        verb: running ? s.toolReadingOutput : s.toolReadOutput,
        object: target,
      );
    case 'KillShell' || 'KillBash' || 'TaskStop':
      return (verb: running ? s.toolStopping : s.toolStopped, object: target);
    case 'WebSearch':
      return (
        verb: running ? s.toolSearchingWeb : s.toolSearchedWeb,
        object: target,
      );
    case 'ToolSearch':
      return (
        verb: running ? s.toolLookingUpTools : s.toolLookedUpTools,
        object: target,
      );
    case 'Glob':
      return (verb: running ? s.toolGlobbing : s.toolGlobbed, object: target);
    case 'Skill':
      return (
        verb: running ? s.toolUsingSkill : s.toolUsedSkill,
        object: target,
      );
    case 'ManageTask':
      final action = input['action'] as String? ?? '';
      return (
        verb: switch (action) {
          'list' => running ? s.toolListingTasks : s.toolListedTasks,
          'send_input' =>
            running ? s.toolSendingTaskInput : s.toolSentTaskInput,
          _ => running ? s.toolManagingTask : s.toolManagedTask,
        },
        object: target,
      );
    case 'Schedule':
      final cron = (input['cron'] as String?)?.trim();
      final isDaemon = input['is_daemon'] == true;
      final hasDuration = input['duration_seconds'] != null;
      if (cron != null && cron.isNotEmpty) {
        return (
          verb: running ? s.toolSchedulingCron : s.toolScheduledCron,
          object: isDaemon ? '$cron · ${s.toolScheduleDaemon}' : cron,
        );
      }
      if (hasDuration) {
        return (
          verb: running ? s.toolSettingTimer : s.toolSetTimer,
          object: target,
        );
      }
      return (
        verb: running ? s.toolScheduling : s.toolScheduled,
        object: target,
      );
    case 'ManageSubagents':
      final action = input['action'] as String? ?? '';
      final rawIds = input['conversation_ids'];
      final ids = rawIds is List
          ? [
              for (final raw in rawIds)
                if ('$raw'.trim().isNotEmpty) '$raw'.trim(),
            ]
          : const <String>[];
      final object = switch (action) {
        'kill' when ids.length == 1 => ids.single,
        'kill' when ids.length > 1 => s.toolSubagentCount(ids.length),
        _ => target,
      };
      return (
        verb: switch (action) {
          'list' => running ? s.toolListingSubagents : s.toolListedSubagents,
          'kill' => running ? s.toolStoppingSubagent : s.toolStoppedSubagent,
          'kill_all' =>
            running ? s.toolStoppingAllSubagents : s.toolStoppedAllSubagents,
          _ => running ? s.toolManagingSubagents : s.toolManagedSubagents,
        },
        object: object,
      );
    case 'DefineSubagent':
      return (
        verb: running ? s.toolDefiningSubagent : s.toolDefinedSubagent,
        object: target,
      );
    case 'McpResource':
      final action = input['action'] as String? ?? '';
      return (
        verb: switch (action) {
          'read' => running ? s.toolReadingMcpResource : s.toolReadMcpResource,
          'list' =>
            running ? s.toolListingMcpResources : s.toolListedMcpResources,
          _ => running ? s.toolAccessingMcpResource : s.toolAccessedMcpResource,
        },
        object: target,
      );
    case 'Swarm':
      final action = (input['action'] as String?)?.trim().toLowerCase() ?? '';
      return (
        verb: switch (action) {
          'title' => running ? s.toolNamingSwarm : s.toolNamedSwarm,
          'add' => running ? s.toolAddingSwarmWorker : s.toolAddedSwarmWorker,
          'kill' =>
            running ? s.toolRemovingSwarmWorker : s.toolRemovedSwarmWorker,
          'model' =>
            running ? s.toolSwitchingWorkerModel : s.toolSwitchedWorkerModel,
          'status' =>
            running ? s.toolCheckingSwarmStatus : s.toolCheckedSwarmStatus,
          'models' =>
            running ? s.toolListingSwarmModels : s.toolListedSwarmModels,
          'channel' =>
            running ? s.toolUpdatingSwarmChannel : s.toolUpdatedSwarmChannel,
          _ => running ? s.toolRunningSwarm : s.toolSwarm,
        },
        object: target,
      );
    case 'SwarmBoard':
      final action =
          (input['action'] as String?)?.trim().toLowerCase() ?? 'read';
      final isStatus = action != 'wait' && input['status'] == true;
      final channel = (input['channel'] as String?)?.trim();
      final trimmedTarget = target.trim();
      final object = channel != null && channel.isNotEmpty && channel != 'main'
          ? '#$channel'
          : (trimmedTarget.isNotEmpty &&
                    !ToolCallRow._swarmSeqDetailPattern.hasMatch(trimmedTarget)
                ? trimmedTarget
                : '');
      return (
        verb: action == 'wait'
            ? (running ? s.toolWaitingSwarmBoard : s.toolWaitedSwarmBoard)
            : isStatus
            ? (running ? s.toolCheckingSwarmStatus : s.toolCheckedSwarmStatus)
            : (running ? s.toolReadingSwarmBoard : s.toolReadSwarmBoard),
        object: object,
      );
    case 'board_read':
      final isStatus = input['status'] == true;
      final locale = s.localeName.toLowerCase();
      final isZh = locale.startsWith('zh');
      final isVi = locale.startsWith('vi');
      final filters = <String>[
        if (!isStatus && input['mine_only'] == true)
          (isZh ? '仅与我相关' : (isVi ? 'chỉ liên quan' : 'mine only')),
        if (!isStatus && input['unread_only'] == true)
          (isZh ? '仅未读' : (isVi ? 'chưa đọc' : 'unread only')),
      ];
      return (
        verb: isStatus
            ? (running ? s.toolCheckingTeamStatus : s.toolCheckedTeamStatus)
            : (running ? s.toolReadingBoard : s.toolReadBoard),
        object: filters.join(' · '),
      );
    case 'orchestrator_control':
      final action = (input['action'] as String?)?.trim().toLowerCase() ?? '';
      final session = (input['session'] as String?)?.trim() ?? '';
      final title = (input['title'] as String?)?.trim() ?? '';
      final model = (input['model'] as String?)?.trim() ?? '';
      final agent = (input['agent'] as String?)?.trim() ?? '';
      final effort = (input['effort'] as String?)?.trim() ?? '';
      final switchedTo = [
        if (model.isNotEmpty) model else if (agent.isNotEmpty) agent,
        if (effort.isNotEmpty) effort,
      ].join(' · ');
      final object = switch (action) {
        'title' => title.isNotEmpty ? title : target,
        'model' => [
          if (session.isNotEmpty) session,
          if (switchedTo.isNotEmpty) '→ $switchedTo',
        ].join(' '),
        'pause' || 'resume' || 'kill' => session.isNotEmpty ? session : target,
        _ => target,
      };
      return (
        verb: switch (action) {
          'title' => running ? s.toolNamingBoard : s.toolNamedBoard,
          'model' =>
            running ? s.toolSwitchingWorkerModel : s.toolSwitchedWorkerModel,
          'pause' => running ? s.toolPausingMember : s.toolPausedMember,
          'resume' => running ? s.toolResumingMember : s.toolResumedMember,
          'kill' => running ? s.toolStoppingWorker : s.toolStoppedWorker,
          _ => running ? s.toolManagingTeam : s.toolManagedTeam,
        },
        object: object,
      );
    default:
      return null;
  }
}

/// What a kind of tool call did, or does while running, as its [status]
/// says; in [l10n]'s language (English when null).
String toolVerb(
  ToolKind kind, {
  ToolStatus status = ToolStatus.succeeded,
  AppLocalizations? l10n,
}) {
  final s = l10n ?? englishLocalizations;
  final running = status == ToolStatus.running;
  return switch (kind) {
    ToolKind.read => running ? s.toolReading : s.toolRead,
    ToolKind.grep => running ? s.toolGrepping : s.toolGrepped,
    ToolKind.listDir => running ? s.toolListing : s.toolListed,
    ToolKind.search => running ? s.toolSearching : s.toolSearched,
    ToolKind.edit =>
      running
          ? s.toolEditing
          : status == ToolStatus.succeeded
          ? s.toolEdited
          : status == ToolStatus.denied
          ? s.toolEditDenied
          : s.toolEditFailed,
    ToolKind.command => running ? s.toolRunning : s.toolRan,
    ToolKind.web => running ? s.toolFetching : s.toolFetched,
    ToolKind.agent => s.toolAgent,
    ToolKind.mcp => 'MCP',
    ToolKind.todo => running ? s.toolUpdatingTodos : s.toolUpdatedTodos,
    ToolKind.message => running ? s.toolSending : s.toolSent,
    // Refused: answered for the user, not asked.
    ToolKind.question =>
      running
          ? s.toolAsking
          : status == ToolStatus.denied
          ? s.toolQuestionSkipped
          : s.toolAsked,
    ToolKind.goal => running ? s.toolProposingGoal : s.toolProposedGoal,
    ToolKind.image =>
      running
          ? s.toolGeneratingImage
          : status == ToolStatus.succeeded
          ? s.toolGeneratedImage
          : s.toolImageFailed,
    ToolKind.browser || ToolKind.other => running ? s.toolUsing : s.toolUsed,
  };
}

/// Sets a proposed goal; once it has, says so.
class _SetGoalButton extends StatefulWidget {
  const _SetGoalButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_SetGoalButton> createState() => _SetGoalButtonState();
}

class _SetGoalButtonState extends State<_SetGoalButton> {
  bool _set = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_set) {
      return Text(
        l10n.goalAdopted,
        style: TextStyle(color: AppColors.textFaint, fontSize: 12),
      );
    }
    return Semantics(
      button: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            setState(() => _set = true);
            widget.onTap();
          },
          child: OpticalControlSurface(
            tier: OpticalControlTier.glass,
            hovered: hovered,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            borderRadius: BorderRadius.circular(5),
            fallbackDecoration: BoxDecoration(
              color: hovered ? AppColors.hover : null,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: AppColors.borderStrong),
            ),
            child: Text(
              l10n.goalAdopt,
              style: TextStyle(
                color: ThemeSurfaceStyle.current != null && hovered
                    ? AppColors.textPrimary
                    : AppColors.text,
                fontSize: 12,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
