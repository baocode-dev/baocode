import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/remote/local_tools.dart';
import 'package:baocode/remote/project_host.dart';
import 'package:baocode/remote/remote_host_settings.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'remote_harness.dart';

class _MockPeerConnector extends RemoteHostConnector {
  _MockPeerConnector(this.dataDir, {this.failPermanently = false});

  final String dataDir;
  final bool failPermanently;
  final connectedHosts = <String>[];
  MemoryConnector? _memory;

  @override
  bool supports(String host) => RemoteTarget.isPeer(host);

  @override
  bool isPermanentFailure(Object error) =>
      failPermanently || error is _PermanentPeerError;

  @override
  Future<RemoteTransportConnection> connect(
    String host, {
    void Function(String message)? onProgress,
    bool interactive = true,
  }) async {
    connectedHosts.add(host);
    onProgress?.call('Dialing $host over iroh');
    if (failPermanently) {
      throw const _PermanentPeerError('peer revoked');
    }
    _memory ??= MemoryConnector(dataDir);
    return _memory!.call(SshTarget.parse(host));
  }
}

class _PermanentPeerError implements Exception {
  const _PermanentPeerError(this.message);
  final String message;

  @override
  String toString() => message;
}

void main() {
  group('RemoteLocation peer:// support', () {
    test('parses and round-trips POSIX peer locations', () {
      const loc = 'peer://node-abc123/home/dev/app';
      expect(RemoteLocation.isRemote(loc), isTrue);
      expect(RemoteLocation.isPeerLocation(loc), isTrue);
      expect(RemoteLocation.isPeer(loc), isTrue);
      expect(RemoteLocation.peerIdOf(loc), 'node-abc123');
      expect(RemoteLocation.hostOf(loc), 'peer:node-abc123');
      expect(RemoteLocation.pathOf(loc), '/home/dev/app');
      expect(RemoteLocation.nameOf(loc), 'app');
      expect(RemoteLocation.of('peer:node-abc123', '/home/dev/app'), loc);
      expect(RemoteLocation.reachedBy('peer:node-abc123'), 'Peer');
      expect(RemoteLocation.hostName('peer:node-abc123'), 'node-abc123');
      expect(RemoteLocation.isPeer('peer:node-abc123'), isTrue);
      expect(RemoteLocation.peerIdOf('peer:node-abc123'), 'node-abc123');
    });

    test('parses and round-trips Windows peer locations', () {
      const loc = 'peer://win-peer/C:/Users/me/project';
      expect(RemoteLocation.isRemote(loc), isTrue);
      expect(RemoteLocation.isPeerLocation(loc), isTrue);
      expect(RemoteLocation.hostOf(loc), 'peer:win-peer');
      expect(RemoteLocation.pathOf(loc), r'C:\Users\me\project');
      expect(RemoteLocation.of('peer:win-peer', r'C:\Users\me\project'), loc);
    });

    test('coexists cleanly with ssh://, wsl+, and local paths', () {
      expect(RemoteLocation.isPeer('ssh://dev/repo'), isFalse);
      expect(RemoteLocation.isPeerLocation('ssh://dev/repo'), isFalse);
      expect(RemoteLocation.peerIdOf('ssh://dev/repo'), isNull);
      expect(RemoteLocation.peerIdOf('peer:'), isNull);
      expect(RemoteLocation.peerIdOf('peer:///repo'), isNull);
      expect(RemoteLocation.reachedBy('dev'), 'SSH');
      expect(RemoteLocation.reachedBy('wsl+Ubuntu'), 'WSL');
      expect(RemoteLocation.hostOf('/local/repo'), isNull);
      expect(RemoteLocation.isRemote('/local/repo'), isFalse);
    });
  });

  group('RemoteHostConnector registration & typedef compatibility', () {
    late Directory temp;
    late RemoteHosts hosts;
    late RemoteHostSettings settings;
    final prevHosts = SshHosts.instance;
    final prevSettings = RemoteHostSettings.instance;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('baocode-remote-decouple-');
      hosts = RemoteHosts();
      SshHosts.instance = hosts;
      settings = RemoteHostSettings.instance = RemoteHostSettings(
        file: p.join(temp.path, 'remote-hosts.json'),
      );
    });

    tearDown(() async {
      await hosts.closeAll();
      SshHosts.instance = prevHosts;
      RemoteHostSettings.instance = prevSettings;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('routes peer:<id> through registered RemoteHostConnector', () async {
      final connector = _MockPeerConnector(p.join(temp.path, 'data'));
      hosts.registerConnector(connector);

      final host = ProjectHost.of('peer://alpha-peer/tmp/repo');
      expect(host, isA<RemoteHost>());
      expect(host, isA<SshHost>());
      final remote = host as RemoteHost;

      final client = await remote.ready;
      expect(remote.state, RemoteHostState.connected);
      expect(remote.state, SshHostState.connected);
      expect(connector.connectedHosts, ['peer:alpha-peer']);
      expect(client.hello, isNotNull);

      expect(hosts.unregisterConnector(connector), isTrue);
      expect(hosts.connectorFor('peer:alpha-peer'), isNull);
    });

    test('respects connector.isPermanentFailure without looping', () async {
      final connector = _MockPeerConnector(
        p.join(temp.path, 'data'),
        failPermanently: true,
      );
      hosts.registerConnector(connector);

      final host = hosts['peer:revoked-peer'];
      await expectLater(host.ready, throwsA(isA<_PermanentPeerError>()));
      expect(host.state, RemoteHostState.failed);
      // Subsequent `ready` returns cached permanent failure immediately.
      await expectLater(host.ready, throwsA(isA<_PermanentPeerError>()));
      expect(connector.connectedHosts, hasLength(1));
    });

    test('fails clearly when no peer connector is registered', () async {
      final host = hosts['peer:unregistered-peer'];
      await expectLater(host.ready, throwsA(isA<SshConnectException>()));
    });

    test('LocalTools instructions distinguish SSH and peer link', () {
      final sshText = LocalTools.instructions('ssh://dev/repo');
      final peerText = LocalTools.instructions('peer://node-1/repo');
      expect(sshText, contains('over SSH'));
      expect(peerText, contains('over peer link'));

      settings.setLocalAccess('dev', false);
      settings.setLocalAccess('peer:node-1', false);
      expect(
        LocalTools.instructions('ssh://dev/repo'),
        contains('Settings → SSH Servers'),
      );
      expect(
        LocalTools.instructions('peer://node-1/repo'),
        contains('Settings → Peers'),
      );
    });
  });
}
