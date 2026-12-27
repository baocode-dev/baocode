/// Which files an agent may not write just now, as features have it (one of
/// a swarm's that another is changing): asked before each edit of its own
/// tools, by the session it is in. What has a say registers it, and nothing
/// here names it.
abstract final class EditRefusals {
  static final Map<String, String? Function(String? session, String path)>
  _whys = {};

  /// [why] is asked of each file about to be written, by its absolute path:
  /// what the agent is told, for one it may not write; null for one it may.
  static void register(
    String feature,
    String? Function(String? session, String path) why,
  ) => _whys[feature] = why;

  static void unregister(String feature) => _whys.remove(feature);

  static String? of(String? session, String path) {
    for (final why in _whys.values) {
      if (why(session, path) case final reason?) return reason;
    }
    return null;
  }
}
