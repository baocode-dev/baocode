@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show ReadTool;
import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart'
    show ClaudeEnvironment, ClaudeSessions, SessionIndexStore;
import 'package:bao_remote/server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _Harness {
  _Harness({
    required this.client,
    required this.server,
    required this.dataDir,
    required this.workDir,
    required this.homeDir,
    required this.tempDir,
  });

  final RemoteClient client;
  final RemoteServer server;
  final Directory dataDir;
  final Directory workDir;
  final Directory homeDir;
  final Directory tempDir;

  Future<void> close() async {
    await server.shutdown();
    client.peer.close();
    ClaudeEnvironment.use(null);
    for (final dir in [dataDir, workDir, homeDir, tempDir]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  }
}

_Harness _startServer({Map<String, String>? extraEnv}) {
  final dataDir = Directory.systemTemp.createTempSync('bao-tools-data-');
  final workDir = Directory.systemTemp.createTempSync('bao-tools-work-');
  final homeDir = Directory.systemTemp.createTempSync('bao-tools-home-');
  final tempDir = Directory.systemTemp.createTempSync('bao-tools-tmp-');
  final env = <String, String>{
    'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
    'HOME': homeDir.path,
    'SHELL': '/bin/sh',
    'TMPDIR': tempDir.path,
    ...?extraEnv,
  };
  ClaudeEnvironment.use(env);

  final toServer = StreamController<String>();
  final toClient = StreamController<String>();
  final serverPeer = RpcPeer(toServer.stream, toClient.add);
  final server = RemoteServer(serverPeer, dataDir: dataDir.path);
  final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
  return _Harness(
    client: client,
    server: server,
    dataDir: dataDir,
    workDir: workDir,
    homeDir: homeDir,
    tempDir: tempDir,
  );
}

/// Builds a valid solid-color 8-bit grayscale PNG using raw chunks + zlib.
Uint8List _makeSolidPng(int width, int height, [int gray = 128]) {
  final out = BytesBuilder(copy: false);
  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  void writeChunk(String type, List<int> data) {
    final typeBytes = ascii.encode(type);
    final header = ByteData(4)..setUint32(0, data.length);
    out.add(header.buffer.asUint8List());
    out.add(typeBytes);
    out.add(data);
    final crc = ByteData(4)..setUint32(0, _crc32([...typeBytes, ...data]));
    out.add(crc.buffer.asUint8List());
  }

  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 0) // grayscale
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  writeChunk('IHDR', ihdr.buffer.asUint8List());

  final stride = width + 1;
  final raw = Uint8List(stride * height);
  for (var y = 0; y < height; y++) {
    raw[y * stride] = 0; // filter None
    raw.fillRange(y * stride + 1, (y + 1) * stride, gray);
  }
  writeChunk('IDAT', zlib.encode(raw));
  writeChunk('IEND', const []);
  return out.takeBytes();
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

(int, int)? _imageDimensions(Uint8List bytes) {
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    final data = ByteData.sublistView(bytes);
    return (data.getUint32(16), data.getUint32(20));
  }
  return null;
}

Future<bool> _pidAlive(int pid) async {
  final res = await Process.run('kill', ['-0', '$pid']);
  return res.exitCode == 0;
}

Future<void> _waitForPidGone(
  int pid, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (!await _pidAlive(pid)) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('PID $pid was still alive after $timeout');
}

String _textOf(List<Map<String, Object?>> content) => [
  for (final b in content)
    if (b['type'] == 'text') '${b['text']}',
].join('\n');

