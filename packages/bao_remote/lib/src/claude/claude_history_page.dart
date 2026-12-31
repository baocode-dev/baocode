/// Whether [attachment], kept beside a session's messages, is a message sent
/// while the agent worked that joined the turn running: the CLI keeps it no
/// other way. `origin: {'kind': 'human'}` covers messages from people in both
/// private and group chats; task notifications stay excluded.
bool isJoinedMessage(Object? attachment) => switch (attachment) {
  final Map<Object?, Object?> it =>
    it['type'] == 'queued_command' &&
        it['commandMode'] == 'prompt' &&
        it['isMeta'] != true &&
        switch (it['origin']) {
          null || {'kind': 'human'} => true,
          _ => false,
        },
  _ => false,
};

/// Some of a kept session's conversation, along the branch it ended on:
/// its last turns, or those before others already read.
class ClaudeHistoryPage {
  const ClaudeHistoryPage(
    this.entries, {
    this.earlier,
    this.toolResultTokens,
  });

  /// The whole of it: nothing before.
  const ClaudeHistoryPage.whole(this.entries, {this.toolResultTokens})
    : earlier = null;

  factory ClaudeHistoryPage.fromJson(Map<String, Object?> json) =>
      ClaudeHistoryPage(
        [
          for (final entry in json['entries'] as List)
            (entry as Map).cast<String, Object?>(),
        ],
        earlier: json['earlier'] as String?,
        toolResultTokens: switch (json['toolResultTokens']) {
          final Map<Object?, Object?> raw => {
            for (final MapEntry(:key, :value) in raw.entries)
              if (key is String && value is num) key: value.toInt(),
          },
          _ => null,
        },
      );

  /// Its lines, oldest first.
  final List<Map<String, Object?>> entries;

  /// What to read the turns before it by (`before`); null when it begins
  /// the conversation.
  final String? earlier;

  /// Estimated tokens of tool results in the active branch after the last
  /// compaction, summed by tool name (computed from the session index on page
  /// 1 so the caller does not need to re-read the entire `.jsonl`).
  final Map<String, int>? toolResultTokens;

  Map<String, Object?> toJson() => {
    'entries': entries,
    'earlier': earlier,
    if (toolResultTokens != null) 'toolResultTokens': toolResultTokens,
  };
}

/// A match found inside an unloaded earlier turn of a session's index.
class IndexedTurnHit {
  const IndexedTurnHit({
    required this.promptUuid,
    required this.occurrences,
  });

  /// The `uuid` of the user prompt starting the matching turn (or the
  /// matching row's `uuid` if it precedes the first prompt).
  final String promptUuid;

  /// How many matches the search pattern had in that turn's searchable text.
  final int occurrences;
}
