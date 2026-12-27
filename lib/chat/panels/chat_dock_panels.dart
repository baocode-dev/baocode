import 'package:flutter/widgets.dart';

import '../chat_session.dart';

/// An interactive card a feature docks above a conversation's composer
/// (e.g. a confirmation card): registered while the feature is on, gone once
/// it is turned off, with nothing in the chat screen naming the feature.
@immutable
class ChatDockPanel {
  const ChatDockPanel({
    required this.id,
    required this.build,
    this.changes,
  });

  final String id;

  /// The card to dock for [session], or null when this feature has nothing to
  /// show there right now.
  final Widget? Function(BuildContext context, ChatSession session) build;

  /// Notifies when [build] may return a different card (or appear / vanish).
  final Listenable? changes;
}

/// Feature-registered dock panels above the composer, mirroring
/// `SidePanelPages` and `TurnNotes`.
abstract final class ChatDockPanels {
  static final List<ChatDockPanel> _panels = [];
  static final _Changes _changes = _Changes();

  static Listenable get changes => _changes;

  static void register(ChatDockPanel panel) {
    _drop(panel.id);
    _panels.add(panel);
    panel.changes?.addListener(_changes.notify);
    _changes.notify();
  }

  static void unregister(String id) {
    _drop(id);
    _changes.notify();
  }

  static void _drop(String id) {
    final existing = _panels.where((p) => p.id == id).firstOrNull;
    if (existing == null) return;
    existing.changes?.removeListener(_changes.notify);
    _panels.remove(existing);
  }

  static List<Widget> buildAll(BuildContext context, ChatSession session) => [
    for (final panel in _panels) ?panel.build(context, session),
  ];
}

class _Changes extends ChangeNotifier {
  void notify() => notifyListeners();
}
