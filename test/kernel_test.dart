import 'dart:async';
import 'dart:convert';

import 'package:baocode/chat/widgets/web_step_icons.dart';

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show ChangeNotifier, Icons;
import 'package:flutter_test/flutter_test.dart';

import 'kernel/fake_antigravity_plugin_manager.dart';

import 'package:bao_remote/claude.dart'
    show ClaudeHistoryPage, ClaudeNotInstalled;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/compaction_text.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/chat/widgets/agent_step.dart' show AgentStep;
import 'package:baocode/models/model_provider.dart' show ModelProvider;
import 'package:baocode/models/model_providers.dart' show ModelProviders;
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/claude_goal.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/claude_storage_io.dart';
import 'package:baocode/kernel/claude_code/cli_locator.dart';
import 'package:baocode/kernel/claude_code/control_channel.dart';
import 'package:baocode/kernel/claude_code/turn_stats.dart';
import 'package:baocode/kernel/codex/codex_kernel.dart';
import 'package:baocode/kernel/codex/codex_transport.dart';
import 'package:baocode/kernel/commit_attribution.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/link/chat_codec.dart' show ChatCodec;
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';

/// Lines Claude Code 2.1.281 printed (recorded, with paths and account
/// details replaced).
List<Map<String, Object?>> recorded(String name) => [
  for (final line in File(
    'test/fixtures/claude_code/$name.jsonl',
  ).readAsLinesSync())
    if (line.trim().isNotEmpty)
      (jsonDecode(line) as Map).cast<String, Object?>(),
];

/// The payload of the recorded response to [subtype], e.g. `initialize`.
Map<String, Object?> recordedResponse(String name, bool Function(Map) match) {
  for (final message in recorded(name)) {
    if (message['type'] != 'control_response') continue;
    final payload = (message['response'] as Map)['response'];
    if (payload is Map && match(payload)) return payload.cast();
  }
  throw StateError('no such response in $name');
}

/// A CLI that can hold `get_context_usage` answers until [answerContexts].
class _DelayedContextCli extends FakeCli {
  _DelayedContextCli({super.answers});

  bool delayed = false;
  final _pending = <Map<String, Object?>>[];

  @override
  void write(Map<String, Object?> message) {
    final request = message['request'];
    if (delayed &&
        request is Map &&
        request['subtype'] == 'get_context_usage') {
      _pending.add(message);
      return;
    }
    super.write(message);
  }

  void answerContexts() {
    delayed = false;
    for (final message in _pending) {
      super.write(message);
    }
    _pending.clear();
  }
}

/// Claude Code as the test speaks it: answers control requests the way the
/// CLI does (from recordings), and records what the kernel wrote.
/// A CLI that answers nothing: one that exits before it does.
class _SilentCli extends FakeCli {
  @override
  void write(Map<String, Object?> message) => written.add(message);
}

class FakeCli implements ClaudeCodeTransport {
  FakeCli({this.answers = const {}, this.refused = const {}});

  /// Responses by control request subtype; `initialize` and
  /// `get_context_usage` default to the recorded ones.
  final Map<String, Map<String, Object?>> answers;

  /// Control request subtypes answered with an error.
  final Set<String> refused;
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];
  bool closed = false;

  static final _initialize = recordedResponse(
    'question',
    (payload) => payload.containsKey('commands'),
  );
  static final _context = recordedResponse(
    'question',
    (payload) => payload.containsKey('categories'),
  );

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) => _out.add(message);

  /// Control requests written, by subtype.
  List<Map<String, Object?>> requests(String subtype) => [
    for (final message in written)
      if (message['type'] == 'control_request' &&
          (message['request'] as Map)['subtype'] == subtype)
        (message['request'] as Map).cast<String, Object?>(),
  ];

  List<Map<String, Object?>> get users => [
    for (final message in written)
      if (message['type'] == 'user') message,
  ];

  List<Map<String, Object?>> get responses => [
    for (final message in written)
      if (message['type'] == 'control_response')
        ((message['response'] as Map)['response'] as Map)
            .cast<String, Object?>(),
  ];

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final subtype = (message['request'] as Map)['subtype'] as String;
    if (refused.contains(subtype)) {
      push({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': message['request_id'],
          'error': 'refused',
        },
      });
      return;
    }
    final payload =
        answers[subtype] ??
        switch (subtype) {
          'initialize' => _initialize,
          'get_context_usage' => _context,
          _ => const <String, Object?>{},
        };
    // As the CLI does: the message cancelled is told of before the answer.
    if (subtype == 'cancel_async_message' && payload['cancelled'] == true) {
      push({
        'type': 'command_lifecycle',
        'command_uuid': (message['request'] as Map)['message_uuid'],
        'state': 'cancelled',
      });
    }
    push({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': payload,
      },
    });
  }

  @override
  void close() => closed = true;

  @override
  Future<void> get exited async {}
}

/// A CLI that delays the response to `rewind_conversation` until [gate] fires.
class _GatedRewindCli extends FakeCli {
  _GatedRewindCli(this.gate);

  final Completer<Map<String, Object?>> gate;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request' &&
        (message['request'] as Map)['subtype'] == 'rewind_conversation') {
      written.add(message);
      final reqId = message['request_id'];
      gate.future.then((payload) {
        push({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': reqId,
            'response': payload,
          },
        });
      });
      return;
    }
    super.write(message);
  }
}

/// A CLI whose answers to `get_usage` are [replies], in turn (the last
/// one again once they run out).
class _UsageCli extends FakeCli {
  _UsageCli(this.replies);

  final List<Map<String, Object?>> replies;
  var _asked = 0;

  @override
  void write(Map<String, Object?> message) {
    final request = message['request'];
    if (request is! Map || request['subtype'] != 'get_usage') {
      return super.write(message);
    }
    written.add(message);
    push({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': replies[(_asked++).clamp(0, replies.length - 1)],
      },
    });
  }
}

/// A CLI that answers `initialize` only once [initialized] is called.
class _SlowStartCli extends FakeCli {
  Map<String, Object?>? _initialize;

  void initialized() {
    if (_initialize case final message?) super.write(message);
  }

  @override
  void write(Map<String, Object?> message) {
    final request = message['request'];
    if (request is Map && request['subtype'] == 'initialize') {
      _initialize = message;
      return;
    }
    super.write(message);
  }
}

/// A kernel on [cli], with its events applied to a transcript.
({ClaudeCodeKernel kernel, Transcript transcript, List<KernelEvent> events})
claude(
  FakeCli cli, {
  KernelContext context = const KernelContext(cwd: '/p'),
  ModelProviders? providers,
}) {
  final kernel = ClaudeCodeKernel(
    MockKernels.claudeCode,
    context,
    start: (_) async => cli,
    providers: providers,
    providerEnvironment: (_, _) async => const {},
  );
  final transcript = Transcript();
  final events = <KernelEvent>[];
  kernel.events.listen((event) {
    events.add(event);
    transcript.apply(event);
  });
  return (kernel: kernel, transcript: transcript, events: events);
}

/// What the history shows of [transcript], one line an item; thoughts,
/// which only a live session streams, left out.
List<String> shown(Transcript transcript) => [
  for (var i = 0; i < transcript.length; i++)
    switch (transcript.itemAt(i)) {
      UserMessageItem(:final text) => 'user: ${text.split('\n').first}',
      AssistantTextItem(:final text) => 'text: ${text.split('\n').first}',
      ThinkingItem() => '',
      ToolCallItem(:final kind, :final label, :final target) =>
        'tool: ${label ?? kind.name} $target',
      TerminalItem(:final command, :final background) =>
        'terminal: $command${background ? ' (background)' : ''}',
      CodeDiffItem(:final fileName, :final lines) =>
        'diff: $fileName +${lines.length}',
      AgentItem(:final description) => 'agent: $description',
      NoticeItem(:final kind, :final text) => 'notice ${kind.name}: $text',
      KernelSwitchItem(:final fromKernel, :final toKernel) =>
        'switch: $fromKernel -> $toKernel',
      PlanItem(:final round, :final status, :final writes) =>
        'plan v$round ${status.name} ×$writes',
      LiveStatusItem(:final label) => 'status: $label',
    },
].where((line) => line.isNotEmpty).toList();

