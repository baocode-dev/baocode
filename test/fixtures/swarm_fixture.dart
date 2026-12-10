/// Demo-only Antigravity Swarm snapshot for UI tests and screenshots.
///
/// This is hand-authored sample data following the real native schema:
/// plan.tasks maps worker names to task descriptions, plan.threads[].tasks
/// lists worker names, and startup posts are `kind: 'brief'` messages that
/// mention their worker. It is NOT a live model call, recorded session, or a
/// measurement of real usage.
library;

import 'package:baocode/swarm/swarm_model.dart';

SwarmMember _member({
  required String name,
  required SwarmMemberStatus status,
  required SwarmMemberRole role,
  String? model,
  String workspaceMode = 'inherit',
  List<String> channels = const [],
  String? currentActivity,
  int totalTokens = 0,
  int postsCount = 0,
  String? parent,
  String? fork,
  String? mode,
  String? effort,
}) => SwarmMember(
  name: name,
  conversationId: 'demo-$name',
  role: role,
  status: status,
  model: model,
  workspaceMode: workspaceMode,
  channels: channels,
  currentActivity: currentActivity,
  totalTokens: totalTokens,
  postsCount: postsCount,
  parent: parent,
  fork: fork,
  mode: mode,
  effort: effort,
);

SwarmMessage _message({
  required int seq,
  required String agent,
  required String text,
  required String time,
  String channel = 'main',
  String? kind,
  List<String> mentions = const [],
}) => SwarmMessage(
  seq: seq,
  agent: agent,
  text: text,
  time: time,
  channel: channel,
  kind: kind,
  mentions: mentions,
);

/// A compact illustrative swarm snapshot: one coordinator, three workers with
/// distinct lifecycle states, and an auxiliary narrator.
///
/// Token counts and timestamps are sample values chosen to exercise the UI;
/// they are not measurements of a real swarm.
SwarmSnapshot demoSwarmSnapshot() {
  final members = <SwarmMember>[
    _member(
      name: 'coordinator',
      role: SwarmMemberRole.coordinator,
      status: SwarmMemberStatus.working,
      model: 'gemini-4-neon-high',
      currentActivity: 'waiting for @api-worker',
      postsCount: 6,
      totalTokens: 18420,
    ),
    _member(
      name: 'api-worker',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.stopped,
      model: 'gemini-4-neon-high',
      workspaceMode: 'worktree',
      channels: const ['main', 'api'],
      currentActivity: 'finished helpers',
      postsCount: 4,
      totalTokens: 12880,
    ),
    _member(
      name: 'ui-worker',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.waiting,
      model: 'gemini-4-neon-low',
      workspaceMode: 'inherit',
      channels: const ['main', 'ui'],
      currentActivity: 'waiting for review',
      postsCount: 3,
      totalTokens: 9640,
      parent: 'coordinator',
      fork: 'api-worker',
      mode: 'plan',
      effort: 'high',
    ),
    _member(
      name: 'docs-worker',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.stopped,
      postsCount: 1,
    ),
    _member(
      name: 'narrator',
      role: SwarmMemberRole.narrator,
      status: SwarmMemberStatus.working,
      channels: const ['main'],
      postsCount: 2,
    ),
  ];

  final messages = <SwarmMessage>[
    _message(
      seq: 1,
      agent: 'coordinator',
      text: 'Goal: ship the Antigravity Swarm pane',
      time: '10:00:01',
    ),
    // Native startup briefs: kind 'brief', worker @mentioned, no [task] marker.
    _message(
      seq: 2,
      agent: 'coordinator',
      text: '@api-worker Implement the presentation helpers',
      time: '10:01:12',
      kind: 'brief',
      mentions: const ['api-worker'],
    ),
    // Only the worker's own [done] prefix counts as completion evidence.
    _message(
      seq: 3,
      agent: 'api-worker',
      text: '[done] helpers implemented with tests',
      time: '10:08:44',
    ),
    _message(
      seq: 4,
      agent: 'coordinator',
      text: '@ui-worker Build the responsive pane layout',
      time: '10:09:02',
      channel: 'ui',
      kind: 'brief',
      mentions: const ['ui-worker'],
    ),
    _message(
      seq: 5,
      agent: 'coordinator',
      text: '@docs-worker Draft release notes',
      time: '10:10:00',
      channel: 'docs',
      kind: 'brief',
      mentions: const ['docs-worker'],
    ),
    _message(
      seq: 6,
      agent: 'ui-worker',
      text: '[stall] waiting for design tokens',
      time: '10:18:31',
      channel: 'ui',
    ),
    _message(
      seq: 7,
      agent: 'narrator',
      text: 'Phase 2: UI worker is blocked on design tokens',
      time: '10:19:00',
      kind: 'brief',
    ),
    _message(
      seq: 8,
      agent: 'coordinator',
      text: 'Please review the board before the next assignment',
      time: '10:22:15',
    ),
  ];

  return SwarmSnapshot(
    swarmId: 'demo-swarm',
    title: 'Antigravity Swarm demo',
    members: members,
    messages: messages,
    channels: const [
      SwarmChannel(name: 'main', topic: 'Coordination'),
      SwarmChannel(name: 'api', topic: 'API work'),
      SwarmChannel(name: 'ui', topic: 'UI work'),
      SwarmChannel(name: 'docs', topic: 'Documentation'),
    ],
    edges: const [
      SwarmEdge(from: 'coordinator', to: 'api-worker', directCount: 2),
      SwarmEdge(from: 'coordinator', to: 'ui-worker', directCount: 2),
      SwarmEdge(from: 'coordinator', to: 'docs-worker', directCount: 1),
      SwarmEdge(from: 'api-worker', to: 'coordinator', directCount: 1),
    ],
    // Real schema: keys are worker names, values are task descriptions;
    // threads.tasks lists worker names, not descriptions.
    plan: SwarmPlan(
      goalTitle: 'Ship the Swarm pane',
      goalLine: 'Overview · Board · Members · Graph in one native view',
      tasks: const {
        'api-worker': 'Implement presentation helpers',
        'ui-worker': 'Build responsive pane layout',
        'docs-worker': 'Draft release notes',
      },
      threads: const [
        SwarmPlanThread(id: 'core', title: 'Core', tasks: ['api-worker']),
        SwarmPlanThread(
          id: 'ui',
          title: 'User interface',
          tasks: ['ui-worker'],
        ),
        SwarmPlanThread(
          id: 'docs',
          title: 'Documentation',
          tasks: ['docs-worker'],
        ),
      ],
    ),
    updatedAt: DateTime(2026, 12, 8, 10, 22, 15),
  );
}
