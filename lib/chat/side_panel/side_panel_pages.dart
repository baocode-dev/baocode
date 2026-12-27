import 'package:flutter/widgets.dart';

import '../chat_session.dart';

/// What a [SidePanelPage] has of the panel it shows in.
@immutable
class SidePanelPageHost {
  const SidePanelPageHost({required this.session, required this.showBeside});

  /// The conversation the panel shows.
  final ChatSession session;

  /// Has the page in front beside another conversation too: for one opened
  /// from the page (by `SessionLinks`), whose panel shows its own otherwise.
  final ValueChanged<ChatSession> showBeside;
}

/// A page of the side panel that is no part of it, a feature's: its tab
/// after the panel's own (the files, the changes…), its button on the rail.
/// What has one registers it ([SidePanelPages.register]) while it can; the
/// panel knows none by name, so one more is no change to it.
@immutable
class SidePanelPage {
  const SidePanelPage({
    required this.id,
    required this.icon,
    required this.label,
    required this.build,
    this.offeredFor,
    this.count,
    this.changes,
  });

  /// Tells it from the others (one registered again takes its place).
  final String id;

  final IconData icon;
  final String Function(BuildContext context) label;

  final Widget Function(BuildContext context, SidePanelPageHost host) build;

  /// Whether a conversation has it; each has for null.
  final bool Function(ChatSession session)? offeredFor;

  /// What its tab and its button count; nothing for null or 0.
  final int Function(ChatSession session)? count;

  /// Tells of what [offeredFor] and [count] say changing.
  final Listenable? changes;
}

/// The [SidePanelPage]s, in the order they were registered.
abstract final class SidePanelPages {
  static final List<SidePanelPage> _pages = [];
  static final _Changes _changes = _Changes();

  /// Tells of one registered or taken back while the app runs (a feature
  /// turned on or off), and of what one says of itself changing.
  static Listenable get changes => _changes;

  static void register(SidePanelPage page) {
    _drop(page.id);
    _pages.add(page);
    page.changes?.addListener(_changes.notify);
    _changes.notify();
  }

  static void unregister(String id) {
    _drop(id);
    _changes.notify();
  }

  static void _drop(String id) {
    final page = byId(id);
    if (page == null) return;
    page.changes?.removeListener(_changes.notify);
    _pages.remove(page);
  }

  /// The page registered as [id]; null once it is not.
  static SidePanelPage? byId(String? id) =>
      _pages.where((page) => page.id == id).firstOrNull;

  /// Those [session] has; none without one.
  static List<SidePanelPage> of(ChatSession? session) => [
    if (session != null)
      for (final page in _pages)
        if (page.offeredFor?.call(session) ?? true) page,
  ];
}

class _Changes extends ChangeNotifier {
  void notify() => notifyListeners();
}
