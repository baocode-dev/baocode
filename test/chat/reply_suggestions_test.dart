import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/reply_suggestions.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/prompt_suggestions.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli;

const _t = ReplySuggestions.tag;
const _b = ReplySuggestions.buttonTag;

String _said(String text) => '<$_t>$text</$_t>';
String _btn(String text) => '[$_b:$text]';

void main() {
  group('in the text (pure brackets)', () {
    test('prompts use pure bracket format and drop next-button marker', () {
      expect(ReplySuggestions.on, contains('[Run the tests first]'));
      expect(ReplySuggestions.on, isNot(contains(_b)));
      expect(ReplySuggestions.stillOn, contains('[…] […]'));
      expect(ReplySuggestions.stillOn, isNot(contains(_b)));
      // The short reminder carries a minimal right example, on one line.
      expect(
        ReplySuggestions.stillOn,
        contains('exactly like: [Run the tests] [Commit it]'),
      );
      expect(ReplySuggestions.of('x\n[Run the tests] [Commit it]'), [
        'Run the tests',
        'Commit it',
      ]);
      expect(ReplySuggestions.off, contains('[…] […]'));
      expect(ReplySuggestions.off, isNot(contains(_b)));
    });

    test('Chinese and English space-separated items on last line extract', () {
      const zh = '改好了，测试都过了。\n\n[选项一] [选项二]\n';
      expect(ReplySuggestions.strip(zh), '改好了，测试都过了。');
      expect(ReplySuggestions.of(zh), ['选项一', '选项二']);
      final item = AssistantTextItem(zh);
      expect(item.raw, zh);
      expect(item.text, '改好了，测试都过了。');
      expect(item.suggestions, ['选项一', '选项二']);

      const en =
          'Done.\n\n  [Run the tests first]   [Why did the filter fail?]  ';
      expect(ReplySuggestions.strip(en), 'Done.');
      expect(ReplySuggestions.of(en), [
        'Run the tests first',
        'Why did the filter fail?',
      ]);
    });

    test('caps at four valid items', () {
      const raw = 'ok\n[a] [b] [c] [d] [e]';
      expect(ReplySuggestions.strip(raw), 'ok');
      expect(ReplySuggestions.of(raw), ['a', 'b', 'c', 'd']);
    });

    test('write emits pure brackets for 2+ valid items and falls back for 1', () {
      expect(ReplySuggestions.write('ok', const []), 'ok');

      final multi = ReplySuggestions.write('ok', ['跑测试', '提交吧']);
      expect(multi, 'ok\n[跑测试] [提交吧]');
      expect(ReplySuggestions.strip(multi), 'ok');
      expect(ReplySuggestions.of(multi), ['跑测试', '提交吧']);

      final single = ReplySuggestions.write('Done.', ['Run the tests']);
      expect(single, 'Done.\n[$_b:Run the tests]');
      expect(ReplySuggestions.strip(single), 'Done.');
      expect(ReplySuggestions.of(single), ['Run the tests']);

      // Non-plain payload falls back to legacy marker for lossless round-trip.
      final numeric = ReplySuggestions.write('Done.', ['1', '2']);
      expect(numeric, 'Done.\n[$_b:1] [$_b:2]');
      expect(ReplySuggestions.of(numeric), ['1', '2']);
    });

    test('phone codec sends stripped text and suggestions separately', () {
      const raw = 'ok\n[跑测试] [提交吧]';
      final json = ChatCodec.encode(AssistantTextItem(raw));
      expect(json['text'], 'ok');
      expect(json['suggest'], ['跑测试', '提交吧']);
      final back = ChatCodec.decode(json) as AssistantTextItem;
      expect(back.text, 'ok');
      expect(back.suggestions, ['跑测试', '提交吧']);
    });

    test('streaming partial pure brackets stay hidden without flashing', () {
      for (final partial in [
        '好了\n[',
        '好了\n[选项',
        '好了\n[选项一] [',
        '好了\n[选项一] [选项二',
        '好了\n[n ',
      ]) {
        expect(ReplySuggestions.strip(partial), '好了', reason: partial);
        expect(ReplySuggestions.of(partial), isEmpty, reason: partial);
      }

      // Once 2+ items are closed while streaming a 3rd, completed items show.
      const thirdStreaming = '好了\n[选项一] [选项二] [选项三';
      expect(ReplySuggestions.strip(thirdStreaming), '好了');
      expect(ReplySuggestions.of(thirdStreaming), ['选项一', '选项二']);

      // Earlier mid-text block survives while tail streams.
      const midPlusStreaming = '前文。\n\n[旧建议一] [旧建议二]\n\n补充说明。\n\n[新建议';
      expect(ReplySuggestions.strip(midPlusStreaming), '前文。\n\n补充说明。');
      expect(ReplySuggestions.of(midPlusStreaming), ['旧建议一', '旧建议二']);
    });

    test(
      'standalone mid-text pure bracket lines are stripped and extracted',
      () {
        const raw = '前文。\n\n[装新版手机端到小米19] [先这样]\n\n`mobile` 的 `main` 也已同步。';
        expect(ReplySuggestions.strip(raw), '前文。\n\n`mobile` 的 `main` 也已同步。');
        expect(ReplySuggestions.of(raw), ['装新版手机端到小米19', '先这样']);

        // Nested balanced bracket inside suggestion text works.
        const nested = '好了\n\n[检查裸 [dependence] 联动] [先这样]';
        expect(ReplySuggestions.strip(nested), '好了');
        expect(ReplySuggestions.of(nested), ['检查裸 [dependence] 联动', '先这样']);
      },
    );

    test('empty brackets are ignored when mixed and kept when alone', () {
      const mixed = '……正文……\n\n[选项甲] [] [选项乙] [   ] [选项丙]';
      expect(ReplySuggestions.strip(mixed), '……正文……');
      expect(ReplySuggestions.of(mixed), ['选项甲', '选项乙', '选项丙']);

      for (final alone in [
        '正文\n\n[]',
        '正文\n\n[   ]',
        '正文\n\n[] []',
        '正文\n\n[x] [ ]',
        '正文\n\n[ ] [x]',
        '正文\n\n[x] [-]',
      ]) {
        expect(ReplySuggestions.strip(alone), alone, reason: alone);
        expect(ReplySuggestions.of(alone), isEmpty, reason: alone);
      }
    });

    test('Markdown links, refs, images, code, singletons, and prose stay', () {
      final cases = [
        // Markdown links
        '详见 [link](https://example.com) 说明。',
        '好了\n[link](https://example.com)',
        '好了\n[a](https://example.com/1) [b](https://example.com/2)',
        // Reference links & definitions
        '好了\n[1]: https://example.com',
        '好了\n[ref]: https://example.com/doc',
        '好了\n[foo][bar] [baz][qux]',
        // Images
        '好了\n![img](a.png)',
        '好了\n![a](1.png) ![b](2.png)',
        // Wiki links / double brackets
        '好了\n[[foo]] [[bar]]',
        // Inline code & fenced code blocks
        '格式是 `[a] [b]`',
        '格式是 `[选项',
        '```text\n[a] [b]\n```',
        '示例：\n```\n[a] [b]',
        '~~~\n[a] [b]\n~~~',
        // Single bracketed item & consecutive single-token lines
        '正文\n\n[TODO]',
        '正文\n\n[注]',
        '正文\n\n[继续]',
        '正文\n\n[TODO]\n[FIXME]',
        // Checkboxes and list markers
        '- [ ] 待办\n- [x] 已完成',
        '好了\n- [a] [b]',
        '好了\n1. [a] [b]',
        // Numeric citations
        '好了\n[1] [2]',
        // Prose mixed on same line
        '前文 [选项一] [选项二]',
        '好了\n[选项一] [选项二] 后面还有字',
        'a [b',
        'arr[',
        // Unclosed bracket followed by newline is not streaming
        '好了\n[选项\n',
        // Streaming checkbox / wiki / image prefixes stay
        '好了\n[ ',
        '好了\n[x',
        '好了\n[X',
        '好了\n[-',
        '好了\n[[',
        '好了\n[!',
        // Overlong item rejects pure bracket line
        'ok\n[a] [${'x' * (ReplySuggestions.maxLength + 1)}]',
      ];
      for (final raw in cases) {
        expect(ReplySuggestions.strip(raw), raw, reason: raw);
        expect(ReplySuggestions.of(raw), isEmpty, reason: raw);
      }

      // Pure brackets after a closed fence still parse.
      const afterFence = '```dart\nprint(1);\n```\n\n[继续] [停下]';
      expect(ReplySuggestions.strip(afterFence), '```dart\nprint(1);\n```');
      expect(ReplySuggestions.of(afterFence), ['继续', '停下']);
    });

    test('mixed pure brackets and legacy next-button keep tail as winner', () {
      final pureTail = '正文\n\n${_btn('旧建议')}\n\n[新建议一] [新建议二]';
      expect(ReplySuggestions.strip(pureTail), '正文');
      expect(ReplySuggestions.of(pureTail), ['新建议一', '新建议二']);

      final legacyTail = '正文\n\n[旧建议一] [旧建议二]\n\n${_btn('新建议')}';
      expect(ReplySuggestions.strip(legacyTail), '正文');
      expect(ReplySuggestions.of(legacyTail), ['新建议']);
    });
  });

  group('in the text (legacy next-button compatibility)', () {
    test('space-separated buttons on the last line are extracted', () {
      final raw = '改好了，测试都过了。\n\n${_btn('帮我看看xxx')} ${_btn('创建一个xxx')}\n';
      expect(ReplySuggestions.strip(raw), '改好了，测试都过了。');
      expect(ReplySuggestions.of(raw), ['帮我看看xxx', '创建一个xxx']);
      final item = AssistantTextItem(raw);
      expect(item.raw, raw);
      expect(item.text, '改好了，测试都过了。');
      expect(item.suggestions, ['帮我看看xxx', '创建一个xxx']);
    });

    test('one still being written is hidden, its bracket prefix too', () {
      for (final tail in [
        '[',
        '[n',
        '[next-',
        '[$_b',
        '[$_b:',
        '[$_b:提交',
        '[$_b:Run tests',
      ]) {
        expect(ReplySuggestions.strip('好了\n${_btn('a')} $tail'), '好了');
        expect(ReplySuggestions.strip('好了\n$tail'), '好了');
      }
      expect(ReplySuggestions.of('好了\n${_btn('a')} [$_b:提交'), ['a']);
    });

    test('ordinary brackets, code and mid-text buttons stay', () {
      final middle = '写 ${_btn('x')} 就行，然后接着说。';
      expect(ReplySuggestions.strip(middle), middle);
      expect(ReplySuggestions.of(middle), isEmpty);
      const code = '格式是 `[$_b:跑测试]`';
      expect(ReplySuggestions.strip(code), code);
      const openCode = '格式是 `[$_b:跑测试';
      expect(ReplySuggestions.strip(openCode), openCode);
      const array = 'arr[';
      expect(ReplySuggestions.strip(array), array);
      const other = 'a [b';
      expect(ReplySuggestions.strip(other), other);
      expect(
        ReplySuggestions.strip('好了\n${_btn('a')} 后面还有字'),
        '好了\n${_btn('a')} 后面还有字',
      );
      expect(ReplySuggestions.of('好了\n${_btn('a')} 后面还有字'), isEmpty);
    });

    test(
      'multiline, list markers, code, and full-width colon are tolerated',
      () {
        final raw = [
          '改好了。',
          '',
          '- ${_btn('跑 `npm test`')}',
          '2. [$_b：查看 diff]',
          '* ${_btn('先别动（等我看看）')}',
        ].join('\n');
        expect(ReplySuggestions.strip(raw), '改好了。');
        expect(ReplySuggestions.of(raw), [
          '跑 `npm test`',
          '查看 diff',
          '先别动（等我看看）',
        ]);
      },
    );

    test('at most four, none empty or too long', () {
      final raw = [
        'ok',
        '${_btn('a')} ${_btn('')} ${_btn('x' * (ReplySuggestions.maxLength + 1))} '
            '${_btn('b')} ${_btn('c')} ${_btn('d')} ${_btn('e')}',
      ].join('\n');
      expect(ReplySuggestions.strip(raw), 'ok');
      expect(ReplySuggestions.of(raw), ['a', 'b', 'c', 'd']);
    });

    test('write produces button format and empty list leaves text as is', () {
      expect(ReplySuggestions.write('ok', const []), 'ok');
      final written = ReplySuggestions.write('ok', ['跑测试', '提交吧']);
      expect(written, 'ok\n[跑测试] [提交吧]');
      expect(ReplySuggestions.strip(written), 'ok');
      expect(ReplySuggestions.of(written), ['跑测试', '提交吧']);
    });

    test('a phone is sent the text without them, and they apart', () {
      final raw = 'ok\n${_btn('a')} ${_btn('b')}';
      final json = ChatCodec.encode(AssistantTextItem(raw));
      expect(json['text'], 'ok');
      expect(json['suggest'], ['a', 'b']);
      final back = ChatCodec.decode(json) as AssistantTextItem;
      expect(back.text, 'ok');
      expect(back.suggestions, ['a', 'b']);
    });

    test('cached parse returns identical results for long text with markers and repeated reads', () {
      final body = '${'这是一段很长的回复内容，中间有 [1] 和 a < b。\n' * 300}结束。';
      final raw = '$body\n\n12. ${_btn('继续优化')} ${_btn('查看 diff')}';
      final item = AssistantTextItem(raw);

      expect(item.text, body);
      expect(item.suggestions, ['继续优化', '查看 diff']);
      // Repeated reads hit the cache and return identical instances.
      expect(identical(item.text, ReplySuggestions.strip(raw)), isTrue);
      expect(identical(item.suggestions, ReplySuggestions.of(raw)), isTrue);
    });

    test('standalone button line in the middle is stripped and extracted', () {
      final raw =
          '要不要我现在顺手装一版最新的手机端到「小米19」上试试？\n\n'
          '${_btn('装新版手机端到小米19')} '
          '${_btn('在 192.168.2.14 上也顺手重编含 DXGI 光标的桌面包')} '
          '${_btn('先这样')}\n\n'
          '`mobile` 的 `main` 也已同步至 `23f5352` 。';
      expect(
        ReplySuggestions.strip(raw),
        '要不要我现在顺手装一版最新的手机端到「小米19」上试试？\n\n'
        '`mobile` 的 `main` 也已同步至 `23f5352` 。',
      );
      expect(ReplySuggestions.of(raw), [
        '装新版手机端到小米19',
        '在 192.168.2.14 上也顺手重编含 DXGI 光标的桌面包',
        '先这样',
      ]);
    });

    test('mid-text standalone button seams preserve surrounding newlines', () {
      // Tight single-newline seam.
      expect(
        ReplySuggestions.strip('前文\n${_btn('a')} ${_btn('b')}\n后文'),
        '前文\n后文',
      );
      expect(ReplySuggestions.of('前文\n${_btn('a')} ${_btn('b')}\n后文'), [
        'a',
        'b',
      ]);

      // Blank line on only one side keeps a single paragraph break.
      expect(ReplySuggestions.strip('前文\n\n${_btn('a')}\n后文'), '前文\n\n后文');
      expect(ReplySuggestions.strip('前文\n${_btn('a')}\n\n后文'), '前文\n\n后文');

      // At the very start drops leading blank lines.
      expect(ReplySuggestions.strip('${_btn('a')}\n\n后文'), '后文');
      expect(ReplySuggestions.of('${_btn('a')}\n\n后文'), ['a']);

      // CRLF line endings stay intact.
      expect(
        ReplySuggestions.strip('前文\r\n\r\n${_btn('a')}\r\n\r\n后文'),
        '前文\r\n\r\n后文',
      );
    });

    test('consecutive mid-text button lines group together and tail wins if both exist', () {
      final multi = [
        '前文。',
        '',
        '- ${_btn('第一项')}',
        '2. [$_b：第二项]',
        '',
        _btn('第三项'),
        '',
        '补充说明。',
      ].join('\n');
      expect(ReplySuggestions.strip(multi), '前文。\n\n补充说明。');
      expect(ReplySuggestions.of(multi), ['第一项', '第二项', '第三项']);

      final both = [
        '前文。',
        '',
        '${_btn('旧建议1')} ${_btn('旧建议2')}',
        '',
        '补充说明。',
        '',
        '${_btn('新建议1')} ${_btn('新建议2')}',
      ].join('\n');
      expect(ReplySuggestions.strip(both), '前文。\n\n补充说明。');
      expect(ReplySuggestions.of(both), ['新建议1', '新建议2']);

      // Streaming a new tail after a mid-text button line hides both cleanly.
      final streamingTail = [
        '前文。',
        '',
        _btn('旧建议1'),
        '',
        '补充说明。',
        '',
        '[$_b:新建议',
      ].join('\n');
      expect(ReplySuggestions.strip(streamingTail), '前文。\n\n补充说明。');
      expect(ReplySuggestions.of(streamingTail), ['旧建议1']);
    });

    test('buttons inside fenced code blocks stay untouched', () {
      final closedFence = [
        '示例：',
        '```text',
        '${_btn('跑测试')} ${_btn('提交')}',
        '```',
        '上面只是例子。',
      ].join('\n');
      expect(ReplySuggestions.strip(closedFence), closedFence);
      expect(ReplySuggestions.of(closedFence), isEmpty);

      final tildeFence = ['~~~', _btn('跑测试'), '~~~'].join('\n');
      expect(ReplySuggestions.strip(tildeFence), tildeFence);
      expect(ReplySuggestions.of(tildeFence), isEmpty);

      final openFenceStreaming = '示例：\n```\n${_btn('跑测试')}';
      expect(ReplySuggestions.strip(openFenceStreaming), openFenceStreaming);
      expect(ReplySuggestions.of(openFenceStreaming), isEmpty);

      // Buttons after a closed fence are still parsed normally.
      final afterClosedFence = [
        '```dart',
        'print(1);',
        '```',
        '',
        _btn('继续'),
      ].join('\n');
      expect(
        ReplySuggestions.strip(afterClosedFence),
        '```dart\nprint(1);\n```',
      );
      expect(ReplySuggestions.of(afterClosedFence), ['继续']);
    });

    test('nested square brackets inside buttons are parsed', () {
      final raw =
          '（刚建好的发布单还没部署的话，可以一起推上去再发。）\n\n'
          '${_btn('前后端一起修，补单测，bw-go准备重新发一版')} '
          '${_btn('只修 bw-go 的 dependence.go 先让线上联动生效')} '
          '${_btn('检查全空间还有多少报表用裸 [dependence] 联动')}';
      expect(ReplySuggestions.strip(raw), '（刚建好的发布单还没部署的话，可以一起推上去再发。）');
      expect(ReplySuggestions.of(raw), [
        '前后端一起修，补单测，bw-go准备重新发一版',
        '只修 bw-go 的 dependence.go 先让线上联动生效',
        '检查全空间还有多少报表用裸 [dependence] 联动',
      ]);

      final deeper =
          '好了\n'
          '${_btn('把 [foo] 和 [bar] 都改了')} '
          '${_btn('检查 a[b[0]] 越界')}';
      expect(ReplySuggestions.strip(deeper), '好了');
      expect(ReplySuggestions.of(deeper), [
        '把 [foo] 和 [bar] 都改了',
        '检查 a[b[0]] 越界',
      ]);

      // Standalone mid-text button line with nested brackets.
      final mid =
          '前文\n\n'
          '${_btn('方案一')} ${_btn('检查裸 [dependence] 联动')}\n\n'
          '补充说明。';
      expect(ReplySuggestions.strip(mid), '前文\n\n补充说明。');
      expect(ReplySuggestions.of(mid), ['方案一', '检查裸 [dependence] 联动']);
    });

    test(
      'unmatched brackets inside inline code spans in a button stay intact',
      () {
        final raw =
            '好了\n'
            '${_btn('把 `[` 改成 `(`')} '
            '${_btn('处理孤立的 `]` 符号')} '
            '${_btn('查一下 ``a]b`` 的解析')} '
            '${_btn('去掉多余的 ` 字符')}';
        expect(ReplySuggestions.strip(raw), '好了');
        expect(ReplySuggestions.of(raw), [
          '把 `[` 改成 `(`',
          '处理孤立的 `]` 符号',
          '查一下 ``a]b`` 的解析',
          '去掉多余的 ` 字符',
        ]);
      },
    );

    test(
      'streaming button with nested brackets stays hidden until outer closes',
      () {
        for (final tail in [
          '[$_b:检查裸 [dependence',
          '[$_b:检查裸 [dependence]',
          '[$_b:检查裸 [dependence] 联动',
          '[$_b:处理 `]`',
          '[$_b:处理 `]` 符号',
        ]) {
          final raw = '好了\n${_btn('先这样')} $tail';
          expect(ReplySuggestions.strip(raw), '好了');
          expect(ReplySuggestions.of(raw), ['先这样']);
        }
      },
    );

    test('earlier inline-code or prose mentions do not block tail buttons', () {
      final raw =
          '格式是 `${_btn('例子')}`，正文里也可以写 ${_btn('占位')} 接着说。\n\n'
          '${_btn('继续')} ${_btn('检查 [dependence] 联动')}';
      expect(
        ReplySuggestions.strip(raw),
        '格式是 `${_btn('例子')}`，正文里也可以写 ${_btn('占位')} 接着说。',
      );
      expect(ReplySuggestions.of(raw), ['继续', '检查 [dependence] 联动']);
    });

    test('bare empty [next-button] tokens do not break adjacent suggestions '
        '(#1580)', () {
      // Exact #1580 layout: bare token between valid tail suggestions.
      final raw =
          '……正文……\n\n'
          '${_btn('选项甲')} [$_b] ${_btn('选项乙')} ${_btn('选项丙')}';
      expect(ReplySuggestions.strip(raw), '……正文……');
      expect(ReplySuggestions.of(raw), ['选项甲', '选项乙', '选项丙']);

      // At start, middle, end, and mixed with empty [next-button:].
      final mixed =
          'ok\n[$_b] ${_btn('a')} ${_btn('')} [$_b] ${_btn('b')} [$_b]';
      expect(ReplySuggestions.strip(mixed), 'ok');
      expect(ReplySuggestions.of(mixed), ['a', 'b']);

      // Standalone mid-text line with prose after.
      final mid = '前文\n\n${_btn('选项甲')} [$_b] ${_btn('选项乙')}\n\n后文';
      expect(ReplySuggestions.strip(mid), '前文\n\n后文');
      expect(ReplySuggestions.of(mid), ['选项甲', '选项乙']);

      // Alone on the last line or after an earlier mid-text block.
      expect(ReplySuggestions.strip('正文\n\n[$_b]'), '正文');
      expect(ReplySuggestions.of('正文\n\n[$_b]'), isEmpty);
      expect(
        ReplySuggestions.strip('前文\n\n${_btn('旧建议')}\n\n后文\n\n[$_b]'),
        '前文\n\n后文',
      );
      expect(ReplySuggestions.of('前文\n\n${_btn('旧建议')}\n\n后文\n\n[$_b]'), [
        '旧建议',
      ]);

      // Bare token in prose, inline code, fenced code, or lookalike names stay.
      for (final intact in [
        '正文中写 [$_b] 接着说。',
        '格式是 `[$_b]`',
        '```\n[$_b]\n```',
        'ok\n[${_b}s:a]',
        'ok\n[$_b-x]',
      ]) {
        expect(ReplySuggestions.strip(intact), intact);
        expect(ReplySuggestions.of(intact), isEmpty);
      }
    });
  });

  group('in the text (legacy XML tag compatibility)', () {
    test('those at the end are taken out of what it said', () {
      final raw = '改好了，测试都过了。\n\n${_said('提交吧')}\n${_said('再跑一遍')}\n';
      expect(ReplySuggestions.strip(raw), '改好了，测试都过了。');
      expect(ReplySuggestions.of(raw), ['提交吧', '再跑一遍']);
      final item = AssistantTextItem(raw);
      expect(item.raw, raw);
      expect(item.text, '改好了，测试都过了。');
      expect(item.suggestions, ['提交吧', '再跑一遍']);
    });

    test('one still being written is hidden, its tag too', () {
      for (final tail in [
        '<',
        '<reply_sugg',
        '<$_t>',
        '<$_t>提交',
        '<$_t>提交</',
        '<$_t>提交</reply_su',
      ]) {
        expect(ReplySuggestions.strip('好了\n${_said('a')}\n$tail'), '好了');
        expect(ReplySuggestions.strip('好了\n$tail'), '好了');
      }
      expect(ReplySuggestions.of('好了\n${_said('a')}\n<$_t>提交'), ['a']);
    });

    test('one spoken of, not at the end or in code, stays', () {
      final middle = '写 ${_said('x')} 就行，然后接着说。';
      expect(ReplySuggestions.strip(middle), middle);
      expect(ReplySuggestions.of(middle), isEmpty);
      const code = '标签是 `<$_t>`';
      expect(ReplySuggestions.strip(code), code);
      const other = 'a <b';
      expect(ReplySuggestions.strip(other), other);
      expect(ReplySuggestions.strip('no tags'), 'no tags');
    });

    test('code and punctuation in one, a list marker before it (#1276)', () {
      final raw = [
        '改好了。',
        '',
        '- ${_said('跑一下 `npm test`，再提交')}',
        '2. ${_said('Why? It "worked" before!')}',
        '* ${_said('先别动（等我看看）…')}',
      ].join('\n');
      expect(ReplySuggestions.strip(raw), '改好了。');
      expect(ReplySuggestions.of(raw), [
        '跑一下 `npm test`，再提交',
        'Why? It "worked" before!',
        '先别动（等我看看）…',
      ]);
    });

    test('one written as something else leaves all as text', () {
      final raw = [
        '好了',
        _said('帮我启动开发服务器'),
        '<｜DSML｜parameter name="description" string="true">确认启动方式'
            '</｜DSML｜parameter>',
        '</｜DSML｜invoke>',
      ].join('\n');
      expect(ReplySuggestions.strip(raw), raw);
      expect(ReplySuggestions.of(raw), isEmpty);
    });

    test('at most four, none too long', () {
      final raw = [
        'ok',
        _said('a'),
        _said('x' * (ReplySuggestions.maxLength + 1)),
        _said('b'),
        _said('c'),
        _said('d'),
        _said('e'),
      ].join('\n');
      expect(ReplySuggestions.of(raw), ['a', 'b', 'c', 'd']);
    });

    test('all in one tag, a line each: each its own', () {
      final raw = '好了。\n${_said('帮我删掉这条\n\n  我自己点删除\r\n先留着，别动它')}';
      expect(ReplySuggestions.strip(raw), '好了。');
      expect(ReplySuggestions.of(raw), ['帮我删掉这条', '我自己点删除', '先留着，别动它']);
    });

    test('a phone is sent the text without them, and they apart', () {
      final raw = 'ok\n${_said('a')}\n${_said('b')}';
      final json = ChatCodec.encode(AssistantTextItem(raw));
      expect(json['text'], 'ok');
      expect(json['suggest'], ['a', 'b']);
      final back = ChatCodec.decode(json) as AssistantTextItem;
      expect(back.text, 'ok');
      expect(back.suggestions, ['a', 'b']);
    });
  });

  test('the agent is told when they turn on, a word while on, and once '
      'when off', () {
    expect(ReplySuggestions.notes(wanted: true, told: null, suggested: false), [
      ReplySuggestions.on,
    ]);
    expect(ReplySuggestions.notes(wanted: true, told: true, suggested: true), [
      ReplySuggestions.stillOn,
    ]);
    expect(
      ReplySuggestions.notes(wanted: true, told: false, suggested: false),
      [ReplySuggestions.on],
    );
    expect(ReplySuggestions.notes(wanted: false, told: true, suggested: true), [
      ReplySuggestions.off,
    ]);
    expect(
      ReplySuggestions.notes(wanted: false, told: false, suggested: false),
      isEmpty,
    );
    // Off before any this run: only if the conversation has some.
    expect(
      ReplySuggestions.notes(wanted: false, told: null, suggested: false),
      isEmpty,
    );
    expect(ReplySuggestions.notes(wanted: false, told: null, suggested: true), [
      ReplySuggestions.off,
    ]);
  });

  group('a conversation', () {
    var suggests = true;
    setUp(() {
      suggests = true;
      PromptSuggestions.current = () => suggests;
    });
    tearDown(() => PromptSuggestions.current = () => true);

    ({ChatSession session, List<ClaudeLaunch> launches}) start(FakeCli cli) {
      final launches = <ClaudeLaunch>[];
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          descriptor,
          context,
          start: (launch) async {
            launches.add(launch);
            return cli;
          },
        ),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      return (session: session, launches: launches);
    }

    /// What was written of the user's message [n] (from 0): its text and
    /// the notes with it.
    List<String> notesOf(FakeCli cli, int n) {
      final content = (cli.users[n]['message'] as Map)['content'];
      return [
        if (content is List)
          for (final block in content)
            if ((block as Map)['text'] case final String text) text,
      ];
    }

    void turn(FakeCli cli, String text) => cli
      ..push({
        'type': 'assistant',
        'parent_tool_use_id': null,
        'message': {
          'id': 'msg-${text.hashCode}',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      })
      ..push({'type': 'result', 'subtype': 'success', 'is_error': false});

    test('Claude Code is never started to suggest prompts itself', () async {
      final cli = FakeCli();
      final (:session, :launches) = start(cli);
      session.send(const ComposerMessage(text: 'hi'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(
        launches.single.arguments,
        isNot(contains('--prompt-suggestions')),
      );
      expect(cli.requests('initialize').single['promptSuggestions'], isFalse);
    });

    test('the user\'s messages tell the agent; what the app sends does '
        'not', () async {
      final cli = FakeCli();
      final (:session, launches: _) = start(cli);
      session.send(const ComposerMessage(text: 'hi'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(notesOf(cli, 0), contains(ReplySuggestions.on));
      turn(cli, 'hello\n${_said('改一下')}\n${_said('先别动')}');
      await pumpEventQueue();
      expect(session.replySuggestions, ['改一下', '先别动']);
      expect(
        (session.itemAt(session.itemCount - 1) as AssistantTextItem).text,
        'hello',
      );

      // Turned off: none shown, and the agent told so once.
      suggests = false;
      expect(session.replySuggestions, isEmpty);
      session.send(const ComposerMessage(text: 'go'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(notesOf(cli, 1), contains(ReplySuggestions.off));
      turn(cli, 'done');
      await pumpEventQueue();
      session.send(const ComposerMessage(text: 'more'), from: UserPlace.phone);
      await pumpEventQueue();
      expect(notesOf(cli, 2), isNot(contains(ReplySuggestions.off)));
      turn(cli, 'done');
      await pumpEventQueue();

      suggests = true;
      session.send(const ComposerMessage(text: 'note from the app'));
      await pumpEventQueue();
      expect(notesOf(cli, 3), ['note from the app']);
      turn(cli, 'ok');
      await pumpEventQueue();
      session.send(const ComposerMessage(text: 'on'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(notesOf(cli, 4), contains(ReplySuggestions.on));
      // Once a message is sent, none of the turn before.
      expect(session.replySuggestions, isEmpty);
      turn(cli, 'yes\n${_said('a')}');
      await pumpEventQueue();
      session.send(const ComposerMessage(text: 'x'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(notesOf(cli, 5), contains(ReplySuggestions.stillOn));
    });

    test('turning them on or off does not start Claude Code again', () async {
      final cli = FakeCli();
      final (:session, :launches) = start(cli);
      session.send(const ComposerMessage(text: 'hi'), from: UserPlace.computer);
      await pumpEventQueue();
      cli.push({'type': 'system', 'subtype': 'init', 'session_id': 's1'});
      turn(cli, 'ok');
      await pumpEventQueue();
      suggests = false;
      session.send(const ComposerMessage(text: 'go'), from: UserPlace.computer);
      await pumpEventQueue();
      expect(launches, hasLength(1));
      expect(cli.closed, isFalse);
    });

    test('trailing postscript item in the same turn still exposes earlier suggestions', () async {
      final cli = FakeCli();
      final (:session, launches: _) = start(cli);
      session.send(const ComposerMessage(text: 'hi'), from: UserPlace.computer);
      await pumpEventQueue();
      cli
        ..push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-1',
            'role': 'assistant',
            'content': [
              {
                'type': 'text',
                'text': '装一版试试？\n\n${_btn('装到手机')} ${_btn('先这样')}',
              },
            ],
          },
        })
        ..push({
          'type': 'assistant',
          'parent_tool_use_id': null,
          'message': {
            'id': 'msg-2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': '`mobile` 的 `main` 也已同步。'},
            ],
          },
        })
        ..push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await pumpEventQueue();
      expect(session.replySuggestions, ['装到手机', '先这样']);
      expect(
        (session.itemAt(session.itemCount - 2) as AssistantTextItem).text,
        '装一版试试？',
      );
      expect(
        (session.itemAt(session.itemCount - 1) as AssistantTextItem).text,
        '`mobile` 的 `main` 也已同步。',
      );
    });

    test(
      'a turn that fails after mid-turn text retells the next one in full',
      () async {
        final cli = FakeCli();
        final (:session, launches: _) = start(cli);
        session.send(
          const ComposerMessage(text: 'hi'),
          from: UserPlace.computer,
        );
        await pumpEventQueue();
        expect(notesOf(cli, 0), contains(ReplySuggestions.on));
        cli
          ..push({
            'type': 'assistant',
            'parent_tool_use_id': null,
            'message': {
              'id': 'msg-mid',
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'Let me check the tests first.'},
                {
                  'type': 'tool_use',
                  'id': 'tool-1',
                  'name': 'Bash',
                  'input': {'command': 'ls'},
                },
              ],
            },
          })
          ..push({
            'type': 'result',
            'subtype': 'success',
            'is_error': true,
            'result': 'quota exceeded',
          });
        await pumpEventQueue();
        session.send(
          const ComposerMessage(text: 'retry'),
          from: UserPlace.computer,
        );
        await pumpEventQueue();
        expect(notesOf(cli, 1), contains(ReplySuggestions.on));
        expect(notesOf(cli, 1), isNot(contains(ReplySuggestions.stillOn)));
      },
    );
  });

  test('the setting reads on unless set to false', () {
    expect(PromptSuggestions.enabled(null), isTrue);
    expect(PromptSuggestions.enabled(true), isTrue);
    expect(PromptSuggestions.enabled('off'), isTrue);
    expect(PromptSuggestions.enabled(false), isFalse);
  });

  group('a model or kernel that has not seen the note is told in full', () {
    setUp(() => PromptSuggestions.current = () => true);
    tearDown(() => PromptSuggestions.current = () => true);

    ({
      ChatSession session,
      Map<String, _SuggestTestKernel> kernels,
      Map<String, KernelDescriptor> descriptors,
    })
    start(List<String> ids, {String model = 'm1'}) {
      final kernels = <String, _SuggestTestKernel>{};
      final descriptors = <String, KernelDescriptor>{};
      for (final id in ids) {
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: id,
          label: id,
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => kernels.putIfAbsent(
            id,
            () => _SuggestTestKernel(descriptor, model: model),
          ),
        );
        descriptors[id] = descriptor;
      }
      final session = ChatSession(
        kernel: descriptors[ids.first]!,
        kernels: [for (final id in ids) descriptors[id]!],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      return (session: session, kernels: kernels, descriptors: descriptors);
    }

    Future<void> send(ChatSession session, String text) async {
      session.send(ComposerMessage(text: text), from: UserPlace.computer);
      await pumpEventQueue();
    }

    test('a round that failed without a reply does not count: another '
        'model is told in full', () async {
      final (:session, kernels: map, descriptors: _) = start(['claude-code']);
      final kernel = map['claude-code']!;
      await send(session, 'hi');
      expect(kernel.sentTurns.single.notes, contains(ReplySuggestions.on));
      kernel.fail(kernel.sentTurns.single.id);
      await pumpEventQueue();
      kernel.selectModel('m2');
      await send(session, 'again');
      expect(kernel.sentTurns, hasLength(2));
      expect(kernel.sentTurns[1].notes, contains(ReplySuggestions.on));
      expect(
        kernel.sentTurns[1].notes,
        isNot(contains(ReplySuggestions.stillOn)),
      );
    });

    test(
      'switching models on one kernel tells the new model in full',
      () async {
        final (:session, kernels: map, descriptors: _) = start(['claude-code']);
        final kernel = map['claude-code']!;
        await send(session, 'hi');
        kernel.reply(kernel.sentTurns[0].id);
        await pumpEventQueue();
        kernel.selectModel('m2');
        await send(session, 'next');
        expect(kernel.sentTurns, hasLength(2));
        expect(kernel.sentTurns[1].notes, contains(ReplySuggestions.on));
        expect(
          kernel.sentTurns[1].notes,
          isNot(contains(ReplySuggestions.stillOn)),
        );
      },
    );

    test('another kernel is told in full', () async {
      final (:session, kernels: map, descriptors: descriptors) = start([
        'claude-code',
        'gemini',
      ]);
      final first = map['claude-code']!;
      await send(session, 'hi');
      first.fail(first.sentTurns[0].id);
      await pumpEventQueue();
      session.setKernel(descriptors['gemini']!);
      await send(session, 'again');
      final second = map['gemini']!;
      expect(second.sentTurns, hasLength(1));
      expect(second.sentTurns.single.notes, contains(ReplySuggestions.on));
      expect(
        second.sentTurns.single.notes,
        isNot(contains(ReplySuggestions.stillOn)),
      );
    });

    test('a run of replies on one model is told in full once', () async {
      final (:session, kernels: map, descriptors: _) = start(['claude-code']);
      final kernel = map['claude-code']!;
      await send(session, 'hi');
      kernel.reply(kernel.sentTurns[0].id);
      await pumpEventQueue();
      await send(session, 'more');
      kernel.reply(kernel.sentTurns[1].id);
      await pumpEventQueue();
      await send(session, 'yet more');
      expect(kernel.sentTurns, hasLength(3));
      expect(kernel.sentTurns[0].notes, contains(ReplySuggestions.on));
      expect(kernel.sentTurns[1].notes, contains(ReplySuggestions.stillOn));
      expect(kernel.sentTurns[2].notes, contains(ReplySuggestions.stillOn));
    });

    test('off is still said after a failed round', () async {
      final (:session, kernels: map, descriptors: _) = start(['claude-code']);
      final kernel = map['claude-code']!;
      await send(session, 'hi');
      kernel.reply(kernel.sentTurns[0].id);
      await pumpEventQueue();
      await send(session, 'two');
      kernel.fail(kernel.sentTurns[1].id);
      await pumpEventQueue();
      PromptSuggestions.current = () => false;
      await send(session, 'three');
      expect(kernel.sentTurns[2].notes, contains(ReplySuggestions.off));
    });

    test('off is still said after a model switch', () async {
      final (:session, kernels: map, descriptors: _) = start(['claude-code']);
      final kernel = map['claude-code']!;
      await send(session, 'hi');
      kernel.reply(kernel.sentTurns[0].id);
      await pumpEventQueue();
      kernel.selectModel('m2');
      PromptSuggestions.current = () => false;
      await send(session, 'two');
      expect(kernel.sentTurns[1].notes, contains(ReplySuggestions.off));
    });

    test('a send that fails before TurnStarted is retold', () async {
      final (:session, kernels: map, descriptors: _) = start(['claude-code']);
      final kernel = map['claude-code']!;
      await send(session, 'hi');
      kernel.reply(kernel.sentTurns[0].id);
      await pumpEventQueue();
      kernel.selectModel('m2');
      await send(session, 'two');
      expect(kernel.sentTurns[1].notes, contains(ReplySuggestions.on));
      kernel.failUnstarted(kernel.sentTurns[1].id);
      await pumpEventQueue();
      await send(session, 'three');
      expect(kernel.sentTurns[2].notes, contains(ReplySuggestions.on));
    });
  });
}

/// A kernel that records what it is sent, with a model pick the test
/// drives: enough of [AgentKernel] for [_suggestionNotes].
class _SuggestTestKernel implements AgentKernel, SelectsModel {
  _SuggestTestKernel(this.descriptor, {required String model})
    : _choice = _FakeModelChoice(model);

  @override
  final KernelDescriptor descriptor;

  final _FakeModelChoice _choice;

  @override
  KernelChoiceSource get model => _choice;

  void selectModel(String id) => _choice.select(id);

  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();
  final List<KernelTurn> sentTurns = [];
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'fake-session';

  @override
  void send(KernelTurn turn) => sentTurns.add(turn);

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() => unawaited(_events.close());

  @override
  Future<void> get stopped => Future.value();

  /// A turn with a reply.
  void reply(String turnId, [String text = 'ok']) => _events
    ..add(TurnStarted(++_seq, turnId))
    ..add(ItemUpserted(++_seq, 'a$_seq', AssistantTextItem(text)))
    ..add(TurnEnded(++_seq, turnId));

  /// A turn that ends without a reply.
  void fail(String turnId) => _events
    ..add(TurnStarted(++_seq, turnId))
    ..add(TurnEnded(++_seq, turnId));

  /// A send that fails before the turn even started.
  void failUnstarted(String turnId) =>
      _events.add(TurnEnded(++_seq, turnId, interrupted: true));
}

class _FakeModelChoice implements KernelChoiceSource {
  _FakeModelChoice(String initial)
    : options = [KernelOption(initial, initial, Icons.memory_outlined, '')],
      _selected = initial;

  @override
  final List<KernelOption> options;

  String _selected;

  @override
  String? get selected => _selected;

  @override
  void select(String id) => _selected = id;
}
