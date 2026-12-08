/// Synthetic benchmark for SwarmTimeline vs the reference scan/sort path.
///
/// Generates 10,000 board posts with 32 workers, then compares:
///   - old: computeSwarmTaskCompletion + snapshot.edgesUpTo per sampled frame
///   - new: SwarmTimeline.frameAt at the same sequences
///
/// Reports real wall-clock timings and operation counts as JSON to stdout.
/// No absolute timing assertions (flaky): this is a measurement tool, not a
/// test. Run with `dart run tool/swarm_benchmark.dart`.
library;

import 'dart:convert';
import 'dart:math';

import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_presentation.dart';
import 'package:baocode/swarm/swarm_timeline.dart';

const int _postCount = 10000;
const int _workerCount = 32;
const int _frameSamples = 200;

SwarmMember _member(String name, {required bool coordinator}) => SwarmMember(
  name: name,
  conversationId: 'bench-$name',
  role: coordinator ? SwarmMemberRole.coordinator : SwarmMemberRole.worker,
  status: SwarmMemberStatus.working,
);

SwarmSnapshot _generate() {
  final members = <SwarmMember>[
    _member('coordinator', coordinator: true),
    for (var i = 0; i < _workerCount; i++)
      _member('worker-$i', coordinator: false),
  ];
  final random = Random(42);
  final messages = <SwarmMessage>[];
  for (var seq = 1; seq <= _postCount; seq++) {
    final agent = seq == 1
        ? 'coordinator'
        : 'worker-${random.nextInt(_workerCount)}';
    final target = 'worker-${random.nextInt(_workerCount)}';
    final isDone = seq > 3 && random.nextDouble() < 0.05;
    final text = isDone ? '[done] task $seq' : '$agent to @$target about $seq';
    messages.add(
      SwarmMessage(
        seq: seq,
        agent: agent,
        text: text,
        kind: seq <= _workerCount ? 'brief' : null,
        // Match what the watcher's RosterMentionIndex would produce from text.
        mentions: isDone || agent == target ? const [] : [target],
      ),
    );
  }
  return SwarmSnapshot(
    swarmId: 'benchmark',
    title: 'Synthetic 10k board',
    members: members,
    messages: messages,
  );
}

void main() {
  final snapshot = _generate();
  final samples = <int>[
    for (var i = 0; i < _frameSamples; i++)
      1 + ((i + 1) * (_postCount ~/ (_frameSamples + 1))),
  ];

  // Old path: recompute completion + edges for every sampled frame.
  final oldWatch = Stopwatch()..start();
  var oldEdges = 0;
  var oldAssignments = 0;
  for (final seq in samples) {
    final completion = computeSwarmTaskCompletion(snapshot, maxSeq: seq);
    oldAssignments += completion.assignments.length;
    oldEdges += snapshot.edgesUpTo(seq).length;
  }
  oldWatch.stop();

  // New path: index once, then read frames.
  final buildWatch = Stopwatch()..start();
  final timeline = SwarmTimeline(snapshot);
  buildWatch.stop();

  final newWatch = Stopwatch()..start();
  var newEdges = 0;
  var newAssignments = 0;
  for (final seq in samples) {
    final frame = timeline.frameAt(seq);
    newAssignments += frame.completion.assignments.length;
    newEdges += frame.edges.length;
  }
  newWatch.stop();

  // Incremental append via a JSON round-trip: native ACP recreates every
  // message object, so identity comparison would fail. Structural signatures
  // must still detect a pure append and ingest only the new tail.
  final tail = <SwarmMessage>[
    for (var i = 1; i <= 10; i++)
      SwarmMessage(
        seq: _postCount + i,
        agent: 'worker-0',
        text: 'tail post $i',
      ),
  ];
  final extended = SwarmSnapshot(
    swarmId: snapshot.swarmId,
    title: snapshot.title,
    members: snapshot.members,
    messages: [...snapshot.messages, ...tail],
  );
  final wire = extended.toJson();
  final decoded = SwarmSnapshot.fromJson(wire);

  timeline.resetProcessedMessages();
  final appendWatch = Stopwatch()..start();
  timeline.update(decoded);
  appendWatch.stop();

  final result = <String, Object?>{
    'posts': _postCount,
    'workers': _workerCount,
    'frameSamples': _frameSamples,
    'old': {
      'totalMs': oldWatch.elapsedMicroseconds / 1000,
      'scannedMessages': samples.fold<int>(0, (sum, s) => sum + s),
      'assignments': oldAssignments,
      'edges': oldEdges,
    },
    'indexed': {
      'buildMs': buildWatch.elapsedMicroseconds / 1000,
      'replayMs': newWatch.elapsedMicroseconds / 1000,
      'processedOnBuild': _postCount,
      'processedAfterAppend': timeline.processedMessages,
      'totalMs':
          buildWatch.elapsedMicroseconds / 1000 +
          newWatch.elapsedMicroseconds / 1000,
      'assignments': newAssignments,
      'edges': newEdges,
    },
    'append': {
      'newPosts': tail.length,
      'viaJsonRoundTrip': true,
      'parsedSinceReset': timeline.processedSinceReset,
      'parseMs': appendWatch.elapsedMicroseconds / 1000,
    },
  };
  // ignore: avoid_print
  print(const JsonEncoder.withIndent('  ').convert(result));
}