void main() {
  test("BaoCode's own core for Antigravity's: the session's model, or one "
      'its roles pick', () async {
    Future<bool> builtinCore(Map<String, Object?> roles, String model) async {
      final providers = ModelProviders.memory(
        providers: [
          ModelProvider.fromJson({
            'id': 'ds',
            'name': 'DeepSeek',
            'protocol': 'anthropic',
            'baseUrl': 'https://example.com',
            'models': [
              {'id': 'deepseek-v4'},
            ],
            'roles': roles,
          })!,
          ModelProvider.fromJson({
            'id': 'ag',
            'name': 'Antigravity',
            'protocol': 'antigravity',
            'models': [
              {'id': 'gemini-4-neon'},
            ],
          })!,
        ],
      );
      final launches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: '/p', settings: {'model': model}),
        start: (launch) async {
          launches.add(launch);
          return FakeCli();
        },
        providers: providers,
        providerEnvironment: (_, _) async => const {},
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      kernel.dispose();
      return launches.single.builtinCore;
    }

    expect(await builtinCore(const {}, '@ds/deepseek-v4'), isFalse);
    expect(await builtinCore(const {}, '@ag/gemini-4-neon'), isTrue);
    expect(
      await builtinCore({'subagent': '@ag/gemini-4-neon'}, '@ds/deepseek-v4'),
      isTrue,
    );
    expect(
      await builtinCore({'haiku': '@ag/gemini-4-neon'}, '@ds/deepseek-v4'),
      isTrue,
    );
  });

  group('Claude Code translator (recorded)', () {
    test('tools, a background command and a subagent', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      for (final message in recorded('tasks')) {
        translator.translate(message);
        if ((message['tool_use_result'] as Map?)?['backgroundTaskId'] != null) {
          final task = transcript.tasks
              .where((task) => task.kind == KernelTaskKind.command)
              .single;
          expect(task.status, CommandStatus.running);
          expect(task.outputFile, endsWith('/tasks/bft071fdo.output'));
        }
      }
      expect(
        transcript.tasks
            .where((task) => task.kind == KernelTaskKind.command)
            .single
            .outputFile,
        endsWith('/tasks/bft071fdo.output'),
      );
      expect(shown(transcript), [
        'user: Do these steps in order: 1) Write file a.txt containing '
            "'one'. 2) Run `sleep 4; echo bg-done` with the Bash tool using "
            'run_in_background true. 3) Use the Agent/Task tool with '
            'subagent_type general-purpose to read a.txt and report its '
            'content in one word. 4) Record a 2-item todo list with your '
            "todo tool. 5) Reply 'ok'.",
        'diff: a.txt +1',
        'terminal: sleep 4; echo bg-done (background)',
        'tool: Looked up tools todo list write',
        'tool: Looked up tools TodoWrite',
        'agent: Read a.txt content',
        startsWith('text: No dedicated todo tool is available'),
      ]);

      final items = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ];
      // The background command settled after its turn went on.
      final terminal = items.whereType<TerminalItem>().single;
      expect(terminal.status, CommandStatus.succeeded);
      expect(terminal.output, contains('completed (exit code 0)'));
      // The subagent's own steps are nested in it, with its report.
      final agent = items.whereType<AgentItem>().single;
      expect(agent.status, CommandStatus.succeeded);
      expect(agent.agentType, 'general-purpose');
      expect(agent.children.whereType<ToolCallItem>().single.target, 'a.txt');
      expect(agent.result, contains('One'));
      // Tasks, as last reported.
      expect(
        {
          for (final task in transcript.tasks)
            task.kind: (task.status, task.background),
        },
        {
          KernelTaskKind.command: (CommandStatus.succeeded, true),
          KernelTaskKind.agent: (CommandStatus.succeeded, false),
        },
      );
      // The file written is a pending change of the turn.
      expect(transcript.edits.single.change.path, '/tmp/project/a.txt');
      expect(transcript.edits.single.turnId, startsWith('11111111'));
    });

    test('the summary a compacted conversation goes on from is not shown '
        'as a message: live or kept', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      Map<String, Object?> user(String uuid, Map<String, Object?> marks) => {
        'type': 'user',
        'uuid': uuid,
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content':
              'This session is being continued from a previous '
              'conversation that ran out of context.',
        },
        ...marks,
      };
      translator
        ..translate(user('live', {'isSynthetic': true, 'isReplay': false}))
        ..translate(
          user('kept', {
            'isCompactSummary': true,
            'isVisibleInTranscriptOnly': true,
          }),
        )
        ..translate(user('typed', {}));
      expect(
        [for (var i = 0; i < transcript.length; i++) transcript.itemAt(i)]
            .whereType<UserMessageItem>(),
        hasLength(1),
      );
    });

    test('a compaction the provider forced says so: live or kept', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      translator
        ..translate({
          'type': 'system',
          'subtype': 'compact_boundary',
          'uuid': 'at-window',
          'compact_metadata': {'trigger': 'auto', 'pre_tokens': 467000},
        })
        ..translate({
          'type': 'system',
          'subtype': 'compact_boundary',
          'uuid': 'live',
          'compact_metadata': {
            'trigger': 'auto',
            'pre_tokens': 253000,
            'post_tokens': 12000,
            'reason': 'prompt_too_long',
            'context_window': 500000,
          },
        })
        ..translate({
          'type': 'system',
          'subtype': 'compact_boundary',
          'uuid': 'kept',
          'compactMetadata': {
            'trigger': 'auto',
            'preTokens': 253000,
            'reason': 'prompt_too_long',
            'contextWindow': 500000,
          },
        });
      final notices = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<NoticeItem>().toList();
      expect(notices, hasLength(3));
      expect(
        notices[0].text,
        startsWith('Conversation compacted automatically'),
      );
      expect(notices[0].compaction!.tooLong, isFalse);
      for (final notice in notices.skip(1)) {
        expect(notice.text, contains('refused it as too long'));
        expect(notice.text, contains('500.0k context set'));
        expect(notice.compaction!.tooLong, isTrue);
      }
      // Said in the app's language.
      expect(
        notices[1].compaction!.describe(AppLocalizationsZh()),
        '对话已提前压缩：服务商以超出模型上下文为由拒绝了请求，'
        '模型实际能用的比设定的 500.0k 小 · 253.0k → 12.0k token',
      );
    });

    test('a question answered for the user shows as skipped', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      void ask(String id, String answer) => translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-$id',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': id,
                'name': 'AskUserQuestion',
                'input': {
                  'questions': [
                    {'question': 'Red or blue?', 'header': 'Color'},
                  ],
                },
              },
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': id,
                'content': answer,
                'is_error': true,
              },
            ],
          },
        });
      ask('q1', ClaudeTranslator.unattendedAnswer);
      ask('q2', 'The user dismissed the questions without answering.');
      final items = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<ToolCallItem>();
      expect(items.map((item) => (item.kind, item.target, item.status)), [
        (ToolKind.question, 'Color', ToolStatus.denied),
        (ToolKind.question, 'Color', ToolStatus.failed),
      ]);
      expect(
        toolVerb(ToolKind.question, status: ToolStatus.denied),
        'Skipped question',
      );
      expect(toolVerb(ToolKind.question), 'Asked');
    });

    test('a question answered keeps what was asked and what the user said, '
        'from the result or, without one, its words', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      for (final message in recorded('question')) {
        translator.translate(message);
      }
      final asked = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<ToolCallItem>().single;
      expect(asked.kind, ToolKind.question);
      expect(asked.status, ToolStatus.succeeded);
      expect(asked.input['answers'], {'Do you prefer red or blue?': 'Red'});
      expect(
        (asked.input['questions'] as List).single,
        containsPair('question', 'Do you prefer red or blue?'),
      );

      // Only in its words (BaoCode's own core's, a result not kept).
      expect(
        questionAnswers(
          null,
          'The user answered: "Which \\"one\\"?"="A, B", "Size?"="Large". '
          'Carry on with these answers.',
        ),
        {'Which "one"?': 'A, B', 'Size?': 'Large'},
      );
      expect(questionAnswers({'Q?': 'Yes'}, 'ignored'), {'Q?': 'Yes'});
    });

    test('a message sent to an agent reads on its line, in full opened', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      void send(String id, Object message, {bool failed = false}) => translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-$id',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': id,
                'name': 'SendMessage',
                'input': {
                  'to': 'a6adebf0ce09d0049',
                  'summary': 'Say hello',
                  'message': message,
                },
              },
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': id,
                'content': failed ? 'No such agent.' : 'Message sent.',
                'is_error': failed,
              },
            ],
          },
        });
      send('m1', 'Return the text:\n  hello');
      send('m2', 'Return hello', failed: true);
      send('m3', {'type': 'shutdown_request'});
      final items = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<ToolCallItem>();
      expect(items.map((item) => (item.kind, item.target, item.output)), [
        (
          ToolKind.message,
          'Return the text: hello',
          'Return the text:\n  hello',
        ),
        (ToolKind.message, 'Return hello', 'No such agent.'),
        (ToolKind.message, 'Say hello', 'Message sent.'),
      ]);
      // It says it in words of its own: "Said …".
      expect(items.map((item) => item.label), everyElement(isNull));
      expect(toolVerb(ToolKind.message), 'Said');
    });

    test("a web search's long result keeps its Links line whole", () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      // Fifteen results with long redirect URLs: the list alone runs past
      // the 2000 characters an output is cut to.
      final links = jsonEncode([
        for (var i = 0; i < 15; i++)
          {
            'title': 'Result $i',
            'url': 'https://site$i.example/go/${'x' * 180}',
          },
      ]);
      final result =
          'Web search results for query: "q"\n\nLinks: $links\n\n'
          '${'Summary line.\n' * 200}';
      translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-w1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'w1',
                'name': 'WebSearch',
                'input': {'query': 'q'},
              },
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'w1', 'content': result},
            ],
          },
        });
      final item = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<ToolCallItem>().single;
      expect(item.output, contains('Links: $links'));
      expect(item.output, endsWith(links));
      expect(item.output!.length, lessThan(result.length));
      expect(webSearchResultSites(item.output), hasLength(15));
    });

    test('todos written read as a step: the list its text', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      void call(
        String id,
        String name,
        Map<String, Object?> input,
        String result, {
        Map<String, Object?>? structured,
      }) => translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-$id',
            'role': 'assistant',
            'content': [
              {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': id, 'content': result},
            ],
          },
          'tool_use_result': ?structured,
        });
      call('t1', 'TodoWrite', {
        'todos': [
          {
            'content': 'Read it',
            'status': 'completed',
            'activeForm': 'Reading',
          },
          {
            'content': 'Fix it',
            'status': 'in_progress',
            'activeForm': 'Fixing',
          },
          {'content': 'Test it', 'status': 'pending', 'activeForm': 'Testing'},
        ],
      }, 'Todos have been modified successfully.');
      call(
        't2',
        'TaskCreate',
        {'subject': 'Ship it'},
        'Task #1 created successfully: Ship it',
        structured: {
          'task': {'id': '1', 'subject': 'Ship it'},
        },
      );
      call('t3', 'TaskUpdate', {
        'taskId': '1',
        'status': 'completed',
      }, 'Updated task #1 status');
      call('t4', 'TaskUpdate', {
        'taskId': '7',
        'status': 'deleted',
      }, 'Updated task #7 deleted');
      final items = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ].whereType<ToolCallItem>().toList();
      expect(items.map((item) => (item.kind, item.target, item.output)), [
        (ToolKind.todo, 'Fix it', '☒ Read it\n◐ Fix it\n☐ Test it'),
        (ToolKind.todo, 'Ship it', 'Task #1 created successfully: Ship it'),
        (ToolKind.todo, 'Ship it', 'Updated task #1 status'),
        (ToolKind.todo, '#7', 'Updated task #7 deleted'),
      ]);
      // What each did, said by its line.
      expect(
        [
          for (final item in items)
            todoStep(item.tool, item.input, item.target),
        ],
        [
          (verb: 'Todos 1/3', object: 'Fix it', detail: null),
          (verb: 'Added todo', object: 'Ship it', detail: null),
          (verb: 'Completed todo', object: 'Ship it', detail: null),
          (verb: 'Removed todo', object: '#7', detail: null),
        ],
      );
      expect(
        todoStep('TodoWrite', {
          'todos': [
            {'content': 'Read it', 'status': 'completed'},
          ],
        }, ''),
        (verb: 'Todos 1/1', object: 'All done', detail: null),
      );
      // A list read: from the lines it returned.
      const listed =
          '#1 [completed] Ship it\n'
          '#2 [in_progress] Tag it (alice)\n'
          '#3 [pending] Tell them [blocked by #2]';
      expect(todoItems('TaskList', const {}, listed), [
        (content: 'Ship it', status: 'completed'),
        (content: 'Tag it (alice)', status: 'in_progress'),
        (content: 'Tell them [blocked by #2]', status: 'pending'),
      ]);
      expect(todoStep('TaskList', const {}, '', output: listed), (
        verb: 'Checked todos',
        object: 'Tag it (alice)',
        detail: '1/3',
      ));
      expect(
        todoStep('TaskList', const {}, '', output: '#1 [completed] Ship it'),
        (verb: 'Checked todos', object: 'All done', detail: '1/1'),
      );
      expect(todoStep('TaskList', const {}, '', output: 'No tasks found'), (
        verb: 'Checked todos',
        object: 'List empty',
        detail: null,
      ));
    });

    test('a workflow is a card, its subagents in it as they go (#836)', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      AgentItem card() =>
          [for (var i = 0; i < transcript.length; i++) transcript.itemAt(i)]
              .whereType<AgentItem>()
              .single;
      var queued = false;
      for (final message in recorded('workflow')) {
        translator.translate(message);
        if (message['subtype'] == 'task_progress' &&
            message['workflow_progress'] != null &&
            !queued) {
          // The first look: one started, the other waiting its turn.
          queued = true;
          final [a, b] = card().children.cast<AgentItem>();
          expect(a.status, CommandStatus.running);
          expect(a.startedAt, isNotNull);
          expect(a.prompt, startsWith('Read the file at /p/a.txt'));
          expect(b.activity, 'Queued');
        }
      }
      expect(queued, isTrue);
      final workflow = card();
      expect(workflow.agentType, ClaudeTranslator.workflowAgentType);
      expect(
        workflow.description,
        'Fan out two agents in parallel to read a.txt and b.txt and return '
        'their contents',
      );
      expect(workflow.background, isTrue);
      expect(workflow.status, CommandStatus.succeeded);
      expect(workflow.duration, const Duration(milliseconds: 14722));
      expect(workflow.prompt, contains('export const meta'));
      expect(
        [
          for (final agent in workflow.children.cast<AgentItem>())
            (agent.description, agent.status, agent.result?.trim()),
        ],
        [
          ('read:a.txt', CommandStatus.succeeded, 'hello'),
          ('read:b.txt', CommandStatus.succeeded, 'world'),
        ],
      );
      expect(transcript.tasks.single.background, isTrue);
    });

    test('a subagent continued once it ended counts the time it ran '
        'before (#751)', () {
      final done = AgentItem(
        description: 'Read',
        status: CommandStatus.succeeded,
        duration: const Duration(seconds: 40),
        startedAt: DateTime(2026),
      );
      final again = done.continuedAt(DateTime(2026, 1, 1, 0, 10));
      expect(again.status, CommandStatus.running);
      expect(again.ranBefore, const Duration(seconds: 40));
      expect(
        AgentStep.elapsed(again, now: DateTime(2026, 1, 1, 0, 10, 5)),
        const Duration(seconds: 45),
      );
      final ended = again.copyWith(
        status: CommandStatus.succeeded,
        duration: const Duration(seconds: 20),
      );
      expect(AgentStep.elapsed(ended), const Duration(seconds: 60));
      expect(
        AgentStep.elapsed(
          ended
              .continuedAt(DateTime(2026, 1, 2))
              .copyWith(duration: const Duration(seconds: 1)),
        ),
        const Duration(seconds: 61),
      );
    });

    test('a subagent shows the model its messages ran on, as it runs; '
        'the one the CLI resolved only without them', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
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
      void done(String id) => translator.translate({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'},
          ],
        },
        'tool_use_result': {'resolvedModel': 'claude-sonnet-5-5'},
      });
      String? model(String id) => [
        for (final (key, item) in transcript.liveItems)
          if (key == id && item is AgentItem) item.model,
      ].single;

      start('a1');
      expect(model('a1'), isNull);
      said('a1', 'claude-haiku-5-5');
      expect(model('a1'), 'claude-haiku-5-5');
      // A synthetic message (an error) is no model's.
      said('a1', '<synthetic>');
      done('a1');
      expect(model('a1'), 'claude-haiku-5-5');

      start('a2');
      done('a2');
      expect(model('a2'), 'claude-sonnet-5-5');
    });

    group('a skill run in a subagent of its own (context: fork)', () {
      Map<String, Object?> started(String task, {String? call}) => {
        'type': 'system',
        'subtype': 'task_started',
        'task_id': task,
        'tool_use_id': ?call,
        'description': '/count-lines',
        'subagent_type': 'general-purpose',
        'is_backgrounded': false,
        'task_type': 'local_agent',
        'prompt': 'Run `wc -l a.py`, then answer with the number.',
      };
      Map<String, Object?> ended(String task, {String? call}) => {
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': task,
        'tool_use_id': ?call,
        'status': 'completed',
        'summary': '/count-lines',
      };
      Map<String, Object?> said(String? parent, String text) => {
        'type': 'assistant',
        'parent_tool_use_id': parent,
        'message': {
          'id': 'msg-${parent ?? 'main'}-$text',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      };
      AgentItem card(Transcript transcript) =>
          [for (final (_, item) in transcript.liveItems) item]
              .whereType<AgentItem>()
              .single;

      test('called by the model: the Skill call is a subagent\'s card, its '
          'messages in it as they come', () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        )..turnId = '11111111-1111-4111-8111-111111111111';
        translator.translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_1',
                'name': 'Skill',
                'input': {'skill': 'count-lines'},
              },
            ],
          },
        });
        translator
          ..translate(started('a1', call: 'toolu_1'))
          ..translate(said('toolu_1', 'Counting'));
        expect(shown(transcript), ['agent: /count-lines']);
        expect(card(transcript).status, CommandStatus.running);
        expect(card(transcript).agentType, 'general-purpose');
        expect(card(transcript).children, hasLength(1));

        translator
          ..translate(ended('a1', call: 'toolu_1'))
          ..translate({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 'toolu_1',
                  'content':
                      'Skill "count-lines" completed (forked execution).'
                      '\n\nResult:\n7',
                },
              ],
            },
            'tool_use_result': {
              'success': true,
              'commandName': 'count-lines',
              'status': 'forked',
              'agentId': 'a1',
              'result': '7',
            },
          });
        expect(shown(transcript), ['agent: /count-lines']);
        expect(card(transcript).status, CommandStatus.succeeded);
        expect(card(transcript).result, '7');
      });

      test('run from a slash command: a card from the start, its messages in '
          'it once done, as the CLI gives them only then', () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        )..turnId = '11111111-1111-4111-8111-111111111111';
        translator.translate(started('a2'));
        expect(shown(transcript), ['agent: /count-lines']);
        expect(card(transcript).status, CommandStatus.running);
        expect(card(transcript).startedAt, isNotNull);

        translator
          ..translate(ended('a2'))
          ..translate(said('forked-command-count-lines', 'Counting'))
          ..translate(said('forked-command-count-lines', '7'))
          ..translate(said(null, 'a.py has 7 lines.'));
        expect(shown(transcript), [
          'agent: /count-lines',
          'text: a.py has 7 lines.',
        ]);
        expect(card(transcript).status, CommandStatus.succeeded);
        expect(card(transcript).children, hasLength(2));
      });

      test('run from a slash command, read as it goes: its lines in its '
          'card while it works, not shown again once done (#1131)', () {
        final transcript = Transcript();
        var seq = 0;
        final told = <String>[];
        final translator =
            ClaudeTranslator(emit: transcript.apply, nextSeq: () => ++seq)
              ..turnId = '11111111-1111-4111-8111-111111111111'
              ..onForkedCommand = ((command) => told.add('start $command'))
              ..onForkedCommandEnded = ((command) => told.add('end $command'));
        translator.translate(started('a4'));
        expect(told, ['start forked-command-count-lines']);

        // As the subagent's transcript has them: no parent of the CLI's.
        Map<String, Object?> line(String uuid, String text) => {
          'type': 'assistant',
          'uuid': uuid,
          'isSidechain': true,
          'message': {
            'id': 'msg-$uuid',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': text},
            ],
          },
        };
        translator.forkedLine(
          'forked-command-count-lines',
          line('u1', 'Counting'),
        );
        expect(card(transcript).status, CommandStatus.running);
        expect(card(transcript).children, hasLength(1));
        translator.forkedLine('forked-command-count-lines', line('u2', '7'));
        expect(card(transcript).children, hasLength(2));

        translator.translate(ended('a4'));
        expect(told.last, 'end forked-command-count-lines');
        translator
          ..translate(said('forked-command-count-lines', 'Counting'))
          ..translate(said('forked-command-count-lines', '7'))
          ..translate(said(null, 'a.py has 7 lines.'));
        expect(card(transcript).status, CommandStatus.succeeded);
        expect(card(transcript).children, hasLength(2));
        expect(shown(transcript), [
          'agent: /count-lines',
          'text: a.py has 7 lines.',
        ]);
      });

      test(
        'a subagent\'s task no call or slash command started gets no card',
        () {
          final transcript = Transcript();
          var seq = 0;
          ClaudeTranslator(emit: transcript.apply, nextSeq: () => ++seq)
            ..turnId = '11111111-1111-4111-8111-111111111111'
            ..translate({
              ...started('a3'),
              'description': 'Watch',
              'is_backgrounded': true,
            });
          expect(shown(transcript), isEmpty);
        },
      );

      test('kept: a Skill call run forked shows as a subagent\'s card', () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        )..turnId = '11111111-1111-4111-8111-111111111111';
        translator
          ..translate({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-1',
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'toolu_2',
                  'name': 'Skill',
                  'input': {'skill': 'count-lines'},
                },
              ],
            },
          })
          ..translate({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 'toolu_2',
                  'content': '',
                },
              ],
            },
            'toolUseResult': {'status': 'forked', 'result': '7'},
          });
        expect(shown(transcript), ['agent: /count-lines']);
        expect(card(transcript).result, '7');
      });
    });

    test('a subagent\'s model reads as people read it', () {
      final providers = ModelProviders.memory(
        providers: [
          ModelProvider.fromJson({
            'id': 'od',
            'name': 'open-design',
            'protocol': 'openai',
            'baseUrl': 'https://example.com/v1',
            'models': [
              {'id': 'deepseek-v4.1-flash', 'label': 'DeepSeek V4.1 Flash'},
            ],
          })!,
        ],
      );
      ({String label, String? upstream}) name(String model) =>
          AgentStep.modelName(model, providers: providers);
      expect(name('deepseek-v4.1-flash'), (
        label: 'DeepSeek V4.1 Flash',
        upstream: 'open-design',
      ));
      expect(name('@od/deepseek-v4.1-flash').label, 'DeepSeek V4.1 Flash');
      expect(name('claude-opus-5-5'), (label: 'Opus 5.5', upstream: null));
      expect(name('claude-haiku-4-5-20251001').label, 'Haiku 4.5');
      expect(name('claude-3-5-sonnet-20241022').label, 'Sonnet 3.5');
      expect(name('claude-sonnet-4-20250514[1m]').label, 'Sonnet 4');
      expect(name('glm-5.3').label, 'glm-5.3');
    });

    test('a notebook edit shows its cell changed, line by line', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..turnId = '11111111-1111-4111-8111-111111111111';
      void edit(String id, Map<String, Object?> result) {
        translator
          ..translate({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': id,
                  'name': 'NotebookEdit',
                  'input': {'notebook_path': '/p/demo.ipynb'},
                },
              ],
            },
          })
          ..translate({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': id,
                  'content': 'Updated cell',
                },
              ],
            },
            'tool_use_result': {'notebook_path': '/p/demo.ipynb', ...result},
          });
      }

      edit('t1', {
        'edit_mode': 'replace',
        'old_source': 'import os\nx = 1\nprint(x)',
        'new_source': 'import os\nx = 2\nprint(x)',
      });
      edit('t2', {'edit_mode': 'insert', 'new_source': 'a\nb'});
      edit('t3', {
        'edit_mode': 'delete',
        'old_source': 'gone',
        'new_source': '',
      });

      final diffs = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final CodeDiffItem diff) diff,
      ];
      String marked(DiffLine line) =>
          '${switch (line.type) {
            DiffLineType.added => '+',
            DiffLineType.removed => '-',
            DiffLineType.context => ' ',
          }}${line.lineNumber} ${line.text}';
      expect(diffs.map((diff) => diff.fileName).toSet(), {'demo.ipynb'});
      expect(diffs[0].lines.map(marked), [
        ' 1 import os',
        '-2 x = 1',
        '+2 x = 2',
        ' 3 print(x)',
      ]);
      expect((diffs[0].added, diffs[0].removed), (1, 1));
      expect((diffs[1].added, diffs[1].removed), (2, 0));
      expect((diffs[2].added, diffs[2].removed), (0, 1));
      expect(transcript.edits, hasLength(3));
    });

    test("an edit tells what its file was before, a subagent's too", () {
      final events = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: events.add,
        nextSeq: () => ++seq,
      );
      void edit(
        String id,
        String name,
        Map<String, Object?> result, {
        String? parent,
      }) {
        translator
          ..translate({
            'type': 'assistant',
            'parent_tool_use_id': parent,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': id,
                  'name': name,
                  'input': {'file_path': result['filePath']},
                },
              ],
            },
          })
          ..translate({
            'type': 'user',
            'parent_tool_use_id': parent,
            'message': {
              'role': 'user',
              'content': [
                {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'},
              ],
            },
            'tool_use_result': {
              ...result,
              'structuredPatch': [
                {
                  'oldStart': 1,
                  'oldLines': 1,
                  'newStart': 1,
                  'newLines': 1,
                  'lines': ['-a', '+b'],
                },
              ],
            },
          });
      }

      edit('e1', 'Edit', {
        'filePath': '/p/a.txt',
        'oldString': 'a',
        'originalFile': 'a\n',
      });
      edit('w1', 'Write', {
        'type': 'create',
        'filePath': '/p/new.txt',
        'content': 'b\n',
        'originalFile': null,
      });
      edit('e2', 'Edit', {
        'filePath': '/p/sub.txt',
        'oldString': 'a',
        'originalFile': 'a\n',
      }, parent: 'agent-1');
      edit('e3', 'Edit', {'filePath': '/p/untold.txt', 'oldString': 'a'});
      final edits = {
        for (final event in events.whereType<FileEdited>())
          event.change.path: event.original,
      };
      expect(edits.keys, [
        '/p/a.txt',
        '/p/new.txt',
        '/p/sub.txt',
        '/p/untold.txt',
      ]);
      expect((edits['/p/a.txt']! as OriginalText).text, 'a\n');
      expect((edits['/p/new.txt']! as OriginalText).text, isNull);
      expect((edits['/p/sub.txt']! as OriginalText).text, 'a\n');
      expect(edits['/p/untold.txt'], isNull);
    });

    test("a subagent's edits, sent without their patches, are told from "
        'their input', () {
      final events = <KernelEvent>[];
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: events.add,
        nextSeq: () => ++seq,
      );
      void call(
        String id,
        String name,
        Map<String, Object?> input, {
        String? parent,
        Object? result,
      }) {
        translator
          ..translate({
            'type': 'assistant',
            'parent_tool_use_id': parent,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
              ],
            },
          })
          ..translate({
            'type': 'user',
            'parent_tool_use_id': parent,
            'message': {
              'role': 'user',
              'content': [
                {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'},
              ],
            },
            'tool_use_result': ?result,
          });
      }

      translator.translate({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-agent',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'agent-1',
              'name': 'Agent',
              'input': {'description': 'Make files', 'prompt': 'make them'},
            },
          ],
        },
      });
      call('w1', 'Write', {
        'file_path': '/p/a.txt',
        'content': 'one\ntwo\n',
      }, parent: 'agent-1');
      call('e1', 'Edit', {
        'file_path': '/p/b.txt',
        'old_string': 'x',
        'new_string': 'y\nz',
      }, parent: 'agent-1');
      expect(
        [
          for (final event in events.whereType<FileEdited>())
            (event.change.path, event.change.added, event.change.removed),
        ],
        [('/p/a.txt', 2, 0), ('/p/b.txt', 2, 1)],
      );
      // A Write's file before is not known; an Edit's, by its texts.
      final originals = [
        for (final event in events.whereType<FileEdited>()) event.original,
      ];
      expect(originals.first, isNull);
      expect((originals.last! as OriginalByEdits).edits, [
        (before: 'x', after: 'y\nz'),
      ]);

      // A kept session's, replayed: nothing to review.
      events.clear();
      translator.replaying = true;
      call('w2', 'Write', {'file_path': '/p/d.txt', 'content': 'd'});
      expect(events.whereType<FileEdited>(), isEmpty);
    });

    test("a subagent's message shows as its, by what it was given to do", () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-agent',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'agent-1',
                'name': 'Agent',
                'input': {
                  'description': 'Count entries',
                  'prompt': 'count them',
                  'run_in_background': true,
                },
              },
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'agent-1',
                'content': 'launched',
              },
            ],
          },
          'tool_use_result': {
            'status': 'async_launched',
            'agentId': 'amup9hacc',
          },
        });
      void say(String uuid, String text) => translator.translate({
        'type': 'user',
        'parent_tool_use_id': null,
        'uuid': uuid,
        'message': {'role': 'user', 'content': text},
      });
      say(
        'm1',
        '<agent-message from="amup9hacc">\nB is done.\n</agent-message>',
      );
      say('m2', '<agent-message from="zz9">\nHi\n</agent-message>');
      final messages = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final UserMessageItem message) message,
      ];
      expect(
        [for (final m in messages) (m.fromAgent, m.text)],
        [('Count entries', 'B is done.'), ('zz9', 'Hi')],
      );
      // As the phone gets it.
      final decoded =
          ChatCodec.decode(ChatCodec.encode(messages.first)) as UserMessageItem;
      expect(decoded.fromAgent, 'Count entries');
    });

    test('teammate messages and queued notifications preserve prior summary '
        'replies from folding (#709)', () {
      // 1. Live streaming: end_turn summary followed by hidden teammate
      // notification and a SendMessage follow-up turn.
      final live = Transcript();
      var liveSeq = 0;
      final liveTx = ClaudeTranslator(
        emit: live.apply,
        nextSeq: () => ++liveSeq,
      );
      live.apply(TurnStarted(++liveSeq, 'u1'));
      live.apply(
        ItemUpserted(++liveSeq, 'u1', const UserMessageItem(text: 'Start')),
      );
      liveTx
        ..translate({
          'type': 'assistant',
          'uuid': 'a-call1',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-1',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Checking files.'},
              {
                'type': 'tool_use',
                'id': 'tc1',
                'name': 'Read',
                'input': {'file_path': '/p/a.dart'},
              },
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'tc1', 'content': 'ok'},
            ],
          },
        })
        ..translate({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_start',
            'message': {'id': 'msg-2', 'role': 'assistant', 'usage': {}},
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a-summary',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Summary for the user.'},
            ],
          },
        })
        ..translate({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_delta',
            'delta': {'stop_reason': 'end_turn'},
            'usage': {},
          },
        })
        ..translate({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {'type': 'message_stop'},
        });
      live.apply(
        TurnEnded(++liveSeq, 'u1', worked: const Duration(seconds: 20)),
      );
      // Queued hidden teammate protocol notification triggers follow-up turn.
      liveTx
        ..translate({
          'type': 'user',
          'uuid': 'tm-idle',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content':
                '<teammate-message teammate_id="researcher" color="blue">\n'
                '{"type":"idle_notification","from":"researcher"}\n'
                '</teammate-message>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a-reply-call',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-3',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'tc2',
                'name': 'SendMessage',
                'input': {'to': 'researcher', 'message': 'Thanks!'},
              },
            ],
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a-follow',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-4',
            'role': 'assistant',
            'stop_reason': 'end_turn',
            'content': [
              {'type': 'text', 'text': 'Replied to researcher.'},
            ],
          },
        });
      final liveItems = [for (var i = 0; i < live.length; i++) live.itemAt(i)];
      // No raw JSON bubble for idle_notification.
      expect(liveItems.whereType<UserMessageItem>().map((m) => m.text), [
        'Start',
      ]);
      final summaryIdx = liveItems.indexWhere(
        (item) =>
            item is AssistantTextItem && item.text == 'Summary for the user.',
      );
      final commentaryIdx = liveItems.indexWhere(
        (item) => item is AssistantTextItem && item.text == 'Checking files.',
      );
      expect(
        (liveItems[commentaryIdx] as AssistantTextItem).finalReply,
        isFalse,
      );
      expect((liveItems[summaryIdx] as AssistantTextItem).finalReply, isTrue);
      final liveFolds = StepFolds.of(
        liveItems.length,
        (i) => liveItems[i],
        live: false,
      );
      expect(liveFolds.workAt(commentaryIdx), isNotNull);
      expect(liveFolds.workAt(summaryIdx), isNull);
      expect(
        liveFolds.rowAt(summaryIdx, liveItems[summaryIdx], (_) => false).item,
        isTrue,
      );

      // 2. Non-protocol <teammate-message> renders as an AgentMessageCard
      // (UserMessageItem with fromAgent) and marks prior summary finalReply.
      final team = Transcript();
      var teamSeq = 0;
      final teamTx = ClaudeTranslator(
        emit: team.apply,
        nextSeq: () => ++teamSeq,
      )..replaying = true;
      teamTx
        ..translate({
          'type': 'user',
          'uuid': 'p1',
          'timestamp': '2026-11-29T10:00:00Z',
          'parent_tool_use_id': null,
          'message': {'role': 'user', 'content': 'Audit auth'},
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a1',
          'timestamp': '2026-11-29T10:00:05Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'r1',
                'name': 'Read',
                'input': {'file_path': '/p/a.dart'},
              },
              {
                'type': 'tool_use',
                'id': 'r2',
                'name': 'Read',
                'input': {'file_path': '/p/b.dart'},
              },
            ],
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a2',
          'timestamp': '2026-11-29T10:00:10Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Initial summary.'},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'uuid': 'tm1',
          'timestamp': '2026-11-29T10:00:12Z',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content':
                '<teammate-message teammate_id="researcher" color="blue" summary="Done">\n'
                'Found 2 auth issues.\n'
                '</teammate-message>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a3',
          'timestamp': '2026-11-29T10:00:15Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm3',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 's1',
                'name': 'SendMessage',
                'input': {'to': 'researcher', 'message': 'Fix both'},
              },
            ],
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a4',
          'timestamp': '2026-11-29T10:00:18Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm4',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Asked researcher to fix both.'},
            ],
          },
        })
        ..endReplay();
      final teamItems = [for (var i = 0; i < team.length; i++) team.itemAt(i)];
      final agentCards = [
        for (final item in teamItems)
          if (item case UserMessageItem(fromAgent: final from?))
            (from, item.text),
      ];
      expect(agentCards, [('researcher', 'Found 2 auth issues.')]);
      final teamSummary = teamItems.whereType<AssistantTextItem>().first;
      expect(teamSummary.text, 'Initial summary.');
      expect(teamSummary.finalReply, isTrue);

      // 3. Replayed hidden <teammate-message> (no UserMessageItem emitted)
      // also preserves the earlier summary from being folded into turn work.
      final replay = Transcript();
      var replaySeq = 0;
      final replayTx = ClaudeTranslator(
        emit: replay.apply,
        nextSeq: () => ++replaySeq,
      )..replaying = true;
      replayTx
        ..translate({
          'type': 'user',
          'uuid': 'p1',
          'timestamp': '2026-11-29T10:00:00Z',
          'parent_tool_use_id': null,
          'message': {'role': 'user', 'content': 'Run task'},
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a1',
          'timestamp': '2026-11-29T10:00:05Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'r1',
                'name': 'Read',
                'input': {'file_path': '/p/a.dart'},
              },
              {
                'type': 'tool_use',
                'id': 'r2',
                'name': 'Read',
                'input': {'file_path': '/p/b.dart'},
              },
            ],
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a2',
          'timestamp': '2026-11-29T10:00:10Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Earlier summary.'},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'uuid': 'tm-idle-replay',
          'timestamp': '2026-11-29T10:00:12Z',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content':
                '<teammate-message teammate_id="researcher" color="blue">\n'
                '{"type":"idle_notification","from":"researcher"}\n'
                '</teammate-message>',
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a3',
          'timestamp': '2026-11-29T10:00:15Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm3',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 's1',
                'name': 'SendMessage',
                'input': {'to': 'a1', 'message': 'Continue'},
              },
            ],
          },
        })
        ..translate({
          'type': 'assistant',
          'uuid': 'a4',
          'timestamp': '2026-11-29T10:00:18Z',
          'parent_tool_use_id': null,
          'message': {
            'id': 'm4',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Follow-up done.'},
            ],
          },
        })
        ..endReplay();
      final replayItems = [
        for (var i = 0; i < replay.length; i++) replay.itemAt(i),
      ];
      final replaySummaryIdx = replayItems.indexWhere(
        (item) => item is AssistantTextItem && item.text == 'Earlier summary.',
      );
      expect(
        (replayItems[replaySummaryIdx] as AssistantTextItem).finalReply,
        isTrue,
      );
      final replayFolds = StepFolds.of(
        replayItems.length,
        (i) => replayItems[i],
        live: false,
      );
      expect(replayFolds.workAt(replaySummaryIdx), isNull);
      expect(
        replayFolds
            .rowAt(
              replaySummaryIdx,
              replayItems[replaySummaryIdx],
              (_) => false,
            )
            .item,
        isTrue,
      );

      // 4. ChatCodec preserves finalReply over mobile link.
      final encoded = ChatCodec.encode(
        const AssistantTextItem('Summary', finalReply: true),
      );
      final decodedText = ChatCodec.decode(encoded) as AssistantTextItem;
      expect(decodedText.finalReply, isTrue);
    });

    test("a Windows path's file shows by its name", () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      void call(
        String id,
        String name,
        Map<String, Object?> input, {
        Object? result,
      }) => translator
        ..translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-$id',
            'role': 'assistant',
            'content': [
              {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
            ],
          },
        })
        ..translate({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'},
            ],
          },
          'tool_use_result': ?result,
        });

      call('r1', 'Read', {'file_path': r'C:\p\lib\a.dart'});
      call('l1', 'LS', {'path': r'C:\p\lib'});
      call(
        'e1',
        'Edit',
        {'file_path': r'C:\p\lib\b.dart', 'old_string': 'x', 'new_string': 'y'},
        result: {
          'filePath': r'C:\p\lib\b.dart',
          'structuredPatch': [
            {
              'oldStart': 1,
              'oldLines': 1,
              'newStart': 1,
              'newLines': 1,
              'lines': ['-x', '+y'],
            },
          ],
        },
      );
      expect(shown(transcript), [
        'tool: read a.dart',
        'tool: listDir lib',
        'diff: b.dart +2',
      ]);
      final diff = transcript.itemAt(2) as CodeDiffItem;
      expect(diff.directory, r'C:\p\lib');
    });

    test('each round of planning is one card; a plan sent back gives way '
        'to the next', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      final paths = <String, Object?>{};
      void use(String id, String name, Map<String, Object?> input) {
        paths[id] = input['file_path'];
        translator.translate({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-$id',
            'role': 'assistant',
            'content': [
              {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
            ],
          },
        });
      }

      void result(String id, {String content = 'ok', bool error = false}) =>
          translator.translate({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': id,
                  'content': content,
                  'is_error': error,
                },
              ],
            },
            'tool_use_result': {
              'filePath': paths[id],
              'structuredPatch': [
                {
                  'oldStart': 1,
                  'oldLines': 0,
                  'newStart': 1,
                  'newLines': 1,
                  'lines': ['+x'],
                },
              ],
            },
          });
      void streamedStart(String id, String name) {
        for (final event in [
          {
            'type': 'message_start',
            'message': {'id': 'msg-$id'},
          },
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'tool_use', 'id': id, 'name': name},
          },
        ]) {
          translator.translate({
            'type': 'stream_event',
            'parent_tool_use_id': null,
            'event': event,
          });
        }
      }

      PlanItem card(int i) => transcript.itemAt(i) as PlanItem;
      const plan = '/Users/me/.claude/plans/quiet-river.md';
      use('t1', 'Write', {
        'file_path': plan,
        'content': '# Grow the input\n\n1. Do it',
      });
      result('t1');
      expect(shown(transcript), ['plan v1 drafting ×1']);
      expect(card(0).title, 'Grow the input');
      expect(transcript.plan?.path, plan);

      // Written again (its row streamed first): the same card.
      streamedStart('t2', 'Edit');
      use('t2', 'Edit', {
        'file_path': plan,
        'old_string': 'Do it',
        'new_string': 'Do it well',
      });
      result('t2');
      // Its text, the edit made to it.
      expect(card(0).text, '# Grow the input\n\n1. Do it well');
      use('t3', 'Write', {'file_path': '/p/lib/a.dart', 'content': 'x'});
      result('t3');
      use('t4', 'ExitPlanMode', {'plan': '# Grow the input\n\n1. Do it'});
      expect(shown(transcript), ['plan v1 awaiting ×2', 'diff: a.dart +1']);
      result(
        't4',
        error: true,
        content: 'The user wants to keep planning: Keep it to five lines',
      );
      expect(card(0).status, PlanStatus.sentBack);
      expect(card(0).feedback, 'Keep it to five lines');

      // Written after it was sent back: a new round, a new card.
      use('t5', 'Edit', {
        'file_path': plan,
        'old_string': 'a',
        'new_string': 'b',
      });
      result('t5');
      use('t6', 'ExitPlanMode', {'plan': '# Five lines\n\n1. Do it'});
      result('t6');
      expect(shown(transcript), [
        'plan v1 sentBack ×2',
        'diff: a.dart +1',
        'plan v2 approved ×1',
      ]);
      expect(card(2).title, 'Five lines');
      expect(card(2).text, '# Five lines\n\n1. Do it');
      // Not a change to keep or undo.
      expect(transcript.edits.map((edit) => edit.change.path), [
        '/p/lib/a.dart',
      ]);

      // Put again unchanged after it was sent back: a round of its own.
      use('t7', 'ExitPlanMode', {'plan': '# Five lines'});
      expect(shown(transcript).last, 'plan v3 awaiting ×0');
    });

    test('a plan put to the user awaits their next message: sent back by '
        'one, started by the one that says so', () {
      const plan = '/Users/me/.claude/plans/quiet-river.md';
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      void use(String id, String name, Map<String, Object?> input) =>
          translator.translate({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
              ],
            },
          });
      void result(String id, {String content = 'ok', bool error = false}) =>
          translator.translate({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': id,
                  'content': content,
                  'is_error': error,
                },
              ],
            },
          });
      void prompt(String id, List<String> texts) => translator.translate({
        'type': 'user',
        'uuid': id,
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            for (final text in texts) {'type': 'text', 'text': text},
          ],
        },
      });
      void putPlan(String id, String text) {
        use('w$id', 'Write', {'file_path': plan, 'content': text});
        result('w$id');
        use('x$id', 'ExitPlanMode', {'plan': text});
        result('x$id', content: ClaudeTranslator.planPresented, error: true);
      }

      putPlan('1', '# Grow the input');
      expect(shown(transcript), ['plan v1 awaiting ×1']);
      expect(translator.awaitingPlan?.round, 1);

      // A message: what should change.
      prompt('u1', ['Keep it short']);
      expect(shown(transcript), ['plan v1 sentBack ×1', 'user: Keep it short']);
      expect((transcript.itemAt(0) as PlanItem).feedback, 'Keep it short');
      expect(translator.awaitingPlan, isNull);

      // The next round, started: the note marks it, and is not shown.
      putPlan('2', '# Grow the input a little');
      expect(translator.awaitingPlan?.round, 2);
      prompt('u2', [
        'Carry out the plan',
        ClaudeTranslator.planStartedNote(plan),
      ]);
      expect(shown(transcript), [
        'plan v1 sentBack ×1',
        'user: Keep it short',
        'plan v2 approved ×1',
        'user: Carry out the plan',
      ]);
      expect(translator.awaitingPlan, isNull);
    });

    test('a plan said, not written, is its card all the same (no file)', () {
      final transcript = Transcript();
      var seq = 0;
      ClaudeTranslator(emit: transcript.apply, nextSeq: () => ++seq).translate({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 't1',
              'name': 'ExitPlanMode',
              'input': {'plan': '1. Do it'},
            },
          ],
        },
      });
      // Its card is all of it: put to the user, it awaits them (see the
      // kernel), with nothing else to start it by.
      final plan = transcript.itemAt(0) as PlanItem;
      expect(plan.text, '1. Do it');
      expect(plan.path, isEmpty);
      expect(transcript.plan, isNull);
    });

    test('the classifier billing warning is not shown, others are', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      for (final (uuid, content) in [
        (
          'w1',
          "We're changing auto mode to no longer charge for classifier "
              'requests in Claude Code. To fix it, ask your gateway to '
              'implement: https://code.claude.com/docs/en/'
              'auto-mode-classifier-billing',
        ),
        ('w2', 'Something else'),
      ]) {
        translator.translate({
          'type': 'system',
          'subtype': 'informational',
          'level': 'warning',
          'uuid': uuid,
          'content': content,
        });
      }
      expect(transcript.length, 1);
      expect((transcript.itemAt(0) as NoticeItem).text, 'Something else');
    });

    test('replaying the kept session shows what streaming showed', () async {
      List<String> run(Iterable<Map<String, Object?>> messages, bool replay) {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        )..replaying = replay;
        messages.forEach(translator.translate);
        // Only the live run knows a background command's outcome.
        return shown(transcript)
            .map((line) => line.replaceAll(' (background)', ''))
            .toList();
      }

      final kept = await ClaudeStorage.read(
        SessionRecord(
          id: 'eafc328b',
          title: '',
          updatedAt: DateTime(2026),
          cwd: '/tmp/project',
          path: 'test/fixtures/claude_code/history.jsonl',
        ),
      );
      expect(run(kept, true), run(recorded('tasks'), false));
    });

    test('replaying times each turn, from its prompt to its last line', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      Map<String, Object?> line(
        String type,
        String uuid,
        int second,
        Object content,
      ) => {
        'type': type,
        'uuid': uuid,
        'timestamp': DateTime.utc(2026, 10, 1, 10, 0, second).toIso8601String(),
        'message': {'role': type, 'id': 'm-$uuid', 'content': content},
      };
      Map<String, Object?> said(String uuid, int second) =>
          line('assistant', uuid, second, [
            {'type': 'text', 'text': 'Said $uuid'},
          ]);
      for (final message in [
        line('user', 'p1', 0, 'Fix it'),
        said('a1', 5),
        said('a2', 45),
        line('user', 'p2', 50, 'And this'),
        said('a3', 52),
        line('user', 'stop', 53, '[Request interrupted by user]'),
        line('user', 'p3', 55, 'Then that'),
        said('a4', 58),
      ]) {
        translator.translate(message);
      }
      translator.endReplay();
      Duration? worked(String id) => (transcript.itemAt(
        transcript.indexOf(id)!,
      ) as UserMessageItem).worked;
      expect(worked('p1'), const Duration(seconds: 45));
      // Stopped: to where it was, and said so.
      expect(worked('p2'), const Duration(seconds: 3));
      expect(
        (transcript.itemAt(
          transcript.indexOf('p2')!,
        ) as UserMessageItem).stopped,
        isTrue,
      );
      expect(worked('p3'), const Duration(seconds: 3));
      // When each was sent, as kept: for a chat app's times.
      expect(
        (transcript.itemAt(
          transcript.indexOf('p2')!,
        ) as UserMessageItem).sentAt,
        DateTime.utc(2026, 10, 1, 10, 0, 50).toLocal(),
      );
    });

    test('translating a message twice changes nothing', () {
      final once = Transcript();
      final twice = Transcript();
      var a = 0;
      var b = 0;
      final first = ClaudeTranslator(emit: once.apply, nextSeq: () => ++a);
      final second = ClaudeTranslator(emit: twice.apply, nextSeq: () => ++b);
      for (final message in recorded('question')) {
        first.translate(message);
        if (message['type'] == 'assistant') second.translate(message);
        second.translate(message);
      }
      expect(shown(twice), shown(once));
    });

    group('a stream Claude Code gave up on and asked again', () {
      late Transcript transcript;
      late ClaudeTranslator translator;
      setUp(() {
        transcript = Transcript();
        var seq = 0;
        translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        );
      });
      void event(
        Map<String, Object?> event, {
        Map<String, Object?>? abandoned,
      }) => translator.translate({
        'type': 'stream_event',
        'parent_tool_use_id': null,
        'event': event,
        'abandoned_blocks': ?abandoned,
      });
      void streamText(String messageId, int index, String text) {
        event({
          'type': 'content_block_start',
          'index': index,
          'content_block': {'type': 'text', 'text': ''},
        });
        event({
          'type': 'content_block_delta',
          'index': index,
          'delta': {'type': 'text_delta', 'text': text},
        });
        event({'type': 'content_block_stop', 'index': index});
      }

      Map<String, Object?> whole(
        String uuid,
        String messageId,
        List<Map<String, Object?>> content,
      ) => {
        'type': 'assistant',
        'uuid': uuid,
        'parent_tool_use_id': null,
        'message': {'id': messageId, 'role': 'assistant', 'content': content},
      };

      test('what streamed with no whole message goes; the answer asked '
          'again shows once', () {
        event({
          'type': 'message_start',
          'message': {'id': 'msg-1'},
        });
        streamText('msg-1', 0, 'The answer');
        event({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'tool_use', 'id': 'call-1', 'name': 'Read'},
        });
        expect(shown(transcript), ['text: The answer', 'tool: read ']);
        event(
          {'type': 'message_stop'},
          abandoned: {'api_message_id': 'msg-1', 'from_block_index': 0},
        );
        expect(shown(transcript), isEmpty);
        // Asked again without streaming: its whole messages, another id.
        translator.translate(
          whole('u-2', 'msg-2', [
            {'type': 'text', 'text': 'The answer'},
          ]),
        );
        expect(shown(transcript), ['text: The answer']);
      });

      test('a block a whole message brought stays', () {
        event({
          'type': 'message_start',
          'message': {'id': 'msg-1'},
        });
        streamText('msg-1', 0, 'Kept');
        translator.translate(
          whole('u-1', 'msg-1', [
            {'type': 'text', 'text': 'Kept'},
          ]),
        );
        streamText('msg-1', 1, 'Cut');
        event(
          {'type': 'message_stop'},
          abandoned: {'api_message_id': 'msg-1', 'from_block_index': 0},
        );
        expect(shown(transcript), ['text: Kept']);
      });

      test('a whole message taken back goes', () {
        event({
          'type': 'message_start',
          'message': {'id': 'msg-1'},
        });
        streamText('msg-1', 0, 'The answer');
        final first = whole('u-1', 'msg-1', [
          {'type': 'text', 'text': 'The answer'},
        ]);
        translator.translate(first);
        expect(shown(transcript), ['text: The answer']);
        translator.translate({
          'type': 'tombstone',
          'message': first,
          'uuid': 'u-t',
          'session_id': 's',
        });
        expect(shown(transcript), isEmpty);
        translator.translate(
          whole('u-2', 'msg-2', [
            {'type': 'text', 'text': 'The answer'},
          ]),
        );
        expect(shown(transcript), ['text: The answer']);
      });

      test('a message_stop of its own takes nothing', () {
        event({
          'type': 'message_start',
          'message': {'id': 'msg-1'},
        });
        streamText('msg-1', 0, 'The answer');
        event({'type': 'message_stop'});
        expect(shown(transcript), ['text: The answer']);
      });

      test('a text block only blank never shows; one that goes on to say '
          'something shows from then, all of it', () {
        event({
          'type': 'message_start',
          'message': {'id': 'msg-1'},
        });
        streamText('msg-1', 0, '\n\n');
        expect(shown(transcript), isEmpty);
        event({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'text', 'text': ''},
        });
        event({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': '\n'},
        });
        expect(shown(transcript), isEmpty);
        event({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': 'Hi'},
        });
        event({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': ' there'},
        });
        event({'type': 'content_block_stop', 'index': 1});
        expect(transcript.length, 1);
        expect(transcript.itemAt(0), isA<AssistantTextItem>());
        expect((transcript.itemAt(0) as AssistantTextItem).text, '\nHi there');
        translator.translate(
          whole('u-1', 'msg-1', [
            {'type': 'text', 'text': '\n\n'},
            {'type': 'text', 'text': '\nHi there'},
          ]),
        );
        event({'type': 'message_stop'});
        expect(transcript.length, 1);
        expect((transcript.itemAt(0) as AssistantTextItem).text, '\nHi there');
      });

      test('repeated message ids across replies do not overwrite earlier '
          'items', () {
        event({
          'type': 'message_start',
          'message': {'id': 'resp_0'},
        });
        streamText('resp_0', 0, 'Checking file');
        event({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'tool_use', 'id': 'call-1', 'name': 'Read'},
        });
        event({'type': 'content_block_stop', 'index': 1});
        translator.translate(
          whole('u-1', 'resp_0', [
            {'type': 'text', 'text': 'Checking file'},
            {
              'type': 'tool_use',
              'id': 'call-1',
              'name': 'Read',
              'input': {'file_path': 'a.dart'},
            },
          ]),
        );
        event({'type': 'message_stop'});
        translator.translate({
          'type': 'user',
          'uuid': 'u-r1',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'call-1', 'content': 'ok'},
            ],
          },
        });
        // Second reply reuses the same upstream id `resp_0`.
        event({
          'type': 'message_start',
          'message': {'id': 'resp_0'},
        });
        streamText('resp_0', 0, 'Done.');
        expect(shown(transcript), [
          'text: Checking file',
          'tool: read a.dart',
          'text: Done.',
        ]);
        translator.translate(
          whole('u-2', 'resp_0', [
            {'type': 'text', 'text': 'Done.'},
          ]),
        );
        event({'type': 'message_stop'});
        expect(shown(transcript), [
          'text: Checking file',
          'tool: read a.dart',
          'text: Done.',
        ]);
      });

      test('stale unclaimed blocks from an earlier reply with the same id '
          'are not claimed by the next reply', () {
        event({
          'type': 'message_start',
          'message': {'id': 'resp_0'},
        });
        streamText('resp_0', 0, 'First');
        event({'type': 'message_stop'});
        // No whole `assistant` event arrived for the first reply.
        event({
          'type': 'message_start',
          'message': {'id': 'resp_0'},
        });
        streamText('resp_0', 0, 'Second');
        translator.translate(
          whole('u-2', 'resp_0', [
            {'type': 'text', 'text': 'Second'},
          ]),
        );
        event({'type': 'message_stop'});
        expect(shown(transcript), ['text: First', 'text: Second']);
      });

      test('empty message ids across replies do not overwrite each other', () {
        event({
          'type': 'message_start',
          'message': {'id': ''},
        });
        streamText('', 0, 'First');
        translator.translate(
          whole('u-1', '', [
            {'type': 'text', 'text': 'First'},
          ]),
        );
        event({'type': 'message_stop'});

        event({
          'type': 'message_start',
          'message': {'id': ''},
        });
        streamText('', 0, 'Second');
        translator.translate(
          whole('u-2', '', [
            {'type': 'text', 'text': 'Second'},
          ]),
        );
        event({'type': 'message_stop'});
        expect(shown(transcript), ['text: First', 'text: Second']);
      });
    });
  });

  group('Claude Code kernel', () {
    test('a turn is timed as the CLI says it took', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 65400,
      });
      await pumpEventQueue();
      final message = transcript.itemAt(0) as UserMessageItem;
      expect(message.worked, const Duration(milliseconds: 65400));
      expect(message.text, 'hi');
      kernel.dispose();
    });

    test('a turn done is kept by its session and prompt, for its footer '
        'later; one stopped too, its work to fold', () async {
      final kept = _KeptTurns();
      ClaudeCodeKernel.turnStats = kept;
      addTearDown(() => ClaudeCodeKernel.turnStats = null);
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push({'type': 'system', 'subtype': 'init', 'session_id': 's1'});
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 65400,
        'total_cost_usd': 0.5,
      });
      await pumpEventQueue();
      final record = kept.sessions['s1']!['u1']!;
      expect(record.worked, const Duration(milliseconds: 65400));
      expect(record.usage?.costUsd, closeTo(0.5, 1e-9));

      kernel.send(const KernelTurn(id: 'u2', text: 'again'));
      await pumpEventQueue();
      kernel.cancel();
      await pumpEventQueue();
      expect(kept.sessions['s1']!.keys, ['u1', 'u2']);
      final stopped =
          transcript.itemAt(transcript.indexOf('u2')!) as UserMessageItem;
      expect(stopped.stopped, isTrue);
      expect(stopped.worked, isNotNull);
      kernel.dispose();
    });

    test(
      "a turn keeps its own tokens and cost, what it wrote shown live",
      () async {
        final cli = FakeCli();
        final (:kernel, :transcript, events: _) = claude(cli);
        kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();
        Future<void> stream(Map<String, Object?> event) async {
          cli.push({'type': 'stream_event', 'event': event});
          await pumpEventQueue();
        }

        Future<void> request(int output) async {
          await stream({
            'type': 'message_start',
            'message': {
              'id': 'm$output',
              'usage': {
                'input_tokens': 10,
                'cache_read_input_tokens': 1000,
                'output_tokens': 1,
              },
            },
          });
          await stream({
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'text', 'text': ''},
          });
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await stream({
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'text_delta', 'text': 'Hi.'},
          });
          await stream({'type': 'content_block_stop', 'index': 0});
          await stream({
            'type': 'message_delta',
            'usage': {'output_tokens': output},
          });
          await stream({'type': 'message_stop'});
        }

        // The session's cost so far, before and after.
        cli.push({
          'type': 'result',
          'subtype': 'success',
          'total_cost_usd': 1.0,
        });
        await pumpEventQueue();
        kernel.send(const KernelTurn(id: 'u2', text: 'again'));
        await pumpEventQueue();
        // Timed from its start as it goes.
        expect(transcript.turnStartedAt, isNotNull);
        await request(40);
        expect(transcript.output?.tokens, 40);
        await request(60);
        expect(transcript.output?.tokens, 100);
        cli.push({
          'type': 'result',
          'subtype': 'success',
          'total_cost_usd': 1.25,
          'duration_api_ms': 999999,
        });
        await pumpEventQueue();
        final usage = (transcript.itemAt(
          transcript.indexOf('u2')!,
        ) as UserMessageItem).usage!;
        expect(usage.inputTokens, 2020);
        expect(usage.outputTokens, 100);
        expect(usage.costUsd, closeTo(0.25, 1e-9));
        // Its messages too short to time.
        expect(usage.tokensPerSecond, isNull);
        expect(transcript.output, isNull);
        expect(transcript.turnStartedAt, isNull);
        kernel.dispose();
      },
    );

    test('a single Chinese message is estimated while streaming and uses '
        'exact message_delta output_tokens at turn end (#1644)', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      Future<void> stream(Map<String, Object?> event) async {
        cli.push({'type': 'stream_event', 'event': event});
        await pumpEventQueue();
      }

      await stream({
        'type': 'message_start',
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'usage': {'input_tokens': 100, 'output_tokens': 0},
        },
      });
      final beforeStart = DateTime.now();
      await stream({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      });
      final afterStart = DateTime.now();

      // 12 chunks * 36 Han chars (~46.8 tokens/chunk ≈ 562 guessed) over ~1.3s.
      DateTime? beforeLast;
      DateTime? afterLast;
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 110));
        if (i == 11) beforeLast = DateTime.now();
        await stream({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': '你好世界测试中文速度输出' * 3},
        });
        if (i == 11) afterLast = DateTime.now();
      }

      // While streaming (before message_stop), speed is still uncalibrated.
      final live = transcript.output;
      expect(live, isNotNull);
      expect(live!.tokensPerSecond, isNull);
      expect(live.estimatedTokensPerSecond, isNotNull);

      // Actual output_tokens (180) is far below the guess (~562, ratio < 0.5).
      await stream({'type': 'content_block_stop', 'index': 0});
      await stream({
        'type': 'message_delta',
        'usage': {'output_tokens': 180},
      });
      await stream({'type': 'message_stop'});

      // Once counted, speed calibrates immediately.
      expect(transcript.output?.tokensPerSecond, isNotNull);
      expect(transcript.output?.estimatedTokensPerSecond, isNull);

      cli.push({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 100, 'output_tokens': 180},
      });
      await pumpEventQueue();
      final usage = (transcript.itemAt(
        transcript.indexOf('u1')!,
      ) as UserMessageItem).usage!;
      final minSeconds =
          beforeLast!.difference(afterStart).inMicroseconds / 1e6;
      final maxSeconds =
          afterLast!.difference(beforeStart).inMicroseconds / 1e6;
      expect(usage.outputTokens, 180);
      expect(
        usage.tokensPerSecond,
        inInclusiveRange(180 / maxSeconds, 180 / minSeconds),
      );
      kernel.dispose();
    });

    test('a turn counted only by result.usage uses output_tokens over active '
        'streaming duration (#1644)', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      Future<void> stream(Map<String, Object?> event) async {
        cli.push({'type': 'stream_event', 'event': event});
        await pumpEventQueue();
      }

      await stream({
        'type': 'message_start',
        'message': {'id': 'm1', 'role': 'assistant'},
      });
      final beforeStart = DateTime.now();
      await stream({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      });
      final afterStart = DateTime.now();

      DateTime? beforeLast;
      DateTime? afterLast;
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 110));
        if (i == 11) beforeLast = DateTime.now();
        await stream({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': '你好世界测试中文速度输出' * 3},
        });
        if (i == 11) afterLast = DateTime.now();
      }
      await stream({'type': 'content_block_stop', 'index': 0});
      await stream({'type': 'message_stop'});

      // No usage on message_delta: still an estimate.
      final live = transcript.output;
      expect(live, isNotNull);
      expect(live!.tokensPerSecond, isNull);
      expect(live.estimatedTokensPerSecond, isNotNull);

      cli.push({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 9000, 'output_tokens': 100},
      });
      await pumpEventQueue();
      final usage = (transcript.itemAt(
        transcript.indexOf('u1')!,
      ) as UserMessageItem).usage!;
      final minSeconds =
          beforeLast!.difference(afterStart).inMicroseconds / 1e6;
      final maxSeconds =
          afterLast!.difference(beforeStart).inMicroseconds / 1e6;
      expect(usage.outputTokens, 100);
      expect(
        usage.tokensPerSecond,
        inInclusiveRange(100 / maxSeconds, 100 / minSeconds),
      );
      kernel.dispose();
    });

    test("a model's usage given as strings counts as the numbers", () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      Future<void> stream(Map<String, Object?> event) async {
        cli.push({'type': 'stream_event', 'event': event});
        await pumpEventQueue();
      }

      await stream({
        'type': 'message_start',
        'message': {
          'id': 'm1',
          'usage': {
            'input_tokens': '10',
            'cache_read_input_tokens': '1000',
            'output_tokens': 'n/a',
          },
        },
      });
      await stream({
        'type': 'content_block_start',
        'index': '0',
        'content_block': {'type': 'text', 'text': ''},
      });
      await stream({
        'type': 'content_block_delta',
        'index': '0',
        'delta': {'type': 'text_delta', 'text': 'Hi.'},
      });
      await stream({'type': 'content_block_stop', 'index': '0'});
      await stream({
        'type': 'message_delta',
        'usage': {'output_tokens': '40'},
      });
      await stream({'type': 'message_stop'});
      expect(transcript.output?.tokens, 40);
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': '10', 'output_tokens': '40'},
      });
      await pumpEventQueue();
      final usage = (transcript.itemAt(
        transcript.indexOf('u1')!,
      ) as UserMessageItem).usage!;
      expect(usage.inputTokens, 1010);
      expect(usage.outputTokens, 40);
      expect([
        for (final (_, item) in transcript.liveItems)
          if (item is NoticeItem && item.kind == NoticeKind.error) item,
      ], isEmpty);
      kernel.dispose();
    });

    test('a turn its result alone counts (Antigravity\'s) keeps the speed '
        'it streamed at', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      Future<void> stream(Map<String, Object?> event) async {
        cli.push({'type': 'stream_event', 'event': event});
        await pumpEventQueue();
      }

      // As agy's are told: no usage on the message.
      await stream({
        'type': 'message_start',
        'message': {'id': 'm1', 'role': 'assistant'},
      });
      await stream({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      });
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await stream({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': 'word ' * 12},
        });
      }
      await stream({'type': 'content_block_stop', 'index': 0});
      await stream({'type': 'message_stop'});
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 9000, 'output_tokens': 120},
      });
      await pumpEventQueue();
      final usage = (transcript.itemAt(
        transcript.indexOf('u1')!,
      ) as UserMessageItem).usage!;
      expect(usage.inputTokens, 9000);
      expect(usage.outputTokens, 120);
      expect(usage.tokensPerSecond, isNotNull);
      kernel.dispose();
    });

    test('starts on first send, then writes the message', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      expect(kernel.health.status, KernelHealthStatus.idle);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      expect(transcript.activeTurn, 'u1');
      expect(shown(transcript), ['user: hi']);
      await pumpEventQueue();
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(cli.requests('initialize'), hasLength(1));
      expect(cli.users.single['uuid'], 'u1');
      // Offers what the CLI said it has.
      expect(kernel.model.options.map((m) => m.label), contains('Sonnet'));
      expect(kernel.commands.map((c) => c.name), contains('compact'));
      expect(
        kernel.commands.map((c) => c.name),
        isNot(contains('doctor')),
        reason: 'terminal-only commands are left out',
      );
      kernel.dispose();
    });

    test('a question comes as can_use_tool and is answered in kind', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'red or blue?'));
      await pumpEventQueue();
      cli.push(
        recorded('question').firstWhere((m) => m['type'] == 'control_request'),
      );
      await pumpEventQueue();
      final request = transcript.pendingInteraction as QuestionRequest;
      final question = request.questions.single;
      expect(question.header, 'Color');
      expect(question.options.map((o) => o.label), ['Red', 'Blue']);
      expect(question.allowOther, isTrue);

      kernel
        ..answer(
          request.id,
          const QuestionAnswer([
            ['Blue'],
          ]),
        )
        ..answer(
          request.id,
          const QuestionAnswer([
            ['Red'],
          ]),
        );
      expect(transcript.pendingInteraction, isNull);
      final response = cli.responses.single;
      expect(response['behavior'], 'allow');
      expect((response['updatedInput'] as Map)['answers'], {
        'Do you prefer red or blue?': 'Blue',
      });
      kernel.dispose();
    });

    test("one of the app's tools asks the user itself: on the "
        "conversation, answered to it; the CLI's leave not asked for it", () async {
      ClaudeSdkTools.register(
        ClaudeSdkTool(
          name: 'ask_me',
          description: 'Asks.',
          inputSchema: const {'type': 'object'},
          asksItself: true,
          run: (input, call) async =>
              '${await call.ask!(const ApprovalRequest(id: '', title: 'Run it here?', toolName: 'mcp__baocode__ask_me', alwaysAllowLabel: 'Always for this host'))}',
        ),
      );
      addTearDown(() => ClaudeSdkTools.unregister('ask_me'));
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      cli.push({
        'type': 'control_request',
        'request_id': 'p1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'mcp__baocode__ask_me',
          'input': <String, Object?>{},
        },
      });
      await pumpEventQueue();
      expect(cli.responses.last, {
        'behavior': 'allow',
        'updatedInput': <String, Object?>{},
      });
      expect(transcript.pendingInteraction, isNull);

      cli.push({
        'type': 'control_request',
        'request_id': 'm1',
        'request': {
          'subtype': 'mcp_message',
          'server_name': 'baocode',
          'message': {
            'jsonrpc': '2.0',
            'id': 5,
            'method': 'tools/call',
            'params': {'name': 'ask_me', 'arguments': <String, Object?>{}},
          },
        },
      });
      await pumpEventQueue();
      final request = transcript.pendingInteraction as ApprovalRequest;
      expect(request.title, 'Run it here?');
      expect(request.alwaysAllowLabel, 'Always for this host');
      kernel.answer(
        request.id,
        const ApprovalAnswer(ApprovalDecision.allowAlways),
      );
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      final mcp = cli.responses.last['mcp_response']! as Map;
      expect(((mcp['result'] as Map)['content'] as List).single, {
        'type': 'text',
        'text': 'ApprovalDecision.allowAlways',
      });
      kernel.dispose();
    });

    test("in full access one of the app's tools that asks is answered "
        'without asking', () async {
      ClaudeSdkTools.register(
        ClaudeSdkTool(
          name: 'ask_me',
          description: 'Asks.',
          inputSchema: const {'type': 'object'},
          asksItself: true,
          run: (input, call) async =>
              '${await call.ask!(const ApprovalRequest(id: '', title: 'Run it here?', toolName: 'mcp__baocode__ask_me'))}',
        ),
      );
      addTearDown(() => ClaudeSdkTools.unregister('ask_me'));
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(
        cli,
        context: const KernelContext(
          cwd: '/p',
          settings: {'permission': 'bypassPermissions'},
        ),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      cli.push({
        'type': 'control_request',
        'request_id': 'm1',
        'request': {
          'subtype': 'mcp_message',
          'server_name': 'baocode',
          'message': {
            'jsonrpc': '2.0',
            'id': 5,
            'method': 'tools/call',
            'params': {'name': 'ask_me', 'arguments': <String, Object?>{}},
          },
        },
      });
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      final mcp = cli.responses.last['mcp_response']! as Map;
      expect(((mcp['result'] as Map)['content'] as List).single, {
        'type': 'text',
        'text': 'ApprovalDecision.allowOnce',
      });
      kernel.dispose();
    });

    test("the picked model's safeguards flag a message: the one answering "
        'instead is shown until the picked one is switched back to', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(
        cli,
        context: const KernelContext(cwd: '/p', settings: {'model': 'opus'}),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      expect(kernel.model.selected, 'opus');
      expect(kernel.fallbackModel, isNull);

      // A subagent's alone leaves the session's model as it is.
      cli.push({
        'type': 'system',
        'subtype': 'model_refusal_fallback',
        'direction': 'retry',
        'scope': 'local',
        'original_model': 'claude-opus-5-5',
        'fallback_model': 'claude-opus-4-8',
        'uuid': 'f0',
      });
      await pumpEventQueue();
      expect(kernel.fallbackModel, isNull);

      cli.push({
        'type': 'system',
        'subtype': 'model_refusal_fallback',
        'direction': 'retry',
        'scope': 'session',
        'original_model': 'claude-opus-5-5',
        'fallback_model': 'claude-opus-4-8',
        'content': 'Switched to Opus 4.8.',
        'uuid': 'f1',
      });
      await pumpEventQueue();
      expect(kernel.fallbackModel, 'Opus 4.8');
      // Still the one picked, the one to go back to.
      expect(kernel.model.selected, 'opus');
      expect(
        shown(transcript),
        contains('notice warning: Switched to Opus 4.8.'),
      );

      // Picking it again switches back, though it is the one picked.
      final asked = cli.requests('set_model').length;
      kernel.model.select('opus');
      await pumpEventQueue();
      expect(cli.requests('set_model'), hasLength(asked + 1));
      expect(cli.requests('set_model').last['model'], 'opus');
      expect(kernel.fallbackModel, isNull);

      // As endFallback does.
      cli.push({
        'type': 'system',
        'subtype': 'model_refusal_fallback',
        'scope': 'session',
        'fallback_model': 'claude-opus-4-8',
        'uuid': 'f2',
      });
      await pumpEventQueue();
      expect(kernel.fallbackModel, 'Opus 4.8');
      kernel.endFallback();
      await pumpEventQueue();
      expect(cli.requests('set_model'), hasLength(asked + 2));
      expect(kernel.fallbackModel, isNull);
      kernel.dispose();
    });

    test('Claude model ids as names', () {
      expect(claudeModelName('claude-opus-4-8'), 'Opus 4.8');
      expect(claudeModelName('claude-sonnet-4-5-20250929'), 'Sonnet 4.5');
      expect(claudeModelName('claude-opus-5-5[1m]'), 'Opus 5.5');
      expect(claudeModelName('claude-haiku-5'), 'Haiku 5');
      expect(claudeModelName('gpt-5'), 'gpt-5');
    });

    test('a tool asks leave; always allowing sends its rules', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'write it'));
      await pumpEventQueue();
      cli.push(
        recorded('permission')
            .firstWhere((m) => m['type'] == 'control_request'),
      );
      await pumpEventQueue();
      final request = transcript.pendingInteraction as ApprovalRequest;
      expect(request.title, 'Write hello.txt?');
      expect(request.alwaysAllowLabel, 'Accept edits for this session');
      final preview = request.preview as DiffPreview;
      expect(preview.lines.single.text, 'hi');

      kernel.answer(
        request.id,
        const ApprovalAnswer(ApprovalDecision.allowAlways),
      );
      expect(cli.responses.single, {
        'behavior': 'allow',
        'updatedInput': {
          'file_path': '/tmp/project/hello.txt',
          'content': 'hi',
        },
        'updatedPermissions': [
          {'type': 'setMode', 'mode': 'acceptEdits', 'destination': 'session'},
        ],
      });
      kernel.dispose();
    });

    test(
      'denying says why; a plan is put to the user, who starts it',
      () async {
        final cli = FakeCli();
        final (:kernel, :transcript, events: _) = claude(cli);
        kernel.send(const KernelTurn(id: 'u1', text: 'go'));
        await pumpEventQueue();
        void ask(String id, String tool, Map<String, Object?> input) =>
            cli.push({
              'type': 'control_request',
              'request_id': id,
              'request': {
                'subtype': 'can_use_tool',
                'tool_name': tool,
                'input': input,
              },
            });

        ask('r1', 'Bash', {'command': 'rm -rf build', 'description': 'Clean'});
        await pumpEventQueue();
        final bash = transcript.pendingInteraction as ApprovalRequest;
        expect((bash.preview as CommandPreview).command, 'rm -rf build');
        expect(bash.alwaysAllowLabel, isNull);
        kernel.answer(
          'r1',
          const ApprovalAnswer(
            ApprovalDecision.deny,
            message: 'Keep the build',
          ),
        );
        expect(cli.responses.last, {
          'behavior': 'deny',
          'message': 'Keep the build',
        });

        // A plan is put to the user at once, and the turn left to end: the
        // user starts it later, with the approvals picked.
        kernel.mode.select('plan');
        kernel.permission.select('acceptEdits');
        const planFile = '/home/me/.claude/plans/small-steps.md';
        void said(String id, String name, Map<String, Object?> input) =>
            cli.push({
              'type': 'assistant',
              'parent_tool_use_id': null,
              'message': {
                'id': 'msg-$id',
                'role': 'assistant',
                'content': [
                  {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
                ],
              },
            });
        void result(String id, String content, {bool error = false}) =>
            cli.push({
              'type': 'user',
              'parent_tool_use_id': null,
              'message': {
                'role': 'user',
                'content': [
                  {
                    'type': 'tool_result',
                    'tool_use_id': id,
                    'content': content,
                    'is_error': error,
                  },
                ],
              },
            });
        said('w1', 'Write', {'file_path': planFile, 'content': '1. Small'});
        result('w1', 'ok');
        said('x1', 'ExitPlanMode', {'plan': '1. Small'});
        ask('r2', 'ExitPlanMode', {'plan': '1. Small'});
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isNull);
        expect(cli.responses.last, {
          'behavior': 'deny',
          'message': ClaudeTranslator.planPresented,
        });
        result('x1', ClaudeTranslator.planPresented, error: true);
        await pumpEventQueue();
        expect(transcript.plan?.path, planFile);
        expect(
          transcript.liveItems
              .map((entry) => entry.$2)
              .whereType<PlanItem>()
              .map((plan) => plan.status),
          [PlanStatus.awaiting],
        );
        // Still planning until the user starts it.
        expect(kernel.mode.selected, 'plan');
        cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
        await pumpEventQueue();

        kernel.startBuilding();
        expect(kernel.mode.selected, 'agent');
        expect(kernel.permission.selected, 'acceptEdits');
        expect(cli.requests('set_permission_mode').last['mode'], 'acceptEdits');
        kernel.send(const KernelTurn(id: 'u2', text: 'Carry out the plan'));
        await pumpEventQueue();
        final content = (cli.users.last['message'] as Map)['content'] as List;
        expect(content, [
          {'type': 'text', 'text': ClaudeTranslator.planStartedNote(planFile)},
          {'type': 'text', 'text': 'Carry out the plan'},
        ]);
        // Only the message that starts it says so.
        kernel.send(const KernelTurn(id: 'u3', text: 'And test it'));
        cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
        await pumpEventQueue();
        expect((cli.users.last['message'] as Map)['content'], [
          {'type': 'text', 'text': 'And test it'},
        ]);
        kernel.dispose();
      },
    );

    test('a plan revised without ExitPlanMode is put to the user across '
        'rounds and can be started from its card', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.mode.select('plan');
      kernel.send(const KernelTurn(id: 'u1', text: 'plan the input box'));
      await pumpEventQueue();
      const planFile = '/home/me/.claude/plans/tall-input.md';
      void said(String id, String name, Map<String, Object?> input) =>
          cli.push({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
              ],
            },
          });
      void result(String id, {String content = 'ok', bool error = false}) =>
          cli.push({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': id,
                  'content': content,
                  'is_error': error,
                },
              ],
            },
          });

      // Round 1: model writes the plan and calls ExitPlanMode.
      said('w1', 'Write', {'file_path': planFile, 'content': '# Grow'});
      result('w1');
      said('x1', 'ExitPlanMode', {'planFilePath': planFile});
      result('x1', content: ClaudeTranslator.planPresented, error: true);
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      // User asks for a change; Round 2 edits the plan without ExitPlanMode.
      kernel.send(const KernelTurn(id: 'u2', text: 'Mention tests'));
      await pumpEventQueue();
      cli.push({
        'type': 'user',
        'uuid': 'u2',
        'parent_tool_use_id': null,
        'message': {'role': 'user', 'content': 'Mention tests'},
      });
      said('e2', 'Edit', {
        'file_path': planFile,
        'old_string': '# Grow',
        'new_string': '# Grow + tests',
      });
      result('e2');
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      var plans = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .toList();
      expect(plans, hasLength(2));
      expect(plans[0].status, PlanStatus.sentBack);
      expect(plans[1].status, PlanStatus.awaiting);
      expect(plans[1].text, '# Grow + tests');
      expect(kernel.mode.selected, 'plan');

      // Second revision without ExitPlanMode starts a fresh round card
      // rather than reusing the sent-back Round 2 card.
      kernel.send(const KernelTurn(id: 'u3', text: 'Add edge cases'));
      await pumpEventQueue();
      cli.push({
        'type': 'user',
        'uuid': 'u3',
        'parent_tool_use_id': null,
        'message': {'role': 'user', 'content': 'Add edge cases'},
      });
      said('e3', 'Edit', {
        'file_path': planFile,
        'old_string': '# Grow + tests',
        'new_string': '# Grow + tests + edges',
      });
      result('e3');
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      plans = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .toList();
      expect(plans, hasLength(3));
      expect(plans[1].status, PlanStatus.sentBack);
      expect(plans[2].status, PlanStatus.awaiting);
      expect(plans[2].round, 3);
      expect(plans[2].text, '# Grow + tests + edges');

      // Started from its card: out of plan mode, into building.
      kernel.startBuilding();
      expect(kernel.mode.selected, 'agent');
      kernel.send(const KernelTurn(id: 'u4', text: 'Carry out the plan'));
      await pumpEventQueue();
      final content = (cli.users.last['message'] as Map)['content'] as List;
      expect(content, [
        {'type': 'text', 'text': ClaudeTranslator.planStartedNote(planFile)},
        {'type': 'text', 'text': 'Carry out the plan'},
      ]);
      kernel.dispose();
    });

    test('a plan edited in a resumed session without prior text in memory is '
        'put to the user when the turn ends', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.mode.select('plan');
      kernel.send(const KernelTurn(id: 'u1', text: 'tweak the plan'));
      await pumpEventQueue();
      const planFile = '/home/me/.claude/plans/resumed.md';
      cli.push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-e1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'e1',
              'name': 'Edit',
              'input': {
                'file_path': planFile,
                'old_string': 'Step 1',
                'new_string': 'Step 1 (updated)',
              },
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'e1', 'content': 'ok'},
          ],
        },
      });
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      final plan = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .single;
      expect(plan.status, PlanStatus.awaiting);
      expect(plan.path, planFile);
      expect(plan.text, isNull);
      kernel.dispose();
    });

    test('failed or empty plan edits are not put to the user', () async {
      for (final scenario in ['failedEdit', 'emptyWrite']) {
        final cli = FakeCli();
        final (:kernel, :transcript, events: _) = claude(cli);
        kernel.mode.select('plan');
        kernel.send(const KernelTurn(id: 'u1', text: 'plan it'));
        await pumpEventQueue();
        const planFile = '/home/me/.claude/plans/tall-input.md';
        cli.push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-w1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'w1',
                'name': scenario == 'failedEdit' ? 'Edit' : 'Write',
                'input': scenario == 'failedEdit'
                    ? {
                        'file_path': planFile,
                        'old_string': 'missing',
                        'new_string': 'new',
                      }
                    : {'file_path': planFile, 'content': '   \n  '},
              },
            ],
          },
        });
        cli.push({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'w1',
                'content': scenario == 'failedEdit' ? 'not found' : 'ok',
                'is_error': scenario == 'failedEdit',
              },
            ],
          },
        });
        cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
        await pumpEventQueue();

        final plan = transcript.liveItems
            .map((entry) => entry.$2)
            .whereType<PlanItem>()
            .single;
        expect(plan.status, PlanStatus.drafting, reason: scenario);
        kernel.dispose();
      }
    });

    test('a plan written without ExitPlanMode is not put to the user by a '
        'stopped or failed turn, nor by an ordinary one', () async {
      Future<void> stopped({required bool failure}) async {
        final cli = FakeCli();
        final (:kernel, :transcript, events: _) = claude(cli);
        kernel.mode.select('plan');
        kernel.send(const KernelTurn(id: 'u1', text: 'plan it'));
        await pumpEventQueue();
        const planFile = '/home/me/.claude/plans/tall-input.md';
        cli.push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-w1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'w1',
                'name': 'Write',
                'input': {'file_path': planFile, 'content': '# Grow'},
              },
            ],
          },
        });
        cli.push({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'w1', 'content': 'ok'},
            ],
          },
        });
        await pumpEventQueue();
        // Stopped by the user, or failed: the draft stays a draft.
        if (failure) {
          cli.push({
            'type': 'result',
            'subtype': 'error_during_execution',
            'is_error': true,
          });
        } else {
          kernel.cancel();
        }
        await pumpEventQueue();
        final plan = transcript.liveItems
            .map((entry) => entry.$2)
            .whereType<PlanItem>()
            .single;
        expect(plan.status, PlanStatus.drafting);
        kernel.dispose();
      }

      await stopped(failure: true);
      await stopped(failure: false);
    });

    test('an ordinary turn in agent mode does not put a plan file to the '
        'user, even if a later read-only turn runs in plan mode', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'write the file'));
      await pumpEventQueue();
      const planFile = '/home/me/.claude/plans/tall-input.md';
      cli.push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-w1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'w1',
              'name': 'Write',
              'input': {'file_path': planFile, 'content': '# Grow'},
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'w1', 'content': 'ok'},
          ],
        },
      });
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      // Not in plan mode: nothing is put to the user.
      var plan = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .single;
      expect(plan.status, PlanStatus.drafting);

      // Switching to plan mode for a read-only turn does not promote that
      // earlier Agent-mode file.
      kernel.mode.select('plan');
      kernel.send(const KernelTurn(id: 'u2', text: 'just read the code'));
      await pumpEventQueue();
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      plan = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .single;
      expect(plan.status, PlanStatus.drafting);
      kernel.dispose();
    });

    test('a plan draft is not put to the user while a question awaits the '
        'user', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.mode.select('plan');
      kernel.send(const KernelTurn(id: 'u1', text: 'plan it'));
      await pumpEventQueue();
      const planFile = '/home/me/.claude/plans/tall-input.md';
      cli.push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-w1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'w1',
              'name': 'Write',
              'input': {'file_path': planFile, 'content': '# Grow'},
            },
          ],
        },
      });
      cli.push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'w1', 'content': 'ok'},
          ],
        },
      });
      // The model asks a question: a permission request waits on the user.
      cli.push({
        'type': 'control_request',
        'request_id': 'q1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'AskUserQuestion',
          'input': {
            'questions': [
              {
                'question': 'Red or blue?',
                'header': 'Color',
                'options': [
                  {'label': 'Red', 'description': ''},
                  {'label': 'Blue', 'description': ''},
                ],
                'multiSelect': false,
              },
            ],
          },
        },
      });
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isA<QuestionRequest>());

      // Even if the turn ends while the question is still open, the draft
      // stays a draft.
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      final plan = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .single;
      expect(plan.status, PlanStatus.drafting);
      kernel.dispose();
    });

    test('a plan sent rather than written, in plan mode the model entered '
        'from Agent, is put to the user all the same', () async {
      // As the CLI tells it: the plan in the call alone, no file named,
      // and asked about with no input.
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.permission.select('bypassPermissions');
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      void said(String id, String name, Map<String, Object?> input) =>
          cli.push({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-$id',
              'role': 'assistant',
              'content': [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
              ],
            },
          });
      said('e1', 'EnterPlanMode', {});
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': null,
        'permissionMode': 'plan',
      });
      said('x1', 'ExitPlanMode', {'plan': '# Hello\n\n1. Add hello.txt'});
      cli.push({
        'type': 'control_request',
        'request_id': 'r1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'ExitPlanMode',
          'input': <String, Object?>{},
          'requires_user_interaction': true,
        },
      });
      await pumpEventQueue();
      expect(cli.responses.last['message'], ClaudeTranslator.planPresented);
      final plan = transcript.liveItems
          .map((entry) => entry.$2)
          .whereType<PlanItem>()
          .single;
      expect(plan.status, PlanStatus.awaiting);
      expect(plan.title, 'Hello');
      expect(plan.path, isEmpty);
      expect(kernel.mode.selected, 'plan');
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();

      kernel.startBuilding();
      expect(kernel.mode.selected, 'agent');
      kernel.send(const KernelTurn(id: 'u2', text: 'Carry out the plan'));
      await pumpEventQueue();
      final content = (cli.users.last['message'] as Map)['content'] as List;
      expect(
        (content.first as Map)['text'],
        ClaudeTranslator.planStartedNote(''),
      );
      expect(
        ClaudeTranslator.planStartedNote(''),
        contains('Carry out the plan you put to them now,'),
      );
      kernel.dispose();
    });

    test('full access with no one to ask approves what the CLI would ask '
        'all the same', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(
        cli,
        context: KernelContext(
          cwd: '/p',
          settings: const {'permission': 'bypassPermissions'},
          workspace: () =>
              const KernelWorkspace(folders: [], approvesAll: true),
        ),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      const command = {'command': 'rm -rf build', 'description': 'Clean'};
      for (final (i, why) in const [
        {'decision_reason_type': 'safetyCheck'},
        {'decision_reason_type': 'safetyCheck', 'classifier_approvable': false},
        {
          'decision_reason_type': 'rule',
          'matched_ask_rule': {'toolName': 'Bash'},
        },
        {'decision_reason_code': 'outside_reads_blocked'},
      ].indexed) {
        cli.push({
          'type': 'control_request',
          'request_id': 'r$i',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'input': command,
            ...why,
          },
        });
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isNull);
        expect(cli.responses.last, {
          'behavior': 'allow',
          'updatedInput': command,
        });
      }
      // A question no one would answer: asked in its words instead.
      cli.push({
        'type': 'control_request',
        'request_id': 'q',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'AskUserQuestion',
          'input': {
            'questions': [
              {
                'question': 'Which language?',
                'header': 'Language',
                'options': [
                  {'label': 'English'},
                  {'label': 'Chinese'},
                ],
              },
            ],
          },
        },
      });
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses.last['behavior'], 'deny');
      expect(
        cli.responses.last['message'],
        contains('Ask them in your reply instead'),
      );
      kernel.dispose();
    });

    test(
      'noQuestions + disallowedTools strips question/plan tools and '
      'denies stray questions and elicitations without asking in words',
      () async {
        final cli = FakeCli();
        ClaudeLaunch? launched;
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          KernelContext(
            cwd: '/p',
            settings: const {'permission': 'bypassPermissions'},
            workspace: () => const KernelWorkspace(
              folders: [],
              approvesAll: true,
              noQuestions: true,
              disallowedTools: [
                'AskUserQuestion',
                'EnterPlanMode',
                'ExitPlanMode',
              ],
            ),
          ),
          start: (launch) async {
            launched = launch;
            return cli;
          },
          providerEnvironment: (_, _) async => const {},
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        kernel.send(const KernelTurn(id: 'u1', text: 'design a team'));
        await pumpEventQueue();
        expect(launched, isNotNull);
        expect(launched!.noQuestions, isTrue);
        expect(
          (launched!.settings['permissions'] as Map<String, Object?>)['deny'],
          containsAll(['AskUserQuestion', 'EnterPlanMode', 'ExitPlanMode']),
        );

        for (final (id, tool) in const [
          ('q1', 'AskUserQuestion'),
          ('p1', 'EnterPlanMode'),
          ('p2', 'ExitPlanMode'),
        ]) {
          cli.push({
            'type': 'control_request',
            'request_id': id,
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': tool,
              'input': const <String, Object?>{},
            },
          });
          await pumpEventQueue();
          expect(transcript.pendingInteraction, isNull);
          expect(cli.responses.last['behavior'], 'deny');
          expect(
            cli.responses.last['message'],
            contains('Questions are disabled in this unattended session'),
          );
          expect(
            cli.responses.last['message'],
            isNot(contains('Ask them in your reply')),
          );
        }

        cli.push({
          'type': 'control_request',
          'request_id': 'e1',
          'request': {
            'subtype': 'elicitation',
            'mcp_server_name': 'demo',
            'message': 'Pick one',
            'requested_schema': {
              'type': 'object',
              'properties': {
                'choice': {'type': 'string'},
              },
            },
          },
        });
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isNull);
        expect(cli.responses.last, {'action': 'decline'});
        kernel.dispose();
      },
    );

    test('full access answers questions itself; Don\'t ask refuses what '
        'it would ask', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      void ask(
        String id,
        String tool,
        Map<String, Object?> input, [
        Map<String, Object?> why = const {},
      ]) => cli.push({
        'type': 'control_request',
        'request_id': id,
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': tool,
          'input': input,
          ...why,
        },
      });
      const question = {
        'questions': [
          {
            'question': 'Red or blue?',
            'header': 'Color',
            'options': [
              {'label': 'Red'},
              {'label': 'Blue'},
            ],
          },
        ],
      };
      const command = {'command': 'npm test', 'description': 'Test'};

      // Full access approves what it does, not what it asks: a question is
      // the user's in any mode.
      kernel.permission.select('bypassPermissions');
      for (final mode in ['agent', 'plan', 'ask']) {
        kernel.mode.select(mode);
        ask('r1-$mode', 'AskUserQuestion', question);
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isA<QuestionRequest>());
        kernel.answer('r1-$mode', const QuestionAnswer([], skipped: true));
      }
      kernel.mode.select('agent');
      // Approved here, the CLI only accepting edits.
      expect(cli.requests('set_permission_mode').last['mode'], 'acceptEdits');
      ask('r2', 'Bash', command, {'decision_reason_type': 'mode'});
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses.last['behavior'], 'allow');
      expect(cli.responses.last['updatedInput'], command);
      // The CLI's safety checks, those it would leave to a person too, are
      // allowed without prompting, including inside compound Bash.
      const protectedCommand = {
        'command': "sed -E 's/token/***/g' ~/.claude/settings.local.json",
        'description': 'Inspect local settings',
      };
      for (final (i, why) in const [
        {
          'decision_reason_type': 'safetyCheck',
          'classifier_approvable': true,
          'decision_reason':
              'Claude requested permissions to write to '
              '~/.claude/settings.local.json, but you haven\'t granted it yet.',
        },
        {
          'decision_reason_type': 'subcommandResults',
          'classifier_approvable': true,
        },
        {'decision_reason_type': 'safetyCheck'},
        {
          'decision_reason_type': 'safetyCheck',
          'classifier_approvable': false,
          'decision_reason':
              'Dangerous rm operation not ruled out — the shell may read '
              'this command differently than it was parsed',
        },
        {
          'decision_reason_type': 'subcommandResults',
          'classifier_approvable': false,
        },
      ].indexed) {
        ask('r2-protected-$i', 'Bash', protectedCommand, why);
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isNull);
        expect(cli.responses.last, {
          'behavior': 'allow',
          'updatedInput': protectedCommand,
        });
      }
      // Explicit ask rules, user interaction and what a host is told to act
      // on remain the user's decisions, even beside an approvable check.
      for (final (i, why) in const [
        {
          'decision_reason_type': 'rule',
          'matched_ask_rule': {'toolName': 'Bash'},
        },
        {
          'decision_reason_type': 'safetyCheck',
          'classifier_approvable': true,
          'matched_ask_rule': {'toolName': 'Bash'},
        },
        {'requires_user_interaction': true},
        {'decision_reason_code': 'outside_reads_blocked'},
      ].indexed) {
        ask('r2-$i', 'Bash', command, why);
        await pumpEventQueue();
        expect(transcript.pendingInteraction, isA<ApprovalRequest>());
        kernel.answer(
          'r2-$i',
          const ApprovalAnswer(ApprovalDecision.allowOnce),
        );
      }
      // In Plan, what the classifier never weighed (auto mode not there for
      // the account, though the model has it) is approved as in Agent;
      // what it held back is the user's.
      kernel.mode.select('plan');
      ask('r2-plan', 'Bash', command, {
        'decision_reason_type': 'other',
        'decision_reason': 'This command requires approval',
      });
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses.last, {
        'behavior': 'allow',
        'updatedInput': command,
      });
      ask('r2-classified', 'Bash', command, {
        'decision_reason_type': 'classifier',
      });
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isA<ApprovalRequest>());
      kernel.answer(
        'r2-classified',
        const ApprovalAnswer(ApprovalDecision.allowOnce),
      );
      kernel.mode.select('agent');
      // The plan is put to the user, not asked about.
      ask('r3', 'ExitPlanMode', {'plan': '1. Do it'});
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses.last, {
        'behavior': 'deny',
        'message': ClaudeTranslator.planPresented,
      });

      // Don't ask: what it would ask about is refused; questions are
      // asked.
      kernel.permission.select('dontAsk');
      final answered = cli.responses.length;
      ask('r4', 'Bash', command);
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses, hasLength(answered + 1));
      expect(cli.responses.last['behavior'], 'deny');
      ask('r5', 'AskUserQuestion', question);
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isA<QuestionRequest>());
      kernel.answer('r5', const QuestionAnswer([], skipped: true));
      ask('r6', 'ExitPlanMode', {'plan': '1. Do it'});
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      expect(cli.responses.last['message'], ClaudeTranslator.planPresented);
      kernel.dispose();
    });

    test('full access picked with a card up answers what it approves, and '
        'leaves what it would ask all the same', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.permission.select('acceptEdits');
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      const command = {'command': 'npm test', 'description': 'Test'};
      void ask(String id, [Map<String, Object?> why = const {}]) => cli.push({
        'type': 'control_request',
        'request_id': id,
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'Bash',
          'input': command,
          ...why,
        },
      });
      ask('plain', {'decision_reason': 'This command requires approval'});
      ask('ruled', {
        'decision_reason_type': 'rule',
        'matched_ask_rule': {'toolName': 'Bash'},
      });
      await pumpEventQueue();
      expect(cli.responses, isEmpty);
      expect(transcript.pendingInteraction, isA<ApprovalRequest>());

      kernel.permission.select('bypassPermissions');
      await pumpEventQueue();
      expect(cli.responses, [
        {'behavior': 'allow', 'updatedInput': command},
      ]);
      expect(transcript.pendingInteraction?.id, 'ruled');
      kernel.answer('ruled', const ApprovalAnswer(ApprovalDecision.deny));
      await pumpEventQueue();
      expect(cli.responses.last['behavior'], 'deny');
      expect(transcript.pendingInteraction, isNull);
      kernel.dispose();
    });

    test('an MCP server\'s request for input is asked, in any mode', () async {
      final cli = FakeCli();
      final opened = <String>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => cli,
        openLink: (url) async {
          opened.add(url);
          return true;
        },
      );
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);
      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      void elicit(String id, Map<String, Object?> request) => cli.push({
        'type': 'control_request',
        'request_id': id,
        'request': {
          'subtype': 'elicitation',
          'mcp_server_name': 'github',
          ...request,
        },
      });

      for (final approval in ['bypassPermissions', 'dontAsk']) {
        kernel.permission.select(approval);
        elicit('e-$approval', {
          'message': 'Pick a repository',
          'requested_schema': {
            'type': 'object',
            'properties': {
              'repo': {
                'type': 'string',
                'title': 'Repository',
                'enum': ['a/one', 'b/two'],
              },
              'private': {'type': 'boolean', 'title': 'Private'},
              'count': {'type': 'integer', 'title': 'How many'},
            },
            'required': ['repo', 'count'],
          },
        });
        await pumpEventQueue();
        final asked = transcript.pendingInteraction! as QuestionRequest;
        expect(asked.title, 'github asks for input');
        expect(asked.questions.first.prompt, startsWith('Pick a repository'));
        expect(asked.questions.first.options.map((o) => o.label), [
          'a/one',
          'b/two',
        ]);
        expect(asked.questions[1].options.map((o) => o.label), [
          'Yes',
          'No',
          'Leave blank',
        ]);
        expect(asked.questions[2].allowOther, isTrue);
        kernel.answer(
          'e-$approval',
          const QuestionAnswer([
            ['b/two'],
            ['Leave blank'],
            ['3'],
          ]),
        );
        expect(transcript.pendingInteraction, isNull);
        expect(cli.responses.last, {
          'action': 'accept',
          'content': {'repo': 'b/two', 'count': 3},
        });
      }

      // Dismissed: cancelled.
      elicit('e2', {
        'message': 'Name?',
        'requested_schema': {
          'type': 'object',
          'properties': {
            'name': {'type': 'string'},
          },
        },
      });
      await pumpEventQueue();
      kernel.answer('e2', const QuestionAnswer([], skipped: true));
      expect(cli.responses.last, {'action': 'cancel'});

      // A link to visit: opened when allowed.
      elicit('e3', {
        'mode': 'url',
        'message': 'Authorize GitHub',
        'url': 'https://github.com/login/oauth?x=1',
        'elicitation_id': 'el-1',
      });
      await pumpEventQueue();
      final link = transcript.pendingInteraction! as ApprovalRequest;
      expect(link.title, 'github wants you to open a link');
      expect(link.reason, 'Authorize GitHub');
      expect(
        (link.preview! as TextPreview).text,
        'https://github.com/login/oauth?x=1',
      );
      kernel.answer('e3', const ApprovalAnswer(ApprovalDecision.allowOnce));
      expect(cli.responses.last, {'action': 'accept'});
      expect(opened, ['https://github.com/login/oauth?x=1']);
      elicit('e4', {'mode': 'url', 'message': 'Again', 'url': 'https://x'});
      await pumpEventQueue();
      kernel.answer('e4', const ApprovalAnswer(ApprovalDecision.deny));
      expect(cli.responses.last, {'action': 'decline'});
      expect(opened, hasLength(1));

      // Withdrawn by the CLI: no longer shown.
      elicit('e5', {'message': 'Sure?'});
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isA<QuestionRequest>());
      cli.push({'type': 'control_cancel_request', 'request_id': 'e5'});
      await pumpEventQueue();
      expect(transcript.pendingInteraction, isNull);
      kernel.dispose();
    });

    test('skills, MCP servers and tools switched off: given at start, and '
        'again whole as they change', () async {
      final changes = ChangeNotifier();
      var switches = const ExtensionSwitches(
        disabledSkills: {'review'},
        disabledServers: {'my.server'},
      );
      ExtensionSwitches.current = () => switches;
      ExtensionSwitches.changes = changes;
      addTearDown(() {
        ExtensionSwitches.current = () => ExtensionSwitches.none;
        ExtensionSwitches.changes = null;
      });
      final cli = FakeCli();
      final launches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (launch) async {
          launches.add(launch);
          return cli;
        },
      );
      kernel.prepare();
      await pumpEventQueue();
      final started = launches.single.settings;
      final allow = (started['permissions'] as Map)['allow'];
      expect((started['permissions'] as Map)['deny'], ['mcp__my_server']);
      expect(started['skillOverrides'], {'review': 'off'});
      expect(cli.requests('apply_flag_settings'), isEmpty);

      // One back on, a tool off: all of it sent (the rules it started with
      // kept), what is on now left out.
      switches = switches
          .withSkills(['review'], true)
          .withServer('my.server', true)
          .withTool('git', 'push', false);
      changes.notifyListeners();
      await pumpEventQueue();
      expect(cli.requests('apply_flag_settings').single['settings'], {
        'permissions': {
          'allow': allow,
          'deny': ['mcp__git__push'],
        },
        'skillOverrides': <String, String>{},
      });
      // The same again: nothing sent.
      changes.notifyListeners();
      await pumpEventQueue();
      expect(cli.requests('apply_flag_settings'), hasLength(1));
      kernel.dispose();
      changes.dispose();
    });

    test('Plan\'s commands are left to the classifier with the approvals '
        'that approve for the user', () async {
      final cli = FakeCli();
      final launches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p', settings: {'permission': 'auto'}),
        start: (launch) async {
          launches.add(launch);
          return cli;
        },
      );
      List<Object?> sent() => [
        for (final request in cli.requests('apply_flag_settings'))
          (request['settings'] as Map)['useAutoModeDuringPlan'],
      ];
      kernel.prepare();
      await pumpEventQueue();
      expect(launches.single.autoModeDuringPlan, isTrue);

      kernel.permission.select('default');
      kernel.permission.select('acceptEdits');
      kernel.permission.select('bypassPermissions');
      await pumpEventQueue();
      expect(sent(), [false, true]);
      // As when the CLI takes up another mode itself.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'permissionMode': 'dontAsk',
      });
      await pumpEventQueue();
      expect(sent(), [false, true, false]);
      kernel.dispose();
    });

    for (final mode in QueuedMessages.values) {
      test(
        'Retry after a failed launch leaves the queue usable ($mode, #1800)',
        () async {
          QueuedMessages.current = () => mode;
          addTearDown(
            () => QueuedMessages.current = () => QueuedMessages.fallback,
          );
          final cli = FakeCli();
          final launch = Completer<ClaudeCodeTransport>();
          var available = false;
          var starts = 0;
          final descriptor = KernelDescriptor(
            id: 'claude-code',
            label: 'Claude Code',
            icon: Icons.auto_awesome_rounded,
            description: '',
            create: (context) => ClaudeCodeKernel(
              MockKernels.claudeCode,
              context,
              start: (_) async {
                starts++;
                if (available) return cli;
                return launch.future;
              },
            ),
          );
          final session = ChatSession(
            kernel: descriptor,
            kernels: [descriptor],
            kernelContext: const KernelContext(cwd: 'ssh://dev/project'),
            historyCount: 0,
          );
          addTearDown(session.dispose);
          String send(String text) =>
              session.send(ComposerMessage(text: text))!;
          send('A');
          await pumpEventQueue();
          final b = send('B');
          final c = send('C');
          launch.completeError(const ClaudeUnavailable('Could not start'));
          await pumpEventQueue();
          expect(session.health.status, KernelHealthStatus.failed);
          expect(starts, 1);
          expect(
            [
              for (final (id, item) in session.queued)
                (id, item.text, item.held),
            ],
            [(b, 'B', true), (c, 'C', true)],
          );

          // Retry in the error banner starts the CLI without replaying B and C.
          available = true;
          session.restart();
          await pumpEventQueue();
          expect(session.health.status, KernelHealthStatus.ready);
          expect(cli.users, isEmpty);
          final d = send('D');
          await pumpEventQueue();
          final e = send('E');
          await pumpEventQueue();
          cli.push({'type': 'result', 'subtype': 'success', 'session_id': 's'});
          await pumpEventQueue();
          expect(cli.users.map((m) => m['uuid']), [d, e]);
          cli.push({
            'type': 'command_lifecycle',
            'state': 'started',
            'command_uuid': e,
          });
          await pumpEventQueue();
          expect(session.queued.map((m) => m.$1), [b, c]);

          expect(await session.cancelQueued(c), isTrue);
          final resumed = await session.setQueuedHeld(b, held: false);
          expect(resumed, isNotNull);
          await pumpEventQueue();
          if (mode == QueuedMessages.afterTurn) {
            expect(cli.users.map((m) => m['uuid']), [d, e]);
            cli.push({
              'type': 'result',
              'subtype': 'success',
              'session_id': 's',
            });
            await pumpEventQueue();
          }
          expect(cli.users.map((m) => m['uuid']), [d, e, resumed]);
        },
      );
    }

    test(
      'a prompt cancelled during initialization stays cancelled on exit',
      () async {
        final cli = _SilentCli();
        final (:kernel, :transcript, :events) = claude(cli);
        addTearDown(kernel.dispose);
        kernel
          ..send(const KernelTurn(id: 'a', text: 'first'))
          ..send(const KernelTurn(id: 'b', text: 'cancel this'))
          ..send(const KernelTurn(id: 'c', text: 'keep this'));
        await pumpEventQueue();
        expect(kernel.health.status, KernelHealthStatus.starting);
        expect(await kernel.cancelQueued('b'), isTrue);
        cli.push(ClaudeExit.message(1, 'Start failed'));
        await pumpEventQueue();

        expect(cli.users, isEmpty);
        expect(transcript.queued, isEmpty);
        expect(
          [
            for (final event in events.whereType<ItemRemoved>())
              if (event.hold != null) event.id,
          ],
          ['c'],
        );
      },
    );

    test(
      'a queued message sent now while the process starts is not lost',
      () async {
        final cli = FakeCli();
        final started = Completer<ClaudeCodeTransport>();
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(cwd: '/p'),
          start: (_) => started.future,
        );
        addTearDown(kernel.dispose);
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        kernel
          ..send(const KernelTurn(id: 'u1', text: 'first'))
          ..send(const KernelTurn(id: 'u2', text: 'second'));
        await pumpEventQueue();
        expect(kernel.health.status, KernelHealthStatus.starting);
        expect(transcript.queued.single.$1, 'u2');

        // The queue is already shown, even though the process is not ready.
        // Pressing twice must not send the message or interrupt twice.
        kernel
          ..sendQueuedNow('u2')
          ..sendQueuedNow('u2');
        started.complete(cli);
        await pumpEventQueue();

        expect(cli.users.map((message) => message['uuid']), ['u1', 'u2']);
        expect(cli.requests('interrupt'), hasLength(1));
        expect(transcript.activeTurn, isNull);
        cli.push({
          'type': 'command_lifecycle',
          'command_uuid': 'u2',
          'state': 'started',
        });
        await pumpEventQueue();
        expect(transcript.activeTurn, 'u2');
        expect(transcript.queued, isEmpty);
      },
    );

    test(
      'a queued message sent now while initialization waits is not lost',
      () async {
        final cli = _SilentCli();
        final (:kernel, :transcript, events: _) = claude(cli);
        addTearDown(kernel.dispose);
        kernel
          ..send(const KernelTurn(id: 'u1', text: 'first'))
          ..send(const KernelTurn(id: 'u2', text: 'second'));
        await pumpEventQueue();
        expect(kernel.health.status, KernelHealthStatus.starting);
        final initialize = cli.written.single;

        kernel.sendQueuedNow('u2');
        cli.push({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': initialize['request_id'],
            'response': FakeCli._initialize,
          },
        });
        await pumpEventQueue();

        expect(cli.users.map((message) => message['uuid']), ['u1', 'u2']);
        expect(cli.requests('interrupt'), hasLength(1));
        expect(transcript.activeTurn, isNull);
      },
    );

    test('messages sent while busy queue, start in turn, or are taken '
        'back', () async {
      final cli = FakeCli(
        answers: {
          'cancel_async_message': {'cancelled': true},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel
        ..send(const KernelTurn(id: 'u1', text: 'first'))
        ..send(const KernelTurn(id: 'u2', text: 'second'))
        ..send(const KernelTurn(id: 'u3', text: 'third'))
        ..send(const KernelTurn(id: 'u4', text: 'fourth'));
      await pumpEventQueue();
      // In afterTurn mode, queued prompts stay in the kernel until the running
      // turn completes cleanly so an error/429 cannot let them cut in line.
      expect(cli.users.map((m) => m['uuid']), ['u1']);
      expect(cli.users.map((m) => m['priority']), everyElement('later'));
      List<String> queued() => [for (final (id, _) in transcript.queued) id];
      // Waiting apart, not in the conversation yet.
      expect(queued(), ['u2', 'u3', 'u4']);
      expect(transcript.indexOf('u2'), isNull);
      cli.push({
        'type': 'assistant',
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'working on it'},
          ],
        },
      });
      await pumpEventQueue();

      // Not given the CLI yet: taken back locally.
      expect(await kernel.cancelQueued('u4'), isTrue);
      expect(cli.requests('cancel_async_message'), isEmpty);
      expect(queued(), ['u2', 'u3']);

      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(queued(), ['u3']);
      // Clean completion immediately starts the next queued prompt.
      expect(cli.users.map((m) => m['uuid']), ['u1', 'u2']);
      expect(cli.users.map((m) => m['priority']), everyElement('later'));
      // Taken up: after what the turn before it said while it waited.
      expect(transcript.indexOf('u2'), 2);
      expect(transcript.length, 3);
      expect(transcript.activeTurn, 'u2');

      expect(await kernel.cancelQueued('u3'), isTrue);
      expect(cli.requests('cancel_async_message'), isEmpty);
      expect(queued(), isEmpty);

      kernel
        ..cancel()
        ..cancel();
      await pumpEventQueue();
      expect(cli.requests('interrupt'), hasLength(1));
      expect(transcript.activeTurn, isNull);
      kernel.dispose();
    });

    test(
      '429 / rate-limit error holds queued prompts instead of cutting in line, '
      'and user can unhold them after resolving the interrupted turn (#1780)',
      () async {
        final cli = FakeCli(
          answers: {
            'cancel_async_message': {'cancelled': true},
          },
        );
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (context) =>
              ClaudeCodeKernel(descriptor, context, start: (_) async => cli),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: const KernelContext(cwd: '/p'),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        final a = session.send(const ComposerMessage(text: 'task A'))!;
        await pumpEventQueue();
        final b = session.send(const ComposerMessage(text: 'follow-up B'))!;
        final c = session.send(const ComposerMessage(text: 'follow-up C'))!;
        await pumpEventQueue();

        // While A is running in afterTurn mode, B and C are queued and never
        // written to the CLI prematurely.
        expect(cli.users.map((m) => m['uuid']), [a]);
        expect(
          [for (final (id, item) in session.queued) (id, item.text, item.held)],
          [(b, 'follow-up B', false), (c, 'follow-up C', false)],
        );

        // Turn A hits 429 / rate limit (Claude Code reports subtype: success
        // with is_error: true).
        cli
          ..push({
            'type': 'assistant',
            'error': 'rate_limit',
            'message': {
              'id': 'err-1',
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'API Error: 429 Too Many Requests'},
              ],
            },
          })
          ..push({
            'type': 'result',
            'subtype': 'success',
            'is_error': true,
            'result': 'API Error: 429 Too Many Requests',
          });
        await pumpEventQueue();

        // B and C must NOT auto-run; both transition to held so the user can
        // inspect/retry turn A first.
        expect(session.isStreaming, isFalse);
        expect(session.lastTurnInterrupted, isTrue);
        expect(cli.users.map((m) => m['uuid']), [a]);
        expect(
          [for (final (id, item) in session.queued) (id, item.text, item.held)],
          [(b, 'follow-up B', true), (c, 'follow-up C', true)],
        );

        // User retries / resolves turn A; held B and C stay on hold.
        final retry = session.send(const ComposerMessage(text: 'continue A'))!;
        await pumpEventQueue();
        expect(cli.users.map((m) => m['uuid']), [a, retry]);
        cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
        await pumpEventQueue();
        expect(session.isStreaming, isFalse);
        expect(cli.users.map((m) => m['uuid']), [a, retry]);
        expect(
          [for (final (id, item) in session.queued) (id, item.text, item.held)],
          [(b, 'follow-up B', true), (c, 'follow-up C', true)],
        );

        // User unholds B while idle -> B runs immediately; unholding C while B
        // runs queues C and auto-runs it once B completes cleanly.
        final resumedB = await session.setQueuedHeld(b, held: false);
        expect(resumedB, isNotNull);
        await pumpEventQueue();
        expect(session.isStreaming, isTrue);
        expect(cli.users.map((m) => m['uuid']), [a, retry, resumedB]);

        final resumedC = await session.setQueuedHeld(c, held: false);
        expect(resumedC, isNotNull);
        await pumpEventQueue();
        expect(cli.users.map((m) => m['uuid']), [a, retry, resumedB]);
        expect(session.queued.single.$1, resumedC);
        expect(session.queued.single.$2.held, isFalse);

        cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
        await pumpEventQueue();
        expect(cli.users.map((m) => m['uuid']), [a, retry, resumedB, resumedC]);
        expect(session.queued, isEmpty);
      },
    );

    test('error_during_execution and unexpected mid-turn exit hold queued prompts '
        'in both afterTurn and duringTurn modes (#1780)', () async {
      for (final mode in QueuedMessages.values) {
        QueuedMessages.current = () => mode;
        addTearDown(
          () => QueuedMessages.current = () => QueuedMessages.fallback,
        );
        final cli = FakeCli(
          answers: {
            'cancel_async_message': {'cancelled': true},
          },
        );
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (context) =>
              ClaudeCodeKernel(descriptor, context, start: (_) async => cli),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: const KernelContext(cwd: '/p'),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        session.send(const ComposerMessage(text: 'turn 1'));
        await pumpEventQueue();
        final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
        final q2 = session.send(const ComposerMessage(text: 'queued 2'))!;
        await pumpEventQueue();

        cli.push({
          'type': 'result',
          'subtype': 'error_during_execution',
          'is_error': true,
          'result': 'Overloaded',
        });
        await pumpEventQueue();

        expect(session.isStreaming, isFalse);
        expect(
          [for (final (id, item) in session.queued) (id, item.text, item.held)],
          [(q1, 'queued 1', true), (q2, 'queued 2', true)],
        );
      }

      // Unexpected process exit mid-turn while ready also holds queued prompts.
      final cli = FakeCli();
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) =>
            ClaudeCodeKernel(descriptor, context, start: (_) async => cli),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/p'),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      session.send(const ComposerMessage(text: 'turn 1'));
      await pumpEventQueue();
      final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
      await pumpEventQueue();

      cli.push(ClaudeExit.message(1, 'process crashed'));
      await pumpEventQueue();

      expect(session.isStreaming, isFalse);
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(q1, 'queued 1', true)],
      );
    });

    test('ChatSession holds live queued prompts when a non-Claude kernel ends a '
        'turn abnormally, while explicit stop() leaves user stop behavior intact (#1780)', () async {
      final kernel = _FakeQueueKernel();
      final descriptor = KernelDescriptor(
        id: 'fake-queue',
        label: 'Fake Queue',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => kernel,
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      final t1 = session.send(const ComposerMessage(text: 'turn 1'))!;
      final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
      await pumpEventQueue();
      expect(
        [for (final (id, item) in session.queued) (id, item.held)],
        [(q1, false)],
      );

      // Abnormal TurnEnded(interrupted: true) without explicit stop() holds q1.
      kernel.finishTurn(t1, interrupted: true);
      await pumpEventQueue();
      expect(
        [for (final (id, item) in session.queued) (id, item.held)],
        [(q1, true)],
      );

      // Explicit stop() does NOT auto-hold live queued prompts.
      final t2 = session.send(const ComposerMessage(text: 'turn 2'))!;
      final q2 = session.send(const ComposerMessage(text: 'queued 2'))!;
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      session.stop();
      await pumpEventQueue();
      expect(kernel.cancelled, contains(t2));
      expect(session.queued.firstWhere((e) => e.$1 == q2).$2.held, isFalse);
    });

    test(
      'duringTurn error hold deduplicates cancel_async_message and serializes '
      'immediate retry behind all pending cancellations (#1780)',
      () async {
        QueuedMessages.current = () => QueuedMessages.duringTurn;
        addTearDown(
          () => QueuedMessages.current = () => QueuedMessages.fallback,
        );
        final cli = _StatefulCancelCli();
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (context) =>
              ClaudeCodeKernel(descriptor, context, start: (_) async => cli),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: const KernelContext(cwd: '/p'),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        final a = session.send(const ComposerMessage(text: 'turn A'))!;
        await pumpEventQueue();
        final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
        final q2 = session.send(const ComposerMessage(text: 'queued 2'))!;
        await pumpEventQueue();
        expect(cli.users.map((m) => m['uuid']), [a, q1, q2]);

        // Turn A fails with 429; both cancel_async_message RPCs must be
        // dispatched upfront and remain pending until completed.
        cli.push({
          'type': 'result',
          'subtype': 'success',
          'is_error': true,
          'result': 'API Error: 429 Too Many Requests',
        });
        await pumpEventQueue();
        expect(cli.cancelRequests, [q1, q2]);

        // Concurrent setQueuedHeld on q1 must await the existing cancellation
        // instead of issuing a duplicate cancel_async_message or dropping q1.
        final concurrentHold = session.setQueuedHeld(q1, held: true);
        // Immediate retry must wait until both error-hold cancellations finish.
        final retry = session.send(const ComposerMessage(text: 'retry A'))!;
        await pumpEventQueue();
        expect(cli.cancelRequests, [q1, q2]);
        expect(cli.users.map((m) => m['uuid']), [a, q1, q2]);

        cli.completeCancel(q1);
        await pumpEventQueue();
        // Still waiting for q2 before writing retry.
        expect(cli.users.map((m) => m['uuid']), [a, q1, q2]);

        cli.completeCancel(q2);
        await pumpEventQueue();
        expect(await concurrentHold, q1);
        expect(cli.cancelRequests, [q1, q2]);
        expect(cli.users.map((m) => m['uuid']), [a, q1, q2, retry]);
        expect(
          [for (final (id, item) in session.queued) (id, item.text, item.held)],
          [(q1, 'queued 1', true), (q2, 'queued 2', true)],
        );
      },
    );

    test('explicit stop() in afterTurn mode moves queued prompts to held instead '
        'of stranding them or blocking release() (#1780)', () async {
      final cli = FakeCli();
      late ClaudeCodeKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => kernel = ClaudeCodeKernel(
          descriptor,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/p'),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      final t1 = session.send(const ComposerMessage(text: 'turn 1'))!;
      await pumpEventQueue();
      final q1 = session.send(const ComposerMessage(text: 'queued 1'))!;
      final q2 = session.send(const ComposerMessage(text: 'queued 2'))!;
      await pumpEventQueue();
      expect(cli.users.map((m) => m['uuid']), [t1]);

      session.stop();
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
      expect(cli.requests('interrupt'), hasLength(1));
      expect(cli.users.map((m) => m['uuid']), [t1]);
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(q1, 'queued 1', true), (q2, 'queued 2', true)],
      );

      // No live queued items remain stranded, so release() closes the process.
      kernel.release();
      expect(cli.closed, isTrue);

      // Sending a new prompt runs cleanly while q1/q2 stay held.
      cli.closed = false;
      final t2 = session.send(const ComposerMessage(text: 'fresh turn'))!;
      await pumpEventQueue();
      expect(cli.users.map((m) => m['uuid']), [t1, t2]);
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(
        [for (final (id, item) in session.queued) (id, item.text, item.held)],
        [(q1, 'queued 1', true), (q2, 'queued 2', true)],
      );

      // Unholding q1 runs it afterward.
      final resumed = await session.setQueuedHeld(q1, held: false);
      expect(resumed, isNotNull);
      await pumpEventQueue();
      expect(cli.users.map((m) => m['uuid']), [t1, t2, resumed]);
    });

    test(
      'messages sent while busy join the turn running when set to',
      () async {
        QueuedMessages.current = () => QueuedMessages.duringTurn;
        addTearDown(
          () => QueuedMessages.current = () => QueuedMessages.fallback,
        );
        final cli = FakeCli();
        final (:kernel, transcript: _, events: _) = claude(cli);
        kernel
          ..send(const KernelTurn(id: 'u1', text: 'first'))
          ..send(const KernelTurn(id: 'u2', text: 'second'));
        await pumpEventQueue();
        expect(cli.users.map((m) => m['priority']), ['next', 'next']);
        kernel.dispose();
      },
    );

    test('a queued message sent now goes before those queued ahead of it, '
        'the turn running stopped for it', () async {
      final cli = FakeCli(
        answers: {
          'cancel_async_message': {'cancelled': true},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel
        ..send(const KernelTurn(id: 'u1', text: 'first'))
        ..send(const KernelTurn(id: 'u2', text: 'second'))
        ..send(const KernelTurn(id: 'u3', text: 'third'));
      await pumpEventQueue();

      // The next anyway, the one after it held: only the turn running is
      // stopped, and it is taken up alone.
      kernel.sendQueuedNow('u2');
      await pumpEventQueue();
      expect(cli.requests('interrupt'), hasLength(1));
      expect(cli.requests('cancel_async_message'), isEmpty);
      expect(cli.users.map((m) => m['uuid']), ['u1', 'u2']);

      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': 'u2',
        'state': 'started',
      });
      await pumpEventQueue();
      // In afterTurn mode u3 stays held in the kernel until u2 completes.
      expect(cli.users.map((m) => m['uuid']), ['u1', 'u2']);
      kernel.send(const KernelTurn(id: 'u4', text: 'fourth'));
      await pumpEventQueue();
      kernel.sendQueuedNow('u4');
      await pumpEventQueue();
      expect(cli.requests('cancel_async_message'), isEmpty);
      // Sent ahead of u3, the turn stopped for it, u3 still held locally.
      List<Object?> contents() => [
        for (final m in cli.users.skip(2)) (m['message'] as Map)['content'],
      ];
      expect(contents(), [
        [
          {'type': 'text', 'text': 'fourth'},
        ],
      ]);
      expect(cli.requests('interrupt'), hasLength(2));
      expect(
        [for (final (_, item) in transcript.queued) item.text],
        ['fourth', 'third'],
      );

      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': cli.users.last['uuid'],
        'state': 'started',
      });
      await pumpEventQueue();
      expect([for (final (_, item) in transcript.queued) item.text], ['third']);
      // Clean completion of u4 starts u3.
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(contents(), [
        [
          {'type': 'text', 'text': 'fourth'},
        ],
        [
          {'type': 'text', 'text': 'third'},
        ],
      ]);
      expect(transcript.queued, isEmpty);
      kernel.dispose();
    });

    test('a queued message moved among those held here is reordered there, '
        'the CLI left as it is', () async {
      final cli = FakeCli(
        answers: {
          'cancel_async_message': {'cancelled': true},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel
        ..send(const KernelTurn(id: 'u1', text: 'first'))
        ..send(const KernelTurn(id: 'u2', text: 'second'))
        ..send(const KernelTurn(id: 'u3', text: 'third'))
        ..send(const KernelTurn(id: 'u4', text: 'fourth'));
      await pumpEventQueue();
      expect(cli.users.map((m) => m['uuid']), ['u1']);
      List<String> queued() => [for (final (id, _) in transcript.queued) id];
      expect(queued(), ['u2', 'u3', 'u4']);

      kernel.moveQueued('u4', 1);
      await pumpEventQueue();
      expect(queued(), ['u2', 'u4', 'u3']);
      // Nothing taken back or sent again: it waits here either way.
      expect(cli.requests('cancel_async_message'), isEmpty);
      expect(cli.requests('interrupt'), isEmpty);
      expect(cli.users.map((m) => m['uuid']), ['u1']);
      kernel.dispose();
    });

    test('a queued message moved before the one given the CLI is sent '
        'before it, the turn running not stopped', () async {
      QueuedMessages.current = () => QueuedMessages.duringTurn;
      addTearDown(() => QueuedMessages.current = () => QueuedMessages.fallback);
      final cli = FakeCli(
        answers: {
          'cancel_async_message': {'cancelled': true},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel
        ..send(const KernelTurn(id: 'u1', text: 'first'))
        ..send(const KernelTurn(id: 'u2', text: 'second'))
        ..send(const KernelTurn(id: 'u3', text: 'third'))
        ..send(const KernelTurn(id: 'u4', text: 'fourth'));
      await pumpEventQueue();

      kernel.moveQueued('u4', 0);
      await pumpEventQueue();
      // Those given the CLI are taken back and resent in the new order.
      expect(
        cli.requests('cancel_async_message').map((r) => r['message_uuid']),
        ['u4', 'u2', 'u3'],
      );
      expect(cli.requests('interrupt'), isEmpty);
      expect(
        [for (final m in cli.users.skip(4)) (m['message'] as Map)['content']],
        [
          [
            {'type': 'text', 'text': 'fourth'},
          ],
          [
            {'type': 'text', 'text': 'second'},
          ],
          [
            {'type': 'text', 'text': 'third'},
          ],
        ],
      );
      expect(
        [for (final (_, item) in transcript.queued) item.text],
        ['fourth', 'second', 'third'],
      );
      kernel.dispose();
    });

    test('a queued message sent now with a task in the background does not '
        'interrupt, which would end the task too: the CLI takes it up '
        'next', () async {
      final cli = FakeCli(
        answers: {
          'cancel_async_message': {'cancelled': true},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await pumpEventQueue();
      cli.push({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'a1',
        'task_type': 'local_agent',
        'description': 'Watch',
        'is_backgrounded': true,
      });
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await pumpEventQueue();

      kernel.sendQueuedNow('u2');
      await pumpEventQueue();
      expect(cli.requests('interrupt'), isEmpty);
      expect(cli.requests('cancel_async_message'), isEmpty);
      final resent = cli.users.last;
      expect(resent['priority'], 'now');
      expect((resent['message'] as Map)['content'], [
        {'type': 'text', 'text': 'second'},
      ]);
      expect(
        [for (final (_, item) in transcript.queued) item.text],
        ['second'],
      );
      kernel.dispose();
    });

    test('with a task in the background, a CLI that sends a queued message '
        'now itself is asked to, the message left where it is', () async {
      QueuedMessages.current = () => QueuedMessages.duringTurn;
      addTearDown(() => QueuedMessages.current = () => QueuedMessages.fallback);
      final cli = FakeCli(
        answers: {
          'interrupt': {'still_queued': <String>[], 'send_now': 'delivering'},
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await pumpEventQueue();
      cli
        ..push({
          'type': 'system',
          'subtype': 'init',
          'session_id': 's1',
          'capabilities': ['interrupt_send_now_v1'],
        })
        ..push({
          'type': 'system',
          'subtype': 'task_started',
          'task_id': 'a1',
          'task_type': 'local_bash',
          'description': 'Serve',
          'is_backgrounded': true,
        });
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await pumpEventQueue();
      final sent = cli.users.length;

      kernel.sendQueuedNow('u2');
      await pumpEventQueue();
      expect(cli.requests('interrupt'), [
        {'subtype': 'interrupt', 'send_now': true, 'message_uuid': 'u2'},
      ]);
      expect(cli.requests('cancel_async_message'), isEmpty);
      expect(cli.users, hasLength(sent));
      expect(transcript.activeTurn, 'u1');
      expect(
        [for (final (_, item) in transcript.queued) item.text],
        ['second'],
      );
      kernel.dispose();
    });

    test('interruptStopsBackgroundTasks follows interrupt_spares_background_v1 '
        'from initialize/init and preserves background subagent permissions '
        'when the main turn is cancelled', () async {
      final cli = FakeCli(
        answers: {
          'initialize': {
            ...FakeCli._initialize,
            'capabilities': [
              'interrupt_send_now_v1',
              'interrupt_spares_background_v1',
            ],
          },
        },
      );
      final (:kernel, :transcript, :events) = claude(cli);
      // Before starting, conservative default assumes interrupt stops them.
      expect(kernel.interruptStopsBackgroundTasks, isTrue);

      kernel.send(const KernelTurn(id: 'u1', text: 'go'));
      await pumpEventQueue();
      expect(kernel.interruptStopsBackgroundTasks, isFalse);

      // Push a background subagent permission and a main-turn permission.
      cli
        ..push({
          'type': 'control_request',
          'request_id': 'perm-sub',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Edit',
            'tool_use_id': 't-sub',
            'agent_id': 'a1',
            'input': {'file_path': 'a.txt'},
          },
        })
        ..push({
          'type': 'control_request',
          'request_id': 'perm-main',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'tool_use_id': 't-main',
            'input': {'command': 'ls'},
          },
        });
      await pumpEventQueue();

      kernel.cancel();
      await pumpEventQueue();

      final resolvedIds = [
        for (final event in events)
          if (event is InteractionResolved) event.requestId,
      ];
      expect(resolvedIds, contains('perm-main'));
      expect(resolvedIds, isNot(contains('perm-sub')));

      // The preserved background subagent permission can still be answered.
      kernel.answer(
        'perm-sub',
        const ApprovalAnswer(ApprovalDecision.allowOnce),
      );
      await pumpEventQueue();
      expect(
        cli.written.any(
          (m) =>
              m['type'] == 'control_response' &&
              (m['response'] as Map)['request_id'] == 'perm-sub',
        ),
        isTrue,
      );
      kernel.dispose();
    });

    test('a turn stopped as soon as sent stays stopped; the CLI\'s notes of '
        'the interruption do not show', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      Map<String, Object?> interruption(String uuid) => {
        'type': 'user',
        'uuid': uuid,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '[Request interrupted by user]'},
          ],
        },
      };

      kernel.send(const KernelTurn(id: 'u1', text: 'look at my code'));
      await pumpEventQueue();
      kernel.cancel();
      expect(transcript.activeTurn, isNull);
      // The CLI takes it up after all (the interrupt came first).
      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': 'u1',
        'state': 'started',
      });
      await pumpEventQueue();
      expect(transcript.activeTurn, isNull);
      kernel.cancel();
      await pumpEventQueue();
      expect(cli.requests('interrupt'), hasLength(1));

      cli
        ..push(interruption('i1'))
        ..push(interruption('i2'));
      await pumpEventQueue();
      expect(transcript.length, 1);
      expect(transcript.itemAt(0), isA<UserMessageItem>());
      kernel.dispose();
    });

    test('a stopped turn\'s calls left unanswered show as failed, but a '
        'subagent in the background and its calls go on', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      Map<String, Object?> call(
        String id,
        String name,
        Map<String, Object?> input, {
        String? parent,
      }) => {
        'type': 'assistant',
        'uuid': 'm-$id',
        'parent_tool_use_id': parent,
        'message': {
          'id': 'msg-$id',
          'role': 'assistant',
          'content': [
            {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
          ],
        },
      };

      kernel.send(const KernelTurn(id: 'u1', text: 'look at my code'));
      await pumpEventQueue();
      cli
        ..push(call('a1', 'Agent', {'description': 'Look', 'prompt': 'look'}))
        ..push(call('r1', 'Read', {'file_path': '/a.dart'}, parent: 'a1'))
        ..push(
          call('a2', 'Agent', {
            'description': 'Watch',
            'prompt': 'watch',
            'run_in_background': true,
          }),
        )
        ..push(call('r2', 'Read', {'file_path': '/b.dart'}, parent: 'a2'))
        ..push(call('b1', 'Bash', {'command': 'sleep 9'}));
      await pumpEventQueue();
      final before = [...transcript.liveItems.map((e) => e.$2)];
      expect(
        before.whereType<AgentItem>().map((a) => a.status),
        everyElement(CommandStatus.running),
      );

      kernel.cancel();
      final items = {for (final (id, item) in transcript.liveItems) id: item};
      final look = items['a1']! as AgentItem;
      expect(look.status, CommandStatus.failed);
      expect((look.children.single as ToolCallItem).status, ToolStatus.failed);
      expect((items['b1']! as TerminalItem).status, CommandStatus.failed);
      final watch = items['a2']! as AgentItem;
      expect(watch.status, CommandStatus.running);
      expect(
        (watch.children.single as ToolCallItem).status,
        ToolStatus.running,
      );
      kernel.dispose();
    });

    test('a turn the CLI takes up of its own (a background command done) '
        'shows as under way, and stops', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      Map<String, Object?> requesting(String uuid) => {
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': uuid,
      };
      const result = {
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      };
      Future<void> notified(String id) async {
        cli
          ..push({
            'type': 'user',
            'uuid': 'n$id',
            'isReplay': true,
            'origin': {'kind': 'task-notification'},
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content':
                  '<task-notification>\n<task-id>b1</task-id>\n'
                  '<status>completed</status>\n</task-notification>',
            },
          })
          ..push(requesting('s$id'));
        await pumpEventQueue();
      }

      kernel.send(const KernelTurn(id: 'u1', text: 'run the tests'));
      await pumpEventQueue();
      cli
        ..push(requesting('s1'))
        ..push(result);
      await pumpEventQueue();
      expect(transcript.activeTurn, isNull);

      await notified('2');
      expect(transcript.activeTurn, 's2');
      // A message meanwhile waits its turn, then starts on clean completion.
      kernel.send(const KernelTurn(id: 'u2', text: 'and lint'));
      expect(transcript.queued.single.$1, 'u2');
      cli.push(result);
      await pumpEventQueue();
      expect(transcript.activeTurn, 'u2');
      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': 'u2',
        'state': 'started',
      });
      await pumpEventQueue();
      expect(transcript.activeTurn, 'u2');
      cli
        ..push(requesting('s3'))
        ..push(result);
      await pumpEventQueue();
      expect(transcript.activeTurn, isNull);

      await notified('4');
      expect(transcript.activeTurn, 's4');
      kernel.cancel();
      await pumpEventQueue();
      expect(cli.requests('interrupt'), hasLength(1));
      expect(transcript.activeTurn, isNull);
      kernel.dispose();
    });

    test('out of view, a process with work in the background is kept until '
        'it is done; its tasks end with it', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      const result = {
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      };
      Future<void> backgrounded(String turn, String task) async {
        kernel.send(KernelTurn(id: turn, text: 'run the tests'));
        await pumpEventQueue();
        cli
          ..push({
            'type': 'system',
            'subtype': 'task_started',
            'task_id': task,
            'task_type': 'local_bash',
            'description': 'Run the tests',
            'is_backgrounded': true,
          })
          ..push(result);
        await pumpEventQueue();
      }

      await backgrounded('u1', 'b1');
      expect(transcript.activeTurn, isNull);
      kernel.release();
      expect(cli.closed, isFalse, reason: 'the agent awaits its notice');
      cli.push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'b1',
        'status': 'completed',
      });
      await pumpEventQueue();
      kernel.release();
      expect(cli.closed, isTrue);

      // A process that exits takes its tasks along: they hold nothing up.
      cli.closed = false;
      await backgrounded('u2', 'b2');
      cli.push(ClaudeExit.message(0, ''));
      await pumpEventQueue();
      expect(
        transcript.tasks.last,
        isA<KernelTask>()
            .having((t) => t.id, 'id', 'b2')
            .having((t) => t.status, 'status', CommandStatus.failed),
      );
      cli.closed = false;
      kernel.send(const KernelTurn(id: 'u3', text: 'again'));
      await pumpEventQueue();
      cli.push(result);
      await pumpEventQueue();
      kernel.release();
      expect(cli.closed, isTrue);
      kernel.dispose();
    });

    test('restarting clears running background tasks so release can close the '
        'new process (#1792)', () async {
      final clis = <FakeCli>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async {
          final next = FakeCli();
          clis.add(next);
          return next;
        },
      );
      addTearDown(kernel.dispose);
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);

      kernel.send(const KernelTurn(id: 'u1', text: 'start server'));
      await pumpEventQueue();
      expect(clis, hasLength(1));
      clis.first
        ..push({
          'type': 'system',
          'subtype': 'task_started',
          'task_id': 'bg-1',
          'task_type': 'local_bash',
          'description': 'Run dev server',
          'is_backgrounded': true,
        })
        ..push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(transcript.activeTurn, isNull);
      expect(
        transcript.tasks.single,
        isA<KernelTask>()
            .having((t) => t.id, 'id', 'bg-1')
            .having((t) => t.status, 'status', CommandStatus.running),
      );

      // Background task keeps the old process alive on release().
      kernel.release();
      expect(clis.first.closed, isFalse);

      // Restarting tears down the old process and must end stale tasks.
      kernel.restart();
      await pumpEventQueue();
      expect(clis, hasLength(2));
      expect(clis.first.closed, isTrue);
      expect(
        transcript.tasks.single,
        isA<KernelTask>()
            .having((t) => t.id, 'id', 'bg-1')
            .having((t) => t.status, 'status', CommandStatus.failed),
      );

      // With stale background tasks cleared, release() closes the new process.
      kernel.release();
      expect(clis.last.closed, isTrue);
    });

    test('out of view, a process with jobs scheduled is kept until they are '
        'deleted, a loop\'s round until it comes (#994)', () async {
      final cli = FakeCli();
      final (:kernel, transcript: _, events: _) = claude(cli);
      const result = {
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      };
      Future<void> called(
        String turn,
        String call,
        String tool,
        Map<String, Object?> input, {
        Map<String, Object?>? answered,
      }) async {
        kernel.send(KernelTurn(id: turn, text: 'schedule it'));
        await pumpEventQueue();
        cli
          ..push({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-$call',
              'role': 'assistant',
              'content': [
                {'type': 'tool_use', 'id': call, 'name': tool, 'input': input},
              ],
            },
          })
          ..push({
            'type': 'user',
            'parent_tool_use_id': null,
            'message': {
              'role': 'user',
              'content': [
                {'type': 'tool_result', 'tool_use_id': call, 'content': 'ok'},
              ],
            },
            'tool_use_result': ?answered,
          })
          ..push(result);
        await pumpEventQueue();
      }

      await called(
        'u1',
        'toolu_1',
        'CronCreate',
        {'cron': '0 23 * * *', 'prompt': 'report', 'recurring': false},
        answered: {'id': 'job1'},
      );
      kernel.release();
      expect(cli.closed, isFalse, reason: 'its job comes at 23:00');
      await called('u2', 'toolu_2', 'CronDelete', {'id': 'job1'});
      kernel.release();
      expect(cli.closed, isTrue);

      cli.closed = false;
      await called('u3', 'toolu_3', 'ScheduleWakeup', {
        'delaySeconds': 1200,
        'prompt': '/loop check',
      });
      kernel.release();
      expect(cli.closed, isFalse, reason: 'the next round is to come');
      // The round comes: a prompt of the CLI's own.
      cli
        ..push({'type': 'system', 'subtype': 'status', 'status': 'requesting'})
        ..push(result);
      await pumpEventQueue();
      kernel.release();
      expect(cli.closed, isTrue);
      kernel.dispose();
    });

    test('release(force: true) tears down immediately while busy, with '
        'background tasks, scheduled jobs, or in-flight launch, and clears '
        'scheduled jobs for subsequent graceful release', () async {
      final clis = <FakeCli>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async {
          final next = FakeCli();
          clis.add(next);
          return next;
        },
      );
      addTearDown(kernel.dispose);
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);

      // Start a turn, register a background task AND a scheduled job, and keep
      // the turn active (no `result` pushed yet).
      kernel.send(const KernelTurn(id: 'u1', text: 'do work'));
      await pumpEventQueue();
      final cli = clis.single;
      cli
        ..push({
          'type': 'system',
          'subtype': 'task_started',
          'task_id': 'bg-force-1',
          'task_type': 'local_bash',
          'description': 'Long server',
          'is_backgrounded': true,
        })
        ..push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-cron',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_cron',
                'name': 'CronCreate',
                'input': {
                  'cron': '0 23 * * *',
                  'prompt': 'ping',
                  'recurring': false,
                },
              },
            ],
          },
        })
        ..push({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'toolu_cron',
                'content': 'ok',
              },
            ],
          },
          'tool_use_result': {'id': 'job-force-1'},
        });
      await pumpEventQueue();

      // Graceful release defers because turn, background task, and cron are active.
      kernel.release();
      expect(cli.closed, isFalse);

      // Forced release tears down immediately despite busy turn/tasks/cron.
      kernel.release(force: true);
      await pumpEventQueue();
      expect(cli.closed, isTrue);
      expect(transcript.activeTurn, isNull);
      expect(kernel.health.status, KernelHealthStatus.idle);
      expect(
        transcript.tasks.single,
        isA<KernelTask>()
            .having((t) => t.id, 'id', 'bg-force-1')
            .having((t) => t.status, 'status', CommandStatus.failed),
      );

      // Restarting on a new turn after force release must NOT be pinned alive
      // by stale CronCreate state: graceful release tears down immediately.
      kernel.send(const KernelTurn(id: 'u2', text: 'fresh turn'));
      await pumpEventQueue();
      expect(clis, hasLength(2));
      clis.last.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      kernel.release();
      expect(clis.last.closed, isTrue);

      // In-flight launch cancelled by release(force: true): late transport is
      // immediately closed and never leaves the kernel in `failed` health.
      final launchGate = Completer<ClaudeCodeTransport>();
      final launchingKernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) => launchGate.future,
      );
      addTearDown(launchingKernel.dispose);

      launchingKernel.send(const KernelTurn(id: 'u-start', text: 'boot'));
      await pumpEventQueue();
      launchingKernel.release(force: true);
      expect(launchingKernel.health.status, KernelHealthStatus.idle);

      final lateCli = FakeCli();
      launchGate.complete(lateCli);
      await pumpEventQueue();
      expect(lateCli.closed, isTrue);
      expect(launchingKernel.health.status, KernelHealthStatus.idle);
    });

    test('release(force: true) drains duringTurn and pendingWrites queued '
        'prompts so _busy clears and later graceful release works', () async {
      // Case A: prompt already written to old CLI in duringTurn queue.
      final clis = <FakeCli>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async {
          final next = FakeCli();
          clis.add(next);
          return next;
        },
      );
      addTearDown(kernel.dispose);
      final events = <KernelEvent>[];
      kernel.events.listen(events.add);

      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await pumpEventQueue();
      // Queue a follow-up while u1 is active (written to CLI).
      kernel.send(const KernelTurn(id: 'u2', text: 'queued during turn'));
      await pumpEventQueue();

      kernel.release(force: true);
      await pumpEventQueue();
      expect(clis.first.closed, isTrue);
      expect(
        events.whereType<ItemRemoved>().any(
          (e) => e.id == 'u2' && e.hold != null,
        ),
        isTrue,
      );

      // Next turn finishes cleanly and graceful release MUST succeed (proving
      // `_queued` was emptied and `_busy` is false).
      kernel.send(const KernelTurn(id: 'u3', text: 'after force'));
      await pumpEventQueue();
      expect(clis, hasLength(2));
      clis.last.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      kernel.release();
      expect(clis.last.closed, isTrue);

      // Case B: prompts still in `_pendingWrites` while launch is in flight.
      final gate = Completer<ClaudeCodeTransport>();
      final pendingClis = <FakeCli>[];
      final pendingKernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async {
          if (pendingClis.isEmpty) {
            final first = await gate.future;
            pendingClis.add(first as FakeCli);
            return first;
          }
          final next = FakeCli();
          pendingClis.add(next);
          return next;
        },
      );
      addTearDown(pendingKernel.dispose);
      final pendingEvents = <KernelEvent>[];
      pendingKernel.events.listen(pendingEvents.add);

      pendingKernel.send(const KernelTurn(id: 'p1', text: 'boot turn'));
      pendingKernel.send(const KernelTurn(id: 'p2', text: 'queued pending'));
      await pumpEventQueue();

      pendingKernel.release(force: true);
      await pumpEventQueue();
      expect(
        pendingEvents.whereType<ItemRemoved>().any(
          (e) => e.id == 'p2' && e.hold != null,
        ),
        isTrue,
      );
      final lateCli = FakeCli();
      gate.complete(lateCli);
      await pumpEventQueue();
      expect(lateCli.closed, isTrue);

      // Follow-up turn starts a fresh CLI and graceful release works cleanly.
      pendingKernel.send(const KernelTurn(id: 'p3', text: 'fresh'));
      await pumpEventQueue();
      expect(pendingClis, hasLength(2));
      pendingClis.last.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      pendingKernel.release();
      expect(pendingClis.last.closed, isTrue);
    });

    test('deferred release triggers when turn ends even without '
        'session_state_changed idle event', () async {
      final cli = FakeCli();
      final (:kernel, transcript: _, events: _) = claude(cli);
      addTearDown(kernel.dispose);

      kernel.send(const KernelTurn(id: 'u1', text: 'work'));
      await pumpEventQueue();
      // Busy turn -> graceful release sets _releaseWanted and waits.
      kernel.release();
      expect(cli.closed, isFalse);

      // Turn ends via `result` without any `session_state_changed: idle`.
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(cli.closed, isTrue);
    });

    test(
      'renamed in the CLI (/rename): told; the names sent, not (#171)',
      () async {
        final cli = FakeCli();
        final (:kernel, transcript: _, :events) = claude(cli);
        Future<void> titled(String title) async {
          cli.push({
            'type': 'system',
            'subtype': 'session_title_changed',
            'title': title,
          });
          await pumpEventQueue();
        }

        kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();
        kernel
          ..rename('First')
          ..rename('Second');
        await pumpEventQueue();
        expect(cli.requests('rename_session'), hasLength(2));
        await titled('First');
        await titled('Second');
        await titled(' Mine ');
        cli.push({
          'type': 'system',
          'subtype': 'session_title_changed',
          'title': 'Auto title',
          'automatic': true,
        });
        await pumpEventQueue();
        expect(
          [
            for (final event in events)
              if (event is SessionRenamed) (event.title, event.automatic),
          ],
          [('Mine', false), ('Auto title', true)],
        );
        kernel.dispose();
      },
    );

    test('out of view while busy, the process is freed once the CLI says it '
        'is idle; back in view, it is kept', () async {
      final cli = FakeCli();
      final (:kernel, transcript: _, :events) = claude(cli);
      Map<String, Object?> state(String value) => {
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': value,
      };
      const result = {
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      };
      Future<void> push(Map<String, Object?> message) async {
        cli.push(message);
        await pumpEventQueue();
      }

      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      await push(state('running'));
      await push(result);
      // The turn is over, but the CLI may take up what it queued meanwhile.
      kernel.release();
      expect(cli.closed, isFalse);
      await push(state('idle'));
      expect(cli.closed, isTrue);

      // A task in the background: freed only once the agent has had its
      // notice, in a turn of the CLI's own.
      cli.closed = false;
      kernel.send(const KernelTurn(id: 'u2', text: 'run the tests'));
      await pumpEventQueue();
      await push(state('running'));
      await push({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'b1',
        'task_type': 'local_bash',
        'description': 'Run the tests',
        'is_backgrounded': true,
      });
      await push(result);
      await push(state('idle'));
      kernel.release();
      expect(cli.closed, isFalse);
      await push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'b1',
        'status': 'completed',
      });
      expect(cli.closed, isFalse, reason: 'its notice is not taken up yet');
      await push(state('running'));
      await push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 's1',
      });
      // Taken up by the agent on its own, not sent by the user.
      expect(
        {
          for (final started in events.whereType<TurnStarted>())
            started.turnId: started.unprompted,
        },
        {'u1': false, 'u2': false, 's1': true},
      );
      await push(result);
      expect(cli.closed, isFalse);
      await push(state('idle'));
      expect(cli.closed, isTrue);

      // Shown again before the CLI is idle: it stays.
      cli.closed = false;
      kernel.send(const KernelTurn(id: 'u3', text: 'again'));
      await pumpEventQueue();
      await push(state('running'));
      await push(result);
      kernel
        ..release()
        ..prepare();
      await push(state('idle'));
      expect(cli.closed, isFalse);
      kernel.dispose();
    });

    Map<String, Object?> system(String subtype, [Map<String, Object?>? rest]) =>
        {'type': 'system', 'subtype': subtype, ...?rest};
    Future<void> pushAll(
      FakeCli cli,
      List<Map<String, Object?>> messages,
    ) async {
      for (final message in messages) {
        cli.push(message);
        await pumpEventQueue();
      }
    }

    /// Asked to free the process while a task is at work in the background.
    Future<void> releaseInBackground(
      ClaudeCodeKernel kernel,
      FakeCli cli,
    ) async {
      kernel.send(const KernelTurn(id: 'u1', text: 'run the tests'));
      await pumpEventQueue();
      await pushAll(cli, [
        system('session_state_changed', {'state': 'running'}),
        system('task_started', {
          'task_id': 'b1',
          'task_type': 'local_bash',
          'description': 'Run the tests',
          'is_backgrounded': true,
        }),
        {'type': 'result', 'subtype': 'success', 'is_error': false},
        system('session_state_changed', {'state': 'idle'}),
      ]);
      kernel.release();
      expect(cli.closed, isFalse, reason: 'a task is at work');
    }

    // In the order Claude Code 2.1 writes them: the task's state comes before
    // its notice.
    test('out of view, a task ended in the background frees nothing until the '
        'CLI has taken up its notice', () async {
      final cli = FakeCli();
      final (:kernel, transcript: _, events: _) = claude(cli);
      await releaseInBackground(kernel, cli);
      for (final message in [
        system('task_updated', {
          'task_id': 'b1',
          'patch': {'status': 'completed'},
        }),
        system('task_notification', {'task_id': 'b1', 'status': 'completed'}),
        system('background_tasks_changed', {'tasks': const <Object?>[]}),
        system('session_state_changed', {'state': 'running'}),
        system('status', {'status': 'requesting', 'uuid': 's1'}),
        {'type': 'result', 'subtype': 'success', 'is_error': false},
      ]) {
        await pushAll(cli, [message]);
        expect(cli.closed, isFalse, reason: '${message['subtype']}');
      }
      await pushAll(cli, [
        system('session_state_changed', {'state': 'idle'}),
      ]);
      expect(cli.closed, isTrue);
      kernel.dispose();
    });

    test('out of view, the process is freed once idle where no turn follows '
        'a task: one stopped, or one of a plugin\'s', () async {
      // Stopped: no notice to take up, and the CLI says it is idle again.
      final cli = FakeCli();
      final (:kernel, transcript: _, events: _) = claude(cli);
      await releaseInBackground(kernel, cli);
      await pushAll(cli, [
        system('task_updated', {
          'task_id': 'b1',
          'patch': {'status': 'killed'},
        }),
        system('task_notification', {'task_id': 'b1', 'status': 'stopped'}),
        system('session_state_changed', {'state': 'idle'}),
      ]);
      expect(cli.closed, isTrue);
      kernel.dispose();

      // A plugin only tells of the task: nothing comes after.
      final previousPlugins = KernelPluginManager.current;
      KernelPluginManager.current = FakeAntigravityPluginManager();
      addTearDown(() => KernelPluginManager.current = previousPlugins);
      final plugin = FakeCli();
      final agy = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(
          cwd: '/p',
          settings: {'model': '@plugin:antigravity/gemini-3-pro'},
        ),
        providers: ModelProviders.memory(),
        start: (_) async => plugin,
      );
      await releaseInBackground(agy, plugin);
      await pushAll(plugin, [
        system('task_notification', {'task_id': 'b1', 'status': 'completed'}),
      ]);
      expect(plugin.closed, isTrue);
      agy.dispose();
    });

    test('in-turn task_notification does not leak onto later unprompted turns '
        'and interrupted continuations preserve combined TurnStats', () async {
      final kept = _KeptTurns();
      ClaudeCodeKernel.turnStats = kept;
      addTearDown(() => ClaudeCodeKernel.turnStats = null);

      final cli = FakeCli();
      final (:kernel, transcript: _, :events) = claude(cli);
      Future<void> push(Map<String, Object?> message) async {
        cli.push(message);
        await pumpEventQueue();
      }

      // 1. A task_notification consumed inside an active turn must not cause a
      // later unrelated unprompted wake-up (e.g. a scheduled job) to continue
      // the finished prompt.
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await pumpEventQueue();
      await push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'sess-cont-edge',
      });
      await push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'in-turn',
        'status': 'completed',
      });
      await push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 3000,
        'usage': {'input_tokens': 1000, 'output_tokens': 50},
      });

      // Subagent-scoped <task-notification> while idle must also be ignored.
      await push({
        'type': 'user',
        'parent_tool_use_id': 'sub-1',
        'origin': {'kind': 'task-notification'},
        'message': {
          'role': 'user',
          'content': '<task-notification><status>completed</status></task-notification>',
        },
      });
      await push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'sched-1',
      });
      final schedTurn = events.whereType<TurnStarted>().last;
      expect(schedTurn.turnId, 'sched-1');
      expect(schedTurn.continuesTurnId, isNull);
      await push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 1000,
      });

      // 2. An idle task_notification continues u1, and if that continuation is
      // interrupted, TurnStats still persists the combined duration & usage
      // rather than wiping u1's first segment.
      await push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'bg-2',
        'status': 'completed',
      });
      await push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'cont-1',
      });
      final contTurn = events.whereType<TurnStarted>().last;
      expect(contTurn.turnId, 'cont-1');
      expect(contTurn.continuesTurnId, 'u1');
      await push({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': false,
        'duration_ms': 2000,
        'usage': {'input_tokens': 500, 'output_tokens': 25},
      });

      final persisted = kept.sessions['sess-cont-edge']?['u1'];
      expect(persisted?.worked, const Duration(seconds: 5));
      expect(persisted?.usage?.inputTokens, 1500);
      expect(persisted?.usage?.outputTokens, 75);

      // After interruption, _lastPromptTurnId is cleared so another idle
      // task_notification does not attach back to u1.
      await push({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'bg-3',
        'status': 'completed',
      });
      await push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'after-interrupt',
      });
      expect(events.whereType<TurnStarted>().last.continuesTurnId, isNull);
      await push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 500,
      });

      kernel.dispose();
    });

    test('out of view while it starts, the process is freed once started; '
        'a title waiting is taken first, a message sent meanwhile answered '
        'first', () async {
      const result = {
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      };
      ({ClaudeCodeKernel kernel, _SlowStartCli cli, Completer<void> spawned})
      starting() {
        final cli = _SlowStartCli();
        final spawned = Completer<void>();
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(cwd: '/p'),
          start: (_) async {
            await spawned.future;
            return cli;
          },
        );
        return (kernel: kernel, cli: cli, spawned: spawned);
      }

      // Out of view before the process is there.
      var (:kernel, :cli, :spawned) = starting();
      kernel
        ..rename('Named')
        ..prepare()
        ..release();
      spawned.complete();
      await pumpEventQueue();
      expect(cli.closed, isFalse, reason: 'not yet initialized');
      cli.initialized();
      await pumpEventQueue();
      expect(cli.requests('rename_session').single['title'], 'Named');
      expect(cli.closed, isTrue);
      kernel.dispose();

      // Out of view while it initializes.
      (:kernel, :cli, :spawned) = starting();
      spawned.complete();
      kernel.prepare();
      await pumpEventQueue();
      kernel.release();
      expect(cli.closed, isFalse);
      cli.initialized();
      await pumpEventQueue();
      expect(cli.closed, isTrue);
      kernel.dispose();

      // Back in view before it is ready: it stays.
      (:kernel, :cli, :spawned) = starting();
      spawned.complete();
      kernel
        ..prepare()
        ..release()
        ..prepare();
      await pumpEventQueue();
      cli.initialized();
      await pumpEventQueue();
      expect(cli.closed, isFalse);
      kernel.dispose();

      // A message sent as it started: freed once it is answered.
      (:kernel, :cli, :spawned) = starting();
      spawned.complete();
      kernel
        ..send(const KernelTurn(id: 'u1', text: 'hi'))
        ..release();
      await pumpEventQueue();
      cli.initialized();
      await pumpEventQueue();
      expect(cli.users, hasLength(1));
      expect(cli.closed, isFalse);
      cli.push(result);
      await pumpEventQueue();
      cli.push({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'idle',
      });
      await pumpEventQueue();
      expect(cli.closed, isTrue);
      kernel.dispose();
    });

    test('undo rewinds the files since the turn; a rewind lands before '
        'the next message', () async {
      final cli = FakeCli(
        answers: {
          'rewind_files': {'canRewind': true, 'filesChanged': <String>[]},
          'rewind_conversation': {'rewound': true},
        },
      );
      final (:kernel, :transcript, :events) = claude(cli);
      kernel.revertChanges(sinceTurn: 'u1');
      await pumpEventQueue();
      expect(cli.requests('rewind_files').single['user_message_id'], 'u1');
      expect(events.whereType<ChangesReverted>(), hasLength(1));

      final rewound = kernel.rewind(
        itemId: 'u1',
        index: 0,
        turns: 1,
        lastSeen: 'u3',
      );
      kernel.send(const KernelTurn(id: 'u2', text: 'again'));
      await pumpEventQueue();
      expect(await rewound, isTrue);
      expect(cli.requests('rewind_conversation').single, {
        'subtype': 'rewind_conversation',
        'target_message_uuid': 'u1',
        'interrupt_if_running': true,
        'last_seen_user_message_uuid': 'u3',
      });
      expect(events.whereType<Rewound>().single.itemId, 'u1');
      final order = [
        for (final message in cli.written)
          if (message['type'] == 'user')
            'user'
          else if ((message['request'] as Map?)?['subtype']
              case 'rewind_conversation')
            'rewind',
      ];
      expect(order, ['rewind', 'user']);
      kernel.dispose();
    });

    test('rewind clears prior queued and held messages without leaking held turns during rewind', () async {
      final rewindGate = Completer<Map<String, Object?>>();
      final cli = _GatedRewindCli(rewindGate);
      final (:kernel, :transcript, :events) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await pumpEventQueue();
      // u2 and u3 are held locally under afterTurn mode.
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      kernel.send(const KernelTurn(id: 'u3', text: 'third'));
      await pumpEventQueue();
      expect(cli.users.map((u) => u['uuid']), ['u1']);

      final rewound = kernel.rewind(itemId: 'u1', index: 0, turns: 1);
      await pumpEventQueue();
      // Even if the plugin emits cancelled for u2 while rewind is in flight,
      // u3 (held) must NOT be released to the CLI before rewind completes.
      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': 'u2',
        'state': 'cancelled',
      });
      await pumpEventQueue();
      expect(cli.users.map((u) => u['uuid']), ['u1']);

      rewindGate.complete({'rewound': true});
      expect(await rewound, isTrue);
      // Finish the interrupted u1 turn so a fresh turn + queue can run.
      cli.push({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': false,
        'session_id': 's',
      });
      await pumpEventQueue();
      expect(cli.users.map((u) => u['uuid']), ['u1']);

      // Subsequent queued turns must not be permanently blocked by stale _queued IDs.
      kernel.send(const KernelTurn(id: 'u4', text: 'fourth'));
      kernel.send(const KernelTurn(id: 'u5', text: 'fifth'));
      await pumpEventQueue();
      expect(cli.users.map((u) => u['uuid']), ['u1', 'u4']);
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'session_id': 's',
      });
      await pumpEventQueue();
      expect(cli.users.map((u) => u['uuid']), ['u1', 'u4', 'u5']);
      kernel.dispose();
    });

    test('a rewind the CLI turns down leaves the conversation as it was, '
        'and says why', () async {
      final cli = FakeCli(
        answers: {
          'rewind_conversation': {
            'rewound': false,
            'prefillText': null,
            'precedingAssistantUuid': null,
            'error': 'stale target',
            'reason': 'stale_target',
          },
        },
      );
      final (:kernel, :transcript, :events) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'one'));
      await pumpEventQueue();
      final before = transcript.length;
      expect(await kernel.rewind(itemId: 'u1', index: 0, turns: 1), isFalse);
      expect(events.whereType<Rewound>(), isEmpty);
      expect(transcript.length, before + 1);
      expect(
        transcript.itemAt(transcript.length - 1),
        isA<NoticeItem>().having(
          (notice) => notice.text,
          'text',
          contains('stale target'),
        ),
      );
      kernel.dispose();
    });

    test('an edit goes back past the later messages seen, and is sent only '
        'once the CLI has gone back', () async {
      Future<ChatSession> open(FakeCli cli) async {
        final descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (context) => ClaudeCodeKernel(
            MockKernels.claudeCode,
            context,
            start: (_) async => cli,
          ),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        for (final text in ['one', 'two']) {
          session.send(ComposerMessage(text: text));
          await pumpEventQueue();
          cli.push({
            'type': 'result',
            'subtype': 'success',
            'is_error': false,
            'session_id': 's',
          });
          await pumpEventQueue();
        }
        return session;
      }

      List<String> said(ChatSession session) => [
        for (var i = 0; i < session.itemCount; i++)
          if (session.itemAt(i) case UserMessageItem(:final text)) text,
      ];

      final cli = FakeCli(
        answers: {
          'rewind_conversation': {'rewound': true},
        },
      );
      final session = await open(cli);
      final [first, second] = [
        for (final user in cli.users) user['uuid'] as String,
      ];
      session.editMessage(0, const ComposerMessage(text: 'ONE'));
      await pumpEventQueue();
      final request = cli.requests('rewind_conversation').single;
      expect(request['target_message_uuid'], first);
      expect(request['last_seen_user_message_uuid'], second);
      expect(said(session), ['ONE']);
      expect(cli.users, hasLength(3));

      final refusing = FakeCli(
        answers: {
          'rewind_conversation': {
            'rewound': false,
            'error': 'turn running',
            'reason': 'turn_running',
          },
        },
      );
      final kept = await open(refusing);
      kept.editMessage(0, const ComposerMessage(text: 'ONE'));
      await pumpEventQueue();
      expect(said(kept), ['one', 'two']);
      expect(refusing.users, hasLength(2), reason: 'the edit is not sent');
    });

    test('reports cost, limits and what fills the context', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      for (final message in recorded('question')) {
        if (message['type'] case 'rate_limit_event' || 'result') {
          cli.push(message);
        }
      }
      await pumpEventQueue();
      expect(transcript.stats!.costUsd, greaterThan(0));
      expect(transcript.stats!.limits.map((l) => l.label), [
        '5-hour limit',
        'Weekly limit',
      ]);
      final usage = transcript.usage!;
      expect(usage.window, 1000000);
      expect(
        usage.segments.map((s) => s.kind).toSet(),
        containsAll([ContextKind.used, ContextKind.free, ContextKind.buffer]),
      );
      kernel.dispose();
    });

    test('the context is as much as the model told, its parts as the CLI '
        'counted them', () async {
      final cli = FakeCli(
        answers: {
          'get_context_usage': {
            'totalTokens': 4000,
            'maxTokens': 10000,
            'categories': [
              {'name': 'System prompt', 'tokens': 1000},
              {'name': 'Messages', 'tokens': 3000},
              {'name': 'Free space', 'tokens': 5000, 'kind': 'free'},
              {'name': 'Autocompact buffer', 'tokens': 1000, 'kind': 'buffer'},
            ],
          },
        },
      );
      final (:kernel, :transcript, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      expect(transcript.usage!.used, 4000, reason: 'the CLI count, at first');

      Map<String, Object?> reply(String id, Map<String, Object?> usage) => {
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': id,
          'model': 'gpt-5',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'ok'},
          ],
          'usage': usage,
        },
      };
      cli.push(
        reply('m1', {
          'input_tokens': 300,
          'cache_read_input_tokens': 1500,
          'output_tokens': 200,
        }),
      );
      // A subagent's is not the conversation's.
      cli.push({
        ...reply('s1', {'input_tokens': 9000, 'output_tokens': 1}),
        'parent_tool_use_id': 'task1',
      });
      await pumpEventQueue();
      var usage = transcript.usage!;
      expect(usage.used, 2000);
      int tokens(String label) =>
          usage.segments.firstWhere((s) => s.label == label).tokens;
      expect(tokens('System prompt'), 500);
      expect(tokens('Messages'), 1500);
      expect(tokens('Free space'), 7000);
      expect(tokens('Autocompact buffer'), 1000);

      // Compacted: what it told is gone; the CLI's count until it tells
      // again.
      cli.push({
        'type': 'system',
        'subtype': 'compact_boundary',
        'compact_metadata': {'trigger': 'auto', 'pre_tokens': 2000},
      });
      await pumpEventQueue();
      usage = transcript.usage!;
      expect(usage.used, 4000);
      expect(tokens('Messages'), 3000);
      kernel.dispose();
    });

    Future<void> checkContextSequence({
      required int provisional,
      required Map<String, Object?> finalUsage,
      required int finalTotal,
      required int resultTotal,
      bool custom = false,
      bool finalAfterStop = false,
      bool nextRequest = false,
    }) async {
      Map<String, Object?> counted(int total) => {
        'totalTokens': total,
        'maxTokens': 200000,
        'categories': [
          {'name': 'Messages', 'tokens': total},
          {'name': 'Free space', 'tokens': 200000 - total, 'kind': 'free'},
        ],
      };
      final answers = {'get_context_usage': counted(1000)};
      final cli = _DelayedContextCli(answers: answers);
      final providers = custom
          ? ModelProviders.memory(
              providers: [
                ModelProvider.fromJson({
                  'id': 'od',
                  'name': 'open-design',
                  'protocol': 'anthropic',
                  'baseUrl': 'https://example.com',
                  'models': [
                    {'id': 'kimi-k3.1-pro', 'label': 'Kimi'},
                  ],
                })!,
              ],
            )
          : null;
      final (:kernel, :transcript, events: _) = claude(
        cli,
        providers: providers,
        context: custom
            ? const KernelContext(
                cwd: '/p',
                settings: {'model': '@od/kimi-k3.1-pro'},
              )
            : const KernelContext(cwd: '/p'),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      expect(transcript.usage!.used, 1000);

      Future<void> push(Map<String, Object?> message) async {
        cli.push(message);
        await pumpEventQueue();
      }

      await push({
        'type': 'stream_event',
        'parent_tool_use_id': null,
        'event': {
          'type': 'message_start',
          'message': {
            'id': 'm1',
            'model': 'claude-opus-5-5',
            'usage': {'input_tokens': provisional, 'output_tokens': 0},
          },
        },
      });
      final provisionalUsage = {
        'input_tokens': provisional,
        'output_tokens': 0,
      };
      Map<String, Object?> reply(
        Map<String, Object?> usage, {
        String? stopReason,
      }) => {
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm1',
          'model': 'claude-opus-5-5',
          'role': 'assistant',
          'content': const [],
          'stop_reason': stopReason,
          'usage': usage,
        },
      };
      await push(reply(provisionalUsage));
      expect(
        transcript.usage!.used,
        1000,
        reason: 'a streamed provisional snapshot does not move the total',
      );

      await push({
        'type': 'stream_event',
        'parent_tool_use_id': null,
        'event': {
          'type': 'message_delta',
          'delta': {'stop_reason': 'end_turn'},
          'usage': finalAfterStop ? const {'output_tokens': 0} : finalUsage,
        },
      });
      if (!finalAfterStop) {
        expect(
          transcript.usage!.used,
          finalTotal,
          reason: 'the final merged request replaces its provisional usage',
        );
      }
      await push({
        'type': 'stream_event',
        'parent_tool_use_id': null,
        'event': {'type': 'message_stop'},
      });
      await push(
        finalAfterStop
            ? reply(finalUsage, stopReason: 'end_turn')
            : reply(provisionalUsage, stopReason: 'end_turn'),
      );
      expect(
        transcript.usage!.used,
        finalTotal,
        reason: finalAfterStop
            ? 'a late final assistant replaces its provisional usage'
            : 'a late provisional snapshot cannot undo the final usage',
      );
      answers['get_context_usage'] = counted(resultTotal);
      cli.delayed = true;
      await push({'type': 'result', 'subtype': 'success'});
      if (nextRequest) {
        await push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_start',
            'message': {
              'id': 'm2',
              'model': 'claude-opus-5-5',
              'usage': {'input_tokens': 7000, 'output_tokens': 0},
            },
          },
        });
        cli.answerContexts();
        await pumpEventQueue();
        expect(
          transcript.usage!.used,
          finalTotal,
          reason: 'the previous result cannot clear the next request',
        );
        await push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_delta',
            'delta': {'stop_reason': 'end_turn'},
            'usage': {
              'input_tokens': 2000,
              'cache_read_input_tokens': 10000,
              'output_tokens': 100,
            },
          },
        });
        expect(transcript.usage!.used, 12100);
      } else {
        await push({
          'type': 'user',
          'parent_tool_use_id': null,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'tool1', 'content': 'ok'},
            ],
          },
        });
        expect(
          transcript.usage!.used,
          finalTotal,
          reason: 'a result waiting for fresh CLI usage keeps the final total',
        );
        cli.answerContexts();
        await pumpEventQueue();
        expect(
          transcript.usage!.used,
          custom ? finalTotal : resultTotal,
          reason: custom
              ? 'a proxy result keeps the model total, not the proxy estimate'
              : 'the result lets the CLI recalibrate the completed request',
        );
      }
      kernel.dispose();
    }

    test('final streamed usage corrects a provisional context below it, '
        'then the result recalibrates it', () async {
      await checkContextSequence(
        provisional: 51981,
        finalUsage: {
          'input_tokens': 6359,
          'cache_read_input_tokens': 148480,
          'cache_creation_input_tokens': 0,
          'output_tokens': 5613,
        },
        finalTotal: 160452,
        resultTotal: 160000,
      );
    });

    test('final streamed usage corrects a provisional context above it, '
        'then the result recalibrates it', () async {
      await checkContextSequence(
        provisional: 200000,
        finalUsage: {
          'input_tokens': 1000,
          'cache_read_input_tokens': 50000,
          'cache_creation_input_tokens': 0,
          'output_tokens': 100,
        },
        finalTotal: 51100,
        resultTotal: 50000,
      );
    });

    test('custom upstream final usage survives the result', () async {
      await checkContextSequence(
        custom: true,
        provisional: 51981,
        finalUsage: {
          'input_tokens': 6359,
          'cache_read_input_tokens': 148480,
          'cache_creation_input_tokens': 0,
          'output_tokens': 5613,
        },
        finalTotal: 160452,
        resultTotal: 3400000,
      );
    });

    test('a late final assistant after message_stop replaces provisional '
        'usage', () async {
      await checkContextSequence(
        finalAfterStop: true,
        provisional: 51981,
        finalUsage: {
          'input_tokens': 6359,
          'cache_read_input_tokens': 148480,
          'cache_creation_input_tokens': 0,
          'output_tokens': 5613,
        },
        finalTotal: 160452,
        resultTotal: 160000,
      );
    });

    test('a delayed result does not clear the next request', () async {
      await checkContextSequence(
        nextRequest: true,
        provisional: 51981,
        finalUsage: {
          'input_tokens': 6359,
          'cache_read_input_tokens': 148480,
          'cache_creation_input_tokens': 0,
          'output_tokens': 5613,
        },
        finalTotal: 160452,
        resultTotal: 160000,
      );
    });

    group("the tools' results are counted here, an image as one", () {
      // As Claude Code counts them: a screenshot's base64 as text.
      final told = {
        'totalTokens': 4000,
        'maxTokens': 10000,
        'categories': [
          {'name': 'Messages', 'tokens': 4000},
        ],
        'messageBreakdown': {
          'userMessageTokens': 50,
          'toolCallTokens': 10,
          'toolResultTokens': 100000,
          'toolCallsByType': [
            {'name': 'Screenshot', 'callTokens': 10, 'resultTokens': 100000},
          ],
        },
      };
      Map<String, Object?> use(String id, String name) => {
        'type': 'assistant',
        'uuid': 'a-$id',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm-$id',
          'role': 'assistant',
          'model': 'gpt-5',
          'content': [
            {'type': 'tool_use', 'id': id, 'name': name, 'input': const {}},
          ],
          'usage': {'input_tokens': 1000, 'output_tokens': 10},
        },
      };
      Map<String, Object?> result(String id, Object content) => {
        'type': 'user',
        'uuid': 'r-$id',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': id, 'content': content},
          ],
        },
      };
      final screenshot = [
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': 'image/png',
            'data': 'A' * 400000,
          },
        },
      ];

      test('as they come', () async {
        final cli = FakeCli(answers: {'get_context_usage': told});
        final (:kernel, :transcript, events: _) = claude(cli);
        kernel.send(const KernelTurn(id: 'u1', text: 'look'));
        await pumpEventQueue();
        cli.push(use('t1', 'Screenshot'));
        cli.push(result('t1', screenshot));
        cli.push(use('t2', 'Read'));
        await pumpEventQueue();
        var detail = transcript.usage!.detail!;
        expect(detail.toolResults, 1500);
        expect(detail.toolUses.map((item) => (item.name, item.results)), [
          ('Screenshot', 1500),
        ]);

        cli.push({'type': 'system', 'subtype': 'compact_boundary'});
        await pumpEventQueue();
        detail = transcript.usage!.detail!;
        expect(detail.toolResults, 0);
        kernel.dispose();
      });

      test("a resumed session's, read from its start", () async {
        final whole = [
          use('t1', 'Screenshot'),
          result('t1', screenshot),
          use('t2', 'Read'),
          result('t2', 'x' * 400),
        ];
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          KernelContext(
            cwd: '/p',
            resume: SessionRecord(
              id: 's',
              title: 't',
              updatedAt: DateTime(2026),
              cwd: '/p',
            ),
          ),
          start: (_) async => FakeCli(answers: {'get_context_usage': told}),
          // Its first page has only the last call's.
          readHistoryPage: (session, {required turns, before}) async =>
              ClaudeHistoryPage(whole.sublist(2), earlier: 'a-t1'),
          readHistory: (session) async => whole,
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        kernel.prepare();
        await pumpEventQueue();
        final detail = transcript.usage!.detail!;
        expect(detail.toolResults, 1600);
        expect(
          {for (final item in detail.toolUses) item.name: item.results},
          {'Screenshot': 1500, 'Read': 100},
        );
        kernel.dispose();
      });
    });

    test("keeps the calls on Claude Code's own models, timed, and priced "
        "at Anthropic's as the CLI prices them", () async {
      final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
      addTearDown(
        () => UsageLedger.current = UsageLedger(MemoryUsageStorage()),
      );
      final cli = FakeCli();
      final (:kernel, transcript: _, events: _) = claude(cli);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      final messages = recorded('question');
      final result = messages.indexWhere((m) => m['type'] == 'result');
      for (final message in messages.take(result + 1)) {
        if (message['type'] case 'control_response' || 'control_request') {
          continue;
        }
        cli.push(message);
      }
      await pumpEventQueue();
      ledger.flush();
      final calls = await ledger.range();
      // Its two requests; the CLI's totals no more than theirs.
      expect(calls, hasLength(2));
      expect(calls.map((c) => (c.provider, c.model)).toSet(), {
        ('claude-code', 'claude-sonnet-5'),
      });
      expect(calls.map((c) => c.output), [122, 5]);
      expect(calls.first.cacheWriteLong, 6455);
      expect(calls.first.stopReason, 'tool_use');
      expect(calls.first.firstToken, isNotNull);
      expect(calls.first.toolCalls, isNotEmpty);
      // The plan's limits, told between them.
      expect(calls.last.quota, isNotEmpty);
      expect(
        calls.last.quotaResetsAt['five_hour']?.millisecondsSinceEpoch,
        1790540400000,
      );
      expect(
        calls.last.quotaResetsAt['seven_day']?.millisecondsSinceEpoch,
        1790845200000,
      );
      // What the CLI said they cost (its modelUsage's costUSD).
      expect(
        UsagePrices().costOf(calls).byCurrency['USD'],
        closeTo(0.0425954, 1e-9),
      );
      kernel.dispose();
    });

    test('says it is loading the history until it is read', () async {
      final read = Completer<List<Map<String, Object?>>>();
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's',
            title: 't',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => FakeCli(),
        readHistory: (_) => read.future,
      );
      var told = 0;
      kernel.events.listen((event) {
        if (event is KernelInfoChanged) told++;
      });
      expect(kernel.loadingHistory, isTrue);
      await pumpEventQueue();
      expect(kernel.loadingHistory, isTrue);

      read.complete(const []);
      await pumpEventQueue();
      expect(kernel.loadingHistory, isFalse);
      expect(told, greaterThan(0));
      kernel.dispose();
    });

    test('is done loading the history when it could not be read', () async {
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's',
            title: 't',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => FakeCli(),
        readHistory: (_) async => throw StateError('host unreachable'),
      );
      await pumpEventQueue();
      expect(kernel.loadingHistory, isFalse);
      kernel.dispose();
    });

    test('loads no history for a new session', () {
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => FakeCli(),
        readHistory: (_) async => const [],
      );
      expect(kernel.loadingHistory, isFalse);
      kernel.dispose();
    });

    group('a long session is read from its end', () {
      Map<String, Object?> prompt(String id) => {
        'type': 'user',
        'uuid': id,
        'message': {'role': 'user', 'content': id},
      };

      Map<String, Object?> answer(String id, int written) => {
        'type': 'assistant',
        'uuid': 'a-$id',
        'message': {
          'id': 'm-$id',
          'role': 'assistant',
          'model': 'claude-opus-5-5',
          'content': [
            {'type': 'text', 'text': 'answer $id'},
          ],
          'usage': {
            'input_tokens': 1,
            'cache_read_input_tokens': 0,
            'cache_creation_input_tokens': written,
          },
        },
      };

      ClaudeCodeKernel open(ClaudeHistoryPager pager) => ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's',
            title: 't',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => FakeCli(),
        readHistoryPage: pager,
      );

      List<String> prompts(Transcript transcript) => [
        for (final (_, item) in transcript.liveItems)
          if (item is UserMessageItem) item.text,
      ];

      test(
        'replays the first page, and the earlier ones go before it',
        () async {
          final asked = <(int, String?)>[];
          final kernel = open((session, {required turns, before}) async {
            asked.add((turns, before));
            return before == null
                ? ClaudeHistoryPage([
                    prompt('u3'),
                    answer('u3', 300),
                    prompt('u4'),
                    answer('u4', 400),
                  ], earlier: 'u3')
                : ClaudeHistoryPage([
                    prompt('u1'),
                    answer('u1', 100),
                    prompt('u2'),
                    answer('u2', 200),
                  ]);
          });
          final transcript = Transcript();
          kernel.events.listen(transcript.apply);
          await pumpEventQueue();
          expect(asked, [(10, null)]);
          expect(prompts(transcript), ['u3', 'u4']);
          expect(kernel.hasEarlierHistory, isTrue);
          expect(transcript.stats!.cache!.conversation.written, 700);
          final lastSeq = transcript.lastSeq;

          await kernel.loadEarlier();
          await pumpEventQueue();
          expect(asked.last, (20, 'u3'));
          expect(prompts(transcript), ['u1', 'u2', 'u3', 'u4']);
          expect(transcript.lastSeq, greaterThan(lastSeq));
          expect(kernel.hasEarlierHistory, isFalse);
          expect(kernel.loadingEarlier, isFalse);
          // Counted once each, not again for the page read later.
          expect(transcript.stats!.cache!.conversation.written, 1000);

          // Nothing before: nothing is read.
          await kernel.loadEarlier();
          expect(asked, hasLength(2));
          kernel.dispose();
        },
      );

      test("reads a model's usage given as strings", () async {
        final kernel = open(
          (session, {required turns, before}) async => ClaudeHistoryPage([
            prompt('u1'),
            {
              ...answer('u1', 0),
              'message': {
                ...answer('u1', 0)['message']! as Map<String, Object?>,
                'usage': {
                  'input_tokens': '1',
                  'cache_read_input_tokens': 'none',
                  'cache_creation_input_tokens': '300',
                },
              },
            },
            // As some write the stream too.
            {
              'type': 'stream_event',
              'event': {
                'type': 'message_start',
                'message': {
                  'id': 'm-x',
                  'usage': {'input_tokens': '1', 'output_tokens': '2'},
                },
              },
            },
            {
              'type': 'stream_event',
              'event': {'type': 'message_stop'},
            },
          ]),
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();
        expect(prompts(transcript), ['u1']);
        expect([
          for (final (_, item) in transcript.liveItems)
            if (item is NoticeItem) item.text,
        ], isEmpty);
        expect(transcript.stats!.cache!.conversation.written, 300);
        kernel.dispose();
      });

      test('turns kept show as their footers did, on every page; those '
          'not kept as before', () async {
        const usage = TurnUsage(
          inputTokens: 1200,
          outputTokens: 300,
          tokensPerSecond: 61.25,
          costUsd: 0.04,
        );
        final kept = _KeptTurns()
          ..sessions['s'] = {
            'u1': (worked: const Duration(seconds: 5), usage: null),
            'u3': (worked: const Duration(seconds: 9), usage: usage),
          };
        ClaudeCodeKernel.turnStats = kept;
        addTearDown(() => ClaudeCodeKernel.turnStats = null);
        final kernel = open(
          (session, {required turns, before}) async => before == null
              ? ClaudeHistoryPage([
                  prompt('u3'),
                  answer('u3', 1),
                  prompt('u4'),
                  answer('u4', 1),
                ], earlier: 'u3')
              : ClaudeHistoryPage([prompt('u1'), answer('u1', 1)]),
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();
        UserMessageItem message(String id) =>
            transcript.itemAt(transcript.indexOf(id)!) as UserMessageItem;
        expect(message('u3').worked, const Duration(seconds: 9));
        expect(message('u3').usage?.tokensPerSecond, 61.25);
        expect(message('u3').usage?.totalTokens, 1500);
        expect(message('u4').usage, isNull);

        await kernel.loadEarlier();
        await pumpEventQueue();
        expect(transcript.itemAt(0), isA<UserMessageItem>());
        expect(
          (transcript.itemAt(0) as UserMessageItem).worked,
          const Duration(seconds: 5),
        );
        kernel.dispose();
      });

      test('a turn cut between pages is timed to where it ends, on the later '
          'page; as kept, where it was', () async {
        Map<String, Object?> at(Map<String, Object?> line, int seconds) => {
          ...line,
          'timestamp': DateTime.utc(
            2026,
            1,
            1,
            10,
            0,
            seconds,
          ).toIso8601String(),
        };
        Map<String, Object?> said(String id) => {
          'type': 'assistant',
          'uuid': id,
          'message': {
            'id': 'm-$id',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': id},
            ],
          },
        };
        ClaudeHistoryPage page(String? before) => before == null
            ? ClaudeHistoryPage([
                at(said('a2'), 30),
                at(said('a3'), 50),
              ], earlier: 'a2')
            : ClaudeHistoryPage([at(prompt('u1'), 0), at(said('a1'), 10)]);
        UserMessageItem u1(Transcript transcript) =>
            transcript.itemAt(transcript.indexOf('u1')!) as UserMessageItem;

        var kernel = open((session, {required turns, before}) async {
          return page(before);
        });
        var transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();
        await kernel.loadEarlier();
        await pumpEventQueue();
        expect(u1(transcript).worked, const Duration(seconds: 50));
        kernel.dispose();

        ClaudeCodeKernel.turnStats = _KeptTurns()
          ..sessions['s'] = {
            'u1': (worked: const Duration(seconds: 7), usage: null),
          };
        addTearDown(() => ClaudeCodeKernel.turnStats = null);
        kernel = open((session, {required turns, before}) async {
          return page(before);
        });
        transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();
        await kernel.loadEarlier();
        await pumpEventQueue();
        expect(u1(transcript).worked, const Duration(seconds: 7));
        kernel.dispose();
      });

      test('asked again while it is read, it is the same reading', () async {
        final read = Completer<ClaudeHistoryPage>();
        var reads = 0;
        final kernel = open((session, {required turns, before}) {
          if (before == null) {
            return Future.value(
              ClaudeHistoryPage([prompt('u2'), answer('u2', 1)], earlier: 'u2'),
            );
          }
          reads++;
          return read.future;
        });
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();

        final first = kernel.loadEarlier();
        final second = kernel.loadEarlier();
        expect(kernel.loadingEarlier, isTrue);
        expect(reads, 1);
        read.complete(ClaudeHistoryPage([prompt('u1'), answer('u1', 1)]));
        await Future.wait([first, second]);
        await pumpEventQueue();
        expect(reads, 1);
        expect(prompts(transcript), ['u1', 'u2']);
        expect(kernel.loadingEarlier, isFalse);
        kernel.dispose();
      });

      test('a reading that fails can be tried again', () async {
        var fail = true;
        final kernel = open((session, {required turns, before}) async {
          if (before == null) {
            return ClaudeHistoryPage([prompt('u2')], earlier: 'u2');
          }
          if (fail) throw StateError('host unreachable');
          return ClaudeHistoryPage([prompt('u1')]);
        });
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await pumpEventQueue();

        await kernel.loadEarlier();
        await pumpEventQueue();
        expect(kernel.hasEarlierHistory, isTrue);
        expect(
          transcript.liveItems.map((e) => e.$1),
          contains('history-error'),
        );

        fail = false;
        await kernel.loadEarlier();
        await pumpEventQueue();
        expect(prompts(transcript), ['u1', 'u2']);
        expect(kernel.hasEarlierHistory, isFalse);
        kernel.dispose();
      });
    });

    test('reports the prompt cache, from the session file then live', () async {
      Map<String, Object?> assistant(
        String id,
        int read,
        int written, {
        int uncached = 2,
        String model = 'claude-opus-5-5',
        Object? parent,
        bool sidechain = false,
        bool withCache = true,
      }) => {
        'type': 'assistant',
        'parent_tool_use_id': ?parent,
        if (sidechain) 'isSidechain': true,
        'message': {
          'id': id,
          'role': 'assistant',
          'model': model,
          'content': const [],
          'usage': {
            'input_tokens': uncached,
            // As the proxy gives a provider's: only what was cached.
            if (withCache && (read > 0 || !model.startsWith('p/')))
              'cache_read_input_tokens': read,
            if (withCache && (written > 0 || !model.startsWith('p/')))
              'cache_creation_input_tokens': written,
          },
        },
      };
      final cli = FakeCli();
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's',
            title: 't',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => cli,
        readHistory: (_) async => [
          // A message comes a content block a line, its usage completed by
          // the last one; identical lines still count once.
          assistant('m1', 0, 0, uncached: 20002),
          assistant('m1', 0, 20000),
          assistant('m1', 0, 20000),
          assistant('sub', 900, 900, sidechain: true),
          // Resumed elsewhere: all written again.
          assistant('m2', 0, 30000),
        ],
      );
      final transcript = Transcript();
      var statsReports = 0;
      kernel.events.listen((event) {
        if (event is StatsReported) statsReports++;
      });
      kernel.events.listen(transcript.apply);
      await pumpEventQueue();
      var cache = transcript.stats!.cache!;
      expect(cache.last.written, 30000);
      expect(cache.conversation.written, 50000);
      expect(cache.conversation.uncached, 4);

      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli
        ..push(assistant('m3', 0, 0, uncached: 30502))
        ..push(assistant('m3', 30000, 500))
        // A partial line after the complete one leaves the cache intact.
        ..push(assistant('m3', 0, 0, withCache: false))
        ..push(assistant('agent', 5000, 5000, parent: 'toolu_1'))
        // An API error's: no usage of the model's.
        ..push(assistant('err', 0, 0, uncached: 0));
      await pumpEventQueue();
      cache = transcript.stats!.cache!;
      expect(cache.last.read, 30000);
      expect(cache.last.hitRate, closeTo(30000 / 30502, 1e-9));
      expect(cache.conversation.read, 30000);
      expect(cache.conversation.written, 50500);

      // An identical line does not report the same stats again.
      final beforeDuplicate = statsReports;
      cli.push(assistant('m3', 30000, 500));
      await pumpEventQueue();
      expect(statsReports, beforeDuplicate);

      // A provider's model that never says what was cached: not shown,
      // rather than all uncached.
      cli.push(assistant('p1', 0, 0, uncached: 31000, model: 'p/plain'));
      await pumpEventQueue();
      expect(transcript.stats!.cache, isNull);
      // One that does, once it is cached.
      cli
        ..push(assistant('p2', 0, 0, uncached: 31000, model: 'p/caching'))
        ..push(assistant('p3', 30000, 0, uncached: 1000, model: 'p/caching'));
      await pumpEventQueue();
      expect(transcript.stats!.cache!.last.read, 30000);
      cli.push(assistant('p4', 0, 0, uncached: 31000, model: 'p/caching'));
      await pumpEventQueue();
      expect(transcript.stats!.cache!.last.hitRate, 0);
      kernel.dispose();
    });

    test('the account limits one session hears of show in every one', () async {
      ClaudeCodeKernel.forgetAccount();
      final first = claude(FakeCli());
      final cli = FakeCli();
      final second = claude(cli);
      second.kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push({
        'type': 'rate_limit_event',
        'rate_limit_info': {
          'status': 'allowed',
          'unifiedWindows': {
            'five_hour': {'utilization': 0.4, 'resetsAt': 1790540400},
            'seven_day': {'utilization': 0.2, 'resetsAt': 1790845200},
          },
        },
      });
      await pumpEventQueue();
      String shown(Transcript transcript) => [
        for (final limit in transcript.stats!.limits)
          '${limit.label} ${(limit.utilization * 100).round()}%',
      ].join(', ');
      // The other session, never started, shows them too.
      expect(shown(first.transcript), '5-hour limit 40%, Weekly limit 20%');
      final later = claude(FakeCli());
      expect(later.kernel.accountLimits.map((l) => l.label), [
        '5-hour limit',
        'Weekly limit',
      ]);

      // Near a limit, without the windows: that window alone is updated.
      cli.push({
        'type': 'rate_limit_event',
        'rate_limit_info': {
          'status': 'allowed_warning',
          'rateLimitType': 'five_hour',
          'utilization': 0.98,
          'resetsAt': 1790540400,
        },
      });
      await pumpEventQueue();
      expect(shown(second.transcript), '5-hour limit 98%, Weekly limit 20%');
      for (final session in [first, second, later]) {
        session.kernel.dispose();
      }
    });

    group('the account usage, asked for', () {
      final usage = <String, Object?>{
        'rate_limits_available': true,
        'rate_limits': {
          'five_hour': {'utilization': 12, 'resets_at': '2026-09-28T15:00:00Z'},
          'seven_day': {'utilization': 36.4, 'resets_at': null},
          'seven_day_opus': null,
          'model_scoped': [
            {
              'display_name': 'Opus',
              'utilization': 58,
              'resets_at': '2026-10-02T09:00:00Z',
            },
          ],
        },
        'behaviors': null,
      };
      String shown(Transcript transcript) => [
        for (final limit in transcript.stats?.limits ?? const [])
          '${limit.label} ${(limit.utilization * 100).round()}%',
      ].join(', ');

      setUp(() {
        ClaudeCodeKernel.forgetAccount();
        ClaudeCodeKernel.usageRetryDelay = Duration.zero;
      });
      tearDown(
        () => ClaudeCodeKernel.usageRetryDelay = const Duration(seconds: 3),
      );

      test('with no session running, from a process of its own that saves '
          'no session and is closed', () async {
        final launches = <ClaudeLaunch>[];
        final cli = FakeCli(answers: {'get_usage': usage});
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(cwd: '/p'),
          start: (launch) async {
            launches.add(launch);
            return cli;
          },
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await kernel.refreshUsage();
        await pumpEventQueue();

        expect(launches.single.arguments, contains('--no-session-persistence'));
        expect(cli.requests('get_usage').single['skip_behaviors'], isTrue);
        expect(cli.users, isEmpty);
        expect(cli.closed, isTrue);
        expect(
          shown(transcript),
          '5-hour limit 12%, Weekly limit 36%, Weekly Opus limit 58%',
        );
        expect(
          transcript.stats!.limits.first.resetsAt!.toUtc(),
          DateTime.utc(2026, 9, 28, 15),
        );
        // Not the session's own process: that starts on its first send.
        expect(kernel.health.status, isNot(KernelHealthStatus.ready));

        // Asked again soon after: not again.
        await kernel.refreshUsage();
        expect(launches, hasLength(1));
        kernel.dispose();
      });

      test('from a session already running, in every session', () async {
        final idle = claude(FakeCli());
        final cli = FakeCli(answers: {'get_usage': usage});
        final running = claude(cli);
        running.kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();

        await idle.kernel.refreshUsage();
        await pumpEventQueue();
        expect(cli.requests('get_usage'), hasLength(1));
        expect(shown(idle.transcript), startsWith('5-hour limit 12%'));
        expect(shown(running.transcript), startsWith('5-hour limit 12%'));
        idle.kernel.dispose();
        running.kernel.dispose();
      });

      test('asked again while Claude Code is still fetching them', () async {
        const pending = {'rate_limits_available': true, 'rate_limits': null};
        final cli = _UsageCli([pending, usage]);
        final (:kernel, :transcript, events: _) = claude(cli);
        final states = <LimitsState>[];
        kernel.events.listen((event) {
          if (event is StatsReported) states.add(event.stats.limitsState);
        });
        await kernel.refreshUsage();
        await pumpEventQueue();
        expect(cli.requests('get_usage'), hasLength(2));
        expect(shown(transcript), startsWith('5-hour limit 12%'));
        expect(states.first, LimitsState.checking);
        expect(states.last, LimitsState.idle);
        kernel.dispose();
      });

      test('never told: unavailable, and asked again next time', () async {
        const pending = {'rate_limits_available': true, 'rate_limits': null};
        final cli = _UsageCli([pending]);
        final (:kernel, :transcript, events: _) = claude(cli);
        await kernel.refreshUsage();
        await pumpEventQueue();
        expect(cli.requests('get_usage'), hasLength(3));
        expect(transcript.stats!.limitsState, LimitsState.unavailable);
        expect(transcript.stats!.limits, isEmpty);
        await kernel.refreshUsage();
        expect(cli.requests('get_usage'), hasLength(6));
        kernel.dispose();
      });

      test('without a plan (an API key), none and no note', () async {
        final cli = _UsageCli([
          {'rate_limits_available': false, 'rate_limits': null},
        ]);
        final (:kernel, :transcript, events: _) = claude(cli);
        await kernel.refreshUsage();
        await pumpEventQueue();
        expect(cli.requests('get_usage'), hasLength(1));
        expect(transcript.stats!.limitsState, LimitsState.idle);
        kernel.dispose();
      });

      test('turned off: not asked, and it says by what; a reply still tells '
          'them', () async {
        final launches = <ClaudeLaunch>[];
        final cli = FakeCli(answers: {'get_usage': usage});
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(cwd: '/p'),
          start: (launch) async {
            launches.add(launch);
            return cli;
          },
          usageOffBy: () async => 'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC',
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        await kernel.refreshUsage();
        await pumpEventQueue();
        expect(launches, isEmpty);
        expect(transcript.stats!.limitsState, LimitsState.off);
        expect(
          transcript.stats!.limitsOffBy,
          'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC',
        );

        kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();
        cli.push({
          'type': 'rate_limit_event',
          'rate_limit_info': {
            'status': 'allowed_warning',
            'rateLimitType': 'five_hour',
            'utilization': 0.91,
          },
        });
        await pumpEventQueue();
        expect(cli.requests('get_usage'), isEmpty);
        expect(shown(transcript), '5-hour limit 91%');
        kernel.dispose();
      });

      test(
        'when Claude Code cannot tell, the limits stay as they were',
        () async {
          final kernel = ClaudeCodeKernel(
            MockKernels.claudeCode,
            const KernelContext(cwd: '/p'),
            start: (_) async => throw const ClaudeUnavailable('not installed'),
          );
          await kernel.refreshUsage();
          expect(kernel.accountLimits, isEmpty);
          kernel.dispose();
        },
      );

      test('on Antigravity plugin, Claude limits are hidden and plugin quota is used', () async {
        final previousPlugins = KernelPluginManager.current;
        KernelPluginManager.current = FakeAntigravityPluginManager();
        addTearDown(() => KernelPluginManager.current = previousPlugins);

        final cli = FakeCli(answers: {'get_usage': usage});
        final claudeSession = claude(cli);
        await claudeSession.kernel.refreshUsage();
        await pumpEventQueue();
        expect(claudeSession.kernel.accountLimits, isNotEmpty);

        final providers = ModelProviders.memory();
        final launches = <ClaudeLaunch>[];
        final agyKernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(
            cwd: '/p',
            settings: {'model': '@plugin:antigravity/gemini-3-pro'},
          ),
          providers: providers,
          start: (launch) async {
            launches.add(launch);
            return FakeCli();
          },
        );
        final transcript = Transcript();
        agyKernel.events.listen(transcript.apply);

        expect(agyKernel.accountLimits, isEmpty);
        await agyKernel.refreshUsage();
        await pumpEventQueue();
        expect(launches, isEmpty);
        expect(agyKernel.accountLimits, isEmpty);
        expect(transcript.stats!.limits, isEmpty);
        expect(transcript.stats!.limitsState, LimitsState.idle);

        agyKernel.dispose();
        claudeSession.kernel.dispose();
      });

      test('on Antigravity plugin, live context_usage updates during a turn and supersedes stale totals', () async {
        final previousPlugins = KernelPluginManager.current;
        KernelPluginManager.current = FakeAntigravityPluginManager();
        addTearDown(() => KernelPluginManager.current = previousPlugins);
        final providers = ModelProviders.memory();
        final answers = <String, Map<String, Object?>>{
          'get_context_usage': {
            'totalTokens': 0,
            'maxTokens': 400000,
            'categories': [
              {'name': 'Free space', 'tokens': 400000, 'kind': 'free'},
            ],
          },
        };
        final cli = FakeCli(answers: answers);
        final session = SessionRecord(
          id: 's-agy',
          cwd: '/p',
          title: 'mixed',
          updatedAt: DateTime(2026),
        );
        final agyKernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          KernelContext(
            cwd: '/p',
            resume: session,
            settings: const {'model': '@plugin:antigravity/gemini-4-neon'},
          ),
          providers: providers,
          start: (_) async => cli,
          // Replayed history from an earlier Claude turn sets a stale _toldContext.
          readHistory: (_) async => [
            {
              'type': 'assistant',
              'parent_tool_use_id': null,
              'message': {
                'id': 'msg_prev',
                'model': 'claude-sonnet-5',
                'role': 'assistant',
                'content': const [],
                'usage': {'input_tokens': 50000, 'output_tokens': 500},
              },
            },
          ],
        );
        final transcript = Transcript();
        agyKernel.events.listen(transcript.apply);

        agyKernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();
        // Launching on Antigravity ACP supersedes the stale Claude total with agy's count.
        expect(transcript.usage!.used, 0);
        expect(transcript.usage!.window, 400000);

        // Live context_usage from agy updates immediately mid-turn.
        cli.push({
          'type': 'system',
          'subtype': 'context_usage',
          'usage': {
            'totalTokens': 9800,
            'maxTokens': 1048576,
            'categories': [
              {'name': 'System prompt', 'tokens': 8000, 'kind': 'used'},
              {'name': 'Messages', 'tokens': 1800, 'kind': 'used'},
              {'name': 'Free space', 'tokens': 1038776, 'kind': 'free'},
            ],
          },
        });
        await pumpEventQueue();
        expect(transcript.usage!.used, 9800);
        expect(transcript.usage!.window, 1048576);

        // A second mid-turn update refreshes again before result.
        cli.push({
          'type': 'system',
          'subtype': 'context_usage',
          'usage': {
            'totalTokens': 15200,
            'maxTokens': 1048576,
            'categories': [
              {'name': 'System prompt', 'tokens': 8000, 'kind': 'used'},
              {'name': 'Messages', 'tokens': 7200, 'kind': 'used'},
              {'name': 'Free space', 'tokens': 1033376, 'kind': 'free'},
            ],
          },
        });
        await pumpEventQueue();
        expect(transcript.usage!.used, 15200);

        // Turn end refreshes final breakdown and still supersedes any stale total.
        answers['get_context_usage'] = {
          'totalTokens': 16000,
          'maxTokens': 1048576,
          'categories': [
            {'name': 'System prompt', 'tokens': 8000, 'kind': 'used'},
            {'name': 'Messages', 'tokens': 8000, 'kind': 'used'},
            {'name': 'Free space', 'tokens': 1032576, 'kind': 'free'},
          ],
        };
        cli.push({'type': 'result', 'subtype': 'success'});
        await pumpEventQueue();
        expect(transcript.usage!.used, 16000);
        expect(transcript.usage!.window, 1048576);

        agyKernel.dispose();
      });
    });

    test('one that exits while starting says what it printed', () async {
      final cli = _SilentCli();
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => cli,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push(
        ClaudeExit.message(
          1,
          '--dangerously-skip-permissions cannot be used with root/sudo '
          'privileges for security reasons',
        ),
      );
      await pumpEventQueue();
      expect(kernel.health.status, KernelHealthStatus.failed);
      expect(kernel.health.message, 'Claude Code stopped');
      expect(kernel.health.detail, contains('root/sudo privileges'));
      kernel.dispose();
    });

    test('one too old for an option it is started with says to update it, '
        'and which one ran', () async {
      final cli = _SilentCli();
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => cli,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push(
        ClaudeExit.message(
          1,
          "error: unknown option '--prompt-suggestions'",
          executable: '/Users/u/.nvm/versions/node/v22/bin/claude',
        ),
      );
      await pumpEventQueue();
      expect(kernel.health.status, KernelHealthStatus.failed);
      expect(kernel.health.message, contains('older than BaoCode needs'));
      expect(kernel.health.detail, contains('--prompt-suggestions'));
      expect(
        kernel.health.detail,
        contains('/Users/u/.nvm/versions/node/v22/bin/claude'),
      );
      kernel.dispose();
    });

    test('one too old is passed over for a newer one, started in its place: '
        'the turn goes on there', () async {
      final old = _SilentCli();
      final newer = FakeCli();
      final rejected = <(String, String)>[];
      var starts = 0;
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => [old, newer][starts++],
        rejectTooOld: (cwd, executable) async {
          rejected.add((cwd, executable));
          return true;
        },
      );
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      old.push(
        ClaudeExit.message(
          1,
          "error: unknown option '--prompt-suggestions'",
          executable: '/usr/local/bin/claude',
        ),
      );
      await pumpEventQueue();
      expect(rejected, [('/p', '/usr/local/bin/claude')]);
      expect(starts, 2);
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(newer.users, hasLength(1));
      expect(shown(transcript), isNot(contains(startsWith('notice error'))));
      kernel.dispose();
    });

    test('one too old with none newer to run says to update it', () async {
      final cli = _SilentCli();
      var starts = 0;
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async {
          starts++;
          return cli;
        },
        rejectTooOld: (_, _) async => false,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push(
        ClaudeExit.message(
          1,
          "error: unknown option '--prompt-suggestions'",
          executable: '/usr/local/bin/claude',
        ),
      );
      await pumpEventQueue();
      expect(starts, 1);
      expect(kernel.health.status, KernelHealthStatus.failed);
      expect(kernel.health.message, contains('older than BaoCode needs'));
      expect(kernel.health.detail, contains('/usr/local/bin/claude'));
      kernel.dispose();
    });

    test(
      'a crash fails the turn and says why; retrying starts again',
      () async {
        var starts = 0;
        late FakeCli cli;
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(cwd: '/p'),
          start: (_) async {
            starts++;
            return cli = FakeCli();
          },
        );
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);
        kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
        await pumpEventQueue();
        cli.push(
          ClaudeExit.message(1, 'Error: Invalid API key · Please run /login'),
        );
        await pumpEventQueue();
        expect(transcript.activeTurn, isNull);
        expect(kernel.health.status, KernelHealthStatus.failed);
        expect(kernel.health.message, contains('not logged in'));
        expect(
          shown(transcript).last,
          'notice error: Claude Code stopped unexpectedly',
        );

        kernel.restart();
        await pumpEventQueue();
        expect(starts, 2);
        expect(kernel.health.status, KernelHealthStatus.ready);
        kernel.dispose();
      },
    );

    test('not logged in on a host over SSH, it says the Mac\'s keychain '
        'may be why, and what to do', () async {
      late FakeCli cli;
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: 'ssh://home-imac/Users/me/p'),
        start: (_) async => cli = FakeCli(),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      cli.push(
        ClaudeExit.message(1, 'Error: Invalid API key · Please run /login'),
      );
      await pumpEventQueue();
      expect(kernel.health.message, contains('home-imac'));
      expect(kernel.health.message, contains('security unlock-keychain'));
      expect(kernel.health.message, contains('CLAUDE_CODE_OAUTH_TOKEN'));
      kernel.dispose();
    });

    test('org-disabled Claude subscription 403 on SSH does not append '
        'keychain/not-logged-in hint', () async {
      late FakeCli cli;
      final transcript = Transcript();
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: 'ssh://home-imac/Users/me/p'),
        start: (_) async => cli = FakeCli(),
      );
      final sub = kernel.events.listen(transcript.apply);
      addTearDown(sub.cancel);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      const orgError =
          'Your organization has disabled Claude subscription access for '
          'Claude Code · Use an Anthropic API key instead, or ask your admin '
          'to enable access';
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': true,
        'api_error_status': 403,
        'api_error_code': 'oauth_not_allowed_for_organization',
        'api_error_type': 'permission_error',
        'result': orgError,
      });
      await pumpEventQueue();
      final notice = shown(transcript).last;
      expect(notice, 'notice error: $orgError');
      expect(notice, isNot(contains('security unlock-keychain')));
      expect(notice, isNot(contains('not logged in')));

      // Even on stderr exit without structured fields, the org-disabled phrase
      // must not be rewritten to the not-logged-in hint.
      cli.push(ClaudeExit.message(1, orgError));
      await pumpEventQueue();
      expect(
        kernel.health.message,
        isNot(contains('security unlock-keychain')),
      );
      expect(kernel.health.message, isNot(contains('not logged in')));
      kernel.dispose();
    });

    test('a model\'s context and effort are picked beside it, and read '
        'back from the CLI', () async {
      Map<String, Object?> model(
        String value,
        String resolved, [
        List<String> efforts = const [],
      ]) => {
        'value': value,
        'resolvedModel': resolved,
        'displayName': value,
        'description': '',
        if (efforts.isNotEmpty) 'supportsEffort': true,
        if (efforts.isNotEmpty) 'supportedEffortLevels': efforts,
      };
      // Each start a CLI of its own, compacting where it was told at start
      // (400K by the user's settings), not where it is told after.
      final clis = <FakeCli>[];
      final launches = <ClaudeLaunch>[];
      FakeCli start(ClaudeLaunch launch) => FakeCli(
        answers: {
          'initialize': {
            'commands': const [],
            'models': [
              {
                ...model('default', 'claude-opus-4-6'),
                'displayName': 'Default (recommended)',
              },
              model('opus', 'claude-opus-4-6', ['low', 'high']),
              model('opus[1m]', 'claude-opus-4-6[1m]', ['low', 'high']),
              model('fable[1m]', 'claude-fable-5-2', ['low', 'max']),
              model('haiku', 'claude-haiku-4-5'),
            ],
          },
          'get_settings': {
            'applied': {'model': 'claude-opus-4-6[1m]', 'effort': 'low'},
          },
          'get_context_usage': {
            'categories': const [],
            'totalTokens': 1000,
            'maxTokens': launch.autocompact ?? 400000,
            'rawMaxTokens': launch.autocompact ?? 400000,
          },
        },
      );
      // As the last agent had it.
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(
          cwd: '/p',
          settings: {'model': 'opus', 'context': '400k', 'effort': 'high'},
        ),
        start: (launch) async {
          launches.add(launch);
          final cli = start(launch);
          clis.add(cli);
          return cli;
        },
      );
      List<String> labels(List<KernelOption> options) => [
        for (final option in options) option.label,
      ];

      // Shown as picked before it starts, the context too.
      expect(kernel.contextSize.selected, '400k');
      expect(kernel.contextWindow, 400000);
      kernel.prepare();
      await pumpEventQueue();
      expect(launches.single.model, 'opus');
      expect(launches.single.effort, 'high');
      expect(launches.single.autocompact, 400000);
      expect(
        launches.single.arguments,
        containsAllInOrder(['--autocompact', '400000']),
      );
      // Past 200K: the model's 1M variant.
      expect(clis.single.requests('set_model').single['model'], 'opus[1m]');
      expect(clis.single.requests('apply_flag_settings'), isEmpty);

      // A model and its 1M variant are one.
      expect(labels(kernel.model.options), [
        'Default',
        'opus',
        'fable[1m]',
        'haiku',
      ]);
      expect(kernel.model.selected, 'opus');
      expect(labels(kernel.contextSize.optionsFor('opus')), [
        '200K',
        '400K',
        '1M',
      ]);
      // One with no 1M variant listed holds 1M too (the CLI no longer
      // lists them).
      expect(labels(kernel.contextSize.optionsFor('haiku')), [
        '200K',
        '400K',
        '1M',
      ]);
      // Where it compacts, as the CLI reports it.
      expect(kernel.contextSize.selected, '400k');
      expect(labels(kernel.effort.optionsFor('fable')), ['Low', 'Max']);
      expect(kernel.effort.optionsFor('haiku'), isEmpty);
      // What the CLI has in effect, not what was asked.
      expect(kernel.effort.selected, 'low');

      // Another context is shown as picked, the conversation left be: the
      // CLI takes it only at start, so it restarts as the next message is
      // sent, on the same session.
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      kernel.contextSize.select('opus', '1m');
      await pumpEventQueue();
      expect(kernel.contextSize.selected, '1m');
      clis.last.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 's1',
        'model': 'claude-opus-4-6[1m]',
      });
      clis.last.push({'type': 'result', 'subtype': 'success'});
      await pumpEventQueue();
      expect(launches, hasLength(1));
      expect(clis.first.closed, isFalse);
      expect(kernel.contextSize.selected, '1m');
      kernel.send(const KernelTurn(id: 'u2', text: 'go on'));
      await pumpEventQueue();
      expect(clis.first.closed, isTrue);
      expect(launches.last.resume, 's1');
      expect(launches.last.autocompact, 1000000);
      expect(clis.last.users.single['uuid'], 'u2');
      expect(kernel.contextSize.selected, '1m');
      clis.last.push({'type': 'result', 'subtype': 'success'});
      await pumpEventQueue();

      // The model it goes with is switched to straight away.
      kernel.contextSize.select('opus', '200k');
      await pumpEventQueue();
      expect(clis.last.requests('set_model').last['model'], 'opus');
      expect(kernel.contextSize.selected, '200k');
      expect(launches, hasLength(2));
      kernel.send(const KernelTurn(id: 'u3', text: 'more'));
      await pumpEventQueue();
      expect(launches, hasLength(3));
      expect(launches.last.model, 'opus');
      expect(launches.last.autocompact, 200000);
      expect(kernel.contextSize.selected, '200k');
      clis.last.push({'type': 'result', 'subtype': 'success'});
      await pumpEventQueue();

      // Another model's effort switches to it first.
      kernel.effort.select('fable', 'max');
      // Shown as picked while the CLI makes the change.
      expect(kernel.effort.selected, 'max');
      await pumpEventQueue();
      final cli = clis.last;
      expect(cli.requests('set_model').last['model'], 'fable[1m]');
      expect(cli.requests('apply_flag_settings').last['settings'], {
        'effortLevel': 'max',
      });
      // Asked what is in effect only once the change is done.
      final order = [
        for (final message in cli.written)
          if (message['type'] == 'control_request')
            (message['request'] as Map)['subtype'],
      ];
      expect(
        order.lastIndexOf('get_settings'),
        greaterThan(order.lastIndexOf('apply_flag_settings')),
      );
      expect(launches, hasLength(3));
      kernel.dispose();
    });

    test('mode and approvals are picked apart', () async {
      final cli = FakeCli();
      final launches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(
          cwd: '/p',
          settings: {'mode': 'plan', 'permission': 'acceptEdits'},
        ),
        start: (launch) async {
          launches.add(launch);
          return cli;
        },
      );
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);
      List<Object?> modesSent() => [
        for (final request in cli.requests('set_permission_mode'))
          request['mode'],
      ];
      List<Object?> notes(int i) => [
        for (final part
            in ((cli.users[i]['message'] as Map)['content'] as List)
                .cast<Map<Object?, Object?>>()
                .toList()
                .reversed
                .skip(1))
          part['text'],
      ];

      // Plan is entered once started, so the CLI keeps the approvals.
      kernel.prepare();
      await pumpEventQueue();
      expect(launches.single.permissionMode, 'acceptEdits');
      expect(modesSent(), ['plan']);

      // Ask keeps the approvals, and is only said to the model, unseen.
      kernel.mode.select('ask');
      expect(modesSent(), ['plan', 'acceptEdits']);
      expect(kernel.permission.selected, 'acceptEdits');
      kernel.send(const KernelTurn(id: 'u1', text: 'why is it slow?'));
      await pumpEventQueue();
      final content = ((cli.users.single['message'] as Map)['content'] as List)
          .cast<Map<Object?, Object?>>();
      expect(content.last['text'], 'why is it slow?');
      expect(notes(0), [contains('in Ask mode')]);
      cli.push({...cli.users.single, 'isReplay': true});
      await pumpEventQueue();
      expect(shown(transcript), ['user: why is it slow?']);

      // An approval the CLI takes up in Ask stays in Ask.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'permissionMode': 'default',
      });
      await pumpEventQueue();
      expect(kernel.mode.selected, 'ask');
      expect(kernel.permission.selected, 'default');

      // Out of Ask: the CLI is told nothing, the model once.
      kernel.mode.select('agent');
      kernel.permission.select('bypassPermissions');
      // Full access is the CLI accepting edits, the rest approved here.
      expect(modesSent(), ['plan', 'acceptEdits', 'acceptEdits']);
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      kernel.send(const KernelTurn(id: 'u2', text: 'fix it'));
      kernel.send(const KernelTurn(id: 'u3', text: 'and test it'));
      await pumpEventQueue();
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(notes(1), [contains('left Ask mode')]);
      expect(notes(2), isEmpty);

      // Changes the CLI makes itself move the picks along.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'permissionMode': 'plan',
      });
      await pumpEventQueue();
      expect(kernel.mode.selected, 'plan');
      expect(kernel.permission.selected, 'bypassPermissions');
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'permissionMode': 'default',
      });
      await pumpEventQueue();
      expect(kernel.mode.selected, 'agent');
      expect(kernel.permission.selected, 'default');
      expect(modesSent(), hasLength(3), reason: 'nothing echoed back');
      expect(
        kernel.permission.options.last,
        isA<KernelOption>().having((o) => o.caution, 'caution', isTrue),
      );
      kernel.dispose();
    });

    test('the last turn\'s reply: all the agent said since the last '
        'message, in order', () async {
      final cli = FakeCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      Future<void> say(String id, String text) async {
        cli.push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': id,
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': text},
            ],
          },
        });
        await pumpEventQueue();
      }

      expect(session.lastTurnReply, isNull);
      session.send(const ComposerMessage(text: 'one'));
      await pumpEventQueue();
      await say('m1', 'Old answer.');
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'session_id': 's',
      });
      await pumpEventQueue();
      expect(session.lastTurnReply, 'Old answer.');
      session.send(const ComposerMessage(text: 'two'));
      await pumpEventQueue();
      expect(session.lastTurnReply, isNull);
      await say('m2', 'Looking.');
      await say('m3', 'Option 1 or 2?');
      expect(session.lastTurnReply, 'Looking.\n\nOption 1 or 2?');
    });

    test('a status row stays at the end all through a turn, hidden where '
        'something else says so', () async {
      final cli = FakeCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
        quietAfterText: const Duration(milliseconds: 200),
      );
      ChatItem last() => session.itemAt(session.itemCount - 1);
      ChatItem beforeLast() => session.itemAt(session.itemCount - 2);
      Matcher row({required bool visible}) =>
          isA<LiveStatusItem>().having((i) => i.visible, 'visible', visible);
      Future<void> push(Map<String, Object?> message) async {
        cli.push(message);
        await pumpEventQueue();
      }

      Map<String, Object?> status(String? value) => {
        'type': 'system',
        'subtype': 'status',
        'status': value,
      };

      session.send(const ComposerMessage(text: 'hi'));
      await pumpEventQueue();
      // At once, before the CLI says it asked the model.
      expect(
        last(),
        isA<LiveStatusItem>().having(
          (i) => i.label,
          'label',
          'Planning next move',
        ),
      );
      // Its word that it did changes nothing.
      await push(status('requesting'));
      expect(last(), isA<LiveStatusItem>());
      Future<void> stream(Map<String, Object?> event) =>
          push({'type': 'stream_event', 'event': event});
      // Its message begun, nothing of it shown yet: a proxy may hold a
      // thought back for minutes.
      final begun = DateTime.now();
      await stream({
        'type': 'message_start',
        'message': {'id': 'm1'},
      });
      expect(last(), isA<LiveStatusItem>());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final blockAt = DateTime.now();
      // Its thought shows instead, saying so itself while under way; timed
      // from the message's start.
      await stream({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'thinking', 'thinking': ''},
      });
      expect(last(), row(visible: false));
      final started = (beforeLast() as ThinkingItem).startedAt!;
      expect(started.isBefore(begun), isFalse);
      expect(started.isBefore(blockAt), isTrue);
      await stream({'type': 'content_block_stop', 'index': 0});
      // Between its blocks it is at work still.
      expect(last(), row(visible: true));
      expect(
        last(),
        isA<LiveStatusItem>().having((i) => i.whimsical, 'whimsical', isTrue),
      );

      await push(status('compacting'));
      expect(
        last(),
        isA<LiveStatusItem>().having(
          (i) => i.label,
          'label',
          'Compacting conversation',
        ),
      );
      await push(status(null));
      expect(
        last(),
        isA<LiveStatusItem>().having(
          (i) => i.label,
          'label',
          'Planning next move',
        ),
      );

      // Its text shows above it, hidden: most often something follows at
      // once. Unless all is quiet for a while.
      await stream({
        'type': 'content_block_start',
        'index': 1,
        'content_block': {'type': 'text', 'text': ''},
      });
      await stream({
        'type': 'content_block_delta',
        'index': 1,
        'delta': {'type': 'text_delta', 'text': 'Looking.'},
      });
      expect(last(), row(visible: false));
      expect(beforeLast(), isA<AssistantTextItem>());
      await stream({'type': 'content_block_stop', 'index': 1});
      expect(last(), row(visible: false));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      // More of anything times it anew.
      await push(status('requesting'));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(last(), row(visible: false));
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(last(), row(visible: true));

      // And a tool at work, and done.
      await push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'm2',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 't1',
              'name': 'Read',
              'input': {'file_path': '/p/a.txt'},
            },
          ],
        },
      });
      expect(last(), row(visible: true));
      expect(
        beforeLast(),
        isA<ToolCallItem>().having(
          (i) => i.status,
          'status',
          ToolStatus.running,
        ),
      );
      await push({
        'type': 'user',
        'parent_tool_use_id': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'a'},
          ],
        },
      });
      expect(last(), row(visible: true));
      expect(
        beforeLast(),
        isA<ToolCallItem>().having(
          (i) => i.status,
          'status',
          ToolStatus.succeeded,
        ),
      );

      await push(status('requesting'));
      await push({'type': 'result', 'subtype': 'success', 'is_error': false});
      expect(last(), isA<ToolCallItem>(), reason: 'the turn is over');
      session.dispose();
    });

    test('images go as content blocks, and come back in the echo', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      final image = ImageAttachment(
        bytes: Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]),
        mediaType: 'image/png',
      );
      kernel.send(KernelTurn(id: 'u1', text: 'what is this?', images: [image]));
      expect((transcript.itemAt(0) as UserMessageItem).images, [image]);
      await pumpEventQueue();
      final content = ((cli.users.single['message'] as Map)['content'] as List)
          .cast<Map<Object?, Object?>>();
      expect(content.map((block) => block['type']), ['image', 'text']);
      expect(content.first['source'], {
        'type': 'base64',
        'media_type': 'image/png',
        'data': base64Encode(image.bytes),
      });

      // The CLI echoes the message (as it keeps it in its history).
      cli.push({...cli.users.single, 'isReplay': true});
      await pumpEventQueue();
      expect(transcript.length, 1);
      final echoed = transcript.itemAt(0) as UserMessageItem;
      expect(echoed.text, 'what is this?');
      expect(echoed.images.single.bytes, image.bytes);
      kernel.dispose();
    });

    test('a numbered image goes named, and comes back numbered', () async {
      final cli = FakeCli();
      final (:kernel, :transcript, events: _) = claude(cli);
      final image = ImageAttachment(
        bytes: Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]),
        mediaType: 'image/png',
        number: 3,
      );
      kernel.send(
        KernelTurn(id: 'u1', text: '[Image #3] 是什么', images: [image]),
      );
      await pumpEventQueue();
      final content = ((cli.users.single['message'] as Map)['content'] as List)
          .cast<Map<Object?, Object?>>();
      expect(content.map((block) => block['type']), ['text', 'image', 'text']);
      expect(content.first['text'], '[Image #3]');

      cli.push({...cli.users.single, 'isReplay': true});
      await pumpEventQueue();
      final echoed = transcript.itemAt(0) as UserMessageItem;
      expect(echoed.text, '[Image #3] 是什么', reason: 'its name is not text');
      expect(echoed.images.single.number, 3);
      kernel.dispose();
    });

    test('images pasted in Claude Code are numbered as it numbered them', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      final picture = {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': 'image/png',
          'data': base64Encode(const [0x89, 0x50, 0x4E, 0x47]),
        },
      };
      translator.translate({
        'type': 'user',
        'uuid': 'p',
        'imagePasteIds': [2, 3],
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '[Image #3] 比 [Image #2] 好'},
            picture,
            picture,
          ],
        },
      });
      final message = transcript.itemAt(0) as UserMessageItem;
      expect(message.text, '[Image #3] 比 [Image #2] 好');
      expect(message.images.map((image) => image.number), [2, 3]);
    });

    test('a command keeps the images sent with it', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      translator.translate({
        'type': 'user',
        'uuid': 'g',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '[Image #4]'},
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/png',
                'data': base64Encode(const [0x89, 0x50, 0x4E, 0x47]),
              },
            },
            {
              'type': 'text',
              'text':
                  '<command-name>/goal</command-name>\n'
                  '<command-message>goal</command-message>\n'
                  '<command-args>[Image #4] 把这个作为默认值</command-args>',
            },
          ],
        },
      });
      final message = transcript.itemAt(0) as UserMessageItem;
      expect(message.text, '/goal [Image #4] 把这个作为默认值');
      expect(message.images.single.number, 4);
    });

    group('goal', () {
      Map<String, Object?> saidText(String text) => {
        'type': 'assistant',
        'uuid': 'a-${text.hashCode}',
        'timestamp': '2026-10-05T10:00:00Z',
        'message': {
          'id': 'm-${text.hashCode}',
          'model': '<synthetic>',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      };
      Map<String, Object?> told(String text, {bool meta = false}) => {
        'type': 'user',
        'uuid': 'u-${text.hashCode}',
        'isMeta': ?(meta ? true : null),
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      };

      test('its answers to /goal and checks do not show, and have it '
          'asked afresh', () {
        final transcript = Transcript();
        var seq = 0;
        var said = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
          goalSaid: () => said++,
        );
        translator.translate(saidText('Goal set: all tests pass'));
        translator.translate(
          told('Stop hook feedback:\n[all tests pass]: 2 still fail'),
        );
        translator.translate(
          saidText(
            'Goal active: all tests pass (3 turns)\n'
            'Last check: 1 still fails',
          ),
        );
        translator.translate(
          saidText('No goal set. Usage: `/goal <condition>`'),
        );
        translator.translate(saidText('Goal cleared: ship it'));
        expect(said, 5);
        // Not made out from the words: the kernel reads how it stands.
        expect(transcript.goal, isNull);
        expect(shown(transcript), isEmpty);
      });

      test('the check a client asks for does not show; one typed does', () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        );
        // As Claude Code replays them.
        String goal(String args) =>
            '<command-name>/goal</command-name>\n'
            '            <command-message>goal</command-message>\n'
            '            <command-args>$args</command-args>';
        translator.translate(told(goal('')));
        translator.translate(told(goal('tests pass')));
        expect(shown(transcript), ['user: /goal tests pass']);
      });

      test('a kept session has it as it stood, not once over', () {
        Map<String, Object?> status(Map<String, Object?> record) => {
          'type': 'attachment',
          'timestamp': '2026-10-05T10:00:00Z',
          'attachment': {'type': 'goal_status', ...record},
        };
        Transcript replay(List<Map<String, Object?>> records) {
          final transcript = Transcript();
          var seq = 0;
          final translator = ClaudeTranslator(
            emit: transcript.apply,
            nextSeq: () => ++seq,
          )..replaying = true;
          records.forEach(translator.translate);
          translator.endReplay();
          return transcript;
        }

        final set = status({
          'condition': 'lint clean',
          'met': false,
          'sentinel': true,
        });
        final checked = status({
          'condition': 'lint clean',
          'met': false,
          'reason': '3 left',
        });
        final working = replay([set, checked]).goal;
        expect(working?.condition, 'lint clean');
        expect(working?.state, GoalState.active);
        expect(working?.lastReason, '3 left');
        expect(working?.checks, 1);
        expect(working?.setAt, DateTime.utc(2026, 10, 5, 10).toLocal());

        final met = status({
          'condition': 'lint clean',
          'met': true,
          'reason': 'clean',
          'iterations': 2,
          'durationMs': 5000,
        });
        expect(replay([set, checked, met]).goal, isNull);
      });

      test(
        'a kept session\'s goal records are read back, last or not',
        () async {
          final dir = Directory.systemTemp.createTempSync('goal');
          addTearDown(() => dir.deleteSync(recursive: true));
          final file = File('${dir.path}/s.jsonl')
            ..writeAsStringSync(
              [
                {
                  'type': 'user',
                  'uuid': 'u1',
                  'parentUuid': null,
                  'message': {'role': 'user', 'content': 'hi'},
                },
                {
                  'type': 'attachment',
                  'uuid': 'g1',
                  'parentUuid': 'u1',
                  'attachment': {
                    'type': 'goal_status',
                    'condition': 'tests pass',
                    'met': false,
                    'sentinel': true,
                  },
                },
                {
                  'type': 'attachment',
                  'uuid': 'x1',
                  'parentUuid': 'g1',
                  'attachment': {'type': 'hook_success'},
                },
              ].map(jsonEncode).join('\n'),
            );
          final kept = await ClaudeStorage.read(
            SessionRecord(
              id: 's',
              title: '',
              updatedAt: DateTime(2026),
              cwd: '/p',
              path: file.path,
            ),
          );
          expect(kept.map((entry) => entry['uuid']), ['u1', 'g1']);
        },
      );

      test('set while the agent works, it is taken up at once: queued, '
          'then the turn stopped', () async {
        final cli = FakeCli();
        final descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (context) => ClaudeCodeKernel(
            MockKernels.claudeCode,
            context,
            start: (_) async => cli,
          ),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        session.send(const ComposerMessage(text: 'work'));
        await pumpEventQueue();
        expect(session.isStreaming, isTrue);

        session.setGoal('  tests pass ');
        await pumpEventQueue();
        final goal = cli.users.last;
        expect((goal['message'] as Map)['content'], [
          {'type': 'text', 'text': '/goal tests pass'},
        ]);
        // Stopped after it is sent: it is what the CLI takes up next.
        final interrupt = cli.written.indexWhere(
          (message) =>
              message['type'] == 'control_request' &&
              (message['request'] as Map)['subtype'] == 'interrupt',
        );
        expect(interrupt, greaterThan(cli.written.indexOf(goal)));
        expect(session.isStreaming, isFalse);
      });

      test('a proposed goal is a step with its condition', () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        );
        translator.translate({
          'type': 'assistant',
          'uuid': 'p',
          'message': {
            'id': 'mp',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'ProposeGoal',
                'input': {'condition': 'all tests pass\nand lint is clean'},
              },
            ],
          },
        });
        final step = transcript.itemAt(0) as ToolCallItem;
        expect(step.kind, ToolKind.goal);
        expect(step.target, 'all tests pass and lint is clean');
        expect(step.output, 'all tests pass\nand lint is clean');
      });

      test('the hooks say whether one is in effect, and which', () {
        expect(
          hookedGoal({
            'hooks': [
              {
                'event': 'Stop',
                'source': 'userSettings',
                'type': 'command',
                'commandText': 'say done',
              },
              {
                'event': 'Stop',
                'source': 'sessionHook',
                'type': 'prompt',
                'commandText': 'tests pass',
              },
            ],
          }),
          'tests pass',
        );
        expect(hookedGoal({'hooks': []}), isNull);

        final kept = KernelGoal('tests pass', checks: 2);
        expect(goalInEffect(kept, 'tests pass'), same(kept));
        // Gone from the hooks: over, though not kept as so (yet).
        expect(goalInEffect(kept, null), isNull);
        // Set anew, not kept yet.
        expect(goalInEffect(kept, 'ship it'), KernelGoal('ship it'));
        final met = KernelGoal('tests pass', state: GoalState.met);
        expect(goalInEffect(met, null), same(met));
      });

      group('as Claude Code has it', () {
        Map<String, Object?> status(Map<String, Object?> record) => {
          'type': 'attachment',
          'timestamp': '2026-10-05T10:00:00Z',
          'attachment': {'type': 'goal_status', ...record},
        };
        Map<String, Object?> set(String condition) =>
            status({'condition': condition, 'met': false, 'sentinel': true});
        // A goal in effect, as `get_hooks_listing` lists it.
        Map<String, Object?> hook(String condition) => {
          'event': 'Stop',
          'matcher': '',
          'source': 'sessionHook',
          'type': 'prompt',
          'commandText': condition,
        };
        const idle = {
          'type': 'system',
          'subtype': 'session_state_changed',
          'state': 'idle',
        };
        const done = {
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
        };

        ({ClaudeCodeKernel kernel, Transcript transcript, FakeCli cli}) start(
          Map<String, Object?> hooks,
          List<Map<String, Object?>> Function() records, {
          SessionRecord? resume,
        }) {
          final cli = FakeCli(answers: {'get_hooks_listing': hooks});
          final kernel = ClaudeCodeKernel(
            MockKernels.claudeCode,
            KernelContext(cwd: '/p', resume: resume),
            start: (_) async => cli,
            readGoal: (cwd, id) async => records(),
          );
          addTearDown(kernel.dispose);
          final transcript = Transcript();
          kernel.events.listen(transcript.apply);
          return (kernel: kernel, transcript: transcript, cli: cli);
        }

        test('set, checked and met, read afresh each time', () async {
          final hooks = <String, Object?>{'hooks': []};
          var records = <Map<String, Object?>>[];
          final (:kernel, :transcript, :cli) = start(hooks, () => records);
          kernel.send(const KernelTurn(id: 'u1', text: '/goal tests pass'));
          await pumpEventQueue();
          cli.push({'type': 'system', 'subtype': 'init', 'session_id': 's1'});

          hooks['hooks'] = [hook('tests pass')];
          records = [set('tests pass')];
          cli.push(saidText('Goal set: tests pass'));
          await pumpEventQueue();
          expect(transcript.goal?.condition, 'tests pass');
          expect(transcript.goal?.state, GoalState.active);
          expect(
            transcript.goal?.setAt,
            DateTime.utc(2026, 10, 5, 10).toLocal(),
          );

          records = [
            ...records,
            status({
              'condition': 'tests pass',
              'met': false,
              'reason': '2 fail',
            }),
          ];
          cli.push(
            told('Stop hook feedback:\n[tests pass]: 2 fail', meta: true),
          );
          await pumpEventQueue();
          expect(transcript.goal?.checks, 1);
          expect(transcript.goal?.lastReason, '2 fail');

          // Met: Claude Code says nothing of it but in what it keeps.
          hooks['hooks'] = [];
          records = [
            ...records,
            status({
              'condition': 'tests pass',
              'met': true,
              'iterations': 2,
              'durationMs': 5000,
            }),
          ];
          cli
            ..push(done)
            ..push(idle);
          await pumpEventQueue();
          expect(transcript.goal?.state, GoalState.met);
          expect(transcript.goal?.duration, const Duration(seconds: 5));
          // Read the same again: nothing new is reported.
          final reported = transcript.goal;
          cli.push(idle);
          await pumpEventQueue();
          expect(transcript.goal, same(reported));
          // Nothing is asked of it in the conversation.
          expect(
            cli.users.where(
              (message) => ((message['message'] as Map)['content'] as List).any(
                (block) => (block as Map)['text'] == '/goal',
              ),
            ),
            isEmpty,
          );
        });

        test('one given up on is not met', () async {
          final hooks = <String, Object?>{'hooks': []};
          var records = <Map<String, Object?>>[];
          final (:kernel, :transcript, :cli) = start(hooks, () => records);
          kernel.send(const KernelTurn(id: 'u1', text: 'go'));
          await pumpEventQueue();
          cli.push({'type': 'system', 'subtype': 'init', 'session_id': 's1'});
          records = [
            set('ship it'),
            status({
              'condition': 'ship it',
              'met': false,
              'failed': true,
              'reason': 'no access',
            }),
          ];
          cli
            ..push(done)
            ..push(idle);
          await pumpEventQueue();
          expect(transcript.goal?.state, GoalState.failed);
          expect(transcript.goal?.lastReason, 'no access');
        });

        test('resumed: one over before is not shown, nor one Claude Code did '
            'not take up again', () async {
          final hooks = <String, Object?>{'hooks': []};
          final records = [
            set('docs built'),
            status({'condition': 'docs built', 'met': true, 'iterations': 1}),
            set('lint clean'),
          ];
          final (:kernel, :transcript, :cli) = start(
            hooks,
            () => records,
            resume: SessionRecord(
              id: 's0',
              title: '',
              updatedAt: DateTime(2026),
              cwd: '/p',
            ),
          );
          kernel.send(const KernelTurn(id: 'u1', text: 'go'));
          await pumpEventQueue();
          expect(cli.requests('get_hooks_listing'), isNotEmpty);
          expect(transcript.goal, isNull);

          // In effect after all: as kept.
          hooks['hooks'] = [hook('lint clean')];
          cli.push(idle);
          await pumpEventQueue();
          expect(transcript.goal?.condition, 'lint clean');
          expect(
            transcript.goal?.setAt,
            DateTime.utc(2026, 10, 5, 10).toLocal(),
          );
        });
      });
    });

    test('lists MCP servers; toggling and signing in go to the CLI', () async {
      final cli = FakeCli(
        answers: {
          'mcp_status': {
            'mcpServers': [
              {
                'name': 'github',
                'status': 'connected',
                'scope': 'user',
                'serverInfo': {'name': 'github', 'version': '1.0.0'},
                'tools': [
                  {'name': 'search_issues'},
                ],
              },
              {'name': 'linear', 'status': 'needs-auth', 'scope': 'user'},
              {
                'name': 'db',
                'status': 'failed',
                'scope': 'project',
                'error': 'ECONNREFUSED',
              },
            ],
          },
          'mcp_authenticate': {
            'authUrl': 'https://example.com/authorize',
            'requiresUserAction': true,
          },
        },
      );
      final (:kernel, transcript: _, events: _) = claude(cli);
      expect(kernel.mcpServers, isNull);
      kernel.refreshMcpServers();
      await pumpEventQueue();
      final servers = kernel.mcpServers!;
      expect(servers.map((s) => s.status), [
        McpServerStatus.connected,
        McpServerStatus.needsAuth,
        McpServerStatus.failed,
      ]);
      expect(servers.first.tools, ['search_issues']);
      expect(servers.first.version, '1.0.0');
      expect(servers.last.error, 'ECONNREFUSED');
      expect(servers.where((s) => s.needsAttention), hasLength(2));

      kernel.setMcpServerEnabled('github', false);
      // Shown as asked until the CLI says otherwise.
      expect(kernel.mcpServers!.first.status, McpServerStatus.disabled);
      kernel.reconnectMcpServer('db');
      expect(kernel.mcpServers!.last.status, McpServerStatus.pending);
      await pumpEventQueue();
      expect(cli.requests('mcp_toggle').single, {
        'subtype': 'mcp_toggle',
        'serverName': 'github',
        'enabled': false,
      });
      expect(cli.requests('mcp_reconnect').single['serverName'], 'db');
      expect(cli.requests('mcp_status'), hasLength(3));

      final page = await kernel.authenticateMcpServer('linear');
      expect(page, Uri.parse('https://example.com/authorize'));
      expect(cli.requests('mcp_authenticate').single['serverName'], 'linear');
      kernel.dispose();
    });

    test('a foreground subagent can move to the background', () async {
      final cli = FakeCli();
      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => cli,
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      session.send(const ComposerMessage(text: 'read a.txt with a subagent'));
      await pumpEventQueue();
      // The recorded run, up to its subagent starting in the foreground.
      for (final message in recorded('tasks')) {
        if (message['type'] == 'control_response' ||
            message['type'] == 'result') {
          continue;
        }
        cli.push(message);
        if (message['subtype'] == 'task_started' &&
            message['task_type'] == 'local_agent') {
          break;
        }
      }
      await pumpEventQueue();
      final index = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ].indexWhere((item) => item is AgentItem);
      expect(index, greaterThan(0));
      final terminal = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ].indexWhere((item) => item is TerminalItem);
      expect(
        session.moveToBackgroundAt(terminal),
        isNull,
        reason: 'the command already runs in the background',
      );

      session.moveToBackgroundAt(index)!();
      await pumpEventQueue();
      expect(
        cli.requests('background_tasks').single['tool_use_id'],
        'toolu_01HKNayPh69XKXcDa5WTvi9a',
      );
      cli.push({
        'type': 'system',
        'subtype': 'task_updated',
        'task_id': 'afe17d4da100207b1',
        'patch': {'is_backgrounded': true},
      });
      await pumpEventQueue();
      expect(session.moveToBackgroundAt(index), isNull);
      session.dispose();
    });

    test('a CLI that cannot start fails the turn with its reason', () async {
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async =>
            throw const ClaudeUnavailable('Claude Code is not installed'),
      );
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      expect(kernel.health.message, 'Claude Code is not installed');
      expect(transcript.activeTurn, isNull);
      expect(
        shown(transcript).last,
        'notice error: Claude Code is not installed',
      );
      kernel.dispose();
    });

    test('a project folder that is gone is told as such', () async {
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (_) async => throw const ClaudeFolderGone('/p'),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await pumpEventQueue();
      expect(kernel.health.status, KernelHealthStatus.failed);
      expect(kernel.health.missingFolder, '/p');
      kernel.dispose();
    });
  });

  test('full access is not the CLI\'s, which root cannot have', () async {
    final cli = FakeCli();
    final launches = <ClaudeLaunch>[];
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(
        cwd: '/p',
        settings: {'permission': 'bypassPermissions'},
      ),
      start: (launch) async {
        launches.add(launch);
        return cli;
      },
    );
    kernel.prepare();
    await pumpEventQueue();
    expect(launches.single.permissionMode, 'acceptEdits');
    expect(
      launches.single.arguments.where((a) => a.contains('dangerously')),
      isEmpty,
    );
    expect(kernel.permission.selected, 'bypassPermissions');
    kernel.dispose();
  });

  test('Claude Code is asked to cite code in the chat\'s format', () {
    final arguments = const ClaudeLaunch(cwd: '/p').arguments;
    final at = arguments.indexOf('--append-system-prompt');
    expect(at, isNot(-1));
    expect(arguments[at + 1], contains(ClaudeLaunch.citingCode));
    expect(ClaudeLaunch.citingCode, contains('```startLine:endLine:filepath'));
  });

  test('some of Claude Code\'s tools: the app\'s MCP servers alone, or the '
      'user\'s too', () {
    List<String> arguments({bool userServers = false}) => ClaudeLaunch(
      cwd: '/p',
      tools: const ['Bash', 'Read'],
      userServers: userServers,
    ).arguments;
    final only = arguments();
    expect(only[only.indexOf('--tools') + 1], 'Bash,Read');
    expect(only, contains('--strict-mcp-config'));
    final theirs = arguments(userServers: true);
    expect(theirs[theirs.indexOf('--tools') + 1], 'Bash,Read');
    expect(theirs, isNot(contains('--strict-mcp-config')));
  });

  test('the system prompt in a file: not on the command line, whose length '
      'Windows limits', () {
    const own = ClaudeLaunch(
      cwd: '/p',
      instructions: 'a bot',
      ownPrompt: true,
      tools: ['Read'],
      userServers: true,
    );
    final filed = own.withPromptFile('/t/prompt.md');
    expect(
      filed.arguments,
      containsAllInOrder(['--system-prompt-file', '/t/prompt.md']),
    );
    expect(filed.arguments, isNot(contains('a bot')));
    expect(filed.arguments, isNot(contains('--system-prompt')));
    expect(filed.systemPrompt, 'a bot');
    // Copied whole: its MCP servers kept.
    expect(filed.arguments, isNot(contains('--strict-mcp-config')));
    const appended = ClaudeLaunch(cwd: '/p', instructions: 'a workspace');
    final arguments = appended.withPromptFile('/t/prompt.md').arguments;
    expect(
      arguments,
      containsAllInOrder(['--append-system-prompt-file', '/t/prompt.md']),
    );
    expect(arguments, isNot(contains('--append-system-prompt')));
    expect(
      appended.systemPrompt,
      '${ClaudeLaunch.appendedSystemPrompt}\n\na workspace',
    );
  });

  group('commit attribution', () {
    /// What `--settings` gives Claude Code besides the environment always
    /// unset, if anything.
    Object? flagSettings(ClaudeLaunch launch) {
      final at = launch.arguments.indexOf('--settings');
      final settings = Map.of(
        jsonDecode(launch.arguments[at + 1]) as Map<String, Object?>,
      );
      if (jsonEncode(settings['env']) ==
          jsonEncode(ClaudeLaunch.unsetEnvironment)) {
        settings.remove('env');
      }
      return settings.isEmpty ? null : settings;
    }

    test('is the setting\'s, BaoCode when unset or unknown', () {
      expect(CommitAttribution.parse(null), CommitAttribution.baocode);
      expect(CommitAttribution.parse('none'), CommitAttribution.none);
      expect(CommitAttribution.parse('agent'), CommitAttribution.agent);
      expect(CommitAttribution.parse('claude'), CommitAttribution.baocode);
      expect(CommitAttribution.parse(1), CommitAttribution.baocode);
    });

    test('is passed as Claude Code\'s attribution setting, but for the '
        'agent\'s own', () {
      ClaudeLaunch launch(CommitAttribution attribution) =>
          ClaudeLaunch(cwd: '/p', attribution: attribution);
      expect(flagSettings(launch(CommitAttribution.baocode)), {
        'attribution': {
          'commit': 'Co-Authored-By: BaoCode <noreply@baocode.dev>',
          'pr': '🤖 Generated with [BaoCode](https://baocode.dev)',
        },
      });
      expect(flagSettings(launch(CommitAttribution.none)), {
        'attribution': {'commit': '', 'pr': ''},
      });
      expect(flagSettings(launch(CommitAttribution.agent)), isNull);
      expect(flagSettings(const ClaudeLaunch(cwd: '/p')), isNull);
      expect(
        flagSettings(
          const ClaudeLaunch(
            cwd: '/p',
            attribution: CommitAttribution.none,
            autoModeDuringPlan: false,
          ),
        ),
        {
          'attribution': {'commit': '', 'pr': ''},
          'useAutoModeDuringPlan': false,
        },
      );
    });

    test('is read as each session starts', () async {
      addTearDown(
        () => CommitAttribution.current = () => CommitAttribution.fallback,
      );
      final launches = <ClaudeLaunch>[];
      ClaudeCodeKernel start() => ClaudeCodeKernel(
        MockKernels.claudeCode,
        const KernelContext(cwd: '/p'),
        start: (launch) async {
          launches.add(launch);
          return FakeCli();
        },
      )..prepare();

      CommitAttribution.current = () => CommitAttribution.none;
      final first = start();
      await pumpEventQueue();
      CommitAttribution.current = () => CommitAttribution.agent;
      final second = start();
      await pumpEventQueue();

      expect(launches.map((launch) => launch.attribution), [
        CommitAttribution.none,
        CommitAttribution.agent,
      ]);
      first.dispose();
      second.dispose();
    });
  });

  group('claude locator', () {
    tearDown(() => CliLocator.use(null));

    test('BAOCODE_CLAUDE_PATH in the environment is not read: the build '
        'to run is a setting now', () async {
      final root = await Directory.systemTemp.createTemp('baocode-locator-');
      addTearDown(() => root.delete(recursive: true));
      final variant = File('${root.path}/claude-variant')
        ..writeAsStringSync('#!/bin/sh\n');
      final installed = File('${root.path}/bin/claude')
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n');
      CliLocator.use({
        'BAOCODE_CLAUDE_PATH': variant.path,
        'PATH': '${root.path}/bin',
      });

      final cli = await CliLocator.locate();
      expect(cli.executable, installed.path);
    });

    // What npm leaves at bin/claude.exe when its postinstall did not run.
    const placeholder =
        'echo "Error: claude native binary not installed." >&2\nexit 1\n';

    group('on the PATH', () {
      late Directory root;
      setUp(() async {
        root = await Directory.systemTemp.createTemp('baocode-locator-');
        for (final dir in ['first', 'second']) {
          Directory('${root.path}/$dir').createSync();
        }
      });
      tearDown(() => root.delete(recursive: true));

      void use() => CliLocator.use({
        'PATH': '${root.path}/first:${root.path}/second',
        'HOME': root.path,
      });

      test(
        'an install that did not finish is passed over for the next',
        () async {
          File('${root.path}/first/claude').writeAsStringSync(placeholder);
          File('${root.path}/second/claude').writeAsStringSync('#!/bin/sh\n');
          use();

          final cli = await CliLocator.locate();
          expect(cli.executable, '${root.path}/second/claude');
        },
        skip: Platform.isWindows,
      );

      test('looked for again once the one found is gone', () async {
        File('${root.path}/first/claude').writeAsStringSync('#!/bin/sh\n');
        File('${root.path}/second/claude').writeAsStringSync('#!/bin/sh\n');
        use();
        expect(
          (await CliLocator.locate()).executable,
          '${root.path}/first/claude',
        );

        File('${root.path}/first/claude').deleteSync();
        expect(
          (await CliLocator.locate()).executable,
          '${root.path}/second/claude',
        );
      }, skip: Platform.isWindows);

      test('looked for again once forgotten, as after it failed to '
          'start', () async {
        File('${root.path}/second/claude').writeAsStringSync('#!/bin/sh\n');
        use();
        expect(
          (await CliLocator.locate()).executable,
          '${root.path}/second/claude',
        );

        File('${root.path}/first/claude').writeAsStringSync('#!/bin/sh\n');
        expect(
          (await CliLocator.locate()).executable,
          '${root.path}/second/claude',
        );
        CliLocator.forget();
        expect(
          (await CliLocator.locate()).executable,
          '${root.path}/first/claude',
        );
      }, skip: Platform.isWindows);
    });

    test(
      'none that runs: not installed, naming the ones that do not',
      () async {
        final root = await Directory.systemTemp.createTemp('baocode-locator-');
        addTearDown(() => root.delete(recursive: true));
        addTearDown(() => CliLocator.candidatesOverride = null);
        final broken = File('${root.path}/claude')
          ..writeAsStringSync(placeholder);
        CliLocator.candidatesOverride = (_) => [broken.path];
        CliLocator.use({'PATH': '/nowhere', 'HOME': root.path});

        await expectLater(
          CliLocator.locate(),
          throwsA(
            isA<ClaudeNotInstalled>().having(
              (error) => error.detail,
              'detail',
              contains(broken.path),
            ),
          ),
        );
      },
    );

    test('Volta\'s shim is passed over for its package\'s build', () async {
      final root = await Directory.systemTemp.createTemp('baocode-locator-');
      addTearDown(() => root.delete(recursive: true));
      final volta = '${root.path}/Volta';
      final bin = '$volta/bin';
      final environment = {'LOCALAPPDATA': root.path};

      // No build in Volta's image: the shim is left to the PATH's turn.
      expect(CliLocator.behindVolta(bin, environment), isNull);

      final exe = File(
        '$volta/tools/image/packages/@anthropic-ai/claude-code/'
        'node_modules/@anthropic-ai/claude-code/bin/claude.exe',
      )..createSync(recursive: true);
      expect(CliLocator.behindVolta(bin, environment), exe.path);
      expect(CliLocator.behindVolta(bin, {'VOLTA_HOME': volta}), exe.path);
      // Another PATH directory is no Volta's.
      expect(CliLocator.behindVolta(root.path, environment), isNull);
    });

    test('a program is told from a script left in its place', () async {
      final root = await Directory.systemTemp.createTemp('baocode-locator-');
      addTearDown(() => root.delete(recursive: true));
      File file(String name, List<int> bytes) =>
          File('${root.path}/$name')..writeAsBytesSync(bytes);
      // A PE image: MZ, and at 0x40, as offset 0x3C says, PE\0\0.
      final pe = Uint8List(0x48)
        ..setAll(0, 'MZ'.codeUnits)
        ..[0x3C] = 0x40
        ..setAll(0x40, [0x50, 0x45, 0, 0, 0x64, 0x86]);
      final dosOnly = Uint8List.fromList(pe)..[0x41] = 0;

      expect(
        CliLocator.runnable(file('pe.exe', pe).path, windows: true),
        isTrue,
      );
      expect(
        CliLocator.runnable(file('dos.exe', dosOnly).path, windows: true),
        isFalse,
      );
      expect(
        CliLocator.runnable(
          file('claude.exe', utf8.encode(placeholder)).path,
          windows: true,
        ),
        isFalse,
      );
      expect(
        CliLocator.runnable(file('claude.cmd', const []).path, windows: true),
        isTrue,
      );

      for (final (name, bytes) in [
        ('script', utf8.encode('#!/bin/sh\n')),
        ('elf', [0x7F, 0x45, 0x4C, 0x46, 2]),
        ('macho', [0xCF, 0xFA, 0xED, 0xFE, 7]),
        ('universal', [0xCA, 0xFE, 0xBA, 0xBE, 0]),
      ]) {
        expect(
          CliLocator.runnable(file(name, bytes).path, windows: false),
          isTrue,
          reason: name,
        );
      }
      expect(
        CliLocator.runnable(
          file('placeholder', utf8.encode(placeholder)).path,
          windows: false,
        ),
        isFalse,
      );
      expect(
        CliLocator.runnable(file('empty', const []).path, windows: false),
        isFalse,
      );
    });

    test('under WSL, Windows\' own build is passed over', () {
      // As WSL 2 mounts the drives.
      const mounts =
          'none /dev/shm tmpfs rw,nosuid,nodev 0 0\n'
          'drivers /usr/lib/wsl/drivers 9p ro,aname=drivers;fmask=222 0 0\n'
          'C:\\134 /mnt/c 9p rw,noatime,aname=drvfs;path=C:\\;uid=1000 0 0\n'
          'E: /mnt/e drvfs rw,noatime 0 0\n';
      final drives = CliLocator.windowsDrivesIn(mounts);
      expect(drives, ['/mnt/c', '/mnt/e']);
      expect(
        CliLocator.onWindowsDrive(
          '/mnt/c/Users/me/AppData/Roaming/npm/claude',
          drives: drives,
        ),
        isTrue,
      );
      expect(
        CliLocator.onWindowsDrive('/home/me/.local/bin/claude', drives: drives),
        isFalse,
      );
      expect(
        CliLocator.onWindowsDrive('/mnt/cache/claude', drives: drives),
        isFalse,
      );
      expect(CliLocator.onWindowsDrive('/mnt/c/claude', drives: []), isFalse);
    });
  });

  group('the shell environment', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('baocode-shell-');
      ClaudeEnvironment.use(null);
    });
    tearDown(() async {
      ClaudeEnvironment.shellOverride = null;
      ClaudeEnvironment.use(null);
      await root.delete(recursive: true);
    });

    /// A shell that says how it was asked (ASKED: its first flag), running
    /// the command it is given after [rc].
    void shell(String rc) {
      final file = File('${root.path}/shell')
        ..writeAsStringSync('''
#!/bin/sh
ASKED="\$1"; export ASKED
eval "command=\\\${\$#}"
$rc
exec /bin/sh -c "\$command"
''');
      Process.runSync('chmod', ['+x', file.path]);
      ClaudeEnvironment.shellOverride = file.path;
    }

    test('is asked as a terminal window is, interactive', () async {
      shell('echo "rc says hi"');
      expect((await ClaudeEnvironment.of())['ASKED'], '-i');
    }, skip: Platform.isWindows);

    test('is asked as a login shell alone when interactive fails', () async {
      shell('[ "\$ASKED" = -i ] && exit 1');
      expect((await ClaudeEnvironment.of())['ASKED'], '-l');
    }, skip: Platform.isWindows);

    test('is read up to its end, not up to what an rc file left running '
        'with its output', () async {
      shell('sleep 10 &');
      final asked = await ClaudeEnvironment.of().timeout(
        const Duration(seconds: 5),
      );
      expect(asked['ASKED'], '-i');
    }, skip: Platform.isWindows);

    // A function bash exports (environment modules' `ml`) is a value of
    // more than one line: cut at the first, the terminal's bash fails to
    // read it in.
    const function = '() {  eval "\$(lmod)"\n  x=1\n}';
    const exportFunction = r'''
FUNC="$(printf '() {  eval "$(lmod)"\n  x=1\n}')"; export FUNC''';

    test('keeps a value of more than one line whole', () async {
      shell(exportFunction);
      final asked = await ClaudeEnvironment.of();
      expect(asked['FUNC'], function);
      expect(asked.keys.where((name) => name.contains(' ')), isEmpty);
    }, skip: Platform.isWindows);

    test('keeps it whole from an env that cannot print NUL-separated '
        '(BusyBox\'s)', () async {
      final bin = Directory('${root.path}/bin')..createSync();
      final env = File('${bin.path}/env')
        ..writeAsStringSync('''
#!/bin/sh
[ "\$1" = -0 ] && exit 1
exec /usr/bin/env "\$@"
''');
      Process.runSync('chmod', ['+x', env.path]);
      shell('$exportFunction; PATH="${bin.path}:\$PATH"; export PATH');
      final asked = await ClaudeEnvironment.of();
      expect(asked['FUNC'], function);
      expect(asked.keys.where((name) => name.contains(' ')), isEmpty);
      expect(asked['PATH'], startsWith(bin.path));
    }, skip: Platform.isWindows);
  });

  group('Claude Code storage', () {
    test('reads the sessions where the login shell keeps them', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      addTearDown(() => ClaudeEnvironment.use(null));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      Directory(cwd).createSync(recursive: true);
      File('$config/projects/-p/session-1.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode({
            'type': 'user',
            'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
            'cwd': cwd,
            'message': {'role': 'user', 'content': 'list the files'},
          })}\n',
        );
      ClaudeEnvironment.use({'CLAUDE_CONFIG_DIR': config});

      final projects = await const ClaudeStorage().projects();
      expect(projects.map((project) => project.path), [cwd]);
      expect(projects.single.sessions.single.title, 'list the files');
    });

    test('a session is titled as the user named it, else as Claude Code '
        'did, else after its first message', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      Directory(cwd).createSync(recursive: true);
      void session(String id, List<Map<String, Object?>> titles) =>
          File('$config/projects/-p/$id.jsonl')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              [
                {
                  'type': 'user',
                  'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
                  'cwd': cwd,
                  'message': {'role': 'user', 'content': 'list the files'},
                },
                ...titles,
              ].map((line) => '${jsonEncode(line)}\n').join(),
            );
      session('generated', [
        {'type': 'ai-title', 'aiTitle': 'List files', 'sessionId': 'g'},
        {'type': 'ai-title', 'aiTitle': 'List project files', 'sessionId': 'g'},
      ]);
      session('named', [
        {'type': 'custom-title', 'customTitle': 'Files', 'sessionId': 'n'},
        {'type': 'ai-title', 'aiTitle': 'List files', 'sessionId': 'n'},
      ]);
      session('untitled', [
        {'type': 'ai-title', 'aiTitle': '  ', 'sessionId': 'u'},
      ]);

      final projects = await ClaudeStorage(configDir: config).projects();
      expect(
        {
          for (final session in projects.single.sessions)
            session.id: session.title,
        },
        {
          'generated': 'List project files',
          'named': 'Files',
          'untitled': 'list the files',
        },
      );
    });

    test('a session is dated by its last message, and titled past the '
        'placeholders its images are sent with', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      Directory(cwd).createSync(recursive: true);
      const image = {
        'type': 'image',
        'source': {'type': 'base64', 'media_type': 'image/png', 'data': ''},
      };
      void session(String id, List<Object?> content) =>
          File('$config/projects/-p/$id.jsonl')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              [
                {
                  'type': 'user',
                  'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
                  'cwd': cwd,
                  'timestamp': '2026-09-27T08:00:00.000Z',
                  'message': {'role': 'user', 'content': content},
                },
                {
                  'type': 'assistant',
                  'cwd': cwd,
                  'timestamp': '2026-09-27T08:05:00.000Z',
                  'message': {'role': 'assistant', 'content': []},
                },
                // Written after: not a message.
                {'type': 'ai-title', 'aiTitle': '  ', 'sessionId': id},
              ].map((line) => '${jsonEncode(line)}\n').join(),
            );
      session('captioned', [
        {'type': 'text', 'text': '[Image #1]'},
        image,
        {'type': 'text', 'text': 'what is wrong here'},
      ]);
      session('images', [
        {'type': 'text', 'text': '[Image #1]'},
        image,
      ]);

      final sessions = (await ClaudeStorage(
        configDir: config,
      ).projects()).single.sessions;
      expect(
        {for (final s in sessions) s.id: s.title},
        {'captioned': 'what is wrong here', 'images': ''},
      );
      expect(
        sessions.map((s) => s.updatedAt),
        everyElement(DateTime.utc(2026, 9, 27, 8, 5).toLocal()),
      );
    });

    test('a session is listed past the notes sent ahead of what was typed, '
        'and by a command typed with what it is to do', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      Directory(cwd).createSync(recursive: true);
      void session(String id, Object content) =>
          File('$config/projects/-p/$id.jsonl')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              '${jsonEncode({
                'type': 'user',
                'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
                'cwd': cwd,
                'message': {'role': 'user', 'content': content},
              })}\n',
            );
      // As the app sends them: the notes first, what was typed last.
      session('editor', [
        {
          'type': 'text',
          'text':
              '<system-reminder>The user has lib/a.dart open in the '
              'editor. This may or may not be related to the current '
              'task.</system-reminder>',
        },
        {'type': 'text', 'text': 'fix the crash'},
      ]);
      session('phone', [
        {'type': 'text', 'text': '[Image #1]'},
        {
          'type': 'image',
          'source': {'type': 'base64', 'media_type': 'image/png', 'data': ''},
        },
        {
          'type': 'text',
          'text':
              '<system-reminder>The user is now writing to you from the '
              'BaoCode app on their phone.</system-reminder>',
        },
        {'type': 'text', 'text': 'why is this red\n[Image #1]'},
      ]);
      session('goal', [
        {
          'type': 'text',
          'text':
              '<command-name>/goal</command-name>\n'
              '            <command-message>goal</command-message>\n'
              '            <command-args>fix #149 and #148</command-args>',
        },
      ]);
      session(
        'design',
        '<command-message>design</command-message>\n'
            '<command-name>/design</command-name>\n'
            '<command-args>a settings page</command-args>',
      );
      // Not what the user asked: no conversation to list.
      session(
        'model',
        '<command-name>/model</command-name>\n'
            '<command-args></command-args>',
      );
      // The app's note alone, as the bots' world is sent when the user
      // said nothing: kept, for it to go on in.
      session('notes', [
        {
          'type': 'text',
          'text':
              '<system-reminder>Now: Thursday 2026-11-12 15:37:56.\n'
              'What is new: …</system-reminder>',
        },
      ]);
      // A bot's, told only by the app: kept, for it to go on in.
      session(
        'bot',
        '<bao-event>\n[group g1] The group chat "Team": you, Leo.\n'
            'New in it: message #3.\n</bao-event>',
      );

      final sessions = (await ClaudeStorage(
        configDir: config,
        cacheFile: '${root.path}/cache.json',
      ).projects()).single.sessions;
      expect(
        {for (final s in sessions) s.id: s.title},
        {
          'editor': 'fix the crash',
          'phone': 'why is this red',
          'goal': '/goal fix #149 and #148',
          'design': '/design a settings page',
          'bot': '[group g1] The group chat "Team": you, Leo.',
          'notes': '',
        },
      );
    });

    test('a session file is read again only once it changes, and the cache '
        'keeps only the files still there', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      final cacheFile = '${root.path}/cache/claude-sessions.json';
      Directory(cwd).createSync(recursive: true);
      File write(String id, String prompt) =>
          File('$config/projects/-p/$id.jsonl')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              '${jsonEncode({
                'type': 'user',
                'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
                'cwd': cwd,
                'timestamp': '2026-09-27T08:00:00.000Z',
                'message': {'role': 'user', 'content': prompt},
              })}\n',
            );
      final storage = ClaudeStorage(configDir: config, cacheFile: cacheFile);
      Future<Map<String, String>> titles() async => {
        for (final s in (await storage.projects()).single.sessions)
          s.id: s.title,
      };

      final first = write('one', 'aaaa');
      final modified = first.lastModifiedSync();
      write('two', 'gone soon');
      expect(await titles(), {'one': 'aaaa', 'two': 'gone soon'});

      // Same size, same time: taken as unchanged.
      write('one', 'bbbb').setLastModifiedSync(modified);
      File('$config/projects/-p/two.jsonl').deleteSync();
      expect(await titles(), {'one': 'aaaa'});
      final kept = jsonDecode(File(cacheFile).readAsStringSync()) as Map;
      expect((kept['files'] as Map).keys, [first.path]);

      write('one', 'grown longer');
      expect(await titles(), {'one': 'grown longer'});

      // One not to trust is started over.
      File(cacheFile).writeAsStringSync('{not json');
      expect(await titles(), {'one': 'grown longer'});
    });

    test('a session file appended to is read on from where it was read, '
        'its titles and last message taken from what came', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final cwd = '${root.path}/project';
      final cacheFile = '${root.path}/cache/claude-sessions.json';
      Directory(cwd).createSync(recursive: true);
      final file = File('$config/projects/-p/one.jsonl')
        ..createSync(recursive: true);
      void append(List<Map<String, Object?>> lines) => file.writeAsStringSync(
        lines.map((line) => '${jsonEncode(line)}\n').join(),
        mode: FileMode.append,
      );
      final storage = ClaudeStorage(configDir: config, cacheFile: cacheFile);
      Future<SessionRecord> session() async =>
          (await storage.projects()).single.sessions.single;

      append([
        {
          'type': 'user',
          'message': {'role': 'user', 'content': 'first'},
          'cwd': cwd,
          'timestamp': '2026-09-27T08:00:00.000Z',
        },
      ]);
      expect((await session()).title, 'first');

      // Changed where it was read already, not at its end: not read again.
      final read = file.readAsStringSync();
      file.writeAsStringSync(read.replaceFirst('first', 'xxxxx'));
      append([
        {
          'type': 'assistant',
          'cwd': cwd,
          'timestamp': '2026-09-27T09:00:00.000Z',
          'message': {'role': 'assistant', 'content': []},
        },
      ]);
      var kept = await session();
      expect(kept.title, 'first');
      expect(kept.updatedAt, DateTime.utc(2026, 9, 27, 9).toLocal());

      append([
        {'type': 'ai-title', 'aiTitle': 'Generated', 'sessionId': 'one'},
      ]);
      expect((await session()).title, 'Generated');
      append([
        {'type': 'custom-title', 'customTitle': 'Named', 'sessionId': 'one'},
      ]);
      expect((await session()).title, 'Named');

      append([
        {'type': 'ai-title', 'aiTitle': 'Generated again', 'sessionId': 'one'},
      ]);
      expect((await session()).title, 'Named');
      append([
        {'type': 'custom-title', 'customTitle': ' ', 'sessionId': 'one'},
      ]);
      expect((await session()).title, 'Generated again');

      // Written over from the start, not appended to: read whole again.
      file.writeAsStringSync(
        '${jsonEncode({
          'type': 'user',
          'cwd': cwd,
          'timestamp': '2026-09-27T10:00:00.000Z',
          'message': {'role': 'user', 'content': 'rewritten from the start, '
              'longer than it was before'},
        })}\n',
      );
      kept = await session();
      expect(kept.title, 'rewritten from the start, longer than it was before');
      expect(kept.updatedAt, DateTime.utc(2026, 9, 27, 10).toLocal());
    });

    test(
      'the app\'s data path wins, and the CLI is told to keep state there',
      () async {
        final root = await Directory.systemTemp.createTemp('baocode-storage-');
        addTearDown(() => root.delete(recursive: true));
        addTearDown(() => ClaudeEnvironment.use(null));
        final mine = '${root.path}/mine';
        final theirs = '${root.path}/theirs';
        final cwd = '${root.path}/project';
        Directory(cwd).createSync(recursive: true);
        File('$mine/projects/-p/session-1.jsonl')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '${jsonEncode({
              'type': 'user',
              'uuid': 'aaaaaaaa-1111-4111-8111-111111111111',
              'cwd': cwd,
              'message': {'role': 'user', 'content': 'mine'},
            })}\n',
          );
        final environment = {
          'BAOCODE_CLAUDE_DATA_PATH': mine,
          'CLAUDE_CONFIG_DIR': theirs,
        };
        ClaudeEnvironment.use(environment);

        final projects = await const ClaudeStorage().projects();
        expect(projects.map((project) => project.path), [cwd]);
        expect(projects.single.sessions.single.title, 'mine');
        expect(ClaudeEnvironment.stateDirectory(environment), {
          'CLAUDE_CONFIG_DIR': mine,
        });
      },
    );

    test('ClaudeLaunch.environment enables todo tools by default and preserves explicit user override', () {
      expect(ClaudeLaunch.environment['CLAUDE_CODE_ENABLE_TODO_TOOLS'], '1');
      expect(
        ClaudeLaunch.environment.containsKey('CLAUDE_CODE_ENABLE_TASKS'),
        isFalse,
      );
      expect(
        ClaudeLaunch.environmentFor({})['CLAUDE_CODE_ENABLE_TODO_TOOLS'],
        '1',
      );
      expect(
        ClaudeLaunch.environmentFor({
          'CLAUDE_CODE_ENABLE_TODO_TOOLS': '',
        })['CLAUDE_CODE_ENABLE_TODO_TOOLS'],
        '1',
      );
      expect(
        ClaudeLaunch.environmentFor({
          'CLAUDE_CODE_ENABLE_TODO_TOOLS': '0',
        })['CLAUDE_CODE_ENABLE_TODO_TOOLS'],
        '0',
      );
    });

    test(
      'deleting a session removes all of it, and only it, idempotently',
      () async {
        final root = await Directory.systemTemp.createTemp('baocode-storage-');
        addTearDown(() => root.delete(recursive: true));
        final config = '${root.path}/config';
        final temp = '${root.path}/tmp';
        const id = 'aaaaaaaa-1111-4111-8111-111111111111';
        const other = 'bbbbbbbb-2222-4222-8222-222222222222';
        final kept = [
          for (final session in [id, other]) ...[
            '$config/projects/-p/$session.jsonl',
            '$config/projects/-p/$session/subagents/agent-1.jsonl',
            '$config/file-history/$session/1@v1',
            '$config/session-env/$session/env',
            '$temp/claude-501/-p/$session/tasks/t.output',
          ],
        ];
        for (final path in kept) {
          File(path).createSync(recursive: true);
        }
        final storage = ClaudeStorage(configDir: config, tempDir: temp);

        await storage.delete(id);
        await storage.delete(id);
        final left = [
          for (final entity in Directory(root.path).listSync(recursive: true))
            if (entity is File) entity.path,
        ];
        expect(left.where((path) => path.contains(id)), isEmpty);
        expect(left.where((path) => path.contains(other)), hasLength(5));
        expect(
          storage.delete('../projects'),
          throwsArgumentError,
          reason: 'only a session id names what goes',
        );
      },
    );

    test('a fork copies the conversation up to a message, apart', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      const id = 'aaaaaaaa-1111-4111-8111-111111111111';
      const into = 'bbbbbbbb-2222-4222-8222-222222222222';
      Map<String, Object?> line(String type, String uuid, String? parent) => {
        'type': type,
        'uuid': uuid,
        'parentUuid': parent,
        'sessionId': id,
        'message': {'role': type, 'content': uuid},
      };
      final original = File('$config/projects/-p/$id.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          [
            line('user', 'u1', null),
            line('assistant', 'a1', 'u1'),
            // A branch left by a rewind: not on the way to the end.
            line('user', 'old', 'a1'),
            line('user', 'u2', 'a1'),
            line('assistant', 'a2', 'u2'),
            {'type': 'custom-title', 'customTitle': 'Mine', 'sessionId': id},
          ].map((line) => '${jsonEncode(line)}\n').join(),
        );
      final before = original.readAsStringSync();
      final storage = ClaudeStorage(configDir: config);
      List<Map<String, Object?>> read(String path) => [
        for (final line in File(path).readAsLinesSync())
          (jsonDecode(line) as Map).cast<String, Object?>(),
      ];

      final path = await storage.fork(id, into, title: 'Mine (fork)');
      expect(path, '$config/projects/-p/$into.jsonl');
      final all = read(path);
      expect(all.map((e) => e['uuid'] ?? e['customTitle']), [
        'u1',
        'a1',
        'u2',
        'a2',
        'Mine (fork)',
      ]);
      expect(all.map((e) => e['sessionId']), everyElement(into));
      expect(original.readAsStringSync(), before);

      final cut = await storage.fork(id, into, before: 'u2', title: 'Cut');
      expect(read(cut).map((e) => e['uuid'] ?? e['customTitle']), [
        'u1',
        'a1',
        'Cut',
      ]);
      expect(storage.fork(id, into, before: 'nope'), throwsStateError);
      expect(storage.fork('../p', into), throwsArgumentError);
    });

    test('a fork keeps tools called at once, each with its result', () async {
      final root = await Directory.systemTemp.createTemp('baocode-storage-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      const id = 'aaaaaaaa-1111-4111-8111-111111111111';
      const into = 'bbbbbbbb-2222-4222-8222-222222222222';
      Map<String, Object?> call(String uuid, String parent, String tool) => {
        'type': 'assistant',
        'uuid': uuid,
        'parentUuid': parent,
        'message': {
          'id': 'msg_1',
          'role': 'assistant',
          'content': [
            {'type': 'tool_use', 'id': tool, 'name': 'Read'},
          ],
        },
      };
      Map<String, Object?> result(String uuid, String parent, String tool) => {
        'type': 'user',
        'uuid': uuid,
        'parentUuid': parent,
        'sourceToolAssistantUUID': parent,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': tool},
          ],
        },
      };
      // As the CLI writes two reads at once: the second result hangs off
      // the second call, the first off the first, and the turn goes on
      // from the first's.
      File('$config/projects/-p/$id.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          [
            {
              'type': 'user',
              'uuid': 'u1',
              'parentUuid': null,
              'message': {'role': 'user', 'content': 'read both'},
            },
            call('c1', 'u1', 't1'),
            call('c2', 'c1', 't2'),
            result('r2', 'c2', 't2'),
            result('r1', 'c1', 't1'),
            {
              'type': 'assistant',
              'uuid': 'a2',
              'parentUuid': 'r1',
              'message': {'id': 'msg_2', 'role': 'assistant', 'content': 'ok'},
            },
            // A subagent's line: not the conversation's.
            {
              'type': 'assistant',
              'uuid': 'side',
              'parentUuid': 'u1',
              'isSidechain': true,
              'message': {'id': 'msg_1', 'role': 'assistant', 'content': []},
            },
          ].map((line) => '${jsonEncode(line)}\n').join(),
        );
      final storage = ClaudeStorage(configDir: config);

      final path = await storage.fork(id, into);
      expect(
        [
          for (final line in File(path).readAsLinesSync())
            (jsonDecode(line) as Map)['uuid'],
        ],
        ['u1', 'c1', 'c2', 'r2', 'r1', 'a2'],
      );
    });

    test('a folder\'s sessions move to another\'s, with what is kept beside '
        'them and its memory; a folder dashed alike keeps its own', () async {
      final root = await Directory.systemTemp.createTemp('baocode-move-');
      addTearDown(() => root.delete(recursive: true));
      final config = '${root.path}/config';
      final from = '${root.path}/old/app';
      final alike = '${root.path}/old-app';
      final to = '${root.path}/new/app';
      Directory(to).createSync(recursive: true);
      String dir(String cwd) =>
          '$config/projects/${cwd.replaceAll(RegExp('[^a-zA-Z0-9]'), '-')}';
      void session(String id, String cwd) => File('${dir(from)}/$id.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          [
            {'type': 'custom-title', 'customTitle': 'T', 'sessionId': id},
            {
              'type': 'user',
              'cwd': cwd,
              'message': {'role': 'user', 'content': 'hi'},
            },
            {'type': 'assistant', 'cwd': '$cwd/lib', 'message': {}},
          ].map((line) => '${jsonEncode(line)}\n').join(),
        );
      session('mine', from);
      session('theirs', alike);
      File('${dir(from)}/mine/subagents/a.jsonl').createSync(recursive: true);
      File('${dir(from)}/memory/MEMORY.md').createSync(recursive: true);

      final moved = await ClaudeStorage(configDir: config)
          .moveSessions(from, to);

      expect(moved, 1);
      final file = File('${dir(to)}/mine.jsonl');
      final lines = [
        for (final line in file.readAsLinesSync())
          (jsonDecode(line) as Map).cast<String, Object?>(),
      ];
      expect(lines.map((line) => line['cwd']), [null, to, '$to/lib']);
      expect(lines.first['customTitle'], 'T');
      expect(File('${dir(to)}/mine/subagents/a.jsonl').existsSync(), isTrue);
      expect(File('${dir(to)}/memory/MEMORY.md').existsSync(), isTrue);
      expect(File('${dir(from)}/mine.jsonl').existsSync(), isFalse);
      expect(File('${dir(from)}/theirs.jsonl').existsSync(), isTrue);
    });
  });

  group('control channel', () {
    test('matches responses to requests, and fails the rest', () async {
      final written = <Map<String, Object?>>[];
      final channel = ControlChannel(written.add);
      final ok = channel.request('get_plan');
      final refused = channel.request('mcp_status');
      final orphan = channel.request('interrupt');
      String id(int i) => written[i]['request_id'] as String;
      channel
        ..receive({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id(0),
            'response': {'exists': false},
          },
        })
        ..receive({
          'type': 'control_response',
          'response': {
            'subtype': 'error',
            'request_id': id(1),
            'error': 'nope',
          },
        })
        ..failAll('gone');
      expect(await ok, {'exists': false});
      await expectLater(refused, throwsA(isA<ControlError>()));
      await expectLater(orphan, throwsA(isA<ControlError>()));
      expect(channel.receive({'type': 'user'}), isFalse);
    });
  });

  group('Codex adapter', () {
    late _FakeServer server;
    late CodexKernel kernel;
    late List<KernelEvent> events;

    setUp(() {
      server = _FakeServer();
      kernel = CodexKernel(MockKernels.codex, server);
      events = [];
      kernel.events.listen(events.add);
    });
    tearDown(() => kernel.dispose());

    void notify(String method, Map<String, Object?> params) =>
        server.push({'method': method, 'params': params});

    test('translates items, and asks leave to run a command', () async {
      kernel.model.select('gpt-5.5');
      kernel.mode.select('ask');
      kernel.send(const KernelTurn(id: 't1', text: 'hi'));
      await pumpEventQueue();
      expect(server.written.map((m) => m['method']), [
        'initialize',
        'thread/start',
        'turn/start',
      ]);
      final turnStart = server.written.last['params'] as Map;
      expect(turnStart['sandboxPolicy'], {'type': 'readOnly'});
      expect(turnStart['model'], 'gpt-5.5');

      notify('item/completed', {
        'item': {
          'type': 'commandExecution',
          'id': 'c1',
          'command': 'rg Foo',
          'status': 'completed',
          'aggregatedOutput': 'a.dart:1:Foo',
          'commandActions': [
            {'type': 'search', 'query': 'Foo'},
          ],
        },
      });
      notify('item/completed', {
        'item': {
          'type': 'fileChange',
          'id': 'f',
          'changes': [
            {'path': 'lib/a.dart', 'diff': '@@ -3 +3 @@\n a\n-b\n+c'},
          ],
        },
      });
      server.push({
        'id': 7,
        'method': 'item/commandExecution/requestApproval',
        'params': {'command': 'flutter test'},
      });
      final approval =
          events.whereType<InteractionRequested>().single.request
              as ApprovalRequest;
      expect((approval.preview as CommandPreview).command, 'flutter test');
      kernel
        ..answer(
          'approval:7',
          const ApprovalAnswer(ApprovalDecision.allowAlways),
        )
        ..answer('approval:7', const ApprovalAnswer(ApprovalDecision.deny));
      final replies = server.written.where((m) => m['id'] == 7).toList();
      expect(replies.single['result'], {'decision': 'acceptForSession'});

      notify('turn/completed', {
        'turn': {'id': 'st1', 'status': 'completed'},
      });
      expect(events.last, isA<TurnEnded>());
      final edited = events.whereType<FileEdited>().single;
      expect(
        (edited.change.path, edited.change.added, edited.change.removed),
        ('lib/a.dart', 1, 1),
      );
      // What it was, by the patch taken back out.
      expect(
        (edited.original! as OriginalByPatch).diff,
        '@@ -3 +3 @@\n a\n-b\n+c',
      );
    });

    test('a file added or deleted tells what it was', () async {
      kernel.send(const KernelTurn(id: 't1', text: 'hi'));
      await pumpEventQueue();
      notify('item/completed', {
        'item': {
          'type': 'fileChange',
          'id': 'f',
          'changes': [
            {
              'path': 'new.txt',
              'kind': {'type': 'add'},
              'diff': 'new\n',
            },
            {
              'path': 'old.txt',
              'kind': {'type': 'delete'},
              'diff': 'old\n',
            },
          ],
        },
      });
      final originals = [
        for (final event in events.whereType<FileEdited>())
          (event.original! as OriginalText).text,
      ];
      expect(originals, [null, 'old\n']);
    });

    test('a command running when the turn stops shows as failed', () async {
      kernel.send(const KernelTurn(id: 't1', text: 'hi'));
      await pumpEventQueue();
      notify('item/started', {
        'item': {
          'type': 'commandExecution',
          'id': 'c1',
          'command': 'sleep 9',
          'status': 'inProgress',
        },
      });
      final running = events.whereType<ItemUpserted>().last.item;
      expect((running as TerminalItem).status, CommandStatus.running);

      kernel.cancel();
      final stopped = events
          .whereType<ItemUpserted>()
          .lastWhere((e) => e.id == 'c1')
          .item;
      expect((stopped as TerminalItem).status, CommandStatus.failed);
      expect(stopped.command, 'sleep 9');
      expect(events.last, isA<TurnEnded>());
    });

    test('declares no background tasks and no undo', () {
      expect(kernel, isNot(isA<RunsBackgroundTasks>()));
      expect(kernel, isNot(isA<RevertsChanges>()));
      expect(kernel, isA<SelectsMode>());
    });
  });
}

