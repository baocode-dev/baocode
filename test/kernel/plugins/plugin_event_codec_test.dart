import 'dart:convert';
import 'dart:typed_data';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PluginEventCodec', () {
    test('encodes turn with base64 images and encodes answers', () {
      final turn = KernelTurn(
        id: 't1',
        text: 'hello',
        mentions: const ['lib/main.dart'],
        notes: const ['note'],
        now: true,
        images: [
          ImageAttachment(
            bytes: Uint8List.fromList([1, 2, 3]),
            mediaType: 'image/png',
            name: 'shot.png',
            number: 1,
          ),
        ],
      );
      final encoded = PluginEventCodec.encodeTurn(turn);
      expect(encoded['id'], 't1');
      expect(encoded['text'], 'hello');
      expect(encoded['mentions'], ['lib/main.dart']);
      expect(encoded['notes'], ['note']);
      expect(encoded['now'], isTrue);
      expect(encoded['images'], [
        {
          'data': base64.encode([1, 2, 3]),
          'mediaType': 'image/png',
          'name': 'shot.png',
          'number': 1,
        },
      ]);

      expect(
        PluginEventCodec.encodeAnswer(
          const ApprovalAnswer(ApprovalDecision.deny, message: 'nope'),
        ),
        {'type': 'approval', 'decision': 'deny', 'message': 'nope'},
      );
      expect(
        PluginEventCodec.encodeAnswer(
          const QuestionAnswer([
            ['A'],
          ], skipped: false),
        ),
        {
          'type': 'question',
          'picks': [
            ['A'],
          ],
          'skipped': false,
        },
      );
    });

    test('decodes all 10 chat item types and preserves tool input', () {
      final items = <Map<String, Object?>>[
        {
          't': 'user',
          'text': 'hi',
          'queued': true,
          'images': [
            {
              'data': base64.encode([9]),
              'mediaType': 'image/webp',
              'number': 2,
            },
          ],
          'worked': 1200,
          'at': 1000,
        },
        {
          't': 'text',
          'text': 'reply',
          'suggest': ['next'],
          'final': true,
          'usage': {'inputTokens': 10, 'outputTokens': 20, 'costUsd': 0.01},
        },
        {'t': 'thinking', 'text': 'hmm', 'tokens': 5, 'seconds': 2},
        {
          't': 'tool',
          'kind': 'read',
          'target': 'a.dart',
          'path': '/repo/a.dart',
          'status': 'succeeded',
          'tool': 'Read',
          'callId': 'c1',
          'input': {'file_path': '/repo/a.dart', 'limit': 10},
          'imageFiles': ['/tmp/x.png'],
        },
        {
          't': 'agent',
          'description': 'explore',
          'status': 'running',
          'children': [
            {'t': 'text', 'text': 'child'},
          ],
        },
        {'t': 'notice', 'kind': 'warning', 'text': 'careful'},
        {'t': 'plan', 'path': '/plan.md', 'round': 2, 'status': 'awaiting'},
        {
          't': 'terminal',
          'command': 'ls',
          'output': 'ok',
          'status': 'succeeded',
        },
        {
          't': 'diff',
          'fileName': 'a.dart',
          'directory': 'lib',
          'lines': [
            {'type': 'added', 'lineNumber': 3, 'text': 'new'},
            [1, 2, 'old'],
          ],
          'added': 1,
          'removed': 1,
        },
        {'t': 'live', 'label': 'Working', 'tokens': 42, 'speed': 12.5},
      ];

      final decoded = items.map(PluginEventCodec.decodeChatItem).toList();
      expect(decoded[0], isA<UserMessageItem>());
      expect((decoded[0] as UserMessageItem).images.single.number, 2);
      expect(decoded[1], isA<AssistantTextItem>());
      final textItem = decoded[1] as AssistantTextItem;
      expect(textItem.text, 'reply');
      expect(textItem.suggestions, ['next']);
      expect(textItem.finalReply, isTrue);
      expect(textItem.usage?.totalTokens, 30);
      expect(decoded[2], isA<ThinkingItem>());
      final tool = decoded[3] as ToolCallItem;
      expect(tool.input, {'file_path': '/repo/a.dart', 'limit': 10});
      expect(tool.callId, 'c1');
      expect(tool.imageFiles, ['/tmp/x.png']);
      expect((decoded[4] as AgentItem).children, hasLength(1));
      expect((decoded[5] as NoticeItem).kind, NoticeKind.warning);
      expect((decoded[6] as PlanItem).status, PlanStatus.awaiting);
      expect((decoded[7] as TerminalItem).command, 'ls');
      final diff = decoded[8] as CodeDiffItem;
      expect(diff.lines, hasLength(2));
      expect(diff.lines.first.type, DiffLineType.added);
      expect(diff.lines.last.type, DiffLineType.removed);
      final live = decoded[9] as LiveStatusItem;
      expect(live.output?.tokens, 42);
      expect(live.output?.tokensPerSecond, 12.5);
    });

    test('decodes all 20 kernel event types', () {
      final rawEvents = <Map<String, Object?>>[
        {'type': 'turnStarted', 'turnId': 't1'},
        {'type': 'turnEnded', 'turnId': 't1', 'workedMs': 500},
        {'type': 'activity', 'kind': 'waiting', 'since': 1000},
        {
          'type': 'itemUpserted',
          'id': 'i1',
          'item': {'t': 'text', 'text': 'hi'},
          'streaming': true,
        },
        {'type': 'itemCompleted', 'id': 'i1'},
        {'type': 'itemRemoved', 'id': 'i1'},
        {'type': 'textDelta', 'id': 'i1', 'offset': 0, 'text': 'hi'},
        {
          'type': 'historyPrepended',
          'items': [
            {
              'id': 'h1',
              'item': {'t': 'text', 'text': 'old'},
            },
          ],
        },
        {
          'type': 'queueReordered',
          'ids': ['q2', 'q1'],
        },
        {
          'type': 'interactionRequested',
          'request': {
            'type': 'approval',
            'id': 'r1',
            'title': 'Run bash',
            'toolName': 'bash',
            'preview': {'type': 'command', 'command': 'rm -rf tmp'},
          },
        },
        {'type': 'interactionResolved', 'requestId': 'r1'},
        {
          'type': 'fileEdited',
          'change': {'path': '/a.dart', 'added': 2, 'removed': 1},
          'original': {'type': 'text', 'text': 'before'},
        },
        {'type': 'planWritten', 'path': '/plan.md'},
        {'type': 'sessionRenamed', 'title': 'New title', 'automatic': true},
        {'type': 'changesReverted'},
        {'type': 'rewound', 'itemId': 'i1'},
        {
          'type': 'output',
          'output': {'tokens': 12},
        },
        {
          'type': 'usage',
          'usage': {'window': 200000, 'used': 1000},
        },
        {
          'type': 'tasks',
          'tasks': [
            {
              'id': 'tk1',
              'description': 'build',
              'kind': 'command',
              'status': 'running',
              'startedAt': 1000,
            },
          ],
        },
        {
          'type': 'stats',
          'stats': {'costUsd': 0.25},
        },
      ];

      final events = [
        for (var i = 0; i < rawEvents.length; i++)
          PluginEventCodec.decodeEvent(rawEvents[i], i + 1),
      ];
      expect(events, everyElement(isNotNull));
      expect(events[0], isA<TurnStarted>());
      expect(events[1], isA<TurnEnded>());
      expect(events[2], isA<ActivityReported>());
      expect(events[3], isA<ItemUpserted>());
      expect(events[4], isA<ItemCompleted>());
      expect(events[5], isA<ItemRemoved>());
      expect(events[6], isA<TextDelta>());
      expect((events[7] as HistoryPrepended).items, hasLength(1));
      expect((events[8] as QueueReordered).ids, ['q2', 'q1']);
      expect(
        ((events[9] as InteractionRequested).request as ApprovalRequest)
            .preview,
        isA<CommandPreview>(),
      );
      expect(events[10], isA<InteractionResolved>());
      expect((events[11] as FileEdited).original, isA<OriginalText>());
      expect(events[12], isA<PlanWritten>());
      expect((events[13] as SessionRenamed).automatic, isTrue);
      expect(events[14], isA<ChangesReverted>());
      expect((events[15] as Rewound).itemId, 'i1');
      expect((events[16] as OutputReported).output.tokens, 12);
      expect((events[17] as UsageReported).usage.window, 200000);
      expect((events[18] as TasksReported).tasks, hasLength(1));
      expect((events[19] as StatsReported).stats.costUsd, 0.25);
    });

    test(
      'maps known brand icons and never throws on malformed/unknown input',
      () {
        final known = PluginEventCodec.decodeOption({
          'id': 'gpt-5',
          'label': 'GPT-5',
          'brand': 'openai',
          'extra': 123,
        });
        expect(known?.iconBuilder, isNotNull);
        expect(known!.iconBuilder!(16, Colors.white), isA<Widget>());

        final unknown = PluginEventCodec.decodeOption({
          'id': 'custom',
          'label': 'Custom',
          'brand': 'not-a-real-brand',
        });
        expect(unknown?.iconBuilder, isNull);

        expect(
          PluginEventCodec.decodeEvent({'type': 'futureEvent'}, 1),
          isNull,
        );
        expect(PluginEventCodec.decodeEvent({'type': 'rewound'}, 1), isNull);
        expect(PluginEventCodec.decodeEvent('not a map', 1), isNull);
        expect(PluginEventCodec.decodeChatItem({'t': 'unknown'}), isNull);
        expect(
          PluginEventCodec.decodeChatItem({
            't': 'user',
            'text': 'ok',
            'images': [
              {'data': '!!!not-base64!!!', 'mediaType': 'image/png'},
            ],
          }),
          isA<UserMessageItem>(),
        );
        expect(PluginEventCodec.decodeInteraction({'type': 'weird'}), isNull);
        final badOrig = PluginEventCodec.decodeEvent({
          'type': 'fileEdited',
          'change': {'path': '/a.dart', 'added': 0, 'removed': 0},
          'original': {'type': 'text', 'text': 12345},
        }, 9);
        expect(((badOrig as FileEdited).original as OriginalText).text, isNull);
        expect(
          PluginEventCodec.decodeHealth({'status': 'bogus'}).status,
          KernelHealthStatus.idle,
        );
        final patch = PluginEventCodec.decodeStatePatch({
          'capabilities': ['model', 'nope'],
          'effort': {
            'selected': 'high',
            'selectedByModel': {'m1': 'medium'},
          },
          'fallbackModel': null,
        });
        expect(patch.capabilities, const {KernelCapability.model});
        expect(patch.effort?.selected, 'high');
        expect(patch.effort?.selectedByModel, const {'m1': 'medium'});
        expect(patch.hasFallbackModel, isTrue);
        expect(patch.fallbackModel, isNull);
      },
    );
  });
}
