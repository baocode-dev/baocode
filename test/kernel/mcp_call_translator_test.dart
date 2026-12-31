import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _streamStart(String id, String name) => {
  'type': 'stream_event',
  'event': {
    'type': 'content_block_start',
    'index': 0,
    'content_block': {
      'type': 'tool_use',
      'id': id,
      'name': name,
      'input': const <String, Object?>{},
    },
  },
};

Map<String, Object?> _toolUse(
  String id,
  String name,
  Map<String, Object?> input,
) => {
  'type': 'assistant',
  'message': {
    'id': 'msg-$id',
    'content': [
      {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
    ],
  },
};

Map<String, Object?> _toolResult(
  String id,
  String content, {
  bool isError = false,
}) => {
  'type': 'user',
  'message': {
    'content': [
      {
        'type': 'tool_result',
        'tool_use_id': id,
        'content': content,
        'is_error': isError,
      },
    ],
  },
};

void main() {
  late Transcript transcript;
  late ClaudeTranslator translator;

  setUp(() {
    transcript = Transcript();
    var seq = 0;
    translator = ClaudeTranslator(emit: transcript.apply, nextSeq: () => ++seq);
  });

  List<ChatItem> items() => [
    for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
  ];

  group('McpCall transparent UI mapping', () {
    test('renders streaming placeholder then unwraps name+arguments to server · tool', () {
      translator.translate(_streamStart('mc-1', 'McpCall'));
      var item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.mcp);
      expect(item.label, 'Calling MCP tool');
      expect(item.target, '');
      expect(item.status, ToolStatus.running);

      translator.translate(
        _toolUse('mc-1', 'McpCall', {
          'name': 'mcp__github__list_issues',
          'arguments': {'repo': 'baocode-dev/baocode', 'state': 'open'},
        }),
      );
      item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.mcp);
      expect(item.label, 'github · list_issues');
      expect(item.target, 'baocode-dev/baocode');
      expect(item.status, ToolStatus.running);

      translator.translate(_toolResult('mc-1', 'Found 3 open issues'));
      item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.mcp);
      expect(item.label, 'github · list_issues');
      expect(item.target, 'baocode-dev/baocode');
      expect(item.status, ToolStatus.succeeded);
      expect(item.output, 'Found 3 open issues');
    });

    test('supports server+tool form, stringified JSON arguments, and denied status', () {
      translator.translate(
        _toolUse('mc-2', 'McpCall', {
          'server': 'postgres',
          'tool': 'run_query',
          'arguments': '{"sql": "SELECT count(*) FROM users"}',
        }),
      );
      var item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.mcp);
      expect(item.label, 'postgres · run_query');
      expect(item.target, 'SELECT count(*) FROM users');
      expect(item.status, ToolStatus.running);

      translator.translate({
        'type': 'system',
        'subtype': 'permission_denied',
        'tool_use_id': 'mc-2',
        'tool_name': 'mcp__postgres__run_query',
        'message': 'Denied by user',
      });
      item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.mcp);
      expect(item.label, 'postgres · run_query');
      expect(item.status, ToolStatus.denied);
    });

    test(
      'delegates unwrapped BaoCode SDK tool to its native ClaudeSdkTool item '
      'and never hijacks built-in tool renderers on malformed names',
      () {
        ClaudeSdkTools.register(
          ClaudeSdkTool(
            name: 'test_deferred_sdk_tool',
            description: 'Test SDK tool',
            inputSchema: const {'type': 'object'},
            kind: ToolKind.web,
            summary: (input, _) => '${input['url'] ?? ''}',
            run: (_, _) async => 'ok',
          ),
        );
        addTearDown(() => ClaudeSdkTools.unregister('test_deferred_sdk_tool'));

        translator.translate(
          _toolUse('mc-sdk', 'McpCall', {
            'name': 'mcp__baocode__test_deferred_sdk_tool',
            'arguments': {'url': 'https://baocode.dev'},
          }),
        );
        translator.translate(_toolResult('mc-sdk', 'loaded'));
        final sdk = items().last as ToolCallItem;
        expect(sdk.kind, ToolKind.web);
        expect(sdk.tool, 'test_deferred_sdk_tool');
        expect(sdk.target, 'https://baocode.dev');
        expect(sdk.status, ToolStatus.succeeded);

        // A bogus McpCall targeting "Bash" must remain ToolKind.mcp, never TerminalItem.
        translator.translate(
          _toolUse('mc-bad', 'McpCall', {
            'name': 'Bash',
            'arguments': {'command': 'echo hi'},
          }),
        );
        translator.translate(
          _toolResult(
            'mc-bad',
            'MCP tool "Bash" is not available',
            isError: true,
          ),
        );
        final bad = items().last;
        expect(bad, isA<ToolCallItem>());
        expect((bad as ToolCallItem).kind, ToolKind.mcp);
        expect(bad.label, 'Bash');
        expect(bad.status, ToolStatus.failed);
      },
    );

    test('ToolSearch renders clean lookup step row', () {
      translator.translate(
        _toolUse('ts-1', 'ToolSearch', {'query': 'github issue'}),
      );
      var item = items().single as ToolCallItem;
      expect(item.kind, ToolKind.search);
      expect(item.tool, 'ToolSearch');
      expect(item.label, 'Looking up tools');
      expect(item.target, 'github issue');

      translator.translate(_toolResult('ts-1', 'Found 2 deferred MCP tools'));
      item = items().single as ToolCallItem;
      expect(item.label, 'Looked up tools');
      expect(item.status, ToolStatus.succeeded);
    });

    test(
      'replays persisted McpCall JSONL entries as native MCP tool steps',
      () {
        translator.replaying = true;
        translator.translate(
          _toolUse('mc-replay', 'McpCall', {
            'name': 'mcp__linear__get_issue',
            'arguments': {'id': 'ENG-42'},
          }),
        );
        translator.translate(_toolResult('mc-replay', 'ENG-42: Fix cache'));
        final item = items().single as ToolCallItem;
        expect(item.kind, ToolKind.mcp);
        expect(item.label, 'linear · get_issue');
        expect(item.target, 'ENG-42');
        expect(item.status, ToolStatus.succeeded);
        expect(item.output, 'ENG-42: Fix cache');
      },
    );
  });
}
