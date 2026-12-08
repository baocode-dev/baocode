/// Pure geometry for the Antigravity Swarm replay view.
///
/// The honeycomb and mention layouts share one contract: every [SwarmGraphNode]
/// is selectable, carries its member identity (so the view can draw a stable
/// bee), and keeps its centre/radius inside the reported [SwarmGraphLayout.size].
/// No Flutter widget imports live here, so geometry is unit-testable without a
/// widget tree.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'swarm_model.dart';
import 'swarm_presentation.dart';

/// One laid-out node: a coordinator/thread cell, or a member pill.
class SwarmGraphNode {
  const SwarmGraphNode({
    required this.id,
    required this.label,
    required this.center,
    required this.isCoordinator,
    required this.isActive,
    required this.isDone,
    required this.isSelected,
    this.threadTitle,
    this.member,
    this.doneCount,
    this.totalCount,
    this.assignment,
    this.recentPost,
    this.currentTask,
    this.waitingFor = const <String>{},
    this.size,
  });

  final String id;
  final String label;
  final Offset center;
  final Size? size;
  final bool isCoordinator;
  final bool isActive;
  final bool isDone;
  final bool isSelected;
  final String? threadTitle;
  final SwarmMember? member;

  /// For thread nodes: task counts visible at this replay frame.
  final int? doneCount;
  final int? totalCount;

  /// The worker assignment in a thread cell; its worker is the bee's identity.
  final SwarmThreadAssignment? assignment;

  /// The latest board post by this member up to the replay frame.
  final SwarmMessage? recentPost;

  /// Active task text from the plan, when known.
  final String? currentTask;

  /// Names this member is waiting on, from conservative routing signals.
  final Set<String> waitingFor;
}

/// One laid-out directed edge: [from] centre to [to] centre.
class SwarmGraphLink {
  const SwarmGraphLink({
    required this.from,
    required this.to,
    required this.viaAllOnly,
    required this.count,
    this.isBidirectional = false,
    this.isWaiting = false,
  });

  final String from;
  final String to;

  /// `@all`-expanded edges are dashed and never mistaken for a direct mention.
  final bool viaAllOnly;
  final int count;

  /// True when another link runs in the opposite direction; drawn with a
  /// sideways offset so both arrowheads are visible.
  final bool isBidirectional;

  /// True for a directed request whose recipient has not reported back yet.
  final bool isWaiting;

  SwarmGraphLink copyWith({
    bool? viaAllOnly,
    int? count,
    bool? isBidirectional,
    bool? isWaiting,
  }) => SwarmGraphLink(
    from: from,
    to: to,
    viaAllOnly: viaAllOnly ?? this.viaAllOnly,
    count: count ?? this.count,
    isBidirectional: isBidirectional ?? this.isBidirectional,
    isWaiting: isWaiting ?? this.isWaiting,
  );
}

/// Result of laying out one replay frame.
class SwarmGraphLayout {
  const SwarmGraphLayout({
    required this.nodes,
    required this.links,
    required this.size,
    required this.radius,
    this.ellipse = const Size(0, 0),
  });

  final List<SwarmGraphNode> nodes;
  final List<SwarmGraphLink> links;
  final Size size;
  final double radius;

  /// Horizontal/vertical radii of the ellipse behind mention mode.
  final Size ellipse;
}