void main() {
  group('tool/read', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test(
      'text numbering, offset 0->1, limit, empty, past-EOF, dedup',
      () async {
        final file = File(p.join(h.workDir.path, 'notes.txt'))
          ..writeAsStringSync('alpha\nbeta\ngamma\n');

        final r1 = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'notes.txt',
        ))!;
        expect(r1.isError, isFalse);
        expect(r1.path, file.path);
        expect(_textOf(r1.content), '1\talpha\n2\tbeta\n3\tgamma\n4\t');

        // Unchanged re-read dedup.
        final r2 = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'notes.txt',
        ))!;
        expect(r2.isError, isFalse);
        expect(_textOf(r2.content), ReadTool.unchanged);

        // Different session is NOT deduped.
        final rOther = (await h.client.toolRead(
          sessionId: 's2',
          cwd: h.workDir.path,
          filePath: 'notes.txt',
        ))!;
        expect(_textOf(rOther.content), contains('1\talpha'));

        // offset 0 treated as 1, limit 2.
        final rSlice = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'notes.txt',
          offset: 0,
          limit: 2,
        ))!;
        expect(_textOf(rSlice.content), '1\talpha\n2\tbeta');

        // Past EOF.
        final rEof = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'notes.txt',
          offset: 99,
        ))!;
        expect(rEof.isError, isFalse);
        expect(_textOf(rEof.content), contains('<system-reminder>'));
        expect(_textOf(rEof.content), contains('only 4 lines'));

        // Empty file.
        File(p.join(h.workDir.path, 'empty.txt')).writeAsStringSync('');
        final rEmpty = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'empty.txt',
        ))!;
        expect(rEmpty.isError, isFalse);
        expect(_textOf(rEmpty.content), contains('empty'));
      },
    );

    test('tilde expansion, EISDIR, not-found sibling suggestion, binary, encodings', () async {
      final homeFile = File(p.join(h.homeDir.path, 'hello.txt'))
        ..writeAsStringSync('from-home');
      final rHome = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: '~/hello.txt',
      ))!;
      expect(rHome.path, homeFile.path);
      expect(_textOf(rHome.content), '1\tfrom-home');

      final rDir = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: h.workDir.path,
      ))!;
      expect(rDir.isError, isTrue);
      expect(_textOf(rDir.content), contains('EISDIR'));

      final sibling = File(p.join(h.workDir.path, 'widget.dart'))
        ..writeAsStringSync('class W {}');
      final rMissing = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'widget.ts',
      ))!;
      expect(rMissing.isError, isTrue);
      expect(_textOf(rMissing.content), contains(sibling.path));

      File(p.join(h.workDir.path, 'blob.bin'))
          .writeAsBytesSync(const [0x00, 0x01, 0x02, 0xFF, 0x00, 0x03]);
      final rBin = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'blob.bin',
      ))!;
      expect(rBin.isError, isTrue);
      expect(_textOf(rBin.content), contains('binary'));

      // UTF-8 BOM.
      File(p.join(h.workDir.path, 'bom.txt'))
          .writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('café')]);
      final rBom = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'bom.txt',
      ))!;
      expect(_textOf(rBom.content), '1\tcafé');

      // UTF-16LE BOM.
      final utf16Bytes = BytesBuilder()..add(const [0xFF, 0xFE]);
      for (final unit in 'hello\nworld'.codeUnits) {
        utf16Bytes.add([unit & 0xFF, (unit >> 8) & 0xFF]);
      }
      File(p.join(h.workDir.path, 'u16.txt'))
          .writeAsBytesSync(utf16Bytes.toBytes());
      final rU16 = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'u16.txt',
      ))!;
      expect(_textOf(rU16.content), '1\thello\n2\tworld');
    });

    test('256KB guard, 2000-char line truncation, 25000-token guard, default 2000-line partial reminder', () async {
      // > 256KB guard without offset/limit.
      final big = File(p.join(h.workDir.path, 'big.txt'));
      big.writeAsStringSync('line\n' * 60000); // 300KB
      final rBig = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'big.txt',
      ))!;
      expect(rBig.isError, isTrue);
      expect(_textOf(rBig.content), contains('256KB'));
      final rBigSlice = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'big.txt',
        offset: 1,
        limit: 3,
      ))!;
      expect(rBigSlice.isError, isFalse);

      // Long line truncation.
      File(p.join(h.workDir.path, 'wide.txt')).writeAsStringSync('x' * 2500);
      final rWide = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'wide.txt',
      ))!;
      expect(_textOf(rWide.content), contains('[line truncated]'));

      // > 25000 tokens guard (60 lines * 1900 chars = 114000 chars => ~28500 tokens).
      File(p.join(h.workDir.path, 'dense.txt'))
          .writeAsStringSync('${'a' * 1900}\n' * 60);
      final rDense = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'dense.txt',
      ))!;
      expect(rDense.isError, isTrue);
      expect(_textOf(rDense.content), contains('25000'));

      // > 2000 short lines (< 256KB) -> partial reminder.
      File(p.join(h.workDir.path, 'many.txt')).writeAsStringSync('a\n' * 2100);
      final rMany = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'many.txt',
      ))!;
      expect(rMany.isError, isFalse);
      expect(_textOf(rMany.content), contains('<system-reminder>'));
      expect(_textOf(rMany.content), contains('lines 1-2000'));
    });

    test('reads real PNG, resizes >2000px PNG on server, sniffs magic bytes, caps >20MB', () async {
      final smallPng = _makeSolidPng(16, 12, 200);
      File(p.join(h.workDir.path, 'small.png')).writeAsBytesSync(smallPng);
      final rSmall = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'small.png',
      ))!;
      expect(rSmall.isError, isFalse);
      expect(rSmall.content.length, 1);
      expect(rSmall.content.first['type'], 'image');
      expect(rSmall.content.first['mimeType'], 'image/png');
      expect(rSmall.content.first.containsKey('source'), isFalse);
      expect(base64Decode(rSmall.content.first['data'] as String), smallPng);

      // Magic-byte sniff without extension.
      File(p.join(h.workDir.path, 'mystery_img')).writeAsBytesSync(smallPng);
      final rSniff = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'mystery_img',
      ))!;
      expect(rSniff.isError, isFalse);
      expect(rSniff.content.first['mimeType'], 'image/png');

      // Oversized 2600x1300 PNG -> resized <= 2000 with coordinate note.
      final largePng = _makeSolidPng(2600, 1300, 64);
      File(p.join(h.workDir.path, 'large.png')).writeAsBytesSync(largePng);
      final rLarge = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'large.png',
      ))!;
      expect(rLarge.isError, isFalse);
      final imgBlock = rLarge.content.first;
      expect(imgBlock['type'], 'image');
      expect(imgBlock['mimeType'], 'image/png');
      expect(imgBlock.containsKey('source'), isFalse);
      final decodedBytes = base64Decode(imgBlock['data'] as String);
      final dims = _imageDimensions(decodedBytes);
      expect(dims, (2000, 1000));
      expect(_textOf(rLarge.content), contains('original 2600x1300'));
      expect(_textOf(rLarge.content), contains('displayed at 2000x1000'));

      // > 20MB raw image rejected before decoding (sparse file).
      final huge = File(p.join(h.workDir.path, 'huge.png'));
      final raf = huge.openSync(mode: FileMode.write);
      raf.writeFromSync(const [0x89, 0x50, 0x4E, 0x47]);
      raf.truncateSync(21 * 1024 * 1024);
      raf.closeSync();
      final rHuge = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'huge.png',
      ))!;
      expect(rHuge.isError, isTrue);
      expect(_textOf(rHuge.content), contains('20MB'));
    });

    test('PDF handling never emits Anthropic document blocks', () async {
      // Invalid PDF header.
      File(p.join(h.workDir.path, 'bad.pdf')).writeAsStringSync('not a pdf');
      final rBad = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'bad.pdf',
      ))!;
      expect(rBad.isError, isTrue);
      expect(_textOf(rBad.content), contains('%PDF-'));

      // > 10 pages without `pages` param -> asks caller for pages: "1-5".
      File(p.join(h.workDir.path, 'long.pdf')).writeAsStringSync(
        '%PDF-1.4\n1 0 obj << /Type /Pages /Count 25 >> endobj\n',
      );
      final rLong = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'long.pdf',
      ))!;
      expect(rLong.isError, isTrue);
      expect(_textOf(rLong.content), contains('pages'));

      // Invalid page range.
      final rRange = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'long.pdf',
        pages: '5-2',
      ))!;
      expect(rRange.isError, isTrue);

      // Unknown page count without `pages` -> actionable error, never document block.
      File(p.join(h.workDir.path, 'unknown.pdf'))
          .writeAsStringSync('%PDF-1.4\n');
      final rUnk = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'unknown.pdf',
      ))!;
      expect(rUnk.isError, isTrue);
      expect(_textOf(rUnk.content), contains('pages'));
      expect(rUnk.content.every((b) => b['type'] != 'document'), isTrue);
    });

    test(
      'reads .ipynb cells and flattens embedded image blocks to MCP shape',
      () async {
        final pngB64 = base64Encode(_makeSolidPng(4, 4, 10));
        final nb = {
          'cells': [
            {
              'id': 'c1',
              'cell_type': 'code',
              'source': ['print("hi")\n'],
              'outputs': [
                {
                  'output_type': 'stream',
                  'text': ['hi\n'],
                },
                {
                  'output_type': 'display_data',
                  'data': {'image/png': pngB64},
                },
              ],
            },
          ],
          'metadata': {},
        };
        File(p.join(h.workDir.path, 'demo.ipynb'))
            .writeAsStringSync(jsonEncode(nb));
        final rNb = (await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'demo.ipynb',
        ))!;
        expect(rNb.isError, isFalse);
        expect(_textOf(rNb.content), contains('<cell id="c1">print("hi")'));
        final img = rNb.content.firstWhere((b) => b['type'] == 'image');
        expect(img['mimeType'], 'image/png');
        expect(img['data'], pngB64);
        expect(img.containsKey('source'), isFalse);
      },
    );
  });

  group('tool/edit', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test('rejects unread, stale mtime, identical strings, missing match, and multi-match without replace_all', () async {
      final file = File(p.join(h.workDir.path, 'a.txt'))
        ..writeAsStringSync('foo\nbar\nfoo\n');

      // Identical.
      final same = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'foo',
        newString: 'foo',
      ))!;
      expect(same.isError, isTrue);

      // Unread.
      final unread = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'bar',
        newString: 'baz',
      ))!;
      expect(unread.isError, isTrue);
      expect(_textOf(unread.content), contains('read'));

      // Read then mutate externally with newer mtime.
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
      );
      file.writeAsStringSync('foo\nbar\nfoo\nchanged\n');
      file.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 5)));
      final stale = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'bar',
        newString: 'baz',
      ))!;
      expect(stale.isError, isTrue);
      expect(_textOf(stale.content), contains('changed since'));

      // Re-read, touch mtime without changing text -> allowed!
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
      );
      file.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 10)));

      // Multi-match without replace_all rejected.
      final multi = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'foo',
        newString: 'qux',
      ))!;
      expect(multi.isError, isTrue);
      expect(_textOf(multi.content), contains('replace_all'));

      // Zero matches rejected.
      final missing = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'nope',
        newString: 'yes',
      ))!;
      expect(missing.isError, isTrue);

      // Exact single replace + structuredPatch shape.
      final ok = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'bar',
        newString: 'baz',
      ))!;
      expect(ok.isError, isFalse);
      expect(ok.created, isFalse);
      expect(ok.originalFile, 'foo\nbar\nfoo\nchanged\n');
      expect(ok.structuredPatch, isNotEmpty);
      final hunk = ok.structuredPatch.first;
      expect(
        hunk.keys,
        containsAll(['oldStart', 'oldLines', 'newStart', 'newLines', 'lines']),
      );
      expect(hunk['lines'], contains('-bar'));
      expect(hunk['lines'], contains('+baz'));
      expect(file.readAsStringSync(), 'foo\nbaz\nfoo\nchanged\n');

      // replace_all succeeds without re-read because tool/edit updated FileState.
      final all = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'a.txt',
        oldString: 'foo',
        newString: 'FOO',
        replaceAll: true,
      ))!;
      expect(all.isError, isFalse);
      expect(file.readAsStringSync(), 'FOO\nbaz\nFOO\nchanged\n');
    });

    test('quote normalization, whole-line delete, CRLF, UTF-8 BOM, create with parents, ipynb allowed', () async {
      // Typographic quotes.
      final q = File(p.join(h.workDir.path, 'q.txt'))
        ..writeAsStringSync('Say “hello”\n');
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'q.txt',
      );
      final rq = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'q.txt',
        oldString: 'Say "hello"',
        newString: 'Say "world"',
      ))!;
      expect(rq.isError, isFalse);
      expect(q.readAsStringSync(), 'Say “world”\n');

      // Whole-line delete consumes trailing \n.
      final del = File(p.join(h.workDir.path, 'del.txt'))
        ..writeAsStringSync('one\ntwo\nthree\n');
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'del.txt',
      );
      await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'del.txt',
        oldString: 'two',
        newString: '',
      );
      expect(del.readAsStringSync(), 'one\nthree\n');

      // CRLF + UTF-8 BOM preserved.
      final crlf = File(p.join(h.workDir.path, 'crlf.txt'))
        ..writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nb\r\n')]);
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf.txt',
      );
      await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf.txt',
        oldString: 'b',
        newString: 'B',
      );
      expect(crlf.readAsBytesSync(), [
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('a\r\nB\r\n'),
      ]);

      // Create new file with nested parent dirs when old_string == ''.
      final created = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'nested/dir/new.txt',
        oldString: '',
        newString: 'fresh\n',
      ))!;
      expect(created.isError, isFalse);
      expect(created.created, isTrue);
      expect(created.originalFile, isNull);
      expect(
        File(p.join(h.workDir.path, 'nested/dir/new.txt')).readAsStringSync(),
        'fresh\n',
      );

      // old_string == '' rejected on non-empty file, allowed on whitespace-empty.
      final nonEmpty = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'nested/dir/new.txt',
        oldString: '',
        newString: 'overwrite',
      ))!;
      expect(nonEmpty.isError, isTrue);

      final ws = File(p.join(h.workDir.path, 'ws.txt'))
        ..writeAsStringSync('   \n  ');
      final rWs = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'ws.txt',
        oldString: '',
        newString: 'filled',
      ))!;
      expect(rWs.isError, isFalse);
      expect(rWs.created, isFalse);
      expect(ws.readAsStringSync(), 'filled');

      // .ipynb NOT blocked.
      final nb = File(p.join(h.workDir.path, 'book.ipynb'))
        ..writeAsStringSync(
          '{"cells":[{"id":"1","cell_type":"code","source":["x=1"]}]}',
        );
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'book.ipynb',
      );
      final rNb = (await h.client.toolEdit(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'book.ipynb',
        oldString: 'x=1',
        newString: 'x=2',
      ))!;
      expect(rNb.isError, isFalse);
      expect(nb.readAsStringSync(), contains('x=2'));
    });

    test(
      'is isolated from RemoteServer IDE file cache and other sessions',
      () async {
        final shared = File(p.join(h.workDir.path, 'shared.txt'))
          ..writeAsStringSync('v1');
        // Read via IDE RPC (fs/read) — must NOT satisfy tool/edit's read check!
        await h.client.peer.request(RemoteProtocol.fsRead, {
          'root': h.workDir.path,
          'path': shared.path,
        });
        final rejected = (await h.client.toolEdit(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'shared.txt',
          oldString: 'v1',
          newString: 'v2',
        ))!;
        expect(rejected.isError, isTrue);

        // Reading in s1 must NOT satisfy s2.
        await h.client.toolRead(
          sessionId: 's1',
          cwd: h.workDir.path,
          filePath: 'shared.txt',
        );
        final rejectedS2 = (await h.client.toolEdit(
          sessionId: 's2',
          cwd: h.workDir.path,
          filePath: 'shared.txt',
          oldString: 'v1',
          newString: 'v2',
        ))!;
        expect(rejectedS2.isError, isTrue);
      },
    );
  });

  group('tool/bash and tool/closeSession', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test('stdout, stderr, exit codes, and empty output', () async {
      final ok = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'echo out; echo err >&2',
      ))!;
      expect(ok.isError, isFalse);
      expect(ok.exitCode, 0);
      expect(ok.stdout, 'out');
      expect(ok.stderr, 'err');
      expect(ok.output, 'out\nerr');
      expect(ok.output, isNot(contains('Exit code')));

      final failRes = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'echo boom; exit 7',
      ))!;
      expect(failRes.isError, isTrue);
      expect(failRes.exitCode, 7);
      expect(failRes.output, 'Exit code 7\nboom');

      final empty = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'true',
      ))!;
      expect(empty.isError, isFalse);
      expect(empty.output, '(Bash completed with no output)');
    });

    test('persistent cwd, explicit workdir/overrideCwd, missing dir rejected, concurrent cwd safe', () async {
      final sub = Directory(p.join(h.workDir.path, 'sub'))..createSync();
      final other = Directory(p.join(h.workDir.path, 'other'))..createSync();
      File(p.join(sub.path, 'in_sub.txt')).writeAsStringSync('found');

      final r1 = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'cd sub && pwd -P',
      ))!;
      expect(r1.isError, isFalse);
      final realSub = sub.resolveSymbolicLinksSync();
      expect(r1.cwd, realSub);

      // Next call stays in sub even when project default cwd is passed.
      final r2 = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'pwd -P',
      ))!;
      expect(r2.stdout, realSub);

      // tool/read resolves relative paths against session's current cwd.
      final rRead = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'in_sub.txt',
      ))!;
      expect(_textOf(rRead.content), '1\tfound');

      // Explicit workdir runs there without altering persistent cwd.
      final realOther = other.resolveSymbolicLinksSync();
      final rWorkdir = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        workdir: other.path,
        command: 'pwd -P',
      ))!;
      expect(rWorkdir.isError, isFalse);
      expect(rWorkdir.stdout, realOther);

      // Explicit overrideCwd: true runs in cwd param without altering persistent cwd.
      final rOverride = (await h.client.toolBash(
        sessionId: 's1',
        cwd: other.path,
        overrideCwd: true,
        command: 'pwd -P',
      ))!;
      expect(rOverride.stdout, realOther);

      // Persistent cwd is still realSub.
      final rStill = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'pwd -P',
      ))!;
      expect(rStill.stdout, realSub);

      // Missing explicit workdir returns error without swallowing.
      final rMissing = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        workdir: p.join(h.workDir.path, 'does-not-exist'),
        command: 'pwd',
      ))!;
      expect(rMissing.isError, isTrue);
      expect(rMissing.output, contains('does not exist'));

      // Concurrent bash: slow command staying in realSub does NOT revert fast `cd ../other`.
      final both = await Future.wait([
        h.client.toolBash(
          sessionId: 's1',
          cwd: h.workDir.path,
          command: 'sleep 0.3',
        ),
        Future<void>.delayed(const Duration(milliseconds: 50)).then(
          (_) => h.client.toolBash(
            sessionId: 's1',
            cwd: h.workDir.path,
            command: 'cd "${other.path}"',
          ),
        ),
      ]);
      expect(both[0]!.isError, isFalse);
      expect(both[1]!.isError, isFalse);
      final rAfter = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'pwd -P',
      ))!;
      expect(rAfter.stdout, realOther);
    });

    test(
      'middle-truncates stdout > 30000 chars (including overflow mode)',
      () async {
        // ~50KB (below 120KB spill threshold).
        final mid = (await h.client.toolBash(
          sessionId: 's1',
          cwd: h.workDir.path,
          command: 'echo START_MARK; i=0; while [ \$i -lt 5000 ]; do echo "line-0123456789"; i=\$((i+1)); done; echo END_MARK',
        ))!;
        expect(mid.isError, isFalse);
        expect(mid.stdout, startsWith('START_MARK'));
        expect(mid.stdout, endsWith('END_MARK'));
        expect(mid.stdout, contains('lines truncated'));

        // ~200KB (above 120KB spill threshold).
        final bigFile = File(p.join(h.workDir.path, 'huge.log'))
          ..writeAsStringSync(
            'BEGIN\n${'0123456789abcdef012\n' * 10000}FINISH\n',
          );
        final huge = (await h.client.toolBash(
          sessionId: 's1',
          cwd: h.workDir.path,
          command: 'cat "${bigFile.path}"',
        ))!;
        expect(huge.isError, isFalse);
        expect(huge.stdout, startsWith('BEGIN'));
        expect(huge.stdout, endsWith('FINISH'));
        expect(huge.stdout, contains('lines truncated'));
      },
    );

    test('timeout kills child process tree via killTree', () async {
      final pidFile = p.join(h.workDir.path, 'child.pid');
      final res = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        timeout: 400,
        command: 'sleep 60 & echo \$! > "$pidFile"; wait',
      ))!;
      expect(res.isError, isTrue);
      expect(res.timedOut, isTrue);
      expect(res.output, contains('timed out'));
      final childPid = int.parse(File(pidFile).readAsStringSync().trim());
      await _waitForPidGone(childPid);
    });

    test(
      r'$/cancel aborts running command and kills child process tree',
      () async {
        final pidFile = p.join(h.workDir.path, 'cancel.pid');
        final cancel = Completer<void>();
        final future = h.client.toolBash(
          sessionId: 's1',
          cwd: h.workDir.path,
          timeout: 30000,
          command: 'sleep 60 & echo \$! > "$pidFile"; wait',
          cancel: cancel.future,
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!File(pidFile).existsSync() ||
            File(pidFile).readAsStringSync().trim().isEmpty) {
          if (DateTime.now().isAfter(deadline)) {
            fail('child pid file never written');
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        final childPid = int.parse(File(pidFile).readAsStringSync().trim());
        cancel.complete();
        await expectLater(future, throwsA(isA<RpcCancelled>()));
        await _waitForPidGone(childPid);
      },
    );

    test('closeSession kills running commands, deletes cwdFiles, and clears FileState', () async {
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final peer = RpcPeer(toServer.stream, toClient.add);
      final tools = ServerTools(
        peer,
        dataDir: h.dataDir.path,
        environment: ClaudeEnvironment.of,
        tempDir: h.tempDir.path,
      );
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(() async {
        await tools.dispose();
        peer.close();
        client.peer.close();
      });

      final file = File(p.join(h.workDir.path, 'f.txt'))
        ..writeAsStringSync('hi');
      await client.toolRead(
        sessionId: 's-close',
        cwd: h.workDir.path,
        filePath: file.path,
      );

      final pidFile = p.join(h.workDir.path, 'close.pid');
      final running = client.toolBash(
        sessionId: 's-close',
        cwd: h.workDir.path,
        timeout: 30000,
        command: 'sleep 60 & echo \$! > "$pidFile"; wait',
      );
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!File(pidFile).existsSync() ||
          File(pidFile).readAsStringSync().trim().isEmpty) {
        if (DateTime.now().isAfter(deadline)) {
          fail('child pid file never written');
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final childPid = int.parse(File(pidFile).readAsStringSync().trim());

      await client.toolCloseSession('s-close');
      final ended = (await running)!;
      expect(ended.interrupted, isTrue);
      await _waitForPidGone(childPid);
      expect(h.tempDir.listSync(), isEmpty);

      // FileState cleared -> tool/edit rejects as unread.
      final edit = (await client.toolEdit(
        sessionId: 's-close',
        cwd: h.workDir.path,
        filePath: file.path,
        oldString: 'hi',
        newString: 'bye',
      ))!;
      expect(edit.isError, isTrue);
    });

    test(
      'peer.done / RemoteServer.shutdown kills active tool/bash children',
      () async {
        final pidFile = p.join(h.workDir.path, 'shutdown.pid');
        final running = h.client.toolBash(
          sessionId: 's-down',
          cwd: h.workDir.path,
          timeout: 30000,
          command: 'sleep 60 & echo \$! > "$pidFile"; wait',
        )..ignore();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!File(pidFile).existsSync() ||
            File(pidFile).readAsStringSync().trim().isEmpty) {
          if (DateTime.now().isAfter(deadline)) {
            fail('child pid file never written');
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        final childPid = int.parse(File(pidFile).readAsStringSync().trim());
        await h.server.shutdown();
        await _waitForPidGone(childPid);
        final ended = (await running)!;
        expect(ended.interrupted, isTrue);
        expect(h.server.peer.isClosed, isTrue);
      },
    );

    test(
      'closeSession/dispose during awaited environment does not spawn process',
      () async {
        final envGate = Completer<Map<String, String>>();
        final toServer = StreamController<String>();
        final toClient = StreamController<String>();
        final peer = RpcPeer(toServer.stream, toClient.add);
        final tools = ServerTools(
          peer,
          dataDir: h.dataDir.path,
          environment: () => envGate.future,
        );
        final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
        addTearDown(() async {
          await tools.dispose();
          peer.close();
          client.peer.close();
        });

        final marker = File(p.join(h.workDir.path, 'must-not-exist'));
        final callFuture = client.toolBash(
          sessionId: 's-race',
          cwd: h.workDir.path,
          command: 'touch "${marker.path}"',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tools.closeSession('s-race');
        await tools.dispose();
        envGate.complete(await ClaudeEnvironment.of());

        final res = (await callFuture)!;
        expect(res.interrupted, isTrue);
        expect(marker.existsSync(), isFalse);
      },
    );

    test('overrideCwd on fresh session does not seed persistent cwd', () async {
      final other = Directory(p.join(h.workDir.path, 'fresh-other'))
        ..createSync();
      final r1 = (await h.client.toolBash(
        sessionId: 's-fresh-override',
        cwd: other.path,
        overrideCwd: true,
        command: 'pwd -P',
      ))!;
      expect(r1.isError, isFalse);
      expect(r1.stdout, other.resolveSymbolicLinksSync());

      // Next call with project default cwd initializes session.cwd to workDir, not other.
      final r2 = (await h.client.toolBash(
        sessionId: 's-fresh-override',
        cwd: h.workDir.path,
        command: 'pwd -P',
      ))!;
      expect(r2.isError, isFalse);
      expect(r2.stdout, h.workDir.resolveSymbolicLinksSync());
    });

    test('respects BASH_MAX_OUTPUT_LENGTH env string and avoids lone surrogates on truncation', () async {
      bool hasLoneSurrogate(String s) {
        for (var i = 0; i < s.length; i++) {
          final u = s.codeUnitAt(i);
          if (u >= 0xD800 && u <= 0xDBFF) {
            if (i + 1 >= s.length) return true;
            final next = s.codeUnitAt(i + 1);
            if (next < 0xDC00 || next > 0xDFFF) return true;
            i++;
          } else if (u >= 0xDC00 && u <= 0xDFFF) {
            return true;
          }
        }
        return false;
      }

      // Line truncation at odd UTF-16 offset (1 + 1000*2 = 2001).
      final emojiLine = 'a${'😀' * 1000}';
      File(p.join(h.workDir.path, 'emoji.txt')).writeAsStringSync(emojiLine);
      final rLine = (await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'emoji.txt',
      ))!;
      expect(hasLoneSurrogate(_textOf(rLine.content)), isFalse);

      // BASH_MAX_OUTPUT_LENGTH=1000 (minimum clamp) with emojis in both non-overflow & overflow paths.
      final base = await ClaudeEnvironment.of();
      ClaudeEnvironment.use({...base, 'BASH_MAX_OUTPUT_LENGTH': '1000'});
      final midEmoji = 'a${'😀' * 1200}z'; // ~2402 code units (<= 4000 spill)
      final fMid = File(p.join(h.workDir.path, 'mid_emoji.txt'))
        ..writeAsStringSync(midEmoji);
      final rMid = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'cat "${fMid.path}"',
      ))!;
      expect(rMid.stdout, contains('lines truncated'));
      expect(rMid.stdout.length, lessThan(1100));
      expect(hasLoneSurrogate(rMid.stdout), isFalse);

      final bigEmoji = 'a${'😀' * 5000}z'; // ~10002 code units (> 4000 spill)
      final fBig = File(p.join(h.workDir.path, 'big_emoji.txt'))
        ..writeAsStringSync(bigEmoji);
      final rBig = (await h.client.toolBash(
        sessionId: 's1',
        cwd: h.workDir.path,
        command: 'cat "${fBig.path}"',
      ))!;
      expect(rBig.stdout, contains('lines truncated'));
      expect(rBig.stdout.length, lessThan(1100));
      expect(hasLoneSurrogate(rBig.stdout), isFalse);
    });
  });

  group('tool/write', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test('creates new file with parent dirs, rejects directory/unread/stale, preserves encoding and CRLF', () async {
      // Directory rejected.
      final dirRes = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: h.workDir.path,
        content: 'x',
      ))!;
      expect(dirRes.isError, isTrue);

      // Create new file with missing parent dirs (matches WriteTool: structuredPatch: []).
      final created = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'deep/nested/file.txt',
        content: 'hello\nworld\n',
      ))!;
      expect(created.isError, isFalse);
      expect(created.created, isTrue);
      expect(created.originalFile, isNull);
      expect(created.structuredPatch, isEmpty);
      final target = File(p.join(h.workDir.path, 'deep/nested/file.txt'));
      expect(target.readAsStringSync(), 'hello\nworld\n');

      // Overwrite immediately works because write updated ReadFileState.
      final updated = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'deep/nested/file.txt',
        content: 'hello\nplanet\n',
      ))!;
      expect(updated.isError, isFalse);
      expect(updated.created, isFalse);
      expect(updated.originalFile, 'hello\nworld\n');
      expect(updated.structuredPatch, isNotEmpty);
      expect(updated.structuredPatch.first['lines'], contains('-world'));
      expect(updated.structuredPatch.first['lines'], contains('+planet'));

      // Unread existing file rejected.
      final existing = File(
        p.join(h.workDir.path, 'crlf_bom.txt'),
      )..writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')]);
      final unread = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf_bom.txt',
        content: 'one\nTWO\n',
      ))!;
      expect(unread.isError, isTrue);
      expect(_textOf(unread.content), contains('read'));

      // Read then modify externally with newer mtime -> stale rejected.
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf_bom.txt',
      );
      existing.writeAsBytesSync([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('one\r\nthree\r\n'),
      ]);
      existing.setLastModifiedSync(
        DateTime.now().add(const Duration(seconds: 5)),
      );
      final stale = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf_bom.txt',
        content: 'one\nFOUR\n',
      ))!;
      expect(stale.isError, isTrue);
      expect(_textOf(stale.content), contains('changed since'));

      // Re-read then write -> preserves CRLF and UTF-8 BOM.
      await h.client.toolRead(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf_bom.txt',
      );
      final ok = (await h.client.toolWrite(
        sessionId: 's1',
        cwd: h.workDir.path,
        filePath: 'crlf_bom.txt',
        content: 'one\nFOUR\n',
      ))!;
      expect(ok.isError, isFalse);
      expect(ok.created, isFalse);
      expect(ok.originalFile, 'one\nthree\n');
      expect(existing.readAsBytesSync(), [
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('one\r\nFOUR\r\n'),
      ]);
    });
  });

  group('tool/bash background and tool/taskStop', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test('runs in background, emits tool/taskUpdate, streams output_file, survives foreground cancel, does not mutate cwd', () async {
      final sub = Directory(p.join(h.workDir.path, 'sub'))..createSync();
      final updates = <RemoteTaskUpdate>[];
      final subStream = h.client.toolTaskUpdates.listen(updates.add);
      addTearDown(subStream.cancel);

      // Move session cwd to workDir first.
      final realWork = h.workDir.resolveSymbolicLinksSync();
      await h.client.toolBash(
        sessionId: 'bg1',
        cwd: h.workDir.path,
        command: 'true',
      );

      final started = (await h.client.toolBash(
        sessionId: 'bg1',
        cwd: h.workDir.path,
        runInBackground: true,
        description: 'emit server url and exit',
        command:
            'cd "${sub.path}"; echo "listening on http://127.0.0.1:4321"; echo "err-line" >&2; sleep 0.35; echo "done"',
      ))!;
      expect(started.isError, isFalse);
      expect(started.status, 'running');
      expect(started.exitCode, isNull);
      expect(started.taskId, isNotNull);
      expect(started.outputFile, isNotNull);
      expect(started.pid, greaterThan(0));
      expect(started.output, contains('Read'));
      expect(started.output, contains('TaskStop'));
      expect(started.output, contains('do not wake'));

      // Cancel a separate foreground bash call while background task runs.
      final cancel = Completer<void>();
      final fg = h.client.toolBash(
        sessionId: 'bg1',
        cwd: h.workDir.path,
        command: 'sleep 30',
        cancel: cancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancel.complete();
      await expectLater(fg, throwsA(isA<RpcCancelled>()));

      // Wait for background task completion notification.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!updates.any(
        (u) => u.taskId == started.taskId && u.status == 'completed',
      )) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Never received completed tool/taskUpdate; got: $updates');
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      final forTask = updates.where((u) => u.taskId == started.taskId).toList();
      expect(forTask.first.status, 'running');
      expect(forTask.last.status, 'completed');
      expect(forTask.last.exitCode, 0);
      final combinedChunks = forTask.map((u) => u.outputChunk ?? '').join();
      expect(combinedChunks, contains('http://127.0.0.1:4321'));

      // Output file remains readable after completion during the session.
      final readLog = (await h.client.toolRead(
        sessionId: 'bg1',
        cwd: h.workDir.path,
        filePath: started.outputFile!,
      ))!;
      expect(readLog.isError, isFalse);
      expect(_textOf(readLog.content), contains('http://127.0.0.1:4321'));
      expect(_textOf(readLog.content), contains('err-line'));
      expect(_textOf(readLog.content), contains('done'));

      // Session persistent cwd was NOT mutated by `cd sub` in background task.
      final pwd = (await h.client.toolBash(
        sessionId: 'bg1',
        cwd: h.workDir.path,
        command: 'pwd -P',
      ))!;
      expect(pwd.stdout, realWork);

      // Stopping an already-completed task returns an actionable error.
      final stopDone = (await h.client.toolTaskStop(
        sessionId: 'bg1',
        taskId: started.taskId,
      ))!;
      expect(stopDone.isError, isTrue);
      expect(stopDone.message, contains('is not running (it is completed)'));

      // Missing / unknown ID errors.
      final stopMissing = (await h.client.toolTaskStop(sessionId: 'bg1'))!;
      expect(stopMissing.isError, isTrue);
      final stopUnknown = (await h.client.toolTaskStop(
        sessionId: 'bg1',
        taskId: 'no-such-task',
      ))!;
      expect(stopUnknown.isError, isTrue);
      expect(
        stopUnknown.message,
        contains('No task found with ID: no-such-task'),
      );

      // closeSession cleans up output_file of finished task.
      await h.client.toolCloseSession('bg1');
      expect(File(started.outputFile!).existsSync(), isFalse);
    });

    test('tool/taskStop kills child tree (with shell_id alias) and timeout marks failed', () async {
      final pidFile = p.join(h.workDir.path, 'bg-stop.pid');
      final started = (await h.client.toolBash(
        sessionId: 'bg2',
        cwd: h.workDir.path,
        runInBackground: true,
        command: 'echo alive; sleep 60 & echo \$! > "$pidFile"; wait',
      ))!;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!File(pidFile).existsSync() ||
          File(pidFile).readAsStringSync().trim().isEmpty) {
        if (DateTime.now().isAfter(deadline)) fail('child pid not written');
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final childPid = int.parse(File(pidFile).readAsStringSync().trim());

      // Stop using shell_id alias.
      final stopped = (await h.client.toolTaskStop(
        sessionId: 'bg2',
        shellId: started.taskId,
      ))!;
      expect(stopped.isError, isFalse);
      expect(stopped.taskId, started.taskId);
      expect(stopped.taskType, 'local_bash');
      await _waitForPidGone(childPid);
      // Output file stays until closeSession.
      expect(File(started.outputFile!).existsSync(), isTrue);

      // Stopping again errors.
      final stoppedAgain = (await h.client.toolTaskStop(
        sessionId: 'bg2',
        taskId: started.taskId,
      ))!;
      expect(stoppedAgain.isError, isTrue);
      expect(stoppedAgain.message, contains('killed'));

      // Background timeout kills child and reports status: 'failed'.
      final updates = <RemoteTaskUpdate>[];
      final sub = h.client.toolTaskUpdates.listen(updates.add);
      addTearDown(sub.cancel);
      final toPidFile = p.join(h.workDir.path, 'bg-to.pid');
      final timed = (await h.client.toolBash(
        sessionId: 'bg2',
        cwd: h.workDir.path,
        runInBackground: true,
        timeout: 300,
        command: 'sleep 60 & echo \$! > "$toPidFile"; wait',
      ))!;
      final deadline2 = DateTime.now().add(const Duration(seconds: 5));
      while (!updates.any(
        (u) => u.taskId == timed.taskId && u.status == 'failed',
      )) {
        if (DateTime.now().isAfter(deadline2)) {
          fail('Never received failed tool/taskUpdate on timeout');
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      if (File(toPidFile).existsSync()) {
        final raw = File(toPidFile).readAsStringSync().trim();
        if (raw.isNotEmpty) await _waitForPidGone(int.parse(raw));
      }

      await h.client.toolCloseSession('bg2');
      expect(File(started.outputFile!).existsSync(), isFalse);
      expect(File(timed.outputFile!).existsSync(), isFalse);
    });

    test(
      'enforces maxBackgroundTasksPerSession cap even concurrently',
      () async {
        final results = await Future.wait([
          for (var i = 0; i < ServerTools.maxBackgroundTasksPerSession + 2; i++)
            h.client.toolBash(
              sessionId: 'bg-cap',
              cwd: h.workDir.path,
              runInBackground: true,
              command: 'sleep 30',
            ),
        ]);
        final started = results.where((r) => !r!.isError).toList();
        final rejected = results.where((r) => r!.isError).toList();
        expect(started.length, ServerTools.maxBackgroundTasksPerSession);
        expect(rejected.length, 2);
        expect(
          rejected.first!.output,
          contains('Too many concurrent background'),
        );

        await h.client.toolCloseSession('bg-cap');
        for (final r in started) {
          expect(File(r!.outputFile!).existsSync(), isFalse);
        }
      },
    );

    test('interleaved split multi-byte UTF-8 across stdout and stderr does not corrupt outputChunk', () async {
      final updates = <RemoteTaskUpdate>[];
      final sub = h.client.toolTaskUpdates.listen(updates.add);
      addTearDown(sub.cancel);

      // Emit first 2 bytes of '😀' (F0 9F) on stdout, 'E' on stderr, then remaining 2 bytes (98 80) on stdout.
      final started = (await h.client.toolBash(
        sessionId: 'bg-utf8',
        cwd: h.workDir.path,
        runInBackground: true,
        command: r"printf '\360\237'; sleep 0.05; printf 'E' >&2; sleep 0.05; printf '\230\200'",
      ))!;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!updates.any(
        (u) => u.taskId == started.taskId && u.status == 'completed',
      )) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Timed out waiting for bg-utf8');
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final combined = updates
          .where((u) => u.taskId == started.taskId)
          .map((u) => u.outputChunk ?? '')
          .join();
      expect(combined, contains('😀'));
      expect(combined, contains('E'));
      expect(combined, isNot(contains('\uFFFD')));
      await h.client.toolCloseSession('bg-utf8');
    });
  });

  group('claude/readRaw and claude/append', () {
    late _Harness h;
    setUp(() => h = _startServer());
    tearDown(() => h.close());

    test('returns null when missing, appends lines, replaces atomically, rejects bad sessionId', () async {
      final missing = await h.client.claudeReadRaw(h.workDir.path, 'sess-1');
      expect(missing, isNull);

      expect(
        await h.client.claudeAppend(h.workDir.path, 'sess-1', [
          '{"a":1}',
          '{"b":2}\n',
        ]),
        isTrue,
      );
      final raw = (await h.client.claudeReadRaw(h.workDir.path, 'sess-1'))!;
      expect(raw.file, endsWith('sess-1.jsonl'));
      expect(raw.text, '{"a":1}\n{"b":2}\n');

      // Append another line.
      await h.client.claudeAppend(h.workDir.path, 'sess-1', ['{"c":3}']);
      final raw2 = (await h.client.claudeReadRaw(h.workDir.path, 'sess-1'))!;
      expect(raw2.text, '{"a":1}\n{"b":2}\n{"c":3}\n');

      // Replace atomically.
      await h.client.claudeAppend(h.workDir.path, 'sess-1', [
        '{"only":true}',
      ], replace: true);
      final raw3 = (await h.client.claudeReadRaw(h.workDir.path, 'sess-1'))!;
      expect(raw3.text, '{"only":true}\n');

      // Backward-compatible full read without maxBytes reports truncated: false.
      expect(raw3.truncated, isFalse);

      // Rejects traversal / unsafe sessionIds and non-positive maxBytes.
      for (final bad in const ['', '../x', '..', 'a/b', r'a\b', '-bad']) {
        await expectLater(
          () => h.client.claudeReadRaw(h.workDir.path, bad),
          throwsA(
            isA<RemoteException>().having(
              (e) => e.code,
              'code',
              RpcError.invalidParams,
            ),
          ),
          reason: bad,
        );
        await expectLater(
          () => h.client.claudeAppend(h.workDir.path, bad, const ['{}']),
          throwsA(
            isA<RemoteException>().having(
              (e) => e.code,
              'code',
              RpcError.invalidParams,
            ),
          ),
          reason: bad,
        );
      }
      for (final badMax in const [0, -1, -1024]) {
        await expectLater(
          () => h.client.claudeReadRaw(
            h.workDir.path,
            'sess-1',
            maxBytes: badMax,
          ),
          throwsA(
            isA<RemoteException>().having(
              (e) => e.code,
              'code',
              RpcError.invalidParams,
            ),
          ),
          reason: 'maxBytes=$badMax',
        );
      }
    });

    test('maxBytes reads complete tail lines, drops partial head, and handles UTF-8 boundaries', () async {
      // Multi-byte 3-byte CJK and 4-byte emoji characters in line 1 so every
      // byte offset around the seek boundary hits a multi-byte continuation.
      final line1 = jsonEncode({
        'type': 'user',
        'uuid': 'u1',
        'text': '你好世界🚀🔥😀你好世界🚀🔥😀padding-before-cut',
      });
      final line2 = jsonEncode({
        'type': 'assistant',
        'uuid': 'a1',
        'parentUuid': 'u1',
        'text': '保留完整中文和表情🎉✅',
      });
      final line3 = jsonEncode({
        'type': 'user',
        'uuid': 'u2',
        'parentUuid': 'a1',
        'text': 'final-line-尾行🚀',
      });
      expect(
        await h.client.claudeAppend(h.workDir.path, 'sess-utf8', [
          line1,
          line2,
          line3,
        ]),
        isTrue,
      );

      final full = (await h.client.claudeReadRaw(h.workDir.path, 'sess-utf8'))!;
      expect(full.truncated, isFalse);
      final fullBytes = utf8.encode(full.text);
      final line1Bytes = utf8.encode('$line1\n').length;
      final tail2And3Bytes = fullBytes.length - line1Bytes;

      // Exact boundary: `length - maxBytes` lands right after line1's `\n`
      // so both line2 and line3 are preserved without dropping line2.
      final exactTail = (await h.client.claudeReadRaw(
        h.workDir.path,
        'sess-utf8',
        maxBytes: tail2And3Bytes,
      ))!;
      expect(exactTail.truncated, isTrue);
      expect(exactTail.text, '$line2\n$line3\n');
      expect(exactTail.text, isNot(contains('\uFFFD')));

      // Cut at EVERY byte inside line1 (including inside 3-byte CJK and 4-byte
      // emoji code points): must drop partial line1 on raw bytes before UTF-8
      // decoding and return intact line2 + line3 with zero replacement chars.
      for (var cutInLine1 = 1; cutInLine1 < line1Bytes; cutInLine1++) {
        final maxBytes = fullBytes.length - cutInLine1;
        final tail = (await h.client.claudeReadRaw(
          h.workDir.path,
          'sess-utf8',
          maxBytes: maxBytes,
        ))!;
        expect(tail.truncated, isTrue, reason: 'cutInLine1=$cutInLine1');
        expect(tail.text, '$line2\n$line3\n', reason: 'cutInLine1=$cutInLine1');
        expect(
          tail.text,
          isNot(contains('\uFFFD')),
          reason: 'cutInLine1=$cutInLine1',
        );
      }

      // maxBytes >= file size returns full file with truncated: false.
      final wholeWithCap = (await h.client.claudeReadRaw(
        h.workDir.path,
        'sess-utf8',
        maxBytes: fullBytes.length + 1024,
      ))!;
      expect(wholeWithCap.truncated, isFalse);
      expect(wholeWithCap.text, full.text);
    });

    test('handles single oversized trailing line exceeding maxBytes without crashing or returning empty', () async {
      final line1 = jsonEncode({
        'type': 'user',
        'uuid': 'u1',
        'text': 'earlier-turn',
      });
      // Simulate a trailing line larger than `maxBytes` (e.g. inline base64
      // image message) with multi-byte UTF-8 mixed in.
      final hugeLine = jsonEncode({
        'type': 'user',
        'uuid': 'u-img',
        'parentUuid': 'u1',
        'caption': '大图测试🖼️',
        'blob': 'A' * 8192,
      });
      expect(
        await h.client.claudeAppend(h.workDir.path, 'sess-bigline', [
          line1,
          hugeLine,
        ]),
        isTrue,
      );

      // maxBytes (512) is far smaller than hugeLine (~8.2 KiB): server scans
      // backward to preserve the complete trailing line rather than returning
      // empty text or splitting UTF-8.
      final tail = (await h.client.claudeReadRaw(
        h.workDir.path,
        'sess-bigline',
        maxBytes: 512,
      ))!;
      expect(tail.truncated, isTrue);
      expect(tail.text, '$hugeLine\n');
      expect(tail.text, isNot(contains('\uFFFD')));
      final decoded = jsonDecode(tail.text.trim()) as Map<String, Object?>;
      expect(decoded['uuid'], 'u-img');
      expect(decoded['caption'], '大图测试🖼️');

      // When the oversized line is the ONLY line in the file, truncated is
      // false because nothing was omitted.
      expect(
        await h.client.claudeAppend(h.workDir.path, 'sess-only-bigline', [
          hugeLine,
        ]),
        isTrue,
      );
      final singleTail = (await h.client.claudeReadRaw(
        h.workDir.path,
        'sess-only-bigline',
        maxBytes: 512,
      ))!;
      expect(singleTail.truncated, isFalse);
      expect(singleTail.text, '$hugeLine\n');

      // Direct safety-ceiling test: if a single line exceeds even
      // `maxSingleLineBytes`, readRawTail degrades gracefully to empty text
      // with `truncated: true` instead of exhausting memory.
      final capped = await ClaudeSessions.readRawTail(
        tail.file,
        maxBytes: 128,
        maxSingleLineBytes: 512,
      );
      expect(capped, isNotNull);
      expect(capped!.text, isEmpty);
      expect(capped.truncated, isTrue);

      // Exact off-by-one boundary: a trailing line whose byte length is
      // EXACTLY `lineCap` (with a preceding line before `\n`) must be kept
      // intact, while `lineCap + 1` must return empty + `truncated: true`.
      const lineCap = 256;
      final exactLine = '{"k":"${'X' * (lineCap - 8)}"}';
      expect(utf8.encode(exactLine).length, lineCap);
      final overLine = '{"k":"${'Y' * (lineCap - 7)}"}';
      expect(utf8.encode(overLine).length, lineCap + 1);

      final exactMultiFile = File(p.join(h.tempDir.path, 'exact-multi.jsonl'))
        ..writeAsStringSync('{"prev":1}\n$exactLine\n');
      final exactMulti = (await ClaudeSessions.readRawTail(
        exactMultiFile.path,
        maxBytes: 64,
        maxSingleLineBytes: lineCap,
      ))!;
      expect(exactMulti.truncated, isTrue);
      expect(exactMulti.text, '$exactLine\n');

      final overMultiFile = File(p.join(h.tempDir.path, 'over-multi.jsonl'))
        ..writeAsStringSync('{"prev":1}\n$overLine\n');
      final overMulti = (await ClaudeSessions.readRawTail(
        overMultiFile.path,
        maxBytes: 64,
        maxSingleLineBytes: lineCap,
      ))!;
      expect(overMulti.truncated, isTrue);
      expect(overMulti.text, isEmpty);

      final exactSingleFile = File(p.join(h.tempDir.path, 'exact-single.jsonl'))
        ..writeAsStringSync('$exactLine\n');
      final exactSingle = (await ClaudeSessions.readRawTail(
        exactSingleFile.path,
        maxBytes: 64,
        maxSingleLineBytes: lineCap,
      ))!;
      expect(exactSingle.truncated, isFalse);
      expect(exactSingle.text, '$exactLine\n');

      final overSingleFile = File(p.join(h.tempDir.path, 'over-single.jsonl'))
        ..writeAsStringSync('$overLine\n');
      final overSingle = (await ClaudeSessions.readRawTail(
        overSingleFile.path,
        maxBytes: 64,
        maxSingleLineBytes: lineCap,
      ))!;
      expect(overSingle.truncated, isTrue);
      expect(overSingle.text, isEmpty);

      // Oversized client-supplied `maxBytes` is safely clamped on the server
      // instead of allocating a giant buffer.
      final clamped = (await h.client.claudeReadRaw(
        h.workDir.path,
        'sess-bigline',
        maxBytes: 1 << 40,
      ))!;
      expect(clamped.truncated, isFalse);
      expect(clamped.text, '$line1\n$hugeLine\n');
    });

    test('RemoteServer configures isolated persistent indexCacheDir and persists session indexes', () async {
      final expectedIndexDir = p.normalize(
        p.join(p.absolute(h.dataDir.path), 'session-index'),
      );
      expect(h.server.sessionIndexDir, expectedIndexDir);
      expect(Directory(expectedIndexDir).existsSync(), isTrue);
      expect(ClaudeSessions.indexCacheDir, expectedIndexDir);

      // Write a multi-turn session and page it through claude/read.
      final lines = [
        jsonEncode({
          'type': 'user',
          'uuid': 'u1',
          'parentUuid': null,
          'cwd': h.workDir.path,
          'message': {'role': 'user', 'content': 'first question'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a1',
          'parentUuid': 'u1',
          'cwd': h.workDir.path,
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'first answer'},
            ],
          },
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'u2',
          'parentUuid': 'a1',
          'cwd': h.workDir.path,
          'message': {'role': 'user', 'content': 'second question'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a2',
          'parentUuid': 'u2',
          'cwd': h.workDir.path,
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'second answer'},
            ],
          },
        }),
      ];
      await h.client.claudeAppend(h.workDir.path, 'sess-idx', lines);
      final raw = (await h.client.claudeReadRaw(h.workDir.path, 'sess-idx'))!;

      final page = await h.client.claudeHistoryPage(raw.file, turns: 1);
      expect(page.entries.map((e) => e['uuid']), containsAll(['u2', 'a2']));
      expect(page.earlier, isNotNull);

      // Verify binary `.idx` and `.txt.gz` sidecars were persisted under
      // `<dataDir>/session-index` (not host `~/.baocode`).
      final idxStore = SessionIndexStore(cacheDir: expectedIndexDir);
      final idxPath = idxStore.indexFilePath(raw.file)!;
      final txtPath = idxStore.textsFilePath(raw.file)!;
      expect(File(idxPath).existsSync(), isTrue);
      expect(File(txtPath).existsSync(), isTrue);

      // Simulating a daemon restart on the same dataDir reuses the persisted
      // index and serves earlier pages cleanly.
      final toServer2 = StreamController<String>();
      final toClient2 = StreamController<String>();
      final server2 = RemoteServer(
        RpcPeer(toServer2.stream, toClient2.add),
        dataDir: h.dataDir.path,
      );
      final client2 = RemoteClient(RpcPeer(toClient2.stream, toServer2.add));
      addTearDown(() async {
        await server2.shutdown();
        client2.peer.close();
      });
      final earlierPage = await client2.claudeHistoryPage(
        raw.file,
        turns: 1,
        before: page.earlier,
      );
      expect(
        earlierPage.entries.map((e) => e['uuid']),
        containsAll(['u1', 'a1']),
      );

      // Graceful degradation when index cache dir cannot be created (e.g.
      // `dataDir` points to an existing regular file), AND isolation: a server
      // whose `sessionIndexDir` failed must NOT fall back to another live
      // server's global `ClaudeSessions.indexCacheDir`.
      final blockingFile = File(p.join(h.tempDir.path, 'not-a-dir'))
        ..writeAsStringSync('x');
      final logs = <String>[];
      expect(
        RemoteServer.prepareSessionIndexDir(blockingFile.path, log: logs.add),
        isNull,
      );
      expect(logs, isNotEmpty);

      final isolatedFile = File(p.join(h.tempDir.path, 'isolated-sess.jsonl'))
        ..writeAsStringSync('${lines.join('\n')}\n');
      final toBadServer = StreamController<String>();
      final toBadClient = StreamController<String>();
      final badServer = RemoteServer(
        RpcPeer(toBadServer.stream, toBadClient.add),
        dataDir: blockingFile.path,
      );
      final badClient = RemoteClient(
        RpcPeer(toBadClient.stream, toBadServer.add),
      );
      addTearDown(() async {
        await badServer.shutdown();
        badClient.peer.close();
      });
      expect(badServer.sessionIndexDir, isNull);
      final badPage = await badClient.claudeHistoryPage(
        isolatedFile.path,
        turns: 1,
      );
      expect(badPage.entries.map((e) => e['uuid']), containsAll(['u2', 'a2']));
      // Must NOT have written `.idx` into `h.server`'s index directory!
      expect(
        File(idxStore.indexFilePath(isolatedFile.path)!).existsSync(),
        isFalse,
      );

      // Multi-instance ownership transfer: shutting down the first server
      // hands `ClaudeSessions.indexCacheDir` to another live server instead of
      // leaving a dangling pointer or wiping it while the other server lives.
      final dataDir3 = Directory.systemTemp.createTempSync('bao-idx-3-');
      addTearDown(() {
        if (dataDir3.existsSync()) dataDir3.deleteSync(recursive: true);
      });
      final toServer3 = StreamController<String>();
      final toClient3 = StreamController<String>();
      final server3 = RemoteServer(
        RpcPeer(toServer3.stream, toClient3.add),
        dataDir: dataDir3.path,
      );
      addTearDown(() async {
        await server3.shutdown();
        toServer3.close();
        toClient3.close();
      });
      await server2.shutdown();
      await h.server.shutdown();
      expect(ClaudeSessions.indexCacheDir, server3.sessionIndexDir);
      await server3.shutdown();
      expect(ClaudeSessions.indexCacheDir, isNull);
    });
  });

  test(
    'RemoteClient returns graceful null/false on methodNotFound (-32601)',
    () async {
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final bareServer = RpcPeer(toServer.stream, toClient.add);
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(() {
        bareServer.close();
        client.peer.close();
      });

      expect(await client.toolRead(sessionId: 's', filePath: '/x'), isNull);
      expect(
        await client.toolEdit(
          sessionId: 's',
          filePath: '/x',
          oldString: 'a',
          newString: 'b',
        ),
        isNull,
      );
      expect(
        await client.toolWrite(sessionId: 's', filePath: '/x', content: 'a'),
        isNull,
      );
      expect(await client.toolBash(sessionId: 's', command: 'echo 1'), isNull);
      expect(await client.toolTaskStop(sessionId: 's', taskId: 't1'), isNull);
      expect(await client.toolEnsureBash(), isNull);
      expect(
        await client.toolInstallBash(
          version: '0.1.0',
          sha256: '00' * 32,
          gzippedBytes: const [1, 2],
        ),
        isNull,
      );
      await client.toolCloseSession('s');
      expect(await client.claudeReadRaw('/p', 's1'), isNull);
      expect(await client.claudeAppend('/p', 's1', const ['{}']), isFalse);
    },
  );
}
