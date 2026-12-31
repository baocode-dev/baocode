import 'package:flutter/material.dart';

import '../../browser/browser_steps.dart';
import '../../images/image_steps.dart';
import '../../l10n/l10n.dart';
import '../chat_models.dart';
import '../composer/message_recall_drag.dart';
import '../session_links.dart';
import '../edit_detail.dart';
import 'activity_row.dart';
import 'agent_message_card.dart';
import 'agent_step.dart';
import 'assistant_text.dart';
import 'code_citation.dart' show MarkdownSnapshotScope;
import 'command_step.dart';
import 'kernel_switch_block.dart';
import 'notice_row.dart';
import 'plan_card.dart';
import 'session_step.dart';
import 'step_header.dart';
import 'edit_step.dart';
import 'markdown_view.dart';
import 'terminal_output.dart';
import 'thinking_section.dart';
import 'tool_call_row.dart';
import 'user_message_bubble.dart';

/// Maps a [ChatItem] to its visual component.
class ChatItemView extends StatelessWidget {
  const ChatItemView({
    super.key,
    required this.item,
    this.expanded = false,
    this.historicalTodo = false,
    this.liveTodo = false,
    this.onToggle,
    this.onEdit,
    this.onRewind,
    this.recallDragData,
    this.onMoveToBackground,
    this.onStop,
    this.onOpen,
    this.onSetGoal,
  });

  final ChatItem item;
  final bool expanded;

  /// Whether this item is an earlier todo-list snapshot superseded by a newer
  /// one in the same turn (rendered as an ultra-light milestone row without
  /// the `Todos x/y` prefix).
  final bool historicalTodo;

  /// Whether this item is the active todo-list call of a live turn.
  final bool liveTodo;
  final VoidCallback? onToggle;

  /// Starts editing a user message.
  final VoidCallback? onEdit;

  /// Rewinds the conversation to before a user message without sending it.
  final VoidCallback? onRewind;

  /// Drag payload allowing a user message to be dragged into the composer to
  /// recall and edit it.
  final MessageRecallDragData? recallDragData;

  /// Moves a running command or subagent to the background.
  final VoidCallback? onMoveToBackground;

  /// Stops a running subagent.
  final VoidCallback? onStop;

  /// Opens a subagent's own conversation.
  final VoidCallback? onOpen;

  /// Sets a goal the agent proposed as the session's.
  final ValueChanged<String>? onSetGoal;

  @override
  Widget build(BuildContext context) {
    final view = _build(context);
    // Steps line up on the left: the history centers what is narrower
    // than its column.
    return isStep(item) ? SizedBox(width: double.infinity, child: view) : view;
  }

  Widget _build(BuildContext context) {
    final snapshot = MarkdownSnapshotScope.active(context);
    return switch (item) {
      UserMessageItem(
        :final text,
        fromAgent: final agent?,
        :final fromSession,
        :final sentAt,
      ) =>
        AgentMessageCard(
          agent: agent,
          text: text,
          session: fromSession,
          sentAt: sentAt,
          expanded: onToggle != null || snapshot ? expanded : null,
          onToggle: onToggle,
          onOpen: onOpen,
        ),
      UserMessageItem(:final text, :final images) => UserMessageBubble(
        text: text,
        images: images,
        onEdit: onEdit,
        onRewind: onRewind,
        recallDragData: recallDragData,
      ),
      AssistantTextItem(:final text) => AssistantText(
        text,
        markTopBlocks: true,
      ),
      final ToolCallItem tool when tool.kind == ToolKind.browser => BrowserStep(
        item: tool,
        expanded: expanded,
        onToggle: onToggle,
      ),
      final ToolCallItem tool when tool.kind == ToolKind.image => ImageStep(
        item: tool,
        expanded: expanded,
        onToggle: onToggle,
      ),
      final ToolCallItem tool
          when tool.kind == ToolKind.other && isSessionTool(tool.tool) =>
        SessionStep(item: tool, expanded: expanded, onToggle: onToggle),
      ThinkingItem(:final text, :final seconds, :final startedAt) =>
        ThinkingSection(
          text: text,
          seconds: seconds,
          startedAt: startedAt,
          expanded: expanded,
          onToggle: onToggle ?? () {},
        ),
      ToolCallItem(
        :final kind,
        :final target,
        :final detail,
        :final path,
        :final results,
        :final label,
        :final tool,
        :final input,
        :final status,
        :final output,
        :final images,
        :final imageFiles,
      ) =>
        ToolCallRow(
          kind: kind,
          target: target,
          detail: detail,
          path: path,
          results: results,
          label: label,
          tool: tool,
          input: input,
          status: status,
          output: output,
          images: images,
          imageFiles: imageFiles,
          expanded: expanded,
          historicalTodo: historicalTodo,
          liveTodo: liveTodo,
          onToggle: onToggle,
          onSetGoal: onSetGoal,
        ),
      final AgentItem agent => AgentStep(
        item: agent,
        onOpen: onOpen,
        onStop: onStop,
        onMoveToBackground: onMoveToBackground,
      ),
      final NoticeItem notice => NoticeRow(item: notice),
      final KernelSwitchItem switched => KernelSwitchBlock.fromItem(switched),
      final PlanItem plan => PlanCard(item: plan),
      TerminalItem(
        :final command,
        :final description,
        :final output,
        :final status,
        :final background,
      ) =>
        CommandStep(
          command: command,
          description: description,
          output: output,
          status: status,
          background: background,
          expanded: expanded,
          onToggle: onToggle,
          onMoveToBackground: onMoveToBackground,
        ),
      final CodeDiffItem diff => EditStep(
        item: diff,
        expanded: expanded,
        onToggle: onToggle,
      ),
      LiveStatusItem(
        :final label,
        :final whimsical,
        :final visible,
        :final cue,
      ) =>
        ActivityRow(
          label: label,
          whimsical: whimsical,
          visible: visible,
          cue: cue,
        ),
    };
  }
}

