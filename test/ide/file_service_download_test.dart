@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/ide/file_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;
  late File target;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('baocode-download-');
    target = File(p.join(folder.path, 'doc'))..writeAsStringSync('previous');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  void expectOnlyTarget([String contents = 'previous']) {
    expect(folder.listSync().map((entry) => entry.path), [target.path]);
    expect(target.readAsStringSync(), contents);
  }

  Future<void> save(
    IdeHostFiles host, {
    Future<void>? cancel,
    FileProgress? onFile,
  }) => saveCopyTo(host, '/doc', target.path, cancel: cancel, onFile: onFile);

  for (final existing in [true, false]) {
    test(
      'disconnect after the first block, existing file: $existing',
      () async {
        if (!existing) target.deleteSync();
        final host = _Ranges((path, offset) {
          if (offset == 0) return _block('abc', 6);
          throw const SocketException('interrupted');
        });
        await expectLater(
          downloadFrom(host, [
            (from: '/doc', to: target.path, directory: false),
          ]),
          throwsA(isA<SocketException>()),
        );
        if (existing) {
          expectOnlyTarget();
        } else {
          expect(folder.listSync(), isEmpty);
        }
      },
    );
  }

  test(
    'Save As keeps the previous file visible until the last block',
    () async {
      final progress = <(int, int)>[];
      final host = _Ranges((path, offset) {
        if (offset == 0) return _block('ab', 3);
        expect(offset, 2);
        expect(target.readAsStringSync(), 'previous');
        return _block('c', 3);
      });
      await save(host, onFile: (done, total) => progress.add((done, total)));
      expect(progress, [(2, 3), (3, 3)]);
      expectOnlyTarget('abc');
    },
  );

  test('Save As can replace with an empty file', () async {
    await save(_Ranges((path, offset) => _block('', 0)));
    expectOnlyTarget('');
  });

  test('a cancelled new download leaves the destination absent', () async {
    target.deleteSync();
    final cancel = Completer<void>();
    final host = _Ranges((path, offset) {
      cancel.complete();
      return _block('abc', 6);
    });
    await expectLater(
      save(host, cancel: cancel.future),
      throwsA(isA<TransferCancelledException>()),
    );
    expect(folder.listSync(), isEmpty);
  });

  test('cancelling a pending range keeps the previous file', () async {
    final cancel = Completer<void>();
    final host = _Ranges((path, offset) async {
      if (offset == 0) return _block('abc', 6);
      cancel.complete();
      await cancel.future;
      throw const SocketException('request cancelled');
    });
    await expectLater(
      save(host, cancel: cancel.future),
      throwsA(isA<TransferCancelledException>()),
    );
    expectOnlyTarget();
  });

  test('cancelling at the last progress update stops replacement', () async {
    final cancel = Completer<void>();
    await expectLater(
      save(
        _Ranges((path, offset) => _block('abc', 3)),
        cancel: cancel.future,
        onFile: (_, _) => cancel.complete(),
      ),
      throwsA(isA<TransferCancelledException>()),
    );
    expectOnlyTarget();
  });

  for (final (reason, last) in [
    ('early EOF', _block('', 6)),
    ('shrunk', _block('', 3)),
    ('grown', _block('defg', 7)),
    ('excess bytes', _block('defg', 6)),
  ]) {
    test('rejects an incomplete or inconsistent download: $reason', () async {
      final host = _Ranges(
        (path, offset) => offset == 0 ? _block('abc', 6) : last,
      );
      await expectLater(save(host), throwsA(isA<FileSystemException>()));
      expectOnlyTarget();
    });
  }

  test(
    'a batch counts completed files and preserves the rest on failure',
    () async {
      final first = File(p.join(folder.path, 'first'));
      final last = File(p.join(folder.path, 'last'));
      final completed = <(int, int)>[];
      final host = _Ranges((path, offset) {
        if (path == '/first') return _block('new', 3);
        if (offset == 0) return _block('ab', 3);
        throw const SocketException('interrupted');
      });
      await expectLater(
        downloadFrom(host, [
          for (final file in [first, target, last])
            (
              from: '/${p.basename(file.path)}',
              to: file.path,
              directory: false,
            ),
        ], onProgress: (done, total) => completed.add((done, total))),
        throwsA(isA<SocketException>()),
      );
      expect(completed, [(0, 3), (1, 3)]);
      expect(first.readAsStringSync(), 'new');
      expect(target.readAsStringSync(), 'previous');
      expect(
        folder.listSync().map((f) => f.path),
        unorderedEquals([first.path, target.path]),
      );
    },
  );

  test('whole-file hosts respect cancellation while reading', () async {
    final cancel = Completer<void>();
    await expectLater(
      save(_WholeFile(onRead: cancel.complete), cancel: cancel.future),
      throwsA(isA<TransferCancelledException>()),
    );
    expectOnlyTarget();
  });

  test('whole-file hosts replace the previous file on success', () async {
    await save(_WholeFile());
    expectOnlyTarget('new');
  });

  test('replacement preserves private and executable file modes', () async {
    for (final mode in ['600', '750']) {
      final result = await Process.run('chmod', ['--', mode, target.path]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      await save(_WholeFile());
      expectOnlyTarget('new');
      expect((target.statSync().mode & 0x1ff).toRadixString(8), mode);
    }
  }, testOn: 'mac-os || linux');

  test(
    'a symbolic link fails fast without transferring and preserves target',
    () async {
      final link = Link(p.join(folder.path, 'link'))..createSync(target.path);
      var transferred = false;
      await expectLater(
        saveCopyTo(
          _WholeFile(onRead: () => transferred = true),
          '/doc',
          link.path,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(transferred, isFalse);
      expect(link.targetSync(), target.path);
      link.deleteSync();
      expectOnlyTarget();
    },
    skip: Platform.isWindows,
  );

  test('a directory target fails fast without transferring', () async {
    final dir = Directory(p.join(folder.path, 'dir'))..createSync();
    var transferred = false;
    await expectLater(
      saveCopyTo(
        _WholeFile(onRead: () => transferred = true),
        '/doc',
        dir.path,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(transferred, isFalse);
    expect(dir.existsSync(), isTrue);
    expect(dir.listSync(), isEmpty);
    dir.deleteSync();
    expectOnlyTarget();
  });

  for (final stage in ['write', 'short write', 'flush', 'close', 'rename']) {
    test('failure at $stage preserves the destination and cleans up', () async {
      final zone = Zone.current;
      final failure = FileSystemException(stage);
      await expectLater(
        IOOverrides.runZoned(
          () => save(_WholeFile()),
          createFile: (path) => path == target.path
              ? target
              : _FaultyFile(zone.run(() => File(path)), failure),
        ),
        throwsA(
          stage == 'short write' ? isA<FileSystemException>() : same(failure),
        ),
      );
      expectOnlyTarget();
    });
  }
}

typedef _Block = ({Uint8List bytes, int size});

_Block _block(String data, int size) =>
    (bytes: Uint8List.fromList(data.codeUnits), size: size);

class _Ranges extends Fake implements IdeHostFiles, IdeRangeFiles {
  _Ranges(this.readBlock);
  final FutureOr<_Block> Function(String path, int offset) readBlock;

  @override
  Future<_Block> readRange(
    String path,
    int offset,
    int length, {
    Future<void>? cancel,
  }) async => readBlock(path, offset);
}

class _WholeFile extends Fake implements IdeHostFiles {
  _WholeFile({this.onRead});
  final void Function()? onRead;

  @override
  Future<Uint8List> readBytes(String path) async {
    onRead?.call();
    return Uint8List.fromList('new'.codeUnits);
  }
}

// Exercise real file I/O with deterministic failures, including a refused
// replacement (e.g. Windows sharing violation).
class _FaultyFile extends Fake implements File {
  _FaultyFile(this.file, this.failure);
  final File file;
  final FileSystemException failure;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _FaultyHandle(await file.open(mode: mode), failure);

  @override
  Future<FileStat> stat() => file.stat();

  @override
  String get path => file.path;

  @override
  Future<File> rename(String newPath) async {
    if (failure.message == 'rename') throw failure;
    return file.rename(newPath);
  }
}

class _FaultyHandle extends Fake implements RandomAccessFile {
  _FaultyHandle(this.handle, this.failure);
  final RandomAccessFile handle;
  final FileSystemException failure;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> bytes, [
    int start = 0,
    int? end,
  ]) async {
    if (failure.message == 'write') throw failure;
    if (failure.message == 'short write') {
      return handle.writeFrom(bytes, start, bytes.length - 1);
    }
    return handle.writeFrom(bytes, start, end);
  }

  @override
  Future<RandomAccessFile> flush() async {
    if (failure.message == 'flush') throw failure;
    return handle.flush();
  }

  @override
  Future<void> close() async {
    await handle.close();
    if (failure.message == 'close') throw failure;
  }
}
