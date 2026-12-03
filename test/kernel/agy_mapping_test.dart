import 'package:baocode/chat/widgets/web_step_icons.dart';
import 'package:baocode/kernel/antigravity/acp_to_claude.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/antigravity/handoff.dart';
import 'package:flutter_test/flutter_test.dart';

AcpToolCall call(Map<String, Object?> update) =>
    AcpToolCall('${update['toolCallId'] ?? 'c1'}')..merge(update);

void main() {
  group('tools as Claude Code\'s', () {
    test('an edit: the lines it changed, numbered as in the file', () {
      final edit = call({
        'kind': 'edit',
        'status': 'completed',
        'content': [
          {
            'type': 'diff',
            'path': '/p/a.txt',
            'oldText': 'one\ntwo\nthree',
            'newText': 'one\n2\nthree',
          },
        ],
      });
      final use = claudeToolUse(edit);
      expect(use.name, 'Edit');
      expect(use.input['old_string'], 'one\ntwo\nthree');
      expect(use.input['new_string'], 'one\n2\nthree');
      final result = claudeToolResult(
        edit,
        use.name,
        fileText: 'zero\none\n2\nthree\nfour',
      );
      final hunk =
          (result.structured!['structuredPatch'] as List).single as Map;
      expect(hunk['oldStart'], 2);
      expect(hunk['lines'], [' one', '-two', '+2', ' three']);
      expect(result.structured!.containsKey('originalFile'), isFalse);
    });

    test('a whole file told: its original kept', () {
      final edit = call({
        'kind': 'edit',
        'status': 'completed',
        'content': [
          {
            'type': 'diff',
            'path': '/p/a.txt',
            'oldText': 'a\nb',
            'newText': 'a\nc',
          },
        ],
      });
      final result = claudeToolResult(edit, 'Edit', fileText: 'a\nc');
      expect(result.structured!['originalFile'], 'a\nb');
    });

    test('a new file: Write, created', () {
      final write = call({
        'kind': 'edit',
        'status': 'completed',
        'content': [
          {'type': 'diff', 'path': '/p/new.txt', 'newText': 'hi'},
        ],
      });
      expect(claudeToolUse(write).name, 'Write');
      expect(claudeToolResult(write, 'Write').structured!['type'], 'create');
    });

    test('commands, reads, searches and the app\'s own tools', () {
      expect(
        claudeToolUse(
          call({
            'kind': 'execute',
            'rawInput': {'CommandLine': 'ls', 'toolSummary': 'List'},
          }),
        ).input,
        {'command': 'ls', 'description': 'List'},
      );
      expect(
        claudeToolUse(
          call({
            'kind': 'read',
            'rawInput': {'Path': '/p/a'},
          }),
        ).input,
        {'file_path': '/p/a'},
      );
      expect(
        claudeToolUse(
          call({
            'kind': 'search',
            'rawInput': {'Query': 'foo'},
          }),
        ).name,
        'Grep',
      );
      final own = claudeToolUse(
        call({
          'name': 'mcp_baocode_session_list',
          'rawInput': {'toolSummary': 'x', 'a': 1},
        }),
        servers: const ['baocode'],
      );
      expect(own.name, 'mcp__baocode__session_list');
      expect(own.input, {'a': 1});
    });

    test('a search of the web: WebSearch, its results not told', () {
      final search = call({
        'name': 'search_web',
        'kind': 'search',
        'status': 'completed',
        'title': '"ai papers" on Web',
        'rawInput': {'query': 'ai papers'},
      });
      final use = claudeToolUse(search);
      expect(use.name, 'WebSearch');
      expect(use.input, {'query': 'ai papers'});
      expect(claudeToolResult(search, use.name).content, '');
    });

    test('a failed command says its exit code', () {
      final result = claudeToolResult(
        call({
          'kind': 'execute',
          'status': 'completed',
          'rawOutput': {'exit_code': 2},
          'content': [
            {
              'type': 'content',
              'content': {'type': 'text', 'text': 'Command output:\nboom'},
            },
          ],
        }),
        'Bash',
      );
      expect(result.isError, isTrue);
      expect(result.content, 'Exit code 2\nboom');
    });

    test('a failed command with no output still says something: the API '
        'refuses an error with empty content (400)', () {
      final result = claudeToolResult(
        call({'kind': 'execute', 'status': 'failed'}),
        'Bash',
      );
      expect(result.isError, isTrue);
      expect(result.content, '(no output)');
    });

    test('ids as the API takes them', () {
      expect(claudeToolId('a b/c'), 'toolu_agy_a_b_c');
    });
  });

  group('handoff', () {
    Map<String, Object?> user(String uuid, String text) => {
      'type': 'user',
      'uuid': uuid,
      'message': {'role': 'user', 'content': text},
    };
    Map<String, Object?> answer(String uuid, List<Map> content) => {
      'type': 'assistant',
      'uuid': uuid,
      'message': {'role': 'assistant', 'content': content},
    };

    test('only what came after, without results or thoughts', () {
      final chain = [
        user('1', 'seen already'),
        user('2', 'new <system-reminder>aside</system-reminder>'),
        answer('3', [
          {'type': 'thinking', 'thinking': 'secret'},
          {
            'type': 'tool_use',
            'id': 't',
            'name': 'Read',
            'input': {'file_path': '/a'},
          },
        ]),
        {
          'type': 'user',
          'uuid': '4',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 't', 'content': 'body'},
            ],
          },
        },
        answer('5', [
          {'type': 'text', 'text': 'read it'},
        ]),
      ];
      final told = handoffReminder(chain, syncedUuid: '1')!;
      expect(told, startsWith('<system-reminder>'));
      expect(told, isNot(contains('seen already')));
      expect(told, isNot(contains('secret')));
      expect(told, isNot(contains('body')));
      expect(told, isNot(contains('aside')));
      expect(told, contains('"text":"new"'));
      expect(told, contains('"name":"Read"'));
      expect(told, contains('read it'));
      expect(handoffReminder(chain, syncedUuid: '5'), isNull);
    });

    test('past its budget: the first and the last kept', () {
      final chain = [
        for (var i = 0; i < 50; i++) user('$i', 'message $i ${'x' * 500}'),
      ];
      final told = handoffReminder(chain, budget: 3000)!;
      expect(told, contains('message 0 '));
      expect(told, contains('message 49 '));
      expect(told, isNot(contains('message 20 ')));
      expect(told, contains('earlier messages left out'));
    });

    test('compacts verbose tool inputs before dropping conversation text', () {
      final chain = [
        user('u0', '调查一下 9WDGB9VW 崩溃'),
        answer('a0', [
          for (var i = 0; i < 40; i++)
            {
              'type': 'tool_use',
              'id': 't0_$i',
              'name': 'Read',
              'input': {'file_path': '/repo/file_$i.dart', 'note': 'a' * 300},
            },
          {'type': 'text', 'text': '第一轮结论：找到 EventLog 和 revealInFinder 卡死'},
        ]),
        user('u1', '先把这两处修掉并补测试'),
        answer('a1', [
          for (var i = 0; i < 40; i++)
            {
              'type': 'tool_use',
              'id': 't1_$i',
              'name': 'Bash',
              'input': {'command': 'echo step_$i && ${'y' * 300}'},
            },
          {'type': 'text', 'text': '最新一轮结论：三件事都已检查并处理完毕'},
        ]),
      ];

      // Even with a tight 8KB budget where each raw assistant turn is >15KB,
      // compacting tools keeps 100% of conversation turns intact.
      final told = handoffReminder(
        chain,
        budget: 8000,
        transcriptFile: '/brain/s1/scratch/handoff-1.md',
        sessionFile: '/claude/sess.jsonl',
      )!;
      expect(told, contains('调查一下 9WDGB9VW 崩溃'));
      expect(told, contains('第一轮结论：找到 EventLog 和 revealInFinder 卡死'));
      expect(told, contains('先把这两处修掉并补测试'));
      expect(told, contains('最新一轮结论：三件事都已检查并处理完毕'));
      expect(told, contains('"tools_summary"'));
      expect(told, isNot(contains('earlier messages left out')));
      expect(told, contains('/brain/s1/scratch/handoff-1.md'));
      expect(told, contains('/claude/sess.jsonl'));
    });

    test('oversized latest message is truncated instead of dropped empty', () {
      final chain = [
        user('u0', '开场问题'),
        answer('a0', [
          {'type': 'text', 'text': '中间回复 ' * 200},
        ]),
        user('u1', '最后一个问题'),
        answer('a1', [
          {'type': 'text', 'text': '${'铺垫内容 ' * 500}最终核心结论：完全够用，可以收尾。'},
        ]),
      ];
      final told = handoffReminder(chain, budget: 1200)!;
      expect(told, contains('开场问题'));
      expect(told, contains('最终核心结论：完全够用，可以收尾。'));
    });

    test('handoffTranscript exports lossless active-branch markdown', () {
      final chain = [
        user('u0', 'already seen'),
        user('u1', 'check crash <system-reminder>ignore</system-reminder>'),
        answer('a1', [
          {'type': 'thinking', 'thinking': 'internal thought'},
          {
            'type': 'tool_use',
            'id': 'call_1',
            'name': 'Bash',
            'input': {'command': 'git status'},
          },
        ]),
        {
          'type': 'user',
          'uuid': 'tr1',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'call_1',
                'is_error': true,
                'content': 'exit 1: boom full output',
              },
            ],
          },
        },
        answer('a2', [
          {'type': 'text', 'text': 'Fixed both bugs completely.'},
        ]),
      ];
      final md = handoffTranscript(chain, syncedUuid: 'u0')!;
      expect(md, isNot(contains('already seen')));
      expect(md, isNot(contains('ignore')));
      expect(md, isNot(contains('internal thought')));
      expect(md, contains('check crash'));
      expect(md, contains('### Tool Call: Bash (call_1)'));
      expect(md, contains('git status'));
      expect(md, contains('### Tool Result: Bash (call_1) [ERROR]'));
      expect(md, contains('exit 1: boom full output'));
      expect(md, contains('Fixed both bugs completely.'));
      expect(handoffTranscript(chain, syncedUuid: 'a2'), isNull);
    });
  });

  group('agy\'s own', () {
    test('update_steps as TodoWrite', () {
      final call = AcpToolCall('call_1')
        ..merge({
          'name': 'update_steps',
          'kind': 'other',
          'title': 'Run update_steps',
          'status': 'completed',
          'rawInput': {
            'steps': [
              {'status': 'done', 'title': 'Read'},
              {'status': 'in_progress', 'title': 'Run'},
              {'status': 'skipped', 'title': 'Bench'},
              {'status': 'failed', 'title': 'Lint'},
              {'status': 'pending', 'title': 'Report'},
            ],
          },
        });
      final use = claudeToolUse(call);
      expect(use.name, 'TodoWrite');
      expect(use.input['todos'], [
        {'content': 'Read', 'status': 'completed', 'activeForm': 'Read'},
        {'content': 'Run', 'status': 'in_progress', 'activeForm': 'Run'},
        {'content': 'Bench', 'status': 'skipped', 'activeForm': 'Bench'},
        {'content': 'Lint', 'status': 'failed', 'activeForm': 'Lint'},
        {'content': 'Report', 'status': 'pending', 'activeForm': 'Report'},
      ]);
      final result = claudeToolResult(call, 'TodoWrite');
      expect(result.content, 'Todos have been modified successfully.');
      expect(result.structured, {'newTodos': use.input['todos']});
    });

    test('call_mcp_tool as the MCP tool it reaches, not a command', () {
      final call = AcpToolCall('call_2')
        ..merge({
          'kind': 'execute',
          'title': 'MCP Tool browser_open',
          'status': 'in_progress',
          'rawInput': {
            'ServerName': 'baocode',
            'ToolName': 'browser_open',
            'Arguments': {'url': 'https://example.com'},
          },
        });
      final use = claudeToolUse(call, servers: ['baocode']);
      expect(use.name, 'mcp__baocode__browser_open');
      expect(use.input, {'url': 'https://example.com'});
    });

    test('an MCP tool\'s result, as its server answered it', () {
      final call = AcpToolCall('call_3')
        ..merge({'name': 'mcp_baocode_shot', 'status': 'completed'});
      expect(
        claudeToolResult(
          call,
          'mcp__baocode__shot',
          mcpResult: {
            'content': [
              {'type': 'text', 'text': 'opened'},
            ],
          },
        ).content,
        'opened',
      );
      final shot = claudeToolResult(
        call,
        'mcp__baocode__shot',
        mcpResult: {
          'isError': false,
          'content': [
            {'type': 'text', 'text': 'here'},
            {'type': 'image', 'data': 'AAAA', 'mimeType': 'image/png'},
          ],
        },
      );
      expect(shot.content, [
        {'type': 'text', 'text': 'here'},
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': 'image/png',
            'data': 'AAAA',
          },
        },
      ]);
    });

    test('run_workflow as Workflow', () {
      final inline = claudeToolUse(
        call({
          'name': 'run_workflow',
          'kind': 'other',
          'rawInput': {
            'Description': 'Fan out tests',
            'Script': 'print("hi")',
            'Cwd': '/repo',
          },
        }),
      );
      expect(inline.name, 'Workflow');
      expect(inline.input, {
        'name': 'Fan out tests',
        'script': 'print("hi")',
        'cwd': '/repo',
      });

      final fromPath = claudeToolUse(
        call({
          'name': 'run_workflow',
          'rawInput': {'ScriptPath': '/repo/scripts/audit.py'},
        }),
      );
      expect(fromPath.name, 'Workflow');
      expect(fromPath.input, {
        'name': 'audit.py',
        'script': '/repo/scripts/audit.py',
      });

      final unnamed = claudeToolUse(
        call({
          'name': 'run_workflow',
          'rawInput': {'Script': 'pass'},
        }),
      );
      expect(unnamed.name, 'Workflow');
      expect(unnamed.input, {'script': 'pass'});
    });

    test('manage_task as TaskOutput, TaskStop, or ManageTask', () {
      final status = claudeToolUse(
        call({
          'name': 'manage_task',
          'kind': 'execute',
          'rawInput': {'Action': 'status', 'TaskId': 'task-1'},
        }),
      );
      expect(status.name, 'TaskOutput');
      expect(status.input, {'task_id': 'task-1'});

      final kill = claudeToolUse(
        call({
          'name': 'manage_task',
          'kind': 'execute',
          'rawInput': {'Action': 'kill', 'TaskId': 'task-2'},
        }),
      );
      expect(kill.name, 'TaskStop');
      expect(kill.input, {'task_id': 'task-2'});

      final list = claudeToolUse(
        call({
          'name': 'manage_task',
          'rawInput': {'Action': 'list'},
        }),
      );
      expect(list.name, 'ManageTask');
      expect(list.input, {'action': 'list'});

      final sendInput = claudeToolUse(
        call({
          'name': 'manage_task',
          'rawInput': {
            'Action': 'send_input',
            'TaskId': 'task-3',
            'Input': 'y\n',
          },
        }),
      );
      expect(sendInput.name, 'ManageTask');
      expect(sendInput.input, {
        'action': 'send_input',
        'task_id': 'task-3',
        'input': 'y\n',
      });
    });

    test('schedule as Schedule', () {
      final cron = claudeToolUse(
        call({
          'name': 'schedule',
          'rawInput': {
            'CronExpression': '*/5 * * * *',
            'Prompt': 'Check build',
            'IsDaemon': true,
            'MaxIterations': 10,
          },
        }),
      );
      expect(cron.name, 'Schedule');
      expect(cron.input, {
        'cron': '*/5 * * * *',
        'prompt': 'Check build',
        'is_daemon': true,
        'max_iterations': 10,
      });

      final timer = claudeToolUse(
        call({
          'name': 'schedule',
          'rawInput': {
            'DurationSeconds': 60,
            'Prompt': 'Wake up',
            'IsDaemon': false,
            'TimerCondition': 'any',
          },
        }),
      );
      expect(timer.name, 'Schedule');
      expect(timer.input, {
        'duration_seconds': 60,
        'prompt': 'Wake up',
        'timer_condition': 'any',
      });
    });

    test('manage_subagents and define_subagent', () {
      final list = claudeToolUse(
        call({
          'name': 'manage_subagents',
          'rawInput': {'Action': 'list'},
        }),
      );
      expect(list.name, 'ManageSubagents');
      expect(list.input, {'action': 'list'});

      final kill = claudeToolUse(
        call({
          'name': 'manage_subagents',
          'rawInput': {
            'Action': 'kill',
            'ConversationIds': ['conv-1', 'conv-2'],
          },
        }),
      );
      expect(kill.name, 'ManageSubagents');
      expect(kill.input, {
        'action': 'kill',
        'conversation_ids': ['conv-1', 'conv-2'],
      });

      final define = claudeToolUse(
        call({
          'name': 'define_subagent',
          'rawInput': {
            'Name': 'reviewer',
            'Description': 'Reviews diffs carefully',
          },
        }),
      );
      expect(define.name, 'DefineSubagent');
      expect(define.input, {
        'name': 'reviewer',
        'description': 'Reviews diffs carefully',
      });
    });

    test('list_resources and read_resource as McpResource', () {
      final list = claudeToolUse(
        call({
          'name': 'list_resources',
          'kind': 'read',
          'rawInput': {'ServerName': 'docs'},
        }),
      );
      expect(list.name, 'McpResource');
      expect(list.input, {'action': 'list', 'server': 'docs'});

      final read = claudeToolUse(
        call({
          'name': 'read_resource',
          'kind': 'read',
          'rawInput': {'ServerName': 'docs', 'Uri': 'docs://api/v1'},
        }),
      );
      expect(read.name, 'McpResource');
      expect(read.input, {
        'action': 'read',
        'server': 'docs',
        'uri': 'docs://api/v1',
      });
    });
  });

  group('questions', () {
    // As agy 1.5.16 sends its ask_question's.
    const schema = {
      'type': 'object',
      'properties': {
        'q1': {
          'type': 'array',
          'title': 'Which colors?',
          'items': {
            'anyOf': [
              {'const': '1', 'title': 'red'},
              {'const': '2', 'title': 'green, light'},
              {'const': '3', 'title': 'green'},
            ],
          },
        },
        'q1_other': {
          'type': 'string',
          'title': 'Other',
          'description': 'Optional free-form answer to: Which colors?',
        },
        'q2': {
          'type': 'string',
          'title': 'Which size?',
          'oneOf': [
            {'const': '1', 'title': '(Recommended) S'},
            {'const': '2', 'title': 'L'},
          ],
        },
        'q2_other': {'type': 'string', 'title': 'Other'},
      },
    };

    test('a form put as AskUserQuestion\'s questions', () {
      final form = AgyQuestionForm.of(schema)!;
      expect(form.questions, [
        {
          'question': 'Which colors?',
          'header': '',
          'options': [
            {'label': 'red', 'description': ''},
            {'label': 'green, light', 'description': ''},
            {'label': 'green', 'description': ''},
          ],
          'multiSelect': true,
        },
        {
          'question': 'Which size?',
          'header': '',
          'options': [
            {'label': '(Recommended) S', 'description': ''},
            {'label': 'L', 'description': ''},
          ],
          'multiSelect': false,
        },
      ]);
    });

    test('the picks given back as numbers, the rest in words', () {
      final form = AgyQuestionForm.of(schema)!;
      expect(
        form.content({
          'Which colors?': 'green, light, red, teal',
          'Which size?': 'L',
        }),
        {
          'q1': ['2', '1'],
          'q1_other': 'teal',
          'q2': '2',
        },
      );
      expect(form.content({'Which size?': 'XL'}), {'q2_other': 'XL'});
    });

    test('a form with a field to write in, not a question', () {
      expect(
        AgyQuestionForm.of({
          'properties': {
            'name': {'type': 'string', 'title': 'Name'},
          },
        }),
        isNull,
      );
    });

    test('ask_question\'s call as AskUserQuestion', () {
      final call = AcpToolCall('call_1')
        ..merge({
          'name': 'ask_question',
          'kind': 'other',
          'rawInput': {
            'questions': [
              {
                'question': 'Which?',
                'options': ['a', 'b'],
                'is_multi_select': false,
              },
            ],
          },
        });
      final use = claudeToolUse(call);
      expect(use.name, 'AskUserQuestion');
      expect((use.input['questions'] as List).single, {
        'question': 'Which?',
        'header': '',
        'options': [
          {'label': 'a', 'description': ''},
          {'label': 'b', 'description': ''},
        ],
        'multiSelect': false,
      });
      final result = claudeToolResult(
        call,
        'AskUserQuestion',
        answers: {'Which?': 'b'},
      );
      expect(result.content, contains('"Which?"="b"'));
      expect(result.structured, {
        'answers': {'Which?': 'b'},
      });
    });

    test(
      'extracts structured rawOutput and uses fallbackOutput when empty',
      () {
        final mapCall = call({
          'name': 'manage_task',
          'status': 'completed',
          'rawOutput': {'result': 'Input sent to task-1'},
        });
        expect(mapCall.output, 'Input sent to task-1');

        final exitOnly = call({
          'name': 'run_command',
          'status': 'completed',
          'rawOutput': {'exit_code': 0},
        });
        expect(exitOnly.output, isNull);

        final empty = call({'name': 'manage_task', 'status': 'completed'});
        final res = claudeToolResult(
          empty,
          'ManageTask',
          fallbackOutput: 'You have 2 background task(s) currently running',
        );
        expect(res.content, 'You have 2 background task(s) currently running');
        expect(res.isError, isFalse);
      },
    );

    test('converts search_web fallback Sources into Links parsed by webSearchResultSites', () {
      final search = call({
        'name': 'search_web',
        'kind': 'search',
        'status': 'completed',
        'rawInput': {'query': 'flutter'},
      });
      const fallback = '''
The search for "flutter" returned the following summary:
Flutter is a UI toolkit[1][2].

Sources:
[1] [github.com](https://vertexaisearch.cloud.google.com/grounding-api-redirect/AAA)
[2] [flutter.dev](https://vertexaisearch.cloud.google.com/grounding-api-redirect/BBB)
[3] [Dart Docs](https://dart.dev/guides)

Note: Source URLs are HTTP redirects; check where they resolve if you need the direct link.''';

      final res = claudeToolResult(
        search,
        'WebSearch',
        fallbackOutput: fallback,
      );
      expect(res.isError, isFalse);
      final text = res.content as String;
      expect(text, contains('Flutter is a UI toolkit'));
      expect(text, isNot(contains('Note: Source URLs are HTTP redirects')));
      expect(text, contains('\n\nLinks: ['));
      expect(webSearchResultSites(text).map((u) => u.host).toList(), [
        'github.com',
        'flutter.dev',
        'dart.dev',
      ]);
    });

    test('extracts trailing search_web citations even when Sources header was truncated and keeps Links under maxResultChars', () {
      final search = call({
        'name': 'search_web',
        'kind': 'search',
        'status': 'completed',
        'rawInput': {'query': 'long'},
      });
      final longBody = 'x' * (maxResultChars + 500);
      final truncatedFallback =
          '$longBody\n'
          '<truncated 2298 bytes>\n'
          'aisearch.cloud.google.com/grounding-api-redirect/PARTIAL\n'
          '[4] [augmentcode.com](https://vertexaisearch.cloud.google.com/grounding-api-redirect/CCC)\n'
          '[5] [reddit.com](https://vertexaisearch.cloud.google.com/grounding-api-redirect/DDD)\n\n'
          'Note: Source URLs are HTTP redirects; check where they resolve if you need the direct link.';

      final res = claudeToolResult(
        search,
        'WebSearch',
        fallbackOutput: truncatedFallback,
      );
      final text = res.content as String;
      expect(webSearchResultSites(text).map((u) => u.host).toList(), [
        'augmentcode.com',
        'reddit.com',
      ]);
    });
    test('normalizes Windows slashed-drive paths from ACP tool calls', () {
      const slashed =
          '/E:/Data/BaoCode/antigravity/home/antigravity-cli/brain/s1/implementation_plan.md';
      const cleaned =
          'E:/Data/BaoCode/antigravity/home/antigravity-cli/brain/s1/implementation_plan.md';

      expect(normalizeAcpPath(slashed), cleaned);
      expect(normalizeAcpPath(r'/c:\proj\a.dart'), r'c:\proj\a.dart');
      expect(normalizeAcpPath('/Users/me/a.md'), '/Users/me/a.md');
      expect(normalizeAcpPath(cleaned), cleaned);

      final writeDiff = call({
        'kind': 'edit',
        'status': 'completed',
        'locations': [
          {'path': slashed},
        ],
        'content': [
          {'type': 'diff', 'path': slashed, 'newText': '# Plan\n'},
        ],
      });
      expect(writeDiff.location, cleaned);
      expect(writeDiff.diff?.path, cleaned);
      expect(claudeToolUse(writeDiff).input['file_path'], cleaned);
      final res = claudeToolResult(writeDiff, 'Write');
      expect(res.structured!['filePath'], cleaned);
      expect(res.content, 'File created successfully at: $cleaned');

      final readCall = call({
        'kind': 'read',
        'rawInput': {'Path': slashed},
      });
      expect(claudeToolUse(readCall).input['file_path'], cleaned);

      final grepCall = call({
        'kind': 'search',
        'rawInput': {'Query': 'foo', 'SearchPath': '/E:/Data/BaoCode'},
      });
      expect(claudeToolUse(grepCall).input['path'], 'E:/Data/BaoCode');
    });
  });

  test('agy models: thinking levels as one model', () {
    final models = parseAgyModels(
      'gemini-3.8-flash-low\tGemini 3.8 Flash (Low)\n'
      'gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n'
      'claude-sonnet-4-6\tClaude Sonnet 4.6\n'
      'Loading…\n',
    );
    expect(models, const [
      AgyModel(
        'gemini-3.8-flash',
        'Gemini 3.8 Flash',
        efforts: ['low', 'high'],
      ),
      AgyModel('claude-sonnet-4-6', 'Claude Sonnet 4.6'),
    ]);
  });
}
