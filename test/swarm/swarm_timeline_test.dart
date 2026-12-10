/// Tests for the indexed [SwarmTimeline] projection.
///
/// These are pure-Dart unit tests: no Flutter binding, no pub resolve, no
/// golden files. They verify parity with the reference
/// `computeSwarmTaskCompletion`, multi-round assignment semantics, safe
/// waiting signals, sparse sequences, incremental updates, replacement/
/// truncation rebuilds, auxiliary exclusion, bounded frame caching and
/// broadcast-time-only @all expansion.
library;

import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_presentation.dart';
import 'package:baocode/swarm/swarm_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

SwarmMember _member(
  String name, {
  SwarmMemberRole role = SwarmMemberRole.worker,
  SwarmMemberStatus status = SwarmMemberStatus.working,
  String? parent,
  List<String> channels = const [],
}) => SwarmMember(
  name: name,
  conversationId: 'test-$name',
  role: role,
  status: status,
  parent: parent,
  channels: channels,
);

SwarmMessage _post(
  int seq,
  String agent,
  String text, {
  String? kind,
  List<String> mentions = const [],
  bool isAll = false,
  List<String> channelMentions = const [],
}) => SwarmMessage(
  seq: seq,
  agent: agent,
  text: text,
  kind: kind,
  mentions: mentions,
  isAll: isAll,
  channelMentions: channelMentions,
);

SwarmSnapshot _snapshot({
  List<SwarmMember>? members,
  List<SwarmMessage>? messages,
  SwarmPlan? plan,
}) => SwarmSnapshot(
  swarmId: 'test',
  title: 'test',
  members:
      members ??
      [
        _member('coordinator', role: SwarmMemberRole.coordinator),
        _member('alpha'),
        _member('beta'),
      ],
  messages: messages ?? const [],
  plan: plan,
);

/// Comparison helper: completion fields that matter to the UI.
Map<String, (int assigned, int? done, int? stall)> _assignmentView(
  SwarmTaskCompletion completion,
) => {
  for (final a in completion.assignments)
    a.worker: (a.assignedSeq, a.doneSeq, a.stallSeq),
};

