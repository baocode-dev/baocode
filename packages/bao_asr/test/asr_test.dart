import 'dart:typed_data';

import 'package:bao_asr/bao_asr.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BaoAsr native FFI', () {
    test('reports upstream tinyasr version and valid default threads', () {
      expect(BaoAsr.version(), 10);
      expect(BaoAsr.defaultThreads(), inInclusiveRange(1, 4));
    });

    test('rejects invalid model bytes with actionable AsrException', () {
      final bogus = Uint8List.fromList('not-a-tinyasr-model'.codeUnits);
      expect(
        () => AsrModels.loadBytes(asrBytes: bogus, vadBytes: bogus),
        throwsA(
          isA<AsrException>().having((e) => e.message, 'message', isNotEmpty),
        ),
      );
      expect(
        () => AsrLid.loadBytes(lidBytes: bogus),
        throwsA(
          isA<AsrException>().having((e) => e.message, 'message', isNotEmpty),
        ),
      );
    });

    test('rejects missing model file paths without crashing', () {
      expect(
        () => AsrModels.loadFile(
          asrPath: '/nonexistent/bao_asr/zh.tzf',
          vadPath: '/nonexistent/bao_asr/silero_vad.onnx',
        ),
        throwsA(isA<AsrException>()),
      );
      expect(
        () => AsrLid.loadFile(lidPath: '/nonexistent/bao_asr/tinylid.bin'),
        throwsA(isA<AsrException>()),
      );
    });
  });

  group('AsrEvent JSON parsing', () {
    test('parses commit, partial, replace, and eou events accurately', () {
      const payload = '''
[
  {"type":"commit","words":[{"text":"你好","start":0.10,"end":0.45,"join":true}]},
  {"type":"partial","open":[{"text":"Hello,","start":0.50,"end":0.80}],"tail":[{"text":"world","start":0.85,"end":1.10}]},
  {"type":"replace","words":[{"text":"你好\\n\\n","start":0.10,"end":1.10,"join":true}]},
  {"type":"eou","at":1.20,"p":0.925}
]
''';
      final events = AsrEvent.parseList(payload);
      expect(events, hasLength(4));
      expect(
        events[0],
        isA<AsrCommitEvent>().having((e) => e.words, 'words', [
          const AsrWord(text: '你好', start: 0.1, end: 0.45, join: true),
        ]),
      );
      expect(
        events[1],
        isA<AsrPartialEvent>()
            .having((e) => e.open.single.text, 'open', 'Hello,')
            .having((e) => e.tail.single.text, 'tail', 'world'),
      );
      expect(
        events[2],
        isA<AsrReplaceEvent>().having((e) => e.words.single.join, 'join', true),
      );
      expect(
        events[3],
        isA<AsrEouEvent>()
            .having((e) => e.at, 'at', 1.2)
            .having((e) => e.probability, 'probability', 0.925),
      );
    });
  });
}
