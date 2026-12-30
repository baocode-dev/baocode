import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// A subagent task's model on its strip row, as the CLI says it
/// (Issue #1494): never the session's own in place of it.
void main() {
  group('subagent model on its task (activity strip)', () {
    late Transcript transcript;
    late ClaudeTranslator translator;

    setUp(() {
      transcript = Transcript();
      var seq = 0;
      translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
    });

    void start(String id) => translator.translate({
      'type': 'assistant',
      'parent_tool_use_id': null,
      'message': {
        'id': 'msg-$id',
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': id,
            'name': 'Agent',
            'input': {'description': 'Look $id', 'prompt': 'look'},
          },
        ],
      },
    });

    void said(String parent, String model) => translator.translate({
      'type': 'assistant',
      'parent_tool_use_id': parent,
      'message': {
        'id': 'msg-$parent-$model',
        'role': 'assistant',
        'model': model,
        'content': [
          {'type': 'text', 'text': 'looking'},
        ],
      },
    });

    void started(String taskId, {String? call}) => translator.translate({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': taskId,
      'tool_use_id': ?call,
      'task_type': 'local_agent',
      'description': 'Look $taskId',
      'is_backgrounded': true,
    });

    void progress(String taskId) => translator.translate({
      'type': 'system',
      'subtype': 'task_progress',
      'task_id': taskId,
      'description': 'still looking',
      'summary': 'still looking',
    });

    void updated(String taskId) => translator.translate({
      'type': 'system',
      'subtype': 'task_updated',
      'task_id': taskId,
      'patch': {'is_backgrounded': false},
    });

    KernelTask? task(String id) =>
        transcript.tasks.where((t) => t.id == id).singleOrNull;

    test('a subagent task carries the model its card said, when the card '
        'learned it first', () {
      start('a1');
      said('a1', 'claude-haiku-5-5');
      started('t1', call: 'a1');
      expect(task('t1')?.model, 'claude-haiku-5-5');
    });

    test('a subagent task without a model of its own stays without one, '
        'not the session model', () {
      start('a1');
      started('t1', call: 'a1');
      expect(task('t1')?.model, isNull);
      progress('t1');
      updated('t1');
      expect(task('t1')?.model, isNull);
    });

    test('progress and updates keep the model a task already carries', () {
      start('a1');
      started('t1', call: 'a1');
      said('a1', 'claude-sonnet-5-5');
      expect(task('t1')?.model, 'claude-sonnet-5-5');
      progress('t1');
      expect(task('t1')?.model, 'claude-sonnet-5-5');
      updated('t1');
      expect(task('t1')?.model, 'claude-sonnet-5-5');
    });

    test('an async-launched subagent task carries the model the CLI '
        'resolved, even when the task started before the answer', () {
      start('a1');
      started('t1', call: 'a1');
      expect(task('t1')?.model, isNull);
      translator.translate({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'a1', 'content': 'ok'},
          ],
        },
        'tool_use_result': {
          'status': 'async_launched',
          'agentId': 'agent-1',
          'resolvedModel': 'claude-opus-5-5',
        },
      });
      expect(task('t1')?.model, 'claude-opus-5-5');
    });

    test('a command task carries no model', () {
      translator.translate({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'b1',
        'task_type': 'local_bash',
        'description': 'Run the tests',
        'is_backgrounded': true,
      });
      expect(task('b1')?.model, isNull);
    });

    test('a subagent model the card reports after its task started lands '
        'on the task too', () {
      start('a1');
      started('t1', call: 'a1');
      expect(task('t1')?.model, isNull);
      said('a1', 'claude-opus-5-5');
      expect(task('t1')?.model, 'claude-opus-5-5');
    });

    test('a running swarm worker that switches model carries the new one '
        'to its task', () {
      translator.applySwarm(
        SwarmSnapshot(
          swarmId: 'swarm-1',
          title: 'Audit',
          members: [
            const SwarmMember(
              name: 'coordinator',
              conversationId: 'conv-coord',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.waiting,
            ),
            const SwarmMember(
              name: 'auditor',
              conversationId: 'conv-auditor',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.working,
              model: 'gemini-4-neon-high',
            ),
          ],
        ),
      );
      expect(task('swarm-worker:auditor')?.model, 'gemini-4-neon-high');
      translator.applySwarm(
        SwarmSnapshot(
          swarmId: 'swarm-1',
          title: 'Audit',
          members: [
            const SwarmMember(
              name: 'coordinator',
              conversationId: 'conv-coord',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.waiting,
            ),
            const SwarmMember(
              name: 'auditor',
              conversationId: 'conv-auditor',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.working,
              model: 'claude-opus-5-5',
            ),
          ],
        ),
      );
      expect(task('swarm-worker:auditor')?.model, 'claude-opus-5-5');
    });

    test('PluginEventCodec.decodeTasks preserves optional task model', () {
      final tasks = PluginEventCodec.decodeTasks([
        {
          'id': 'tk1',
          'description': 'Run command',
          'kind': 'command',
          'status': 'running',
          'startedAt': 1000,
        },
        {
          'id': 'tk2',
          'description': 'Look up files',
          'kind': 'agent',
          'status': 'running',
          'startedAt': 1000,
          'model': 'claude-haiku-5-5',
        },
      ]);
      expect(tasks, hasLength(2));
      expect(tasks.first.model, isNull);
      expect(tasks.last.model, 'claude-haiku-5-5');
    });
  });
}
