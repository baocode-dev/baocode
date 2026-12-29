import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../chat_session.dart';

/// A conversation dragged over a composer (from the sidebar): its persistent
/// session [id] and localized display [title].
@immutable
class ComposerSession {
  const ComposerSession({required this.id, required this.title});

  final String id;
  final String title;

  @override
  bool operator ==(Object other) =>
      other is ComposerSession && other.id == id && other.title == title;

  @override
  int get hashCode => Object.hash(id, title);
}

/// What a [SessionDropRegion] does with conversations dragged over it.
abstract interface class SessionDropDelegate {
  /// The conversation this composer belongs to (used to reject self-drops).
  ChatSession get dropTargetSession;

  /// [sessions] are over this composer at [position] (window coordinates);
  /// returns true if this composer accepts the drag.
  bool sessionDragOver(Offset position, List<ComposerSession> sessions);

  /// The drag left this composer or ended elsewhere.
  void sessionDragLeave();

  /// [sessions] were let go over this composer at [position].
  void sessionDrop(Offset position, List<ComposerSession> sessions);
}

/// Where dragged conversations can be dropped into a composer: hit-tested
/// under the drag layer so multi-pane splits and layered views route to the
/// topmost visible composer under the pointer.
class SessionDropRegion extends SingleChildRenderObjectWidget {
  const SessionDropRegion({super.key, required this.delegate, super.child});

  final SessionDropDelegate delegate;

  /// The topmost [RenderSessionDropRegion] inside [root] at [globalPosition],
  /// or null when none is hit.
  static RenderSessionDropRegion? at(RenderBox root, Offset globalPosition) {
    if (!root.attached || !root.hasSize) return null;
    final local = root.globalToLocal(globalPosition);
    if (!(Offset.zero & root.size).contains(local)) return null;
    final result = BoxHitTestResult();
    root.hitTest(result, position: local);
    for (final entry in result.path) {
      if (entry.target case final RenderSessionDropRegion region) {
        return region;
      }
    }
    return null;
  }

  @override
  RenderSessionDropRegion createRenderObject(BuildContext context) =>
      RenderSessionDropRegion(delegate);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSessionDropRegion renderObject,
  ) {
    renderObject.delegate = delegate;
  }
}

class RenderSessionDropRegion extends RenderProxyBoxWithHitTestBehavior {
  RenderSessionDropRegion(this.delegate)
    : super(behavior: HitTestBehavior.translucent);

  SessionDropDelegate delegate;
}