/// What a copy of [item] takes while it is not built: the text it shows
/// that selects ([chatItemPlainText]): of an edit, only a compact one's
/// line; a card's name and counts do not select, and the diff selects in
/// its own editor.
String chatItemCopyText(
  ChatItem item, {
  bool expanded = false,
  AppLocalizations? l10n,
}) => switch (item) {
  CodeDiffItem() when EditDetail.current.value == EditDetail.card => '',
  CodeDiffItem() => chatItemPlainText(item, l10n: l10n),
  _ => chatItemPlainText(item, expanded: expanded, l10n: l10n),
};

/// The text of [item] as the history shows it, for copying items that are
/// wholly inside a selection (built or not). Mirrors the widgets above: one
/// line per text block, blocks on the same row joined by a space, so it
/// matches what copying the rendered item yields. In [l10n]'s language
/// (English when null), as the widgets are.
String chatItemPlainText(
  ChatItem item, {
  bool expanded = false,
  AppLocalizations? l10n,
}) {
  final strings = l10n ?? englishLocalizations;
  String inline(String text) {
    if (!text.contains('`')) return text;
    final parts = text.split('`');
    return parts.join();
  }

  return switch (item) {
    UserMessageItem(:final text, fromAgent: final agent?) =>
      '$agent: ${inline(text)}',
    UserMessageItem(:final text) => inline(text),
    AssistantTextItem(:final text) => MarkdownView.copyText(text),
    ThinkingItem(:final text, :final seconds) => switch (thoughtSummary(text)) {
      (:final title, :final body) => [
        title,
        if (expanded && body.isNotEmpty) body,
      ].join('\n'),
      null => [
        thinkingTitle(seconds: seconds, l10n: strings),
        if (expanded) text.trimRight(),
      ].join('\n'),
    },
    ToolCallItem(
      :final kind,
      :final target,
      :final detail,
      :final label,
      :final status,
      :final results,
      :final output,
      :final tool,
      :final input,
    ) =>
      [
        switch (kind == ToolKind.todo
            ? todoStep(tool, input, target, output: output, l10n: strings)
            : null) {
          (:final verb, :final object, detail: final todoDetail)
              when label == null =>
            StepHeader.text(verb, object, todoDetail ?? detail),
          _ => switch (label == null
              ? localizedToolStep(
                  tool,
                  input,
                  target,
                  status: status,
                  l10n: strings,
                )
              : null) {
            (:final verb, :final object) => StepHeader.text(
              verb,
              object,
              detail,
            ),
            null => StepHeader.text(
              label ??
                  (kind == ToolKind.browser
                      ? browserVerb(tool, input, status: status, l10n: strings)
                      : toolVerb(kind, status: status, l10n: strings)),
              target,
              detail,
            ),
          },
        },
        if (expanded)
          if (results.isNotEmpty)
            results.join('\n')
          else if (output?.trimRight() case final output?
              when output.isNotEmpty)
            output,
      ].join('\n'),
    final AgentItem agent => AgentStep.plainText(agent, l10n: strings),
    NoticeItem(:final text) => text,
    final KernelSwitchItem switched => KernelSwitchBlock.plainText(
      switched,
      l10n: strings,
    ),
    final PlanItem plan => PlanCard.plainText(plan, l10n: strings),
    TerminalItem(
      :final command,
      :final description,
      :final output,
      :final status,
      :final background,
    ) =>
      [
        StepHeader.text(
          CommandStep.verb(status, background: background, l10n: strings),
          CommandStep.title(command, description),
          background ? strings.commandInBackground : null,
        ),
        if (expanded) ...[
          '\$ $command',
          if (terminalOutput(output).text case final printed
              when printed.isNotEmpty)
            printed,
        ],
      ].join('\n'),
    CodeDiffItem(:final fileName, :final lines) => [
      [
        // A card shows only the file's name over its lines, always open.
        if (EditDetail.current.value == EditDetail.compact)
          StepHeader.text(strings.toolEdited, fileName)
        else
          fileName,
        if (item.added > 0) '+${item.added}',
        if (item.removed > 0) '-${item.removed}',
      ].join(' '),
      if (expanded || EditDetail.current.value == EditDetail.card)
        for (final line in lines)
          '${line.lineNumber} ${switch (line.type) {
            DiffLineType.added => '+',
            DiffLineType.removed => '-',
            DiffLineType.context => ' ',
          }} ${line.text}',
    ].join('\n'),
    LiveStatusItem(:final label, :final visible) =>
      visible ? localizedActivityLabel(label, strings) : '',
  };
}

/// Whether [item] is a step the agent took (a thought, a tool call…): one
/// line that may open.
bool isStep(ChatItem item) => switch (item) {
  ThinkingItem() ||
  ToolCallItem() ||
  AgentItem() ||
  TerminalItem() ||
  CodeDiffItem() ||
  LiveStatusItem() => true,
  _ => false,
};

/// Whether a step is open unless opened or closed by hand. Thoughts and tool
/// calls alike stay closed by default so the stream stays steady as they run;
/// the user can tap any step to inspect it.
bool defaultExpanded(ChatItem item) => false;
