import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_presentation.dart';

SwarmSnapshot _snapshot({
  required List<SwarmMessage> messages,
  SwarmPlan? plan,
  List<SwarmMember> members = const [],
}) => SwarmSnapshot(
  swarmId: 'test',
  title: 'Test swarm',
  messages: messages,
  members: members,
  plan: plan,
);

SwarmMessage _msg(
  int seq,
  String agent,
  String text, {
  String? kind,
  List<String> mentions = const [],
}) => SwarmMessage(
  seq: seq,
  agent: agent,
  text: text,
  kind: kind,
  mentions: mentions,
);

SwarmMember _worker(
  String name, {
  SwarmMemberStatus status = SwarmMemberStatus.working,
}) => SwarmMember(
  name: name,
  conversationId: name,
  role: SwarmMemberRole.worker,
  status: status,
);

void main() {
  group('computeSwarmTaskCompletion (real native schema)', () {
    test('empty plan and auxiliary reports never fabricate success', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          messages: [
            _msg(1, 'narrator', '[done] everything is fine'),
            _msg(2, 'coordinator', '[done] the swarm is done'),
          ],
          members: const [
            SwarmMember(
              name: 'coordinator',
              conversationId: 'c',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.working,
            ),
            SwarmMember(
              name: 'narrator',
              conversationId: 'n',
              role: SwarmMemberRole.narrator,
              status: SwarmMemberStatus.working,
            ),
          ],
        ),
      );
      expect(completion.total, 0);
      expect(completion.done, 0);
      expect(completion.progress, 0);
      expect(completion.isComplete, isFalse);
    });

    test('plan tasks are worker names; brief assignment + worker [done]', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(
            tasks: {'ui-worker': 'Build responsive pane layout'},
            threads: [
              SwarmPlanThread(id: 'ui', title: 'UI', tasks: ['ui-worker']),
            ],
          ),
          members: [_worker('ui-worker')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@ui-worker Start the layout',
              kind: 'brief',
              mentions: const ['ui-worker'],
            ),
            _msg(2, 'ui-worker', '[done] layout is ready'),
          ],
        ),
      );
      expect(completion.total, 1);
      expect(completion.done, 1);
      expect(completion.isComplete, isTrue);
      final assignment = completion.assignments.single;
      expect(assignment.worker, 'ui-worker');
      expect(assignment.task, 'Build responsive pane layout');
      expect(assignment.assignedSeq, 1);
      expect(assignment.doneSeq, 2);
      expect(assignment.outcome, SwarmThreadOutcome.done);
    });

    test('plan worker is pending before any brief evidence', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          messages: const [],
          members: [_worker('worker-a')],
          plan: const SwarmPlan(tasks: {'worker-a': 'Fix parser'}),
        ),
      );
      expect(completion.total, 1);
      expect(completion.done, 0);
      expect(completion.assignments.single.outcome, SwarmThreadOutcome.pending);
    });

    test('later brief reopens a task; killed worker is not success', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(tasks: {'worker-a': 'Fix parser'}),
          members: [_worker('worker-a', status: SwarmMemberStatus.killed)],
          messages: [
            _msg(
              1,
              'coordinator',
              '@worker-a Fix the parser',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
            _msg(2, 'worker-a', '[done] parser fixed'),
            _msg(
              3,
              'coordinator',
              '@worker-a Retry the parser fix',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
          ],
        ),
      );
      expect(completion.done, 0);
      final assignment = completion.assignments.single;
      expect(assignment.assignedSeq, 3);
      expect(assignment.doneSeq, isNull);
      expect(assignment.outcome, SwarmThreadOutcome.pending);
    });

    test('ordinary leading @worker request reopens without brief kind', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(tasks: {'worker-a': 'Next round'}),
          members: [_worker('worker-a')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@worker-a Fix the parser',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
            _msg(2, 'worker-a', '[done] first round'),
            // Ordinary post: direct leading mention, no kind 'brief'.
            _msg(
              3,
              'coordinator',
              '@worker-a please take the next round',
              mentions: const ['worker-a'],
            ),
          ],
        ),
      );
      expect(completion.done, 0);
      expect(completion.assignments.single.assignedSeq, 3);
      expect(completion.assignments.single.outcome, SwarmThreadOutcome.pending);
    });

    test('mid-sentence @worker in ordinary post does not reopen', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(tasks: {'worker-a': 'Keep done'}),
          members: [_worker('worker-a')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@worker-a Fix the parser',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
            _msg(2, 'worker-a', '[done] finished'),
            _msg(
              3,
              'coordinator',
              'FYI, @worker-a was great, thanks',
              mentions: const ['worker-a'],
            ),
          ],
        ),
      );
      expect(completion.done, 1);
      expect(completion.assignments.single.outcome, SwarmThreadOutcome.done);
    });

    test(
      'peer follow-ups and mentions inside another brief keep done work',
      () {
        final completion = computeSwarmTaskCompletion(
          _snapshot(
            members: [_worker('worker-a'), _worker('worker-b')],
            messages: [
              _msg(1, 'coordinator', '@worker-a Fix parser', kind: 'brief'),
              _msg(2, 'worker-a', '@coordinator [done] Parser verified'),
              _msg(
                3,
                'coordinator',
                '@worker-b Check #2 from @worker-a',
                kind: 'brief',
                mentions: ['worker-b', 'worker-a'],
              ),
              _msg(4, 'worker-b', '@worker-a Thanks for the result'),
            ],
          ),
        );
        expect(completion.done, 1);
        expect(
          completion.assignments
              .firstWhere((a) => a.worker == 'worker-a')
              .assignedSeq,
          1,
        );
      },
    );

    test('a reported parent can reopen its helper in another round', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          members: [
            _worker('author'),
            const SwarmMember(
              name: 'helper',
              conversationId: 'helper',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.waiting,
              parent: 'author',
              fork: 'coordinator',
            ),
          ],
          messages: [
            _msg(1, 'author', '@helper Review parser', kind: 'brief'),
            _msg(2, 'helper', '@author [done] Checked'),
            _msg(3, 'author', '@helper Check the edge case too'),
          ],
        ),
      );
      final helper = completion.assignments.firstWhere(
        (a) => a.worker == 'helper',
      );
      expect(helper.assignedSeq, 3);
      expect(helper.isDone, isFalse);
    });

    test('worker [stall] after [done] is reported as stalled', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(tasks: {'docs-worker': 'Review docs'}),
          members: [_worker('docs-worker')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@docs-worker Review the docs',
              kind: 'brief',
              mentions: const ['docs-worker'],
            ),
            _msg(2, 'docs-worker', '[done] draft ready'),
            _msg(3, 'docs-worker', '[stall] blocked on feedback'),
          ],
        ),
      );
      final assignment = completion.assignments.single;
      expect(assignment.doneSeq, 2);
      expect(assignment.stallSeq, 3);
      expect(assignment.outcome, SwarmThreadOutcome.stalled);
      expect(completion.done, 0);
    });

    test('quoted [done], auxiliary and other-worker reports never count', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(
            tasks: {'worker-a': 'Task A', 'worker-b': 'Task B'},
            threads: [
              SwarmPlanThread(id: 'a', title: 'A', tasks: ['worker-a']),
              SwarmPlanThread(id: 'b', title: 'B', tasks: ['worker-b']),
            ],
          ),
          members: [_worker('worker-a'), _worker('worker-b')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@worker-a Fix the parser',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
            _msg(
              2,
              'coordinator',
              '@worker-b Verify the change',
              kind: 'brief',
              mentions: const ['worker-b'],
            ),
            _msg(3, 'worker-a', 'The log says [done] but I am still working'),
            _msg(4, 'narrator', '[done] worker-a finished'),
            _msg(5, 'worker-b', '[done] Task B complete'),
          ],
        ),
      );
      expect(completion.done, 1);
      expect(
        completion.assignments.where((a) => a.isDone).map((a) => a.worker),
        ['worker-b'],
      );
    });

    test('worker in two threads is counted once (first wins)', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(
            tasks: {'worker-a': 'One task'},
            threads: [
              SwarmPlanThread(id: 'first', title: 'First', tasks: ['worker-a']),
              SwarmPlanThread(
                id: 'second',
                title: 'Second',
                tasks: ['worker-a'],
              ),
            ],
          ),
          members: [_worker('worker-a')],
          messages: [
            _msg(
              1,
              'coordinator',
              '@worker-a Fix the parser',
              kind: 'brief',
              mentions: const ['worker-a'],
            ),
            _msg(2, 'worker-a', '[done] done'),
          ],
        ),
      );
      expect(completion.total, 1);
      expect(completion.done, 1);
      expect(completion.progress, 1);
      expect(completion.assignments, hasLength(1));
      expect(completion.assignments.single.threadId, 'first');
      expect(completion.groups[1].assignments, isEmpty);
    });

    test('auxiliary entries in plan are excluded', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          plan: const SwarmPlan(
            tasks: {
              'worker-a': 'Real task',
              'narrator': 'Fake task',
              'monitor': 'Fake monitor',
              'coordinator': 'Fake coordination',
            },
          ),
          members: [
            _worker('worker-a'),
            const SwarmMember(
              name: 'narrator',
              conversationId: 'n',
              role: SwarmMemberRole.narrator,
              status: SwarmMemberStatus.working,
            ),
            const SwarmMember(
              name: 'monitor',
              conversationId: 'm',
              role: SwarmMemberRole.monitor,
              status: SwarmMemberStatus.working,
            ),
            const SwarmMember(
              name: 'coordinator',
              conversationId: 'c',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.working,
            ),
          ],
          messages: const [],
        ),
      );
      expect(completion.total, 1);
      expect(completion.unassignedTasks, ['worker-a']);
    });

    test('no plan falls back to real worker roster', () {
      final completion = computeSwarmTaskCompletion(
        _snapshot(
          members: [
            _worker('worker-a'),
            _worker('worker-b'),
            const SwarmMember(
              name: 'narrator',
              conversationId: 'n',
              role: SwarmMemberRole.narrator,
              status: SwarmMemberStatus.working,
            ),
          ],
          messages: const [],
        ),
      );
      expect(completion.total, 2);
      expect(completion.done, 0);
      expect(completion.unassignedTasks, ['worker-a', 'worker-b']);
      expect(completion.groups, hasLength(1));
      expect(completion.groups.single.id, '');
    });

    test('maxSeq limits board evidence for graph replay', () {
      final snapshot = _snapshot(
        plan: const SwarmPlan(tasks: {'worker-a': 'Task A'}),
        members: [_worker('worker-a')],
        messages: [
          _msg(
            1,
            'coordinator',
            '@worker-a Fix the parser',
            kind: 'brief',
            mentions: const ['worker-a'],
          ),
          _msg(2, 'worker-a', '[done] done'),
        ],
      );
      expect(computeSwarmTaskCompletion(snapshot, maxSeq: 1).done, 0);
      expect(computeSwarmTaskCompletion(snapshot, maxSeq: 2).done, 1);
    });
  });

  group('groupSwarmMessagesByOutcome', () {
    test('groups by own outcome prefix and sorts newest first', () {
      final groups = groupSwarmMessagesByOutcome([
        _msg(1, 'coordinator', '@worker-a Fix the parser', kind: 'brief'),
        _msg(2, 'worker-a', '[done] first'),
        _msg(3, 'worker-a', '[stall] blocked'),
        _msg(4, 'worker-a', '[done] second'),
      ], maxSeq: 3);
      expect(groups.done.map((m) => m.seq), [2]);
      expect(groups.stalled.map((m) => m.seq), [3]);
      expect(groups.pending.map((m) => m.seq), [1]);
    });
  });
}
