import 'dart:async';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart';
import 'package:bao_remote/server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('fs/list link fields', () {
    test('a 3-tuple is not a symlink and the request asks for links', () async {
      Object? params;
      final client = _client((received, _) {
        params = received;
        return [
          ['/proj/a.txt', 'a.txt', false],
          ['/proj/lib', 'lib', true],
        ];
      });

      final files = await client.list('/proj', '/proj');

      expect(params, {'root': '/proj', 'path': '/proj', 'links': true});
      expect(files, hasLength(2));
      expect(files[0].name, 'a.txt');
      expect(files[0].isDirectory, isFalse);
      expect(files[0].isSymbolicLink, isFalse);
      expect(files[0].linkTarget, isNull);
      expect(files[0].linkBroken, isFalse);
      expect(files[1].isDirectory, isTrue);
      expect(files[1].isSymbolicLink, isFalse);
    });

    test('an extended tuple carries the link target and broken flag', () async {
      final client = _client(
        (_, _) => [
          ['/proj/link.txt', 'link.txt', false, true, 'real.txt', false],
          ['/proj/gone', 'gone', false, true, null, true],
          ['/proj/linked-dir', 'linked-dir', true, true, '/tmp/sub', false],
          ['/proj/plain.txt', 'plain.txt', false, false, null, false],
        ],
      );

      final files = await client.list('/proj', '/proj');

      expect(files.map((file) => file.name), [
        'link.txt',
        'gone',
        'linked-dir',
        'plain.txt',
      ]);
      expect(files[0].isSymbolicLink, isTrue);
      expect(files[0].linkTarget, 'real.txt');
      expect(files[0].linkBroken, isFalse);
      expect(files[0].isDirectory, isFalse);
      expect(files[1].isSymbolicLink, isTrue);
      expect(files[1].linkTarget, isNull);
      expect(files[1].linkBroken, isTrue);
      expect(files[2].isDirectory, isTrue);
      expect(files[2].isSymbolicLink, isTrue);
      expect(files[2].linkTarget, '/tmp/sub');
      expect(files[2].linkBroken, isFalse);
      expect(files[3].isSymbolicLink, isFalse);
      expect(files[3].linkTarget, isNull);
    });
  });

  group('on disk', () {
    late Directory root;
    late Directory project;

    setUp(() {
      root = Directory.systemTemp.createTempSync('bao-symlink-');
      project = Directory(p.join(root.path, 'proj'))..createSync();
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    Future<List<IdeFile>> listed() =>
        LocalFiles(project.path).list(project.path);

    IdeFile named(List<IdeFile> files, String name) =>
        files.singleWhere((file) => file.name == name);

    test('a file link, a directory link, and a dangling link', () async {
      File(p.join(project.path, 'real.txt')).writeAsStringSync('hi');
      Directory(p.join(project.path, 'subdir')).createSync();
      Link(p.join(project.path, 'file-link')).createSync('real.txt');
      Link(p.join(project.path, 'dir-link')).createSync('subdir');
      Link(p.join(project.path, 'dangling')).createSync('missing.txt');
      final missing = p.join(project.path, 'no-such');
      Link(p.join(project.path, 'abs-gone')).createSync(missing);

      final files = await listed();
      // Listing resolves the directory, not the link, so /var vs /private/var
      // must not be compared against the path we created the link at.
      final listedRoot = await project.resolveSymbolicLinks();

      final fileLink = named(files, 'file-link');
      expect(fileLink.path, p.join(listedRoot, 'file-link'));
      expect(await FileSystemEntity.isLink(fileLink.path), isTrue);
      expect(fileLink.isDirectory, isFalse);
      expect(fileLink.isSymbolicLink, isTrue);
      expect(fileLink.linkTarget, 'real.txt');
      expect(fileLink.linkBroken, isFalse);

      final dirLink = named(files, 'dir-link');
      expect(dirLink.isDirectory, isTrue);
      expect(dirLink.isSymbolicLink, isTrue);
      expect(dirLink.linkTarget, 'subdir');
      expect(dirLink.linkBroken, isFalse);

      final dangling = named(files, 'dangling');
      expect(dangling.isDirectory, isFalse);
      expect(dangling.isSymbolicLink, isTrue);
      expect(dangling.linkTarget, 'missing.txt');
      expect(dangling.linkBroken, isTrue);

      final absolute = named(files, 'abs-gone');
      expect(absolute.isSymbolicLink, isTrue);
      expect(absolute.linkTarget, missing);
      expect(absolute.linkBroken, isTrue);
      expect(absolute.isDirectory, isFalse);

      final real = named(files, 'real.txt');
      expect(real.isSymbolicLink, isFalse);
      expect(real.linkTarget, isNull);
      expect(real.linkBroken, isFalse);
      expect(named(files, 'subdir').isSymbolicLink, isFalse);
    });

    test(
      'chained broken symlinks and symlink loops are marked broken',
      () async {
        Link(p.join(project.path, 'chain-b')).createSync('missing.txt');
        Link(p.join(project.path, 'chain-a')).createSync('chain-b');
        Link(p.join(project.path, 'loop-a')).createSync('loop-b');
        Link(p.join(project.path, 'loop-b')).createSync('loop-a');

        final files = await listed();

        final chainA = named(files, 'chain-a');
        expect(chainA.isSymbolicLink, isTrue);
        expect(chainA.linkTarget, 'chain-b');
        expect(chainA.linkBroken, isTrue);
        expect(chainA.isDirectory, isFalse);

        final chainB = named(files, 'chain-b');
        expect(chainB.isSymbolicLink, isTrue);
        expect(chainB.linkTarget, 'missing.txt');
        expect(chainB.linkBroken, isTrue);
        expect(chainB.isDirectory, isFalse);

        final loopA = named(files, 'loop-a');
        expect(loopA.isSymbolicLink, isTrue);
        expect(loopA.linkTarget, 'loop-b');
        expect(loopA.linkBroken, isTrue);
        expect(loopA.isDirectory, isFalse);

        final loopB = named(files, 'loop-b');
        expect(loopB.isSymbolicLink, isTrue);
        expect(loopB.linkTarget, 'loop-a');
        expect(loopB.linkBroken, isTrue);
        expect(loopB.isDirectory, isFalse);
      },
    );

    test('the server appends link fields only when links is true', () async {
      File(p.join(project.path, 'real.txt')).writeAsStringSync('hi');
      Link(p.join(project.path, 'file-link')).createSync('real.txt');
      Link(p.join(project.path, 'dangling')).createSync('missing.txt');
      final data = Directory.systemTemp.createTempSync('bao-symlink-data-');
      final toServer = StreamController<String>();
      final toClient = StreamController<String>();
      final serverPeer = RpcPeer(toServer.stream, toClient.add);
      final server = RemoteServer(serverPeer, dataDir: data.path);
      final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
      addTearDown(() async {
        await server.shutdown();
        client.peer.close();
        serverPeer.close();
        await toServer.close();
        await toClient.close();
        if (data.existsSync()) data.deleteSync(recursive: true);
      });

      final plain = await client.peer.request(RemoteProtocol.fsList, {
        'root': project.path,
        'path': project.path,
      });
      expect(plain, isA<List>());
      for (final entry in plain as List) {
        expect(entry, isA<List>());
        expect((entry as List).length, 3);
      }

      final linked = await client.peer.request(RemoteProtocol.fsList, {
        'root': project.path,
        'path': project.path,
        'links': true,
      });
      final rows = {
        for (final entry in linked as List) (entry as List)[1] as String: entry,
      };
      final listedRoot = await project.resolveSymbolicLinks();
      expect(rows['real.txt'], [
        p.join(listedRoot, 'real.txt'),
        'real.txt',
        false,
        false,
        null,
        false,
      ]);
      expect(rows['file-link'], [
        p.join(listedRoot, 'file-link'),
        'file-link',
        false,
        true,
        'real.txt',
        false,
      ]);
      expect(rows['dangling'], [
        p.join(listedRoot, 'dangling'),
        'dangling',
        false,
        true,
        'missing.txt',
        true,
      ]);

      // A non-bool does not opt in: old clients send no flag, and a stray
      // string must not change the tuple they match exactly.
      final ignored = await client.peer.request(RemoteProtocol.fsList, {
        'root': project.path,
        'path': project.path,
        'links': 'true',
      });
      for (final entry in ignored as List) {
        expect((entry as List).length, 3);
      }
    });
  }, skip: Platform.isWindows ? 'symlink listing' : false);
}

RemoteClient _client(RpcHandler onList) {
  final toServer = StreamController<String>();
  final toClient = StreamController<String>();
  final serverPeer = RpcPeer(toServer.stream, toClient.add);
  serverPeer.handlers[RemoteProtocol.fsList] = onList;
  final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
  addTearDown(() async {
    client.peer.close();
    serverPeer.close();
    await toServer.close();
    await toClient.close();
  });
  return client;
}
