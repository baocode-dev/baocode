import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/usage/usage_storage_io.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('UsageFiles.writeTrace streaming chunked gzip & bounded queue', () {
    test('round-trips >256 KB multi-chunk payload with UTF-8 losslessly via '
        'streaming gzip and leaves no .tmp artifacts', () async {
      final folder = await Directory.systemTemp.createTemp('trace_chunked_');
      addTearDown(() => folder.delete(recursive: true));
      final files = UsageFiles(folder.path);

      // Build >380 KB payload spanning >5 chunks of 64 KiB, including multi-byte
      // CJK/emoji sequences straddling chunk boundaries.
      final buf = StringBuffer();
      for (var i = 0; i < 6000; i++) {
        buf.write('line-$i-你好世界🚀-alpha-beta-gamma-delta-epsilon-');
        buf.write((i * 7919).toRadixString(36));
        buf.write('\n');
      }
      final largeBody = buf.toString();
      expect(utf8.encode(largeBody).length, greaterThan(256 * 1024));

      final trace = UsageTrace('large01', at: DateTime(2026, 12, 29, 10))
        ..asked(
          method: 'POST',
          url: '/p/gw/v1/messages',
          headers: {'content-type': 'application/json'},
          body: largeBody,
        )
        ..answered(200, {'content-type': 'text/event-stream'})
        ..upstreamText('event: message_stop\ndata: {"type":"message_stop"}\n\n')
        ..finish(200, {'content-type': 'text/event-stream'});

      files.writeTrace('2026-12-29', 'large01', trace.toJson());
      await files.flushTraces();

      final dayDir = Directory(p.join(folder.path, 'traces', '2026-12-29'));
      final entries = dayDir.listSync().map((e) => p.basename(e.path)).toList();
      expect(entries, ['large01.json.gz']);

      final file = File(p.join(dayDir.path, 'large01.json.gz'));
      final rawBytes = file.readAsBytesSync();
      // Valid RFC 1952 gzip header magic bytes.
      expect(rawBytes[0], 0x1f);
      expect(rawBytes[1], 0x8b);
      expect(rawBytes.length, lessThan(utf8.encode(largeBody).length ~/ 3));

      // Standard gzip.decode + readTrace must both decode cleanly and losslessly.
      final directJson = jsonDecode(
        utf8.decode(gzip.decode(rawBytes)),
      ) as Map<String, Object?>;
      expect((directJson['request']! as Map)['body'], largeBody);

      final readBack = await files.readTrace('2026-12-29', 'large01');
      expect(readBack, isNotNull);
      expect(readBack!.id, 'large01');
      expect(readBack.request!.body, largeBody);
      expect(readBack.request!.truncated, isFalse);
      expect(
        readBack.received.single.body,
        'event: message_stop\ndata: {"type":"message_stop"}\n\n',
      );
    });

    test('serializes writes (concurrency = 1) and drops oldest pending items '
        'when queue overflows under concurrent storm', () async {
      final folder = await Directory.systemTemp.createTemp('trace_queue_');
      addTearDown(() => folder.delete(recursive: true));

      final firstGate = Completer<void>();
      var active = 0;
      var maxConcurrent = 0;
      final writtenIds = <String>[];

      final files = UsageFiles(
        folder.path,
        maxPendingTraces: 4,
        traceWriter: (path, trace) async {
          active++;
          if (active > maxConcurrent) maxConcurrent = active;
          final id = trace['id']! as String;
          writtenIds.add(id);
          try {
            if (id == 't0') {
              await firstGate.future;
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
          } finally {
            active--;
          }
        },
      );

      // Enqueue 10 traces in a burst: t0 starts immediately; queue holds 4.
      // t1..t5 are evicted as t6..t9 arrive.
      for (var i = 0; i < 10; i++) {
        files.writeTrace('2026-12-29', 't$i', {'id': 't$i'});
        expect(files.pendingTraceCount, lessThanOrEqualTo(4));
      }

      expect(files.pendingTraceCount, 4);
      expect(files.droppedTraceCount, 5);
      expect(writtenIds, ['t0']);

      firstGate.complete();
      await files.flushTraces();

      expect(maxConcurrent, 1);
      expect(files.pendingTraceCount, 0);
      expect(writtenIds, ['t0', 't6', 't7', 't8', 't9']);
    });

    test('cleans up .tmp file and continues draining queue after a mid-stream '
        'serialization failure', () async {
      final folder = await Directory.systemTemp.createTemp('trace_error_');
      addTearDown(() => folder.delete(recursive: true));
      final files = UsageFiles(folder.path);

      // Over 150 KB before the unencodable value forces multiple 64 KiB
      // compressed chunks to be written to the .tmp file before failing.
      final badTrace = <String, Object?>{
        'id': 'bad1',
        'request': {'body': 'a' * (150 * 1024)},
        'unencodable': Object(),
      };
      final badPath = p.join(
        folder.path,
        'traces',
        '2026-12-29',
        'bad1.json.gz',
      );
      expect(
        () => UsageFiles.writeTraceGzippedSync(badPath, badTrace),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );

      final dayDir = Directory(p.join(folder.path, 'traces', '2026-12-29'));
      expect(dayDir.listSync(), isEmpty);

      // Same failure through writeTrace must not break subsequent writes.
      files.writeTrace('2026-12-29', 'bad2', badTrace);
      files.writeTrace('2026-12-29', 'ok1', {
        'id': 'ok1',
        't': 0,
        'request': {'body': 'still works'},
      });
      await files.flushTraces();

      final names = dayDir.listSync().map((e) => p.basename(e.path)).toList();
      expect(names, ['ok1.json.gz']);
      final readBack = await files.readTrace('2026-12-29', 'ok1');
      expect(readBack?.request?.body, 'still works');
    });
  });

  group('UsageTrace body and total budget caps', () {
    test('enforces tightened defaults (2M per message, 4M total)', () {
      expect(UsageTraceMessage.maxBody, 2 * 1024 * 1024);
      expect(UsageTrace.maxTotalBody, 4 * 1024 * 1024);
    });

    test('truncates oversized constructor & streamed bodies with clear marker '
        'and preserves exact original length across JSON round-trip', () {
      final msg = UsageTraceMessage(body: 'x' * 300, maxBody: 100);
      expect(msg.truncated, isTrue);
      expect(msg.length, 300);
      expect(msg.keptChars, 100);
      expect(msg.body, '${'x' * 100}${UsageTraceMessage.truncationMarker}');

      // Subsequent writes update length without growing body or duplicating marker.
      final added = msg.write('y' * 50);
      expect(added, 0);
      expect(msg.length, 350);
      expect(msg.body, '${'x' * 100}${UsageTraceMessage.truncationMarker}');

      final restored = UsageTraceMessage.fromJson(msg.toJson())!;
      expect(restored.truncated, isTrue);
      expect(restored.length, 350);
      expect(restored.body, msg.body);
    });

    test('enforces total trace budget across all legs while reserving space '
        'for response legs', () {
      final trace = UsageTrace(
        'budget1',
        maxMessageBody: 200,
        maxTotalBody: 400,
        responseReserve: 100,
      );

      // Request-side budget is 400 - 100 = 300 chars shared across request + sent.
      trace.asked(
        method: 'POST',
        url: '/v1/messages',
        headers: const {},
        body: 'r' * 500,
      );
      expect(trace.request!.truncated, isTrue);
      expect(trace.request!.keptChars, 200);
      expect(trace.request!.length, 500);
      expect(trace.request!.body, endsWith(UsageTraceMessage.truncationMarker));

      // First upstream try gets remaining 100 request-side chars.
      trace.sending(
        method: 'POST',
        url: Uri.parse('https://example.test/v1'),
        headers: const {},
        body: 's' * 500,
      );
      expect(trace.sent.first.truncated, isTrue);
      expect(trace.sent.first.keptChars, 100);
      expect(trace.sent.first.length, 500);

      // Second retry gets 0 chars (request-side budget exhausted) without
      // eating into the 100-char response reserve.
      trace.sending(
        method: 'POST',
        url: Uri.parse('https://example.test/v1'),
        headers: const {},
        body: 's' * 500,
      );
      expect(trace.sent.last.truncated, isTrue);
      expect(trace.sent.last.keptChars, 0);
      expect(trace.sent.last.body, UsageTraceMessage.truncationMarker);

      // Response legs still get their full reserved 100 chars shared across
      // interleaved upstreamText + answerText.
      trace.answered(200, const {});
      trace.upstreamText('u' * 60);
      trace.answerText('a' * 60);
      trace.upstreamText('u' * 20);
      trace.finish(200, const {});

      expect(trace.received.single.keptChars, 60);
      expect(trace.received.single.truncated, isTrue);
      expect(trace.received.single.length, 80);
      expect(trace.answer!.keptChars, 40);
      expect(trace.answer!.truncated, isTrue);
      expect(trace.answer!.length, 60);
      expect(trace.answer!.body, endsWith(UsageTraceMessage.truncationMarker));

      final totalKept =
          trace.request!.keptChars +
          trace.sent.fold(0, (sum, m) => sum + m.keptChars) +
          trace.received.fold(0, (sum, m) => sum + m.keptChars) +
          trace.answer!.keptChars;
      expect(totalKept, 400);
    });
  });
}
