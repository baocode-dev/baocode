import 'chat_session.dart' show ChatSession;

/// What features tell an agent with a message it is sent, whoever sends it,
/// not shown to the user (a `<system-reminder>` each): asked as it is sent
/// ([ChatSession.send]). What has one registers it, and nothing here names
/// it.
abstract final class TurnNotes {
  static final Map<String, String? Function(ChatSession session, String text)>
  _of = {};

  /// [of] is asked at each message, with its text: null for nothing to tell
  /// with it.
  static void register(
    String feature,
    String? Function(ChatSession session, String text) of,
  ) => _of[feature] = of;

  static void unregister(String feature) => _of.remove(feature);

  static List<String> of(ChatSession session, String text) => [
    for (final of in _of.values) ?of(session, text),
  ];
}