String _normalize(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Members' names as they first appear on the board up to [seq].
///
/// A coordinator is allowed at seq 0 so the empty replay frame still has a
/// centre. `@all` never expands to a future roster.
Set<String> visibleMemberNames(
  List<SwarmMessage> messages,
  List<SwarmMember> members, {
  required int seq,
}) {
  final normalized = {
    for (final member in members) _normalize(member.name): member.name,
  };
  final visible = <String>{};
  final coordinator = members
      .where((m) => m.role == SwarmMemberRole.coordinator)
      .firstOrNull;
  if (coordinator != null) visible.add(coordinator.name);
  for (final message in messages) {
    if (message.seq > seq) break;
    final canonical = normalized[_normalize(message.agent)];
    if (canonical != null) visible.add(canonical);
    for (final target in message.mentions) {
      final memberName = normalized[_normalize(target)];
      if (memberName != null) visible.add(memberName);
    }
  }
  return visible;
}

Map<String, SwarmMessage> latestPostsAt(
  List<SwarmMessage> messages, {
  required int seq,
}) {
  final result = <String, SwarmMessage>{};
  for (final message in messages) {
    if (message.seq > seq) break;
    result[message.agent] = message;
  }
  return result;
}

Map<String, List<String>> waitingForAt(
  List<SwarmMessage> messages, {
  required int seq,
}) {
  final assigned = <String, (int seq, String target)>{};
  final reported = <String, int>{};
  for (final message in messages) {
    if (message.seq > seq) break;
    final prefix = RegExp(r'^\s*((?:@[A-Za-z0-9_-]+\s+)+)')
        .firstMatch('${message.text.trim()} ');
    final targets = <String>[
      ...message.mentions,
      if (prefix != null)
        for (final match in RegExp(
          r'@([A-Za-z0-9_-]+)',
        ).allMatches(prefix.group(1)!))
          match.group(1)!,
    ];
    for (final target in targets) {
      assigned[target] = (message.seq, message.agent);
    }
    if (message.isDone || message.isStall) {
      reported[message.agent] = message.seq;
    }
  }
  final result = <String, List<String>>{};
  for (final entry in assigned.entries) {
    final record = entry.value;
    final last = reported[entry.key] ?? 0;
    if (last < record.$1) {
      result[record.$2] ??= <String>[];
      result[record.$2]!.add(entry.key);
    }
  }
  return result;
}

/// Lays out plan threads as a honeycomb around the coordinator.
///
/// Each of the first six thread cells carries the worker bees assigned to it;
/// later threads continue on the next ring. The coordinator may show several
/// bees in its own cell, as in the reference replay.
SwarmGraphLayout layoutPlanHoneycomb({
  required Size viewport,
  required List<({String id, String title})> threads,
  required Set<String> doneThreads,
  required List<SwarmMember> members,
  required String? selectedId,
  Map<String, ({int done, int total})>? threadProgress,
  List<SwarmThreadAssignment> assignments = const [],
  Map<String, SwarmMessage> latestPosts = const {},
  Map<String, List<String>> waitingFor = const {},
  Map<String, String> taskByWorker = const {},
  List<SwarmEdge> edges = const [],
}) {
  final w = viewport.width <= 0 ? 320.0 : viewport.width;
  final radius = math.max(40.0, math.min((w - 24) / 5.8, 92.0));
  final cx = w / 2;
  final cy = radius + 32;
  // Flat-top hex neighbours: edge-to-edge at sqrt(3) * radius.
  final spacing = math.sqrt(3) * radius * 1.02;

  final coordinator = members
      .where((m) => m.role == SwarmMemberRole.coordinator)
      .firstOrNull;
  final coordId = 'member:${coordinator?.name ?? 'coordinator'}';
  final nodes = <SwarmGraphNode>[
    SwarmGraphNode(
      id: coordId,
      label: coordinator?.name ?? 'coordinator',
      center: Offset(cx, cy),
      isCoordinator: true,
      isActive: coordinator?.isWorking ?? false,
      isDone: false,
      isSelected: selectedId == coordId,
      member: coordinator,
      currentTask: coordinator?.currentActivity,
      recentPost: coordinator == null
          ? null
          : latestPosts[coordinator.name] ?? latestPosts['coordinator'],
      waitingFor: coordinator == null
          ? const <String>{}
          : (waitingFor[coordinator.name] ?? const <String>{}).toSet(),
    ),
  ];

  final byThread = <String, List<SwarmThreadAssignment>>{};
  for (final assignment in assignments) {
    byThread.putIfAbsent(assignment.threadId, () => []).add(assignment);
  }
  for (var i = 0; i < threads.length; i++) {
    final thread = threads[i];
    final (q, r) = _hexRingPosition(i);
    final workerAssignments = byThread[thread.id] ?? const [];
    final progress = threadProgress?[thread.id];
    nodes.add(
      SwarmGraphNode(
        id: 'thread:${thread.id}',
        label: thread.title.isEmpty ? thread.id : thread.title,
        center: Offset(
          cx + spacing * (q + r / 2),
          cy + spacing * (math.sqrt(3) / 2) * r,
        ),
        isCoordinator: false,
        isActive: workerAssignments.any((a) => !a.isDone),
        isDone: doneThreads.contains(thread.id),
        isSelected: selectedId == 'thread:${thread.id}',
        threadTitle: thread.title,
        doneCount: progress?.done,
        totalCount: progress?.total,
        assignment: null,
        recentPost: workerAssignments.isEmpty
            ? null
            : latestPosts[workerAssignments.first.worker],
        currentTask: workerAssignments.isEmpty
            ? null
            : taskByWorker[workerAssignments.first.worker] ??
                  workerAssignments.first.task,
        waitingFor: workerAssignments.isEmpty
            ? const <String>{}
            : (waitingFor[workerAssignments.first.worker] ?? const <String>{})
                  .toSet(),
      ),
    );
  }

  // Workers occupy their task cell, including every completed/retired worker.
  // Separate hit targets keep each name and its conversation reachable.
  final membersByName = {for (final member in members) member.name: member};
  for (final cell in List<SwarmGraphNode>.of(nodes)) {
    if (!cell.id.startsWith('thread:')) continue;
    final assigned =
        (byThread[cell.id.substring(7)] ?? const <SwarmThreadAssignment>[])
            .where((task) => membersByName.containsKey(task.worker))
            .toList();
    final columns = math.min(3, math.max(1, assigned.length));
    final rows = (assigned.length / columns).ceil();
    final beeWidth = math.min(54.0, radius * 1.4 / columns);
    final beeHeight = math.min(46.0, radius * 0.95 / math.max(1, rows));
    for (final (i, task) in assigned.indexed) {
      final member = membersByName[task.worker]!;
      final column = i % columns;
      final row = i ~/ columns;
      nodes.add(
        SwarmGraphNode(
          id: 'member:${_normalize(member.name)}',
          label: member.name,
          center:
              cell.center +
              Offset(
                (column - (columns - 1) / 2) * beeWidth,
                radius * 0.05 + (row - (rows - 1) / 2) * beeHeight + 10,
              ),
          size: Size(beeWidth, beeHeight),
          isCoordinator: false,
          isActive: !task.isDone && !member.isKilled,
          isDone: task.isDone,
          isSelected: selectedId == 'member:${_normalize(member.name)}',
          member: member,
          assignment: task,
          recentPost: latestPosts[member.name],
          currentTask: task.task,
          waitingFor: (waitingFor[member.name] ?? const <String>{}).toSet(),
        ),
      );
    }
  }

  return _bounded(nodes, viewport, radius, edges);
}

SwarmGraphLayout _bounded(
  List<SwarmGraphNode> nodes,
  Size viewport,
  double radius,
  List<SwarmEdge> edges,
) {
  var minX = double.infinity;
  var maxX = -double.infinity;
  var minY = double.infinity;
  var maxY = -double.infinity;
  for (final node in nodes) {
    minX = math.min(minX, node.center.dx - radius);
    maxX = math.max(maxX, node.center.dx + radius);
    minY = math.min(minY, node.center.dy - radius);
    maxY = math.max(maxY, node.center.dy + radius);
  }
  final margin = radius * 0.25 + 4;
  final width = math.max(viewport.width, maxX - minX + margin * 2);
  final shiftX = (width - (maxX - minX)) / 2 - minX;
  final shiftY = margin - minY;
  final positioned = [
    for (final node in nodes)
      SwarmGraphNode(
        id: node.id,
        label: node.label,
        center: Offset(node.center.dx + shiftX, node.center.dy + shiftY),
        size: node.size,
        isCoordinator: node.isCoordinator,
        isActive: node.isActive,
        isDone: node.isDone,
        isSelected: node.isSelected,
        threadTitle: node.threadTitle,
        member: node.member,
        doneCount: node.doneCount,
        totalCount: node.totalCount,
        assignment: node.assignment,
        recentPost: node.recentPost,
        currentTask: node.currentTask,
        waitingFor: node.waitingFor,
      ),
  ];
  return SwarmGraphLayout(
    nodes: positioned,
    links: [
      for (final edge in edges)
        if (positioned.any((n) => n.id == 'member:${_normalize(edge.from)}') &&
            positioned.any((n) => n.id == 'member:${_normalize(edge.to)}'))
          SwarmGraphLink(
            from: 'member:${_normalize(edge.from)}',
            to: 'member:${_normalize(edge.to)}',
            viaAllOnly: edge.directCount == 0 && edge.viaAllCount > 0,
            count: edge.totalCount,
            isBidirectional: edges.any(
              (other) => other.from == edge.to && other.to == edge.from,
            ),
          ),
    ],
    radius: radius,
    size: Size(width, maxY + shiftY + margin),
  );
}

(int, int) _hexRingPosition(int index) {
  var ring = 1;
  while (index >= 6 * ring) {
    index -= 6 * ring;
    ring++;
  }
  const directions = [(0, -1), (-1, 0), (-1, 1), (0, 1), (1, 0), (1, -1)];
  var q = ring;
  var r = 0;
  for (var step = 0; step < index; step++) {
    final direction = directions[step ~/ ring];
    q += direction.$1;
    r += direction.$2;
  }
  return (q, r);
}

/// Lays out the directed mention graph as an ellipse of pill-shaped members.
SwarmGraphLayout layoutMentionGraph({
  required Size viewport,
  required List<SwarmMember> members,
  required Set<String> activeNames,
  required List<SwarmEdge> edges,
  required bool expandAll,
  required bool hideInactive,
  required String? selectedId,
  Map<String, SwarmMessage> latestPosts = const {},
  Map<String, List<String>> waitingFor = const {},
  Map<String, String> taskByWorker = const {},
}) {
  final w = viewport.width <= 0 ? 320.0 : viewport.width;
  final radius = math.max(20.0, math.min(w / 14, 34.0));
  final visible = <SwarmMember>[
    ...members.where((m) => m.role == SwarmMemberRole.coordinator),
    ...members.where(
      (m) =>
          m.role != SwarmMemberRole.coordinator &&
          (!hideInactive || activeNames.contains(_normalize(m.name))),
    ),
  ];
  final pill = Size(math.min(128.0, w / 3.2), 34);
  final horizontal = math.max(radius * 2, w / 2 - pill.width / 2 - 12);
  final vertical = math.max(
    radius * 2,
    math.min(viewport.height / 2 - radius - 18, 140.0),
  );
  final cx = w / 2;
  final cy = vertical + radius + 12;
  final nodes = <SwarmGraphNode>[];
  final positions = <String, Offset>{};
  for (final (i, member) in visible.indexed) {
    final angle = (i / visible.length) * math.pi * 2 - math.pi / 2;
    final center = i == 0
        ? Offset(cx, cy)
        : Offset(
            cx + horizontal * math.cos(angle),
            cy + vertical * math.sin(angle),
          );
    final id = 'member:${_normalize(member.name)}';
    positions[id] = center;
    nodes.add(
      SwarmGraphNode(
        id: id,
        label: member.name,
        center: center,
        size: pill,
        isCoordinator: member.role == SwarmMemberRole.coordinator,
        isActive: activeNames.contains(_normalize(member.name)),
        isDone: false,
        isSelected: selectedId == id,
        member: member,
        recentPost: latestPosts[member.name],
        currentTask: member.currentActivity ?? taskByWorker[member.name],
        waitingFor: (waitingFor[member.name] ?? const <String>{}).toSet(),
      ),
    );
  }

  final links = <SwarmGraphLink>[];
  final seen = <(String, String)>{};
  final pairs = <(String, String)>{};
  for (final edge in edges) {
    final from = 'member:${_normalize(edge.from)}';
    final to = 'member:${_normalize(edge.to)}';
    if (!positions.containsKey(from) || !positions.containsKey(to)) continue;
    final key = (from, to);
    if (!seen.add(key)) continue;
    pairs.add(key);
    links.add(
      SwarmGraphLink(
        from: from,
        to: to,
        viaAllOnly: edge.directCount == 0 && edge.viaAllCount > 0,
        count: edge.totalCount,
      ),
    );
  }
  final marked = [
    for (final link in links)
      link.copyWith(
        isBidirectional: pairs.contains((link.to, link.from)),
        isWaiting: false,
      ),
  ];
  return SwarmGraphLayout(
    nodes: nodes,
    links: marked,
    size: Size(w, cy + vertical + radius + 18),
    radius: radius,
    ellipse: Size(horizontal, vertical),
  );
}