void main() {
  group('SwarmTimeline', () {
    test('a startup brief makes its addressed worker visible before its first reply', () {
      final timeline = SwarmTimeline(
        _snapshot(
          messages: [
            _post(
              1,
              'coordinator',
              '@alpha Start with the parser',
              kind: 'brief',
            ),
            _post(2, 'coordinator', 'Waiting for the result'),
            _post(3, 'alpha', '[done] Finished'),
          ],
        ),
      );
      expect(timeline.frameAt(1).visibleNames, contains('alpha'));
      expect(timeline.frameAt(1).visibleNames, isNot(contains('beta')));
      expect(timeline.frameAt(1).completion.done, 0);
    });
    test('parity with computeSwarmTaskCompletion (branch: no plan)', () {
      final messages = <SwarmMessage>[
        _post(10, 'coordinator', 'Kickoff', kind: 'brief'),
        _post(
          11,
          'coordinator',
          '@alpha do the work',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(12, 'alpha', '[done] finished'),
        _post(
          13,
          'coordinator',
          '@beta follow up',
          kind: 'brief',
          mentions: const ['beta'],
        ),
        _post(14, 'beta', '[stall] blocked'),
      ];
      final snapshot = _snapshot(messages: messages);
      final timeline = SwarmTimeline(snapshot);
      final frame = timeline.frameAt(snapshot.headSeq);
      final expected = computeSwarmTaskCompletion(snapshot, maxSeq: 14);

      expect(frame.completion.total, expected.total);
      expect(frame.completion.done, expected.done);
      expect(_assignmentView(frame.completion), _assignmentView(expected));
      expect(frame.completion.headSeq, 14);
    });

    test(
      'parity with plan threads, duplicate-thread first wins, Other fallback',
      () {
        final members = [
          _member('coordinator', role: SwarmMemberRole.coordinator),
          _member('alpha'),
          _member('beta'),
          _member('gamma'),
          _member('narrator', role: SwarmMemberRole.narrator),
        ];
        final messages = <SwarmMessage>[
          _post(
            1,
            'coordinator',
            '@alpha brief',
            kind: 'brief',
            mentions: const ['alpha'],
          ),
          _post(2, 'alpha', '[done] one'),
          _post(
            3,
            'coordinator',
            '@beta brief',
            kind: 'brief',
            mentions: const ['beta'],
          ),
          _post(4, 'beta', '[done] two'),
          _post(5, 'narrator', '[done] not a worker report'),
        ];
        final plan = SwarmPlan(
          tasks: const {'alpha': 'A', 'beta': 'B', 'gamma': 'G'},
          threads: const [
            SwarmPlanThread(id: 't1', title: 'T1', tasks: ['alpha', 'beta']),
            // alpha is duplicated; first thread wins.
            SwarmPlanThread(id: 't2', title: 'T2', tasks: ['alpha']),
          ],
        );
        final snapshot = _snapshot(
          members: members,
          messages: messages,
          plan: plan,
        );
        final timeline = SwarmTimeline(snapshot);
        final actual = timeline.frameAt(5).completion;
        final expected = computeSwarmTaskCompletion(snapshot, maxSeq: 5);

        expect(actual.total, expected.total);
        expect(actual.done, expected.done);
        expect(_assignmentView(actual), _assignmentView(expected));
        expect(
          actual.groups.map((g) => g.id),
          expected.groups.map((g) => g.id),
        );
        // gamma has no thread -> Other fallback.
        expect(
          actual.assignments.where((a) => a.worker == 'gamma').single.threadId,
          '',
        );
        // narrator is auxiliary and never counted.
        expect(actual.assignments.any((a) => a.worker == 'narrator'), isFalse);
      },
    );

    test('multi-round assignment restarts pending on direct new request', () {
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@alpha task one',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(2, 'alpha', '[done] one'),
        _post(
          3,
          'coordinator',
          '@alpha task two',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      final frame = timeline.frameAt(3);
      final assignment = frame.completion.assignments
          .where((a) => a.worker == 'alpha')
          .single;
      expect(assignment.assignedSeq, 3);
      expect(assignment.doneSeq, isNull);
      expect(assignment.isDone, isFalse);
      expect(frame.completion.done, 0);
    });

    test('fork is not a parent: parent-only direct follow-ups count', () {
      final members = [
        _member('coordinator', role: SwarmMemberRole.coordinator),
        _member('alpha'),
        _member('beta', parent: 'alpha'),
      ];
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@beta brief',
          kind: 'brief',
          mentions: const ['beta'],
        ),
        _post(2, 'beta', '[done] first'),
        // alpha is beta's parent; a direct follow-up reopens it.
        _post(3, 'alpha', '@beta one more thing'),
        _post(
          4,
          'coordinator',
          '@beta unrelated',
          kind: 'brief',
          mentions: const ['beta'],
        ),
      ];
      final timeline = SwarmTimeline(
        _snapshot(members: members, messages: messages),
      );
      final atThree = timeline
          .frameAt(3)
          .completion
          .assignments
          .where((a) => a.worker == 'beta')
          .single;
      expect(atThree.assignedSeq, 3);
      expect(atThree.doneSeq, isNull);
      // Coordinator brief at 4 restarts again; still pending.
      final atFour = timeline
          .frameAt(4)
          .completion
          .assignments
          .where((a) => a.worker == 'beta')
          .single;
      expect(atFour.assignedSeq, 4);
      expect(atFour.doneSeq, isNull);
    });

    test('waitingFor reflects latest outgoing mentions until a report', () {
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@alpha brief',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(2, 'alpha', '@beta please review', mentions: const ['beta']),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      final waiting = timeline.frameAt(2).waitingFor;
      expect(waiting['alpha'], contains('beta'));

      // beta reports -> alpha no longer waits.
      final withReport = [...messages, _post(3, 'beta', '[done] reviewed')];
      final t2 = SwarmTimeline(_snapshot(messages: withReport));
      expect(t2.frameAt(3).waitingFor['alpha'], isNull);
    });

    test('sparse starting sequence and gapped frameAt are handled', () {
      final messages = <SwarmMessage>[
        _post(100, 'coordinator', 'start'),
        _post(
          150,
          'coordinator',
          '@alpha brief',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(160, 'alpha', '[done] work'),
      ];
      final snapshot = _snapshot(messages: messages);
      final timeline = SwarmTimeline(snapshot);

      expect(timeline.indexAtOrBefore(99), -1);
      expect(timeline.indexAtOrBefore(100), 0);
      expect(timeline.indexAtOrBefore(149), 0);
      expect(timeline.indexAtOrBefore(150), 1);
      expect(timeline.indexedMessages, 3);

      final gap = timeline.frameAt(120);
      expect(gap.message, messages.first); // last post <= 120
      expect(gap.seq, 120);
      expect(gap.completion.headSeq, 100);

      final expected = computeSwarmTaskCompletion(snapshot, maxSeq: 155);
      expect(
        _assignmentView(timeline.frameAt(155).completion),
        _assignmentView(expected),
      );
    });

    test('append update reuses prefix, processedMessages counts new posts', () {
      final first = [
        _post(1, 'coordinator', 'one'),
        _post(2, 'coordinator', 'two'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: first));
      expect(timeline.processedMessages, 2);

      final appended = [...first, _post(3, 'coordinator', 'three')];
      timeline.update(_snapshot(messages: appended));
      expect(timeline.indexedMessages, 3);
      expect(timeline.processedMessages, 3);
      // Same objects in prefix: only one new post parsed.
      expect(timeline.frameAt(3).message, appended.last);
    });

    test('full replacement and truncation rebuild from scratch', () {
      final first = [
        _post(1, 'coordinator', 'a'),
        _post(2, 'coordinator', 'b'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: first));
      final replacement = [
        _post(5, 'coordinator', 'new a'),
        _post(6, 'coordinator', 'new b'),
      ];
      timeline.update(_snapshot(messages: replacement));
      expect(timeline.indexedMessages, 2);
      expect(timeline.indexAtOrBefore(2), -1);
      expect(timeline.frameAt(6).message, replacement.last);

      // Truncation to a shorter list: only seq 5 remains.
      timeline.update(_snapshot(messages: [replacement.first]));
      expect(timeline.indexedMessages, 1);
      // seq 5 <= 6, so the single remaining message is still at or before 6.
      expect(timeline.indexAtOrBefore(6), 0);
      expect(timeline.indexAtOrBefore(4), -1);
    });

    test('JSON round-trip append ingests only new tail', () {
      final first = [
        _post(1, 'coordinator', 'one'),
        _post(2, 'coordinator', 'two'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: first));
      expect(timeline.processedMessages, 2);

      final extended = _snapshot(
        messages: [...first, _post(3, 'coordinator', 'three')],
      );
      // Simulate native protocol: every object recreated by fromJson.
      final wire = extended.toJson();
      final decoded = SwarmSnapshot.fromJson(wire);
      timeline.resetProcessedMessages();
      timeline.update(decoded);

      expect(timeline.indexedMessages, 3);
      expect(timeline.processedSinceReset, 1);
      expect(timeline.frameAt(3).message?.text, 'three');
    });

    test('same content with new swarmId forces full rebuild', () {
      final messages = [
        _post(1, 'coordinator', 'one'),
        _post(2, 'coordinator', 'two'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      timeline.resetProcessedMessages();

      // Same messages, same roster, different swarm identity: must not reuse
      // the old prefix.
      final other = SwarmSnapshot(
        swarmId: 'different-swarm',
        title: 'test',
        members: _snapshot().members,
        messages: messages,
      );
      timeline.update(other);

      expect(timeline.snapshot.swarmId, 'different-swarm');
      expect(timeline.processedSinceReset, 2); // full rebuild re-parsed all
    });

    test('metadata-only update refreshes live frame without re-ingest', () {
      final messages = [_post(1, 'coordinator', 'start')];
      // Keep the default roster shape (coordinator, alpha, beta); only the
      // volatile status of alpha changes.
      final originalMembers = [
        _member('coordinator', role: SwarmMemberRole.coordinator),
        _member('alpha'),
        _member('beta'),
      ];
      final timeline = SwarmTimeline(
        _snapshot(members: originalMembers, messages: messages),
      );
      timeline.resetProcessedMessages();

      timeline.update(
        _snapshot(
          members: [
            _member('coordinator', role: SwarmMemberRole.coordinator),
            _member('alpha', status: SwarmMemberStatus.waiting),
            _member('beta'),
          ],
          messages: messages,
        ),
      );
      expect(timeline.processedSinceReset, 0);
      expect(
        timeline
            .frameAt(1)
            .members
            .where((m) => m.name == 'alpha')
            .single
            .status,
        SwarmMemberStatus.waiting,
      );
    });

    test('update with different roster rebuilds visibility', () {
      final timeline = SwarmTimeline(
        _snapshot(messages: [_post(1, 'coordinator', 'start')]),
      );
      // At the empty board only the coordinator is visible.
      expect(timeline.frameAt(0).visibleNames.contains('alpha'), isFalse);

      timeline.update(
        _snapshot(
          members: [
            _member('coordinator', role: SwarmMemberRole.coordinator),
            _member('alpha'),
            _member('beta'),
          ],
          messages: [
            _post(1, 'coordinator', 'start'),
            _post(2, 'alpha', 'hello'),
          ],
        ),
      );
      // Live head shows the full roster; a historical frame shows only
      // first-seen identities.
      expect(timeline.frameAt(2).visibleNames.contains('beta'), isTrue);
      expect(timeline.frameAt(1).visibleNames.contains('alpha'), isFalse);
      expect(timeline.frameAt(2).latestPosts['alpha']?.text, 'hello');
    });

    test('update with different plan rebuilds completion', () {
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@alpha brief',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(2, 'alpha', '[done] first'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      expect(timeline.frameAt(2).completion.total, 2); // no plan: alpha + beta

      timeline.update(
        _snapshot(
          messages: messages,
          plan: SwarmPlan(
            tasks: const {'alpha': 'A'},
            threads: const [
              SwarmPlanThread(id: 't', title: 'T', tasks: ['alpha']),
            ],
          ),
        ),
      );
      final completion = timeline.frameAt(2).completion;
      expect(completion.total, 1);
      expect(completion.done, 1);
      expect(completion.groups.single.id, 't');
    });

    test('latestPosts includes done/stall reports', () {
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@alpha brief',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(2, 'alpha', '[done] finished'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      final frame = timeline.frameAt(2);
      expect(frame.latestPosts['alpha']?.isDone, isTrue);
      expect(frame.latestPosts['alpha']?.text, '[done] finished');
    });

    test('auxiliary members are excluded from visible/membership', () {
      final members = [
        _member('coordinator', role: SwarmMemberRole.coordinator),
        _member('alpha'),
        _member('narrator', role: SwarmMemberRole.narrator),
        _member('monitor-1', role: SwarmMemberRole.monitor),
      ];
      final messages = <SwarmMessage>[
        _post(1, 'narrator', 'aux post'),
        _post(2, 'alpha', 'real post'),
        _post(3, 'monitor-1', '[done] aux report'),
      ];
      final timeline = SwarmTimeline(
        _snapshot(members: members, messages: messages),
      );
      final frame = timeline.frameAt(3);
      expect(frame.visibleNames.contains('narrator'), isFalse);
      expect(frame.visibleNames.contains('monitor-1'), isFalse);
      expect(frame.visibleNames.contains('alpha'), isTrue);
      expect(
        frame.completion.assignments.any((a) => a.worker == 'narrator'),
        isFalse,
      );
    });

    test('frame cache is bounded to 24 entries', () {
      final messages = [
        for (var i = 1; i <= 60; i++) _post(i, 'coordinator', 'post $i'),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      for (var i = 1; i <= 60; i++) {
        timeline.frameAt(i);
      }
      // All frames still return correct values even after eviction.
      expect(timeline.frameAt(1).seq, 1);
      expect(timeline.frameAt(60).seq, 60);
      // Private cache size is observable via the cap constant.
      expect(SwarmTimeline.maxCachedFrames, 24);
    });

    test('@all expansion includes only members visible at broadcast time', () {
      final messages = <SwarmMessage>[
        _post(
          1,
          'coordinator',
          '@alpha brief',
          kind: 'brief',
          mentions: const ['alpha'],
        ),
        _post(2, 'alpha', '@all sync up', isAll: true),
        // beta only appears after the broadcast.
        _post(
          3,
          'coordinator',
          '@beta brief',
          kind: 'brief',
          mentions: const ['beta'],
        ),
      ];
      final timeline = SwarmTimeline(_snapshot(messages: messages));
      final frame = timeline.frameAt(3, expandAll: true);
      final edge = frame.edges.where(
        (e) => e.from == 'alpha' && e.to == 'beta',
      );
      expect(edge, isEmpty, reason: 'future member must not get @all edge');
      final toCoordinator = frame.edges.where(
        (e) => e.from == 'alpha' && e.to == 'coordinator',
      );
      expect(toCoordinator, isNotEmpty);
    });
  });
}
