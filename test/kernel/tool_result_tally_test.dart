import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show ClaudeHistoryPage, SessionIndex, SessionIndexStore;
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/tool_result_tally.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

Map<String, Object?> call(String id, String name, {String? uuid}) => {
  'type': 'assistant',
  'uuid': ?uuid,
  'message': {
    'content': [
      {'type': 'tool_use', 'id': id, 'name': name, 'input': const {}},
    ],
  },
};

Map<String, Object?> result(String id, Object? content, {String? uuid}) => {
  'type': 'user',
  'uuid': ?uuid,
  'message': {
    'content': [
      {'type': 'tool_result', 'tool_use_id': id, 'content': content},
    ],
  },
};

List<Object?> screenshot(int bytes) => [
  {
    'type': 'image',
    'source': {
      'type': 'base64',
      'media_type': 'image/png',
      'data': 'A' * bytes,
    },
  },
];

void main() {
  test('an image is one, whatever its base64 comes to', () {
    final tally = ToolResultTally()
      ..add(call('t1', 'Screenshot'))
      ..add(result('t1', screenshot(4)))
      ..add(call('t2', 'Screenshot'))
      ..add(result('t2', screenshot(400000)))
      ..add(call('t3', 'Read'))
      ..add(result('t3', 'x' * 400));
    final tools = tally.byTool;
    expect(tools['Screenshot'], inInclusiveRange(2000, 4000));
    expect(tools['Read'], 100);
  });

  test("a subagent's results are not the conversation's", () {
    final tally = ToolResultTally()
      ..add({...call('t1', 'Read'), 'parent_tool_use_id': 'task'})
      ..add({...result('t1', 'x' * 400), 'parent_tool_use_id': 'task'})
      ..add({...result('t2', 'x' * 400), 'isSidechain': true});
    expect(tally.byTool, isEmpty);
  });

  test('a compaction leaves none before it', () {
    final tally = ToolResultTally()
      ..add(call('t1', 'Read'))
      ..add(result('t1', 'x' * 400))
      ..add({'type': 'system', 'subtype': 'compact_boundary'})
      ..add(call('t2', 'Bash'))
      ..add(result('t2', 'x' * 40));
    expect(tally.byTool, {'Bash': 10});
  });

  test('a rewind to a message drops the results from it on', () {
    final tally = ToolResultTally()
      ..mark('u1')
      ..add(call('t1', 'Read'))
      ..add(result('t1', 'x' * 400))
      ..mark('u2')
      ..add(call('t2', 'Bash'))
      ..add(result('t2', 'x' * 40));
    expect(tally.rewind('u2'), isTrue);
    expect(tally.byTool, {'Read': 100});
    expect(tally.rewind('unseen'), isFalse);
    expect(tally.rewind('u1'), isTrue);
    expect(tally.byTool, isEmpty);
  });

  test('takes in the results that came while the session was read', () {
    final live = ToolResultTally()
      ..add(call('t2', 'Bash'))
      ..add(result('t2', 'x' * 40));
    final read = ToolResultTally()
      ..add(call('t1', 'Read'))
      ..add(result('t1', 'x' * 400))
      ..add(call('t2', 'Bash'))
      ..add(result('t2', 'x' * 40))
      ..takeNewer(live);
    expect(read.byTool, {'Read': 100, 'Bash': 10});
  });

  test('seed combines with subsequent live results and clears on compaction', () {
    final tally = ToolResultTally()
      ..seed({'Read': 500, 'Bash': 200})
      ..add(call('t1', 'Bash'))
      ..add(result('t1', 'x' * 40));
    expect(tally.byTool, {'Read': 500, 'Bash': 210});
    tally.add({'type': 'system', 'subtype': 'compact_boundary'});
    expect(tally.byTool, isEmpty);
  });

  test('SessionIndex.estimateToolResultTokens and toolResultTokens match '
      'ToolResultTally byte-for-byte across ASCII, CJK, JSON, and media', () {
    final samples = <Object?>[
      null,
      '',
      'hello world 1234',
      '你好世界，这是一段包含 ASCII 和中文的混合输出！',
      {'nested': ['a', 42, true, null, {'中文键': '中文值'}]},
      [
        {'type': 'text', 'text': 'prefix 文本'},
        {
          'type': 'image',
          'source': {'type': 'base64', 'data': 'AAAA' * 5000},
        },
        {
          'type': 'document',
          'source': {'type': 'base64', 'data': 'BBBB' * 1000},
        },
        {'custom': 123, 'arr': ['x', 'y']},
      ],
    ];
    for (final sample in samples) {
      expect(
        SessionIndex.estimateToolResultTokens(sample),
        estimateToolResultTokens(sample),
      );
    }

    final temp = Directory.systemTemp.createTempSync('tally_parity');
    addTearDown(() => temp.deleteSync(recursive: true));
    final lines = <Map<String, Object?>>[
      {
        'type': 'user',
        'uuid': 'u1',
        'parentUuid': null,
        'message': {'role': 'user', 'content': 'first'},
      },
      {...call('t0', 'Read', uuid: 'a0'), 'parentUuid': 'u1'},
      {...result('t0', 'pre compact ' * 100, uuid: 'r0'), 'parentUuid': 'a0'},
      {
        'type': 'system',
        'subtype': 'compact_boundary',
        'uuid': 'cb1',
        'parentUuid': 'r0',
      },
      {...call('t1', 'Read', uuid: 'a1'), 'parentUuid': 'cb1'},
      {...result('t1', samples[3], uuid: 'r1'), 'parentUuid': 'a1'},
      {...call('t2', 'Screenshot', uuid: 'a2'), 'parentUuid': 'r1'},
      {...result('t2', samples[5], uuid: 'r2'), 'parentUuid': 'a2'},
      {...result('t_orphan', samples[4], uuid: 'r3'), 'parentUuid': 'r2'},
    ];
    final file = File(p.join(temp.path, 's.jsonl'))
      ..writeAsStringSync('${lines.map(jsonEncode).join('\n')}\n');

    final tally = ToolResultTally();
    for (final line in lines) {
      tally.add(line);
    }
    final index = SessionIndexStore(
      cacheDir: p.join(temp.path, 'idx'),
    ).openSync(file.path);
    expect(index.toolResultTokens(), equals(tally.byTool));
  });

  test('ClaudeCodeKernel uses indexed page.toolResultTokens without calling '
      'full readHistory, and ChatSession batches replay notifications', () async {
    var fullReads = 0;
    final pageEntries = <Map<String, Object?>>[];
    for (var i = 0; i < 60; i++) {
      pageEntries.add({
        'type': 'user',
        'uuid': 'u$i',
        'message': {'role': 'user', 'content': 'Prompt $i'},
      });
      pageEntries.add({
        'type': 'assistant',
        'uuid': 'a$i',
        'message': {
          'id': 'm$i',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Answer $i'},
          ],
        },
      });
    }

    final told = {
      'maxTokens': 200000,
      'totalTokens': 10000,
      'categories': [
        {'name': 'Messages', 'tokens': 5000, 'kind': 'used'},
      ],
      'messageBreakdown': {
        'toolCallsByType': [
          {'name': 'Screenshot', 'callTokens': 20, 'resultTokens': 999999},
        ],
      },
    };
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        descriptor,
        context,
        start: (_) async => FakeCli(answers: {'get_context_usage': told}),
        readHistoryPage: (session, {required turns, before}) async =>
            ClaudeHistoryPage(
              pageEntries,
              earlier: 'u_prev',
              toolResultTokens: const {'Screenshot': 1500, 'Read': 100},
            ),
        readHistory: (_) async {
          fullReads++;
          return const [];
        },
      ),
    );

    final session = ChatSession(
      kernel: descriptor,
      kernels: [descriptor, ...MockKernels.all.skip(1)],
      kernelContext: KernelContext(
        cwd: '/p',
        resume: SessionRecord(
          id: 's-batched',
          title: 't',
          updatedAt: DateTime(2026),
          cwd: '/p',
        ),
      ),
      historyCount: 0,
    );
    addTearDown(session.dispose);

    var notifications = 0;
    session.addListener(() => notifications++);
    session.attach();
    await pumpEventQueue();

    // Full-file `_readResults` was NEVER called because page 1 carried
    // `toolResultTokens` directly from the binary session index.
    expect(fullReads, 0);
    // All 120 items loaded into the transcript.
    expect(session.itemCount, 120);
    // Notifications were batched instead of firing 120+ times synchronously.
    expect(notifications, lessThan(10));
    final detail = session.context?.detail;
    expect(detail, isNotNull);
    expect(detail!.toolResults, 1600);
    expect(
      {for (final item in detail.toolUses) item.name: item.results},
      {'Screenshot': 1500, 'Read': 100},
    );
  });
}
