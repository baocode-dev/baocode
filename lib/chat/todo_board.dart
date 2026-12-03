import 'package:flutter/foundation.dart';

import 'chat_models.dart';
import 'widgets/tool_call_row.dart' show TodoItem;

/// Where the agent's plan stands, for the board docked over the composer.
enum TodoBoardPhase {
  /// The turn runs, with items left.
  working,

  /// Every item is resolved while the turn is still running.
  done,
}

/// The agent's plan as the conversation leaves it: its items and how far the
/// turn has got through them.
@immutable
class TodoBoard {
  const TodoBoard(this.items, this.phase);

  final List<TodoItem> items;
  final TodoBoardPhase phase;

  int get total => items.length;

  /// Items resolved: completed or intentionally skipped.
  int get done => items.where((todo) => isTodoResolved(todo.status)).length;

  /// The item in progress, the first of them.
  TodoItem? get current =>
      items.where((todo) => todo.status == 'in_progress').firstOrNull;

  /// What the collapsed header names when the plan is not done: the item in
  /// progress, else the first failed or pending item, so the bar is never
  /// left blank between steps.
  TodoItem? get headline =>
      current ??
      items.where((todo) => todo.status == _failed).firstOrNull ??
      items.where((todo) => todo.status == 'pending').firstOrNull ??
      items.lastOrNull;

  /// 1-based position of [headline] in [items], for the running ring badge.
  int? get headlineIndex {
    final target = headline;
    if (target == null) return null;
    final index = items.indexOf(target);
    return index < 0 ? null : index + 1;
  }

  @override
  bool operator ==(Object other) =>
      other is TodoBoard &&
      other.phase == phase &&
      listEquals(other.items, items);

  @override
  int get hashCode => Object.hash(phase, Object.hashAll(items));
}

/// The plan the conversation of [count] items ([itemAt]) holds, worked out
/// from them alone (nothing is kept, so a conversation read again, resumed or
/// sent to the phone shows the same), or null where there is none to show.
/// [running] says the agent's turn is under way; once the turn ends the board
/// disappears so a plan never lingers over the conversation.
///
/// Every source of a plan is read the same way, as what it does to the list:
/// TodoWrite and an ACP agent's plan (written as TodoWrite, see
/// acp_to_claude.dart) replace it, an empty one clearing it; TaskList sets it
/// to what it returned; TaskCreate adds an item, and TaskUpdate changes or
/// removes one by its id. A subagent's todos are in its own card, not here.
///
/// A prompt of the user's ends a plan that was finished. One left unfinished
/// is carried on unseen, to show again if the agent goes on with it (a
/// TaskUpdate needs the items it updates), and else gone: the board never
/// stays through turns the agent did not mention it in.
TodoBoard? todoBoardOf(
  int count,
  ChatItem Function(int index) itemAt, {
  required bool running,
}) {
  if (!running) return null;
  final tasks = <_Task>[];
  var stale = false;
  for (var i = 0; i < count; i++) {
    switch (itemAt(i)) {
      // What the user sent, not what a subagent or another conversation did.
      case UserMessageItem(queued: false, fromAgent: null, fromSession: null):
        if (tasks.isNotEmpty) {
          if (tasks.every((task) => isTodoResolved(task.status))) {
            tasks.clear();
          } else {
            stale = true;
          }
        }
      case ToolCallItem(kind: ToolKind.todo) && final call
          when call.status != ToolStatus.failed &&
              call.status != ToolStatus.denied:
        if (_apply(tasks, call)) stale = false;
      case _:
    }
  }
  if (stale || tasks.isEmpty) return null;
  final items = [
    for (final task in tasks) (content: task.content, status: task.status),
  ];
  return TodoBoard(
    items,
    tasks.every((task) => isTodoResolved(task.status))
        ? TodoBoardPhase.done
        : TodoBoardPhase.working,
  );
}

const _completed = 'completed';
const _skipped = 'skipped';
const _failed = 'failed';

/// Whether a todo [status] needs no further work (`completed` or `skipped`).
bool isTodoResolved(String status) =>
    status == _completed || status == _skipped;

class _Task {
  _Task(this.id, this.content, this.status);

  final String? id;
  String content;
  String status;
}

/// [status] as one of a todo's, else pending.
String _status(Object? status) => switch (status) {
  'completed' || 'done' => _completed,
  'in_progress' => 'in_progress',
  'skipped' || 'cancelled' || 'canceled' => _skipped,
  'failed' => _failed,
  _ => 'pending',
};

final _created = RegExp(r'#(\S+) created');
final _listed = RegExp(r'^#(\S+) \[(\w+)\] (.+)$');

/// Does what [call] did to [tasks]; whether it did anything.
bool _apply(List<_Task> tasks, ToolCallItem call) {
  final input = call.input;
  switch (call.tool) {
    case 'TodoWrite':
      final todos = input['todos'];
      if (todos is! List) return false;
      tasks.clear();
      for (final todo in todos) {
        if (todo is! Map) continue;
        tasks.add(
          _Task(null, '${todo['content'] ?? ''}', _status(todo['status'])),
        );
      }
      return true;
    case 'TaskList':
      final output = call.output;
      if (call.status == ToolStatus.running || output == null) return false;
      tasks.clear();
      for (final line in output.split('\n')) {
        if (_listed.firstMatch(line) case final match?) {
          if (match[2] == 'deleted') continue;
          tasks.add(_Task(match[1], match[3]!, _status(match[2])));
        }
      }
      return true;
    case 'TaskCreate':
      final subject = _text(input['subject']) ?? _text(call.target);
      if (subject == null) return false;
      final id = _created.firstMatch(call.output ?? '')?[1];
      if (id != null && tasks.any((task) => task.id == id)) return false;
      tasks.add(_Task(id, subject, 'pending'));
      return true;
    case 'TaskUpdate':
      final id = '${input['taskId'] ?? ''}';
      if (id.isEmpty) return false;
      final at = tasks.indexWhere((task) => task.id == id);
      final status = input['status'];
      if (status == 'deleted') {
        if (at < 0) return false;
        tasks.removeAt(at);
        return true;
      }
      final subject = _text(input['subject']);
      if (at >= 0) {
        if (status != null) tasks[at].status = _status(status);
        if (subject != null) tasks[at].content = subject;
        return true;
      }
      // One of an earlier list, not seen here: named by its subject if the
      // call knew it (its target is `#id` if it did not).
      final named = subject ?? _text(call.target);
      if (named == null || named == '#$id') return false;
      tasks.add(_Task(id, named, _status(status)));
      return true;
  }
  return false;
}

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;
