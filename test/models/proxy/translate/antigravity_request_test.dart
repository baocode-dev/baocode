import 'dart:convert';

import 'package:baocode/models/proxy/translate/antigravity_request.dart';
import 'package:baocode/models/proxy/translate/antigravity_response.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, Object?> tool(
    String name, {
    bool deferred = false,
    bool cacheControl = false,
  }) => {
    'name': name,
    'description': 'Tool $name',
    'input_schema': {
      'type': 'object',
      'properties': {
        'q': {'type': 'string'},
      },
    },
    if (deferred) 'defer_loading': true,
    if (cacheControl) 'cache_control': {'type': 'ephemeral'},
  };

  List<String> declNames(Map<String, Object?> out) {
    final tools = out['tools'] as List?;
    if (tools == null || tools.isEmpty) return const [];
    final decls =
        ((tools.first as Map)['functionDeclarations'] as List?) ?? const [];
    return [for (final d in decls) '${(d as Map)['name']}'];
  }

  group('convertClaudeRequestToAntigravity defer_loading and tool_reference', () {
    test('first turn omits deferred tools and DeferredToolPlaceholder without '
        'leaking defer_loading or cache_control', () {
      final out = convertClaudeRequestToAntigravity({
        'messages': [
          {'role': 'user', 'content': 'hello'},
        ],
        'tools': [
          tool('DeferredToolPlaceholder'),
          tool('Bash', cacheControl: true),
          tool('ToolSearch'),
          tool('mcp__alpha', deferred: true, cacheControl: true),
          tool('mcp__beta', deferred: true),
        ],
      }, model: 'gemini-4-neon-high');

      expect(declNames(out), ['Bash', 'ToolSearch']);
      final decls =
          ((out['tools'] as List).first as Map)['functionDeclarations'] as List;
      for (final d in decls.cast<Map>()) {
        expect(d.containsKey('defer_loading'), isFalse);
        expect(d.containsKey('cache_control'), isFalse);
      }
    });

    test(
      'activates referenced deferred tools in first-seen order and translates '
      'tool_reference cleanly',
      () {
        final tools = [
          tool('Bash'),
          tool('ToolSearch'),
          tool('mcp__alpha', deferred: true),
          tool('mcp__beta', deferred: true),
          tool('mcp__gamma', deferred: true),
        ];
        final out = convertClaudeRequestToAntigravity({
          'tools': tools,
          'messages': [
            {'role': 'user', 'content': 'load tools'},
            {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 's1',
                  'name': 'ToolSearch',
                  'input': {'query': 'beta'},
                },
              ],
            },
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 's1',
                  'content': [
                    {'type': 'tool_reference', 'tool_name': 'mcp__beta'},
                  ],
                },
              ],
            },
            {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 's2',
                  'name': 'ToolSearch',
                  'input': {'query': 'alpha'},
                },
              ],
            },
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 's2',
                  'content': [
                    {'type': 'tool_reference', 'tool_name': 'mcp__alpha'},
                  ],
                },
              ],
            },
          ],
        }, model: 'gemini-4-neon-high');

        expect(declNames(out), [
          'Bash',
          'ToolSearch',
          'mcp__beta',
          'mcp__alpha',
        ]);
        final contents = out['contents'] as List;
        final resp1 =
            (((contents[2] as Map)['parts'] as List).single
                    as Map)['functionResponse']
                as Map;
        final resp2 =
            (((contents[4] as Map)['parts'] as List).single
                    as Map)['functionResponse']
                as Map;
        expect(resp1['response'], {'result': 'Tool loaded: mcp__beta'});
        expect(resp2['response'], {'result': 'Tool loaded: mcp__alpha'});
      },
    );

    test('activates deferred tools from tool_use and tool_choice', () {
      final out = convertClaudeRequestToAntigravity({
        'tools': [
          tool('Bash'),
          tool('1st-used', deferred: true),
          tool('2nd-forced', deferred: true),
          tool('mcp__unused', deferred: true),
        ],
        'tool_choice': {'type': 'tool', 'name': '2nd-forced'},
        'messages': [
          {'role': 'user', 'content': 'go'},
          {
            'role': 'assistant',
            'content': [
              {'type': 'tool_use', 'id': 'u1', 'name': '1st-used', 'input': {}},
            ],
          },
          {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'u1', 'content': 'ok'},
            ],
          },
        ],
      }, model: 'gemini-4-neon-high');

      expect(declNames(out), ['Bash', '_x_1st-used', '_x_2nd-forced']);
      expect(out['toolConfig'], {
        'functionCallingConfig': {
          'mode': 'ANY',
          'allowedFunctionNames': ['_x_2nd-forced'],
        },
      });
    });

    test('shortens >64-char deferred tool names consistently across declaration, '
        'tool_reference, and reverse mapping (including text-encoded calls)', () {
      const longOne =
          'mcp__very_long_server_one_name_exceeding_sixty_four_characters__search';
      const longTwo =
          'mcp__very_long_server_two_name_exceeding_sixty_four_characters__search';
      final longDigit = '1${'a' * 68}';
      final body = <String, Object?>{
        'tools': [
          tool('ToolSearch'),
          tool(longOne, deferred: true),
          tool(longTwo, deferred: true),
          tool(longDigit, deferred: true),
        ],
        'messages': [
          {'role': 'user', 'content': 'load tools'},
          {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 's1',
                'name': 'ToolSearch',
                'input': {},
              },
            ],
          },
          {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 's1',
                'content': [
                  {'type': 'tool_reference', 'tool_name': longTwo},
                  {'type': 'tool_reference', 'tool_name': longDigit},
                ],
              },
            ],
          },
        ],
      };
      final out = convertClaudeRequestToAntigravity(
        body,
        model: 'gemini-4-neon-high',
      );
      final names = declNames(out);
      expect(names, hasLength(3));
      expect(names[0], 'ToolSearch');
      final shortTwo = names[1];
      final shortDigit = names[2];
      expect(shortTwo.length, lessThanOrEqualTo(64));
      expect(shortTwo, isNot(longTwo));
      expect(shortDigit.length, lessThanOrEqualTo(64));
      expect(shortDigit, startsWith('_x_'));

      final contents = out['contents'] as List;
      final resp =
          (((contents[2] as Map)['parts'] as List).single
                  as Map)['functionResponse']
              as Map;
      expect(resp['response'], {
        'result': 'Tool loaded: $shortTwo\nTool loaded: $shortDigit',
      });

      final reverse = buildAntigravityReverseToolNameMap(body);
      expect(reverse[shortTwo], longTwo);
      expect(reverse[shortDigit], longDigit);

      final translator = AntigravityResponseTranslator(
        model: 'gemini-4-neon-high',
        reverseToolNames: reverse,
      );
      translator.convert(
        'data: ${jsonEncode({
          'response': {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'functionCall': {
                        'name': shortTwo,
                        'id': 'call_1',
                        'args': {'q': 'abc'},
                      },
                    },
                    {'text': 'call:default_api:$shortDigit{q:<ctrl46>hi<ctrl46>}'},
                  ],
                },
                'finishReason': 'STOP',
              },
            ],
          },
        })}',
      );
      translator.finish();
      final msg = antigravityMessage(translator.events)!;
      final blocks = (msg['content'] as List).cast<Map>();
      expect(blocks, hasLength(2));
      expect(blocks[0]['name'], longTwo);
      expect(blocks[1]['name'], longDigit);
    });

    test('preserves text, tool_reference, and image in tool_result without '
        'breaking functionResponse adjacency on Claude models', () {
      final out = convertClaudeRequestToAntigravity({
        'tools': [tool('ToolSearch'), tool('mcp__a', deferred: true)],
        'messages': [
          {'role': 'user', 'content': 'go'},
          {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 's1',
                'name': 'ToolSearch',
                'input': {},
              },
              {
                'type': 'tool_use',
                'id': 's2',
                'name': 'ToolSearch',
                'input': {},
              },
            ],
          },
          {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 's1',
                'content': [
                  {'type': 'text', 'text': 'Found:'},
                  {'type': 'tool_reference', 'tool_name': 'mcp__a'},
                  {
                    'type': 'image',
                    'source': {
                      'type': 'base64',
                      'media_type': 'image/png',
                      'data': 'aW1hZ2U=',
                    },
                  },
                ],
              },
              {
                'type': 'tool_result',
                'tool_use_id': 's2',
                'content': {'type': 'tool_reference', 'tool_name': 'mcp__a'},
              },
            ],
          },
        ],
      }, model: 'claude-opus-5-5-high');

      final contents = out['contents'] as List;
      final userParts = (contents[2] as Map)['parts'] as List;
      // Both functionResponse parts stay contiguous before the relayed image.
      expect((userParts[0] as Map)['functionResponse'], {
        'name': 'ToolSearch',
        'id': 's1',
        'response': {'result': 'Found:\nTool loaded: mcp__a'},
      });
      expect((userParts[1] as Map)['functionResponse'], {
        'name': 'ToolSearch',
        'id': 's2',
        'response': {'result': 'Tool loaded: mcp__a'},
      });
      expect((userParts[2] as Map)['text'], contains('Image returned by tool'));
      expect((userParts[3] as Map)['inlineData'], {
        'mimeType': 'image/png',
        'data': 'aW1hZ2U=',
      });
    });

    test(
      'falls back to keeping all deferred tools when no eager tools exist',
      () {
        final out = convertClaudeRequestToAntigravity({
          'tools': [
            tool('mcp__a', deferred: true),
            tool('mcp__b', deferred: true),
          ],
          'tool_choice': {'type': 'any'},
          'messages': [
            {'role': 'user', 'content': 'go'},
          ],
        }, model: 'gemini-4-neon-high');
        expect(declNames(out), ['mcp__a', 'mcp__b']);
        expect(out['toolConfig'], {
          'functionCallingConfig': {'mode': 'ANY'},
        });
      },
    );

    test(
      'web_search plus all-deferred tools retains function declarations on '
      'Antigravity Claude, while still filtering when ToolSearch is present',
      () {
        final withoutToolSearch = convertClaudeRequestToAntigravity({
          'tools': [
            {'type': 'web_search_20250305', 'name': 'web_search'},
            tool('mcp__a', deferred: true),
            tool('mcp__b', deferred: true),
          ],
          'messages': [
            {'role': 'user', 'content': 'go'},
          ],
        }, model: 'claude-opus-5-5-high');
        expect(declNames(withoutToolSearch), ['mcp__a', 'mcp__b']);

        final withToolSearch = convertClaudeRequestToAntigravity({
          'tools': [
            {'type': 'web_search_20250305', 'name': 'web_search'},
            tool('ToolSearch'),
            tool('mcp__a', deferred: true),
            tool('mcp__b', deferred: true),
          ],
          'messages': [
            {'role': 'user', 'content': 'go'},
          ],
        }, model: 'claude-opus-5-5-high');
        expect(declNames(withToolSearch), ['ToolSearch']);
      },
    );
  });
}
