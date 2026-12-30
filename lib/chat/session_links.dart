// What a conversation shows of the user's others it works with (the
// `session_*` tools, see workspace/session_tools.dart): their names in its
// steps and cards, opened with a click, and those it handed work to over
// its composer, as each stands. The workspace answers (see
// workspace/session_links_host.dart); without it, none of it links.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'chat_models.dart';
import 'chat_session.dart';

/// How a conversation handed work stands.
enum HandedStatus { running, waiting, done, failed }

/// A conversation another handed work to, as it stands.
@immutable
class HandedConversation {
  const HandedConversation({
    required this.id,
    required this.title,
    required this.status,
    this.model,
    this.detail,
  });

  final String id;
  final String title;
  final HandedStatus status;

  /// The model it is on, by its name; null where not known.
  final String? model;

  /// What it did last while running, as a short single-line summary; null
  /// when idle or nothing to say.
  final String? detail;

  @override
  bool operator ==(Object other) =>
      other is HandedConversation &&
      other.id == id &&
      other.title == title &&
      other.status == status &&
      other.model == model &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(id, title, status, model, detail);
}

int _handedRank(HandedStatus status) => switch (status) {
  HandedStatus.waiting => 0,
  HandedStatus.running => 1,
  HandedStatus.done || HandedStatus.failed => 2,
};

/// Orders [handed] so conversations waiting on the user come first, then
/// running ones, then finished/failed ones, keeping their original relative
/// order within each group. Returns [handed] unchanged when already ordered.
List<HandedConversation> prioritizeHanded(Iterable<HandedConversation> handed) {
  if (handed is List<HandedConversation>) {
    var maxRank = -1;
    var ordered = true;
    for (final conversation in handed) {
      final rank = _handedRank(conversation.status);
      if (rank < maxRank) {
        ordered = false;
        break;
      }
      maxRank = rank;
    }
    if (ordered) return handed;
  }
  final waiting = <HandedConversation>[];
  final running = <HandedConversation>[];
  final settled = <HandedConversation>[];
  for (final conversation in handed) {
    switch (conversation.status) {
      case HandedStatus.waiting:
        waiting.add(conversation);
      case HandedStatus.running:
        running.add(conversation);
      case HandedStatus.done || HandedStatus.failed:
        settled.add(conversation);
    }
  }
  return [...waiting, ...running, ...settled];
}

/// The user's conversations, by their ids as the `session_*` tools give
/// them.
abstract interface class SessionLinkHost {
  /// Its title; null for none there is.
  String? titleOf(String id);

  /// How it stands; null for none there is.
  HandedStatus? statusOf(String id);

  /// The model it is on, by its name as the user sees it; null where not
  /// known.
  String? modelOf(String id);

  /// Told as how they stand changes.
  Listenable get statuses;

  /// Shows it.
  void open(String id);

  /// Those [session] handed work to, as they stand: told as that changes.
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session);
}

/// Optional lifecycle actions on a [SessionLinkHost] backed by a workspace.
abstract interface class SessionLinkActions {
  /// Archives it (reusing the workspace's archived state).
  void archive(String id);

  /// Archives all of [ids] together.
  void archiveAll(Iterable<String> ids);

  /// The live [ChatSession] of [id] if open and not disposed; null otherwise.
  ChatSession? openSessionOf(String id);

  /// Stops the turn it is working on, if open and streaming.
  void stop(String id);

  /// Deletes it (same as deleting it in the sidebar).
  void delete(String id);
}

/// The [SessionLinkHost] for what is under it.
class SessionLinks extends InheritedWidget {
  const SessionLinks({super.key, required this.host, required super.child});

  final SessionLinkHost host;

  static SessionLinkHost? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionLinks>()?.host;

  @override
  bool updateShouldNotify(SessionLinks oldWidget) =>
      !identical(oldWidget.host, host);
}

/// Whether [tool] (a step's) is one of the `session_*` tools.
bool isSessionTool(String? tool) => tool != null && tool.startsWith('session_');

/// The conversations a `session_*` step is about, by their ids: the one it
/// started, else those it names.
List<String> sessionIdsOf(ToolCallItem item) => [
  if (item.tool == 'session_new') ?_startedIdOf(item.output),
  if (item.input['session'] case final String id when id.isNotEmpty) id,
  if (item.input['sessions'] case final List<Object?> ids)
    ...ids.whereType<String>(),
];

String? _startedIdOf(String? output) {
  if (output == null || output.isEmpty) return null;
  return _startedInProject.firstMatch(output)?[1]?.trim() ??
      _started.firstMatch(output)?[1];
}

final _startedInProject = RegExp(r'^Started: (.+?) in ');
final _started = RegExp(r'^Started: (\S+)');