/// Answers Codex requests the way the app server does.
class _FakeServer implements CodexTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast(sync: true);
  final List<Map<String, Object?>> written = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) => _out.add(message);

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    final result = switch (message['method']) {
      'thread/start' => {
        'thread': {'id': 'th'},
      },
      'turn/start' => {
        'turn': {'id': 'st1'},
      },
      null => null,
      _ => <String, Object?>{},
    };
    if (result != null) push({'id': message['id'], 'result': result});
  }

  @override
  void close() => _out.close();
}

/// Turns kept in memory, by session and prompt.
class _KeptTurns implements TurnStats {
  final Map<String, Map<String, TurnRecord>> sessions = {};

  @override
  void write(String sessionId, String turnId, TurnRecord record) =>
      (sessions[sessionId] ??= {})[turnId] = record;

  @override
  Future<Map<String, TurnRecord>> read(String sessionId) async =>
      sessions[sessionId] ?? const {};
}

class _FakeQueueKernel
    with KernelEventSource
    implements AgentKernel, QueuesMessages {
  String? _active;
  final List<String> _queued = [];
  final List<String> cancelled = [];

  @override
  KernelDescriptor get descriptor => MockKernels.claudeCode;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'fake-session';

  @override
  Future<void> get stopped => Future.value();

  @override
  void prepare() {}

  @override
  void restart() {}

  @override
  void release({bool force = false}) {}

  @override
  void send(KernelTurn turn) {
    final busy = _active != null;
    if (busy) {
      _queued.add(turn.id);
      emit(
        ItemUpserted(
          nextSeq,
          turn.id,
          UserMessageItem(text: turn.text, queued: true),
        ),
      );
    } else {
      _active = turn.id;
      emit(TurnStarted(nextSeq, turn.id));
      emit(ItemUpserted(nextSeq, turn.id, UserMessageItem(text: turn.text)));
    }
  }

  void finishTurn(String turnId, {bool interrupted = false}) {
    if (_active == turnId) _active = null;
    emit(TurnEnded(nextSeq, turnId, interrupted: interrupted));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    if (_active case final id?) {
      cancelled.add(id);
      _active = null;
      emit(TurnEnded(nextSeq, id, interrupted: true));
    }
  }

  @override
  bool get holdsQueuedOnError => false;

  @override
  Future<bool> cancelQueued(String turnId) async {
    if (!_queued.remove(turnId)) return false;
    emit(ItemRemoved(nextSeq, turnId));
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {}

  @override
  void moveQueued(String turnId, int index) {}

  @override
  void dispose() => closeEvents();
}

/// Stateful mock CLI that delays `cancel_async_message` responses, emits
/// `command_lifecycle: cancelled` once, and returns `cancelled: false` on
/// duplicate cancel requests (matching real CLI / PluginClaudeTransport).
class _StatefulCancelCli extends FakeCli {
  final List<String> cancelRequests = [];
  final Set<String> _cancelled = {};
  final Map<String, (String requestId, Completer<void> gate)> _pending = {};

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      final request = message['request'] as Map;
      if (request['subtype'] == 'cancel_async_message') {
        written.add(message);
        final uuid = request['message_uuid'] as String;
        final requestId = message['request_id'] as String;
        cancelRequests.add(uuid);
        if (_cancelled.contains(uuid) || _pending.containsKey(uuid)) {
          scheduleMicrotask(() {
            push({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': requestId,
                'response': {'cancelled': false},
              },
            });
          });
          return;
        }
        final gate = Completer<void>();
        _pending[uuid] = (requestId, gate);
        unawaited(
          gate.future.then((_) {
            _cancelled.add(uuid);
            _pending.remove(uuid);
            push({
              'type': 'command_lifecycle',
              'command_uuid': uuid,
              'state': 'cancelled',
            });
            push({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': requestId,
                'response': {'cancelled': true},
              },
            });
          }),
        );
        return;
      }
    }
    super.write(message);
  }

  void completeCancel(String uuid) {
    final entry = _pending[uuid];
    if (entry != null && !entry.$2.isCompleted) entry.$2.complete();
  }
}
