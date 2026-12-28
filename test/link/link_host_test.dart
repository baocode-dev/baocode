import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/icons/project_icon.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelChoiceKind;
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/link_platform.dart';
import 'package:baocode/link/phone_push.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/platform/event_log.dart';
import 'package:baocode/workspace/project_workspace.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fake_link_platform.dart';

void main() {
  late FakeLinkPlatform platform;
  late Workspace workspace;
  late LinkHost host;
  final phone = LinkIdentity.generate();

  late Directory config;

  setUp(() async {
    platform = FakeLinkPlatform();
    workspace = Workspace.mock();
    config = await Directory.systemTemp.createTemp('link_host_test');
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      customizations: CustomizationStore(
        configDir: config.path,
        homeDir: config.path,
      ),
      filesOf: (project) => (
        files: _MemoryFiles({
          '~/code/baocode/README.md': '# BaoCode',
          '~/code/baocode/lib/chat/chat_history_view.dart': 'class View {}',
          '~/code/baocode/assets/logo.png': null,
          '~/code/baocode/node_modules/x/index.js': '',
          '/tmp/a.log': 'started',
        }),
        paths: p.posix,
      ),
    );
    await host.load();
  });

  tearDown(() => config.delete(recursive: true));

  tearDown(() => host.dispose());

  /// A phone's connection to the host, over the memory network.
  Future<LinkPeer> connect(LinkIdentity identity) async {
    final connection = await platform
        .phone(identity)
        .connect(LinkAddress(host.id));
    return LinkPeer.connect(connection);
  }

  Future<LinkPeer> pair() async {
    final offer = (await host.beginPairing())!;
    final peer = await connect(phone);
    final hello = await peer.call(LinkMethods.hello, {
      'name': 'iPhone',
      'system': 'iOS 26.1',
      'token': encodeKey(offer.token),
    }) as Map;
    expect(hello['pairing'], isTrue);
    expect(host.pending!.code, safetyCode(offer.key, phone.publicKey));
    await peer.call(LinkMethods.confirm);
    return peer;
  }

  test('a phone pairs with the code shown, and is kept', () async {
    expect(host.enabled, isFalse);
    final peer = await pair();
    expect(host.enabled, isTrue);
    expect(host.status, LinkHostStatus.listening);
    expect(host.phones.single.name, 'iPhone');
    expect(host.justPaired?.id, deviceIdOf(phone.publicKey));
    expect(host.offer, isNull);
    expect(host.isConnected(deviceIdOf(phone.publicKey)), isTrue);
    expect((platform.kept['phones']! as List).length, 1);
    await peer.close();

    // Known: it gets in without a code, after a restart too.
    final again = LinkHost(workspace: workspace, platform: platform);
    addTearDown(again.dispose);
    await host.setEnabled(false);
    await again.load();
    await again.setEnabled(true);
    expect(again.phones.single.id, deviceIdOf(phone.publicKey));
    final peer2 = await connect(phone);
    final hello =
        await peer2.call(LinkMethods.hello, {'name': 'iPhone'}) as Map;
    expect((hello['device'] as Map)['name'], 'Test Mac');
    final device = DeviceInfo.fromJson(
      hello['device']! as Map<String, Object?>,
    );
    expect(device.addrs.first, '192.168.1.5:47100');
    expect(device.relays, contains(defaultLinkRelays.first));
  });

  test('the offer tells where the desktop is: relays, addresses', () async {
    final offer = (await host.beginPairing())!;
    expect(offer.id, host.id);
    expect(offer.relays, defaultLinkRelays);
    expect(offer.addrs, ['192.168.1.5:47100']);
    final parsed = PairingOffer.parse(offer.uri);
    expect(parsed.address.id, host.id);
    expect(parsed.address.relays, offer.relays);
  });

  test('relays listed: the first bound to alone, all told and kept; '
      'automatic again, all of BaoCode\'s', () async {
    await host.setEnabled(true);
    expect(platform.boundRelays, defaultLinkRelays);
    // The one in use listed at first.
    await host.setRelayMode(LinkRelayMode.pinned);
    expect(host.relays, [defaultLinkRelays.first]);
    expect(platform.boundRelays, host.relays);

    await host.setPinnedRelays([defaultLinkRelays.last]);
    expect(platform.boundRelays, [defaultLinkRelays.last]);

    // One at an address of one's own first, BaoCode's after it.
    const own = 'https://relay.example.com';
    const extra = 'https://relay.backup.example.com';
    final binds = platform.binds;
    await host.setPinnedRelays([own, defaultLinkRelays.last, own]);
    expect(host.relays, [own, defaultLinkRelays.last]);
    expect(host.activeRelay, own);
    expect(platform.boundRelays, [own]);
    expect(platform.binds, binds + 1);
    expect(platform.kept['relayMode'], 'pinned');
    expect(platform.kept['pinnedRelays'], [own, defaultLinkRelays.last]);
    expect(platform.kept['pinnedRelay'], own);
    final offer = (await host.beginPairing())!;
    expect(offer.relays, [own, defaultLinkRelays.last]);

    // One added after the one bound to: not bound again.
    await host.setPinnedRelays([...host.relays, extra]);
    expect(platform.binds, binds + 1);
    // None: nothing changed.
    await host.setPinnedRelays(const []);
    expect(host.relays, hasLength(3));

    await host.setRelayMode(LinkRelayMode.auto);
    expect(platform.boundRelays, defaultLinkRelays);
  });

  group('relays listed, in order', () {
    const first = 'https://relay.example.com';
    const second = 'https://relay.other.com';
    const third = 'https://relay.third.com';

    setUp(() async {
      host.dispose();
      host = LinkHost(
        workspace: workspace,
        platform: platform,
        relayFailover: const Duration(milliseconds: 20),
        relayRecheck: const Duration(milliseconds: 60),
      );
      await host.load();
      await host.setEnabled(true);
      await host.setPinnedRelays([first, second, third]);
      expect(platform.boundRelays, [first]);
    });

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 150));

    test('the next that answers when the one kept to is out of reach; '
        'back to the first once it answers', () async {
      platform.network.relaysDown.addAll([first, second]);
      await platform.node!.changed();
      await settle();
      expect(host.activeRelay, third);
      expect(platform.boundRelays, [third]);
      // All still told: a phone reaches it through the one it fell to.
      final offer = (await host.beginPairing())!;
      expect(offer.relays, containsAll([first, second, third]));

      platform.network.relaysDown.remove(first);
      await settle();
      expect(host.activeRelay, first);
      expect(platform.boundRelays, [first]);
      // Kept to the first: none looked at any more.
      platform.probed.clear();
      await settle();
      expect(platform.probed, isEmpty);
      // The list kept as it was.
      expect(host.relays, [first, second, third]);
    });

    test('none answers: it stays, binding no other', () async {
      final binds = platform.binds;
      platform.network.relaysDown.addAll([first, second, third]);
      await platform.node!.changed();
      await settle();
      expect(host.activeRelay, first);
      expect(platform.binds, binds);
      expect(platform.probed, containsAll([second, third]));
    });

    test('one that turns it away is left, and not gone back to', () async {
      platform.network.relaysDenying[first] = 'banned';
      await platform.node!.changed();
      await settle();
      expect(host.activeRelay, second);
      await settle();
      expect(host.activeRelay, second);
      expect(platform.probed, isNot(contains(first)));

      // The list changed: the first tried again.
      platform.network.relaysDenying.clear();
      await host.setPinnedRelays([second, first]);
      expect(host.activeRelay, second);
      await host.setPinnedRelays([first, second]);
      expect(host.activeRelay, first);
    });
  });

  test(
    'direct only: no relay kept, told or bound to; its own port alone',
    () async {
      await host.setEnabled(true);
      await host.setRelayMode(LinkRelayMode.direct);
      expect(host.relays, isEmpty);
      expect(platform.boundRelays, isEmpty);
      expect(platform.boundStrictPort, isTrue);
      expect(platform.kept['relayMode'], 'direct');

      final offer = (await host.beginPairing())!;
      expect(offer.relays, isEmpty);
      expect(offer.direct, isTrue);
      final parsed = PairingOffer.parse(offer.uri);
      expect(parsed.direct, isTrue);
      expect(parsed.relays, isEmpty);

      final peer = await connect(phone);
      final hello = await peer.call(LinkMethods.hello, {
        'name': 'iPhone',
        'token': encodeKey(offer.token),
      }) as Map;
      final device = DeviceInfo.fromJson(
        hello['device']! as Map<String, Object?>,
      );
      expect(device.direct, isTrue);
      expect(device.relays, isEmpty);
      await peer.close();
    },
  );

  test('the direct port: kept, and bound to alone', () async {
    await host.setEnabled(true);
    await host.setRelayMode(LinkRelayMode.direct);
    expect(host.linkPort, defaultLinkPort);
    expect(platform.boundPort, defaultLinkPort);

    expect(await host.setLinkPort(51000), isTrue);
    expect(host.linkPort, 51000);
    expect(platform.boundPort, 51000);
    expect(platform.kept['linkPort'], 51000);

    expect(await host.setLinkPort(80), isFalse);
    expect(host.linkPort, 51000);
  });

  test('relays of one\'s own kept before there was a choice: listed, in '
      'order', () async {
    host.dispose();
    platform.kept = {
      'relays': ['https://relay.example.com', 'https://relay.other.com'],
    };
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    expect(host.relayMode, LinkRelayMode.pinned);
    expect(host.relays, [
      'https://relay.example.com',
      'https://relay.other.com',
    ]);
  });

  test('one relay picked before there were more: listed alone', () async {
    host.dispose();
    platform.kept = {
      'relayMode': 'pinned',
      'pinnedRelay': 'https://relay.example.com',
    };
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    expect(host.relays, ['https://relay.example.com']);
  });

  test(
    'a connected phone\'s path is shown, and counted once settled',
    () async {
      platform.network.path = const LinkPath(
        LinkPathKind.direct,
        rtt: Duration(milliseconds: 42),
      );
      host.dispose();
      host = LinkHost(
        workspace: workspace,
        platform: platform,
        pathSettle: const Duration(milliseconds: 50),
      );
      await host.load();
      final peer = await pair();
      final id = deviceIdOf(phone.publicKey);
      expect(host.pathOf(id)?.kind, LinkPathKind.direct);
      expect(host.pathOf(id)?.rtt, const Duration(milliseconds: 42));
      await _until(() => host.pathCounts.pending != null);
      expect(host.pathCounts.pending, {'direct': 1});
      host.pathCountsSent({'direct': 1});
      expect(host.pathCounts.pending, isNull);
      await peer.close();
      await _until(() => host.pathOf(id) == null);
    },
  );

  test('phones paired over the old link are kept to pair again', () async {
    platform.kept = {
      'version': 1,
      'identity': {
        'privateKey': encodeKey(Uint8List(32)),
        'publicKey': encodeKey(Uint8List(32)),
      },
      'enabled': true,
      'port': 47100,
      'phones': [
        {
          'key': encodeKey(Uint8List(32)),
          'name': 'Old iPhone',
          'system': 'iOS 18',
          'pairedAt': 1700000000000,
        },
      ],
    };
    host.dispose();
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    expect(host.phones, isEmpty);
    expect(host.legacyPhones.single.name, 'Old iPhone');
    expect(host.id, hasLength(64));
    expect(host.enabled, isTrue);
    expect(platform.kept['version'], 2);
    expect((platform.kept['identity']! as Map)['kind'], 'ed25519');
    expect(platform.kept['legacyPhones'], hasLength(1));

    // Paired again under the same name: no longer listed as old.
    final offer = (await host.beginPairing())!;
    final again = await connect(phone);
    await again.call(LinkMethods.hello, {
      'name': 'Old iPhone',
      'token': encodeKey(offer.token),
    });
    await again.call(LinkMethods.confirm);
    expect(host.phones.single.name, 'Old iPhone');
    expect(host.legacyPhones, isEmpty);

    // Or let go.
    host.dispose();
    platform.kept = {
      ...platform.kept,
      'legacyPhones': [
        {'name': 'iPad', 'system': 'iPadOS', 'pairedAt': 1700000000000},
      ],
    };
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    host.forgetLegacy(host.legacyPhones.single);
    expect(host.legacyPhones, isEmpty);
    expect(platform.kept['legacyPhones'], isNull);
  });

  test(
    'a phone without the code, or with a wrong one, is turned away',
    () async {
      final offer = (await host.beginPairing())!;
      final stranger = await connect(LinkIdentity.generate());
      await expectLater(
        stranger.call(LinkMethods.hello, {'name': 'x'}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'unpaired'),
        ),
      );
      await expectLater(
        stranger.call(LinkMethods.state),
        throwsA(isA<LinkRemoteException>()),
      );
      final wrong = await connect(LinkIdentity.generate());
      final token = [...offer.token]..[0] ^= 1;
      await expectLater(
        wrong.call(LinkMethods.hello, {'token': encodeKey(token)}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'badToken'),
        ),
      );
      expect(host.phones, isEmpty);
    },
  );

  test(
    'codes that do not match, said on the desktop, end the pairing',
    () async {
      final offer = (await host.beginPairing())!;
      final peer = await connect(phone);
      await peer.call(LinkMethods.hello, {'token': encodeKey(offer.token)});
      host.rejectPending();
      await peer.done;
      expect(host.phones, isEmpty);
      expect(host.offer, isNull);
    },
  );

  test('the phone lists, follows and drives the agents', () async {
    final peer = await pair();
    final state = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    expect(state.device.name, 'Test Mac');
    expect(
      [for (final p in state.projects) p.name],
      ['baocode', 'cursor-docs', 'api-gateway'],
    );
    expect(state.projects.first.branch, 'main');
    final first = state.sessions.firstWhere(
      (s) => s.title == 'Sticky user message on scroll',
    );
    expect(first.project, '~/code/baocode');

    final opened = LinkSessionUpdate.fromJson(
      (await peer.call(LinkMethods.open, {'session': first.id}))!
          as Map<String, Object?>,
    );
    expect(opened.start, 0);
    expect(opened.count, opened.items.length);
    expect(opened.items, isNotEmpty);
    final items = [for (final json in opened.items) ChatCodec.decode(json)];
    expect(items, everyElement(isNotNull));
    expect(opened.changes.first['path'], 'lib/chat/chat_history_view.dart');
    expect([
      for (final c in opened.choices) c.kind,
    ], containsAll(['model', 'mode', 'permission']));

    final updates = <LinkSessionUpdate>[];
    final sub = peer.events
        .where((e) => e.name == LinkEvents.session)
        .listen(
          (e) => updates.add(
            LinkSessionUpdate.fromJson(e.data! as Map<String, Object?>),
          ),
        );
    addTearDown(sub.cancel);
    await peer.call(LinkMethods.send, {
      'session': first.id,
      'text': 'hello from the phone',
    });
    await _until(() => updates.any((u) => u.live));
    final update = updates.firstWhere((u) => u.live);
    // Only what changed: from the end of what was there.
    expect(update.start, greaterThanOrEqualTo(opened.count - 1));
    final sent = [
      for (final u in updates)
        for (final json in u.items) ChatCodec.decode(json),
    ];
    expect(
      sent.whereType<UserMessageItem>().map((m) => m.text),
      contains('hello from the phone'),
    );

    // A new agent, in a project.
    final created = await peer.call(LinkMethods.send, {
      'project': '~/code/cursor-docs',
      'text': 'new one',
    }) as Map;
    final thread = workspace.threads.firstWhere(
      (t) => t.isOpen && t.title == 'new one',
    );
    expect(thread.project.path, '~/code/cursor-docs');
    expect(created['session'], isA<String>());
    // Not shown on the desktop.
    expect(workspace.current, isNot(thread));

    await peer.call(LinkMethods.pin, {'session': first.id, 'pinned': true});
    expect(
      workspace.threads.firstWhere((t) => t.title == first.title).pinned,
      isTrue,
    );

    // A project pinned from the phone, on top as the desktop's.
    await peer.call(LinkMethods.pinProject, {
      'project': '~/code/cursor-docs',
      'pinned': true,
    });
    final pinned = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    expect(pinned.projects.first.id, '~/code/cursor-docs');
    expect(pinned.projects.first.pinned, isTrue);
    expect(pinned.projects.skip(1).map((p) => p.pinned), everyElement(false));

    // Deleted from the phone, as the desktop deletes one.
    await peer.call(LinkMethods.delete, {'session': created['session']});
    expect(workspace.threads, isNot(contains(thread)));
    // A project off the list, as the desktop's Remove from list.
    await peer.call(LinkMethods.hideProject, {'project': '~/code/cursor-docs'});
    final after = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    expect([
      for (final p in after.projects) p.name,
    ], isNot(contains('cursor-docs')));
  });

  test('a new agent from the phone starts as picked there', () async {
    final peer = await pair();
    final draft =
        (await peer.call(LinkMethods.draft, {'project': '~/code/cursor-docs'}))!
            as Map;
    final id = draft['session']! as String;
    // The same one until it is started.
    expect(
      ((await peer.call(LinkMethods.draft, {'project': '~/code/cursor-docs'}))!
          as Map)['session'],
      id,
    );
    Future<List<String>> listed() async => [
      for (final s in LinkState.fromJson(
        (await peer.call(LinkMethods.state))! as Map<String, Object?>,
      ).sessions)
        s.id,
    ];
    expect(await listed(), isNot(contains(id)));

    final opened = LinkSessionUpdate.fromJson(
      (await peer.call(LinkMethods.open, {'session': id}))!
          as Map<String, Object?>,
    );
    expect(opened.items, isEmpty);
    final mode = opened.choices.firstWhere((c) => c.kind == 'mode');
    final other = mode.options.firstWhere((o) => o.id != mode.selected);
    await peer.call(LinkMethods.choose, {
      'session': id,
      'kind': 'mode',
      'option': other.id,
    });

    await peer.call(LinkMethods.send, {'session': id, 'text': 'drafted'});
    final thread = workspace.threads.firstWhere((t) => t.title == 'drafted');
    expect(thread.project.path, '~/code/cursor-docs');
    expect(thread.session.selected(KernelChoiceKind.mode), other.id);
    expect(await listed(), contains(id));
    // The next one is another.
    expect(
      ((await peer.call(LinkMethods.draft, {'project': '~/code/cursor-docs'}))!
          as Map)['session'],
      isNot(id),
    );
    await expectLater(
      peer.call(LinkMethods.draft, {'project': '/etc'}),
      throwsA(isA<LinkRemoteException>()),
    );
  });

  test('the phone reads the projects\' files, and only theirs', () async {
    final peer = await pair();
    // An agent open there, with its changes.
    workspace.threads
        .firstWhere((t) => t.title == 'Sticky user message on scroll')
        .session
        .attach();
    final listed =
        (await peer.call(LinkMethods.files, {'project': '~/code/baocode'}))!
            as Map;
    // Not what the index leaves out (node_modules).
    expect(listed['paths'], [
      'README.md',
      'assets/logo.png',
      'lib/chat/chat_history_view.dart',
    ]);
    expect(
      listed['changes'],
      containsPair('lib/chat/chat_history_view.dart', 'modified'),
    );
    // A folder as it is on disk: what the list leaves out too.
    expect(
      await peer.call(LinkMethods.folder, {
        'project': '~/code/baocode',
        'path': '',
      }),
      {
        'folders': ['lib', 'assets', 'node_modules'],
        'files': ['README.md'],
      },
    );
    expect(
      await peer.call(LinkMethods.folder, {
        'project': '~/code/baocode',
        'path': 'node_modules/x',
      }),
      {
        'folders': <String>[],
        'files': ['index.js'],
      },
    );
    await expectLater(
      peer.call(LinkMethods.folder, {
        'project': '~/code/baocode',
        'path': '../..',
      }),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
      ),
    );

    final read =
        (await peer.call(LinkMethods.read, {
              'project': '~/code/baocode',
              'path': 'lib/chat/chat_history_view.dart',
            }))!
            as Map;
    expect(read['text'], 'class View {}');
    final image =
        (await peer.call(LinkMethods.read, {
              'project': '~/code/baocode',
              'path': 'assets/logo.png',
            }))!
            as Map;
    expect(image['binary'], isTrue);

    for (final (project, path) in [
      ('~/code/baocode', '../../.ssh/id_ed25519'),
      ('~/code/baocode', ''),
      ('~', 'code/baocode/README.md'),
    ]) {
      await expectLater(
        peer.call(LinkMethods.read, {'project': project, 'path': path}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
        ),
      );
    }
    // Nor a new agent in a folder not listed.
    await expectLater(
      peer.call(LinkMethods.send, {'project': '/etc', 'text': 'hi'}),
      throwsA(isA<LinkRemoteException>()),
    );
  });

  test('a message sent again is not taken twice', () async {
    final peer = await pair();
    Future<Object?> send(String text, String id) => peer.call(
      LinkMethods.send,
      {'project': '~/code/baocode', 'text': text, 'id': id},
    );
    final first = await send('only once', 'm1');
    // Its answer lost, sent again: answered as before.
    expect(await send('only once', 'm1'), first);
    expect(
      workspace.threads.where((t) => t.title == 'only once'),
      hasLength(1),
    );
    // Another message, though it says the same.
    await send('only once', 'm2');
    expect(
      workspace.threads.where((t) => t.title == 'only once'),
      hasLength(2),
    );
  });

  test('any file of the machine opens by its full path', () async {
    final peer = await pair();
    final read =
        (await peer.call(LinkMethods.read, {
              'project': '~/code/baocode',
              'path': '/tmp/./a.log',
            }))!
            as Map;
    expect(read['text'], 'started');
    await expectLater(
      peer.call(LinkMethods.read, {
        'project': '~/code/baocode',
        'path': '/tmp/none.log',
      }),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
      ),
    );
    // As it is, for an app of the phone's to open.
    final file =
        (await peer.call(LinkMethods.download, {
              'project': '~/code/baocode',
              'path': '/tmp/a.log',
            }))!
            as Map;
    expect(utf8.decode(base64.decode(file['data'] as String)), 'started');
  });

  test('a project whose server cannot be reached says so, not that it has '
      'no files', () async {
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      filesOf: (project) => (
        files: _MemoryFiles({'~/code/baocode/README.md': '#'}),
        paths: p.posix,
      ),
      reachHost: (project) async => throw StateError('ssh: timed out'),
    );
    await host.load();
    final peer = await pair();
    for (final (method, params) in [
      (LinkMethods.files, {'project': '~/code/baocode'}),
      (LinkMethods.read, {'project': '~/code/baocode', 'path': 'README.md'}),
    ]) {
      await expectLater(
        peer.call(method, params),
        throwsA(
          isA<LinkRemoteException>()
              .having((e) => e.code, 'code', LinkErrors.unreachable)
              .having((e) => e.message, 'message', contains('timed out')),
        ),
      );
    }
  });

  test('a workspace\'s files are its folders\', each under its name', () async {
    host.dispose();
    final multi = Workspace(
      kernels: [MockKernels.claudeCode],
      workspaceDirectories: _WorkspaceDirectories(),
    );
    final made = multi.createWorkspace('web', ['/code/site', '/code/api'])!;
    host = LinkHost(
      workspace: multi,
      platform: platform,
      filesOf: (project) => (
        files: _MemoryFiles({
          '${made.path}/web.code-workspace': '{}',
          '/code/site/index.html': '<p>',
          '/code/api/main.go': 'package main',
          '/code/api/go.mod': 'module api',
          '${made.path}/shot.png': 'png',
        }),
        paths: p.posix,
      ),
    );
    await host.load();
    final peer = await pair();

    final listed =
        (await peer.call(LinkMethods.files, {'project': made.path}))! as Map;
    expect(listed['paths'], ['site/index.html', 'api/go.mod', 'api/main.go']);
    // A picture in the workspace's own folder (an agent's working there),
    // named from the project's path as the phone names it.
    expect(
      await peer.call(LinkMethods.image, {
        'project': made.path,
        'path': 'shot.png',
      }),
      containsPair('type', 'image/png'),
    );
    expect(await peer.call(LinkMethods.folder, {'project': made.path}), {
      'folders': ['site', 'api'],
      'files': <String>[],
    });
    expect(
      await peer.call(LinkMethods.folder, {
        'project': made.path,
        'path': 'api',
      }),
      {
        'folders': <String>[],
        'files': ['main.go', 'go.mod'],
      },
    );
    final read =
        (await peer.call(LinkMethods.read, {
              'project': made.path,
              'path': 'api/main.go',
            }))!
            as Map;
    expect(read['text'], 'package main');
    // By its full path too, as any file of the machine.
    expect(
      ((await peer.call(LinkMethods.read, {
            'project': made.path,
            'path': '/code/api/main.go',
          }))!
          as Map)['text'],
      'package main',
    );
    // As an agent wrote it in its words: under one of the folders, not
    // named.
    expect(
      ((await peer.call(LinkMethods.read, {
            'project': made.path,
            'path': 'main.go',
          }))!
          as Map)['text'],
      'package main',
    );
    for (final path in ['site/../api/main.go', 'web.code-workspace', 'api']) {
      await expectLater(
        peer.call(LinkMethods.read, {'project': made.path, 'path': path}),
        throwsA(isA<LinkRemoteException>()),
        reason: path,
      );
    }

    // A file named from the phone, by its path for the agent.
    await peer.call(LinkMethods.send, {
      'project': made.path,
      'text': 'look at @api/main.go',
      'mentions': ['api/main.go'],
    });
    expect(
      multi.threads.map((t) => t.title),
      contains('look at @/code/api/main.go'),
    );
  });

  test('the phone lists the skills and servers here', () async {
    final skill = Directory(p.join(config.path, 'skills', 'review'));
    await skill.create(recursive: true);
    await File(
      p.join(skill.path, 'SKILL.md'),
    ).writeAsString('---\nname: review\ndescription: Reviews a change\n---\n');
    await File(p.join(config.path, '.claude.json')).writeAsString(
      jsonEncode({
        'mcpServers': {
          'github': {'command': 'gh-mcp'},
        },
      }),
    );
    final peer = await pair();
    final items = [
      for (final json
          in ((await peer.call(LinkMethods.extensions))! as Map)['items']
              as List)
        LinkExtension.fromJson(json as Map<String, Object?>),
    ];
    final review = items.singleWhere((e) => e.kind == 'skill');
    expect(review.name, 'review');
    expect(review.description, 'Reviews a change');
    expect(review.scope, 'user');
    expect(review.project, isNull);
    expect(items.singleWhere((e) => e.kind == 'mcp').name, 'github');
  });

  test(
    'the phone is told of the projects\' icons, and reads their pictures',
    () async {
      final peer = await pair();
      final projects = workspace.sidebarProjects;
      final svg = await workspace.icons.add(
        Uint8List.fromList(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"/>',
          ),
        ),
        name: 'logo',
      );
      workspace
        ..setIcon(projects[0], const EmojiIcon('🚀'))
        ..setIcon(projects[1], LibraryIcon(svg.id));
      final state = LinkState.fromJson(
        (await peer.call(LinkMethods.state))! as Map<String, Object?>,
      );
      final icons = {for (final p in state.projects) p.id: p.icon};
      expect(icons[projects[0].path], {'type': 'emoji', 'emoji': '🚀'});
      expect(icons[projects[1].path], {'type': 'image', 'id': svg.id});

      final image = (await peer.call(LinkMethods.icon, {'id': svg.id}))! as Map;
      expect(image['kind'], 'svg');
      expect(base64Decode(image['data'] as String), svg.bytes);
      await expectLater(
        peer.call(LinkMethods.icon, {'id': 'nope'}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
        ),
      );
    },
  );

  test('a message from the phone brings its images', () async {
    final peer = await pair();
    final state = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    final first = state.sessions.firstWhere(
      (s) => s.title == 'Sticky user message on scroll',
    );
    await peer.call(LinkMethods.open, {'session': first.id});
    await peer.call(LinkMethods.send, {
      'session': first.id,
      'text': 'like this',
      'images': [
        {
          'data': base64.encode(Uint8List.fromList([1, 2, 3])),
          'type': 'image/png',
        },
        {'data': 'not base64!', 'type': 'image/png'},
        {'data': '', 'type': 'text/html'},
      ],
    });
    final thread = workspace.threads.firstWhere((t) => t.title == first.title);
    final session = thread.session;
    final sent = [for (var i = 0; i < session.itemCount; i++) session.itemAt(i)]
        .whereType<UserMessageItem>()
        .last;
    expect(sent.text, matches(RegExp(r'^like this\n\[Image #\d+\]$')));
  });

  test('it is advertised on the LAN while phones may connect', () async {
    await host.setEnabled(true);
    await host.advertising;
    final advert = platform.advertised.single;
    expect(advert.name, 'Test Mac');
    expect(advert.port, 47100);
    expect(advert.pairing, isFalse);
    expect(
      advert.key,
      LinkIdentity.fromJson(platform.kept['identity']! as Map<String, Object?>)!
          .publicKey,
    );

    // Pairing: says so, to be listed among the phones' nearby ones.
    await host.beginPairing();
    await host.advertising;
    expect(platform.advertised.single.pairing, isTrue);
    host.endPairing();
    await host.advertising;
    expect(platform.advertised.single.pairing, isFalse);

    host.setDiscoverable(false);
    await host.advertising;
    expect(platform.advertised, isEmpty);
    expect(platform.kept['discoverable'], isFalse);
    host.setDiscoverable(true);
    await host.advertising;
    expect(platform.advertised, hasLength(1));
    await host.setEnabled(false);
    await host.advertising;
    expect(platform.advertised, isEmpty);
  });

  test('quitting, it is advertised no more, whatever changes', () async {
    await host.setEnabled(true);
    await host.advertising;
    expect(platform.advertised, hasLength(1));

    await host.stopAdvertising();
    expect(platform.advertised, isEmpty);
    await host.beginPairing();
    await host.advertising;
    expect(platform.advertised, isEmpty);
  });

  test('a phone that found it nearby pairs once allowed here', () async {
    await host.setEnabled(true);
    final early = await connect(phone);
    await expectLater(
      early.call(LinkMethods.hello, {'name': 'iPhone', 'request': true}),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'notPairing'),
      ),
    );

    final offer = (await host.beginPairing())!;
    final peer = await connect(phone);
    final hello = await peer.call(LinkMethods.hello, {
      'name': 'iPhone',
      'system': 'iOS 26.1',
      'request': true,
    }) as Map;
    expect(hello['pairing'], isTrue);
    expect(hello['approval'], isTrue);
    final pending = host.pending!;
    expect(pending.needsApproval, isTrue);
    expect(pending.code, safetyCode(offer.key, phone.publicKey));
    // Anonymous nearby requests must not hide the QR / pairing advert.
    await host.advertising;
    expect(platform.advertised.single.pairing, isTrue);

    // Matched on the phone: not kept until allowed here.
    var confirmed = false;
    final confirm = peer
        .call(LinkMethods.confirm)
        .whenComplete(() => confirmed = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(confirmed, isFalse);
    expect(host.phones, isEmpty);
    host.approvePending();
    final answer = await confirm as Map;
    expect((answer['device'] as Map)['name'], 'Test Mac');
    expect(host.phones.single.name, 'iPhone');
    expect(host.isConnected(deviceIdOf(phone.publicKey)), isTrue);
    expect(await peer.call(LinkMethods.state), isA<Map>());
  });

  test('a phone found nearby, turned down here, is not kept', () async {
    await host.beginPairing();
    final stranger = LinkIdentity.generate();
    final peer = await connect(stranger);
    await peer.call(LinkMethods.hello, {'name': 'x', 'request': true});
    // Same peer cannot claim another queue slot.
    await expectLater(
      peer.call(LinkMethods.hello, {'name': 'x2', 'request': true}),
      throwsA(isA<LinkRemoteException>().having((e) => e.code, 'code', 'busy')),
    );
    final confirm = peer.call(LinkMethods.confirm);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    host.rejectPending();
    await expectLater(
      confirm,
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'rejected'),
      ),
    );
    await peer.done;
    expect(host.phones, isEmpty);
    expect(host.offer, isNull);
  });

  test('bounded pending queue prevents LAN DoS and reserves priority slot '
      'for QR token', () async {
    final offer = (await host.beginPairing())!;
    final squatters = <LinkPeer>[];
    for (var i = 0; i < LinkHost.maxPendingRequests; i++) {
      final squatter = await connect(LinkIdentity.generate());
      squatters.add(squatter);
      final res = await squatter.call(LinkMethods.hello, {
        'name': 'lan-$i',
        'request': true,
      }) as Map;
      expect(res['pairing'], isTrue);
      expect(res['approval'], isTrue);
    }
    expect(host.pendingCount, LinkHost.maxPendingRequests);

    // 9th anonymous LAN request is rejected with busy.
    final overflow = await connect(LinkIdentity.generate());
    await expectLater(
      overflow.call(LinkMethods.hello, {'name': 'overflow', 'request': true}),
      throwsA(isA<LinkRemoteException>().having((e) => e.code, 'code', 'busy')),
    );
    await overflow.close();

    // A legitimate QR token pairing uses the dedicated priority slot and is
    // not starved by 8 anonymous LAN requests.
    final qrPeer = await connect(phone);
    final hello = await qrPeer.call(LinkMethods.hello, {
      'name': 'Owner iPhone',
      'token': encodeKey(offer.token),
      'ack': true,
    }) as Map;
    expect(hello['pairing'], isTrue);
    expect(host.pending?.name, 'Owner iPhone');
    expect(host.pending?.needsApproval, isFalse);

    // Replaying the burned token is rejected immediately.
    final replayer = await connect(LinkIdentity.generate());
    await expectLater(
      replayer.call(LinkMethods.hello, {
        'name': 'Replay',
        'token': encodeKey(offer.token),
      }),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'badToken'),
      ),
    );
    await replayer.close();

    await qrPeer.call(LinkMethods.confirm);
    expect(host.phones.single.name, 'Owner iPhone');
    for (final squatter in squatters) {
      await squatter.done;
    }
    await qrPeer.close();
  });

  test('QR token disconnected before confirm does not become a dead code and '
      'beginPairing clears stale queue', () async {
    final offer = (await host.beginPairing())!;
    final first = await connect(phone);
    await first.call(LinkMethods.hello, {
      'name': 'Dropped',
      'token': encodeKey(offer.token),
    });
    // Advertising pauses while an active QR token attempt is in progress.
    await host.advertising;
    expect(platform.advertised.single.pairing, isFalse);
    await first.close();
    await _until(() => host.pending == null);
    expect(host.offer, isNotNull);

    // Same QR code can be scanned again after the dropped attempt.
    final second = await connect(phone);
    final hello = await second.call(LinkMethods.hello, {
      'name': 'Recovered',
      'token': encodeKey(offer.token),
    }) as Map;
    expect(hello['pairing'], isTrue);

    // Starting a brand new pairing clears stale pending attempts.
    final nextOffer = (await host.beginPairing())!;
    expect(host.pending, isNull);
    await second.done;
    expect(nextOffer.token, isNot(equals(offer.token)));
  });

  test('anonymous queued request expires after pendingRequestTimeout and '
      'approvePending works even with an active token attempt', () async {
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      pendingRequestTimeout: const Duration(milliseconds: 80),
    );
    await host.load();
    await host.beginPairing();
    final squatter = await connect(LinkIdentity.generate());
    await squatter.call(LinkMethods.hello, {'name': 'stale', 'request': true});
    expect(host.pendingCount, 1);
    await squatter.done.timeout(const Duration(seconds: 2));
    expect(host.pendingCount, 0);

    // With a fresh longer timeout, approvePending still approves nearby queue
    // even while a QR token pairing occupies _tokenPending.
    host.dispose();
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    final offer = (await host.beginPairing())!;
    final nearby = await connect(LinkIdentity.generate());
    await nearby.call(LinkMethods.hello, {'name': 'Nearby', 'request': true});
    final nearbyConfirm = nearby.call(LinkMethods.confirm);
    final tokenPeer = await connect(phone);
    await tokenPeer.call(LinkMethods.hello, {
      'name': 'TokenPeer',
      'token': encodeKey(offer.token),
    });
    host.approvePending();
    final answer = await nearbyConfirm as Map;
    expect((answer['device'] as Map)['name'], 'Test Mac');
    expect(host.phones.single.name, 'Nearby');
    await tokenPeer.done;
    await nearby.close();
  });

  test('unauthenticated inbound connection closes after authTimeout', () async {
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      authTimeout: const Duration(milliseconds: 80),
    );
    await host.load();
    await host.setEnabled(true);
    final idle = await connect(LinkIdentity.generate());
    await idle.done.timeout(const Duration(seconds: 2));
    expect(host.phones, isEmpty);
  });

  test('newly paired phone preserves acks flag from hello', () async {
    final offer = (await host.beginPairing())!;
    final peer = await connect(phone);
    final updates = <Map<String, Object?>>[];
    final sub = peer.events.listen((event) {
      if (event.name == LinkEvents.session &&
          event.data is Map<String, Object?>) {
        updates.add(event.data! as Map<String, Object?>);
      }
    });
    addTearDown(sub.cancel);
    await peer.call(LinkMethods.hello, {
      'name': 'Ack iPhone',
      'token': encodeKey(offer.token),
      'ack': true,
    });
    await peer.call(LinkMethods.confirm);
    final state = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    final sessionId = state.sessions.first.id;
    await peer.call(LinkMethods.open, {'session': sessionId});
    await peer.call(LinkMethods.send, {'session': sessionId, 'text': 'hi'});
    await _until(() => updates.isNotEmpty);
    expect(updates.first['seq'], isA<int>());
    await peer.close();
  });

  test('QR token with invalid length is rejected and offer expires', () async {
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      offerLifetime: const Duration(milliseconds: 80),
    );
    await host.load();
    await host.beginPairing();
    final peer = await connect(phone);
    await expectLater(
      peer.call(LinkMethods.hello, {
        'name': 'ShortToken',
        'token': encodeKey(Uint8List(8)),
      }),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'badToken'),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 140));
    expect(host.offer, isNull);
    await peer.close();
  });

  test('loading pinnedRelays filters retired relay URLs', () async {
    host.dispose();
    platform.kept = {
      'relayMode': 'pinned',
      'pinnedRelays': [
        'https://relay-us1.baocode.dev',
        'https://relay-jp1.baocode.dev',
        'https://relay-hk1.baocode.dev',
      ],
    };
    host = LinkHost(workspace: workspace, platform: platform);
    await host.load();
    expect(host.relays, ['https://relay-hk1.baocode.dev']);
  });

  test(
    'phone-initiated unpair stops remote screen stream and revokes peer',
    () async {
      final screenHost = _RecordingScreenHost();
      host.dispose();
      host = LinkHost(
        workspace: workspace,
        platform: platform,
        screenHost: screenHost,
      );
      await host.load();
      final peer = await pair();
      final phoneId = deviceIdOf(phone.publicKey);
      await peer.call(LinkMethods.unpair);
      expect(screenHost.stoppedPeers, [phoneId]);
      expect(host.phones, isEmpty);
      await expectLater(
        peer.call(LinkMethods.state),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'unpaired'),
        ),
      );
      await expectLater(
        peer.openChannel(LinkMethods.screenStream),
        throwsA(anyOf(isA<LinkRemoteException>(), isA<LinkClosedException>())),
      );
      await peer.done;
    },
  );

  test('desktop unpair stops screen stream, rejects during drain, and emits '
      'unpaired before closing', () async {
    final screenHost = _RecordingScreenHost();
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      screenHost: screenHost,
    );
    await host.load();
    final peer = await pair();
    final phoneId = deviceIdOf(phone.publicKey);
    final told = peer.events.firstWhere((e) => e.name == LinkEvents.unpaired);
    host.unpair(host.phones.single);
    expect(screenHost.stoppedPeers, [phoneId]);
    await told;
    await peer.done;
  });

  test('away pauses state and session pushes until returning', () async {
    final peer = await pair();
    final events = <LinkEvent>[];
    final sub = peer.events.listen(events.add);
    addTearDown(sub.cancel);
    final state = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    final sessionId = state.sessions.first.id;
    await peer.call(LinkMethods.open, {'session': sessionId});
    events.clear();

    await peer.call(LinkMethods.away, {'away': true});
    await peer.call(LinkMethods.send, {'session': sessionId, 'text': 'quiet'});
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(
      events.where(
        (e) => e.name == LinkEvents.state || e.name == LinkEvents.session,
      ),
      isEmpty,
    );

    await peer.call(LinkMethods.away, {'away': false});
    await _until(
      () =>
          events.any((e) => e.name == LinkEvents.session) &&
          events.any((e) => e.name == LinkEvents.state),
    );
    await peer.close();
  });

  test('sensitive external paths are blocked by read and download', () async {
    host.dispose();
    host = LinkHost(
      workspace: workspace,
      platform: platform,
      filesOf: (project) => (
        files: _MemoryFiles({
          '/tmp/a.log': 'started',
          '/home/me/.ssh/id_ed25519': 'SECRET-SSH-KEY',
          '/Users/me/Library/Application Support/baocode/state/mobile.json':
              'SECRET-MOBILE-KEY',
        }),
        paths: p.posix,
      ),
    );
    await host.load();
    final peer = await pair();
    for (final blocked in [
      '/home/me/.ssh/id_ed25519',
      '/tmp/../home/me/.ssh/id_ed25519',
      '/Users/me/Library/Application Support/baocode/state/mobile.json',
    ]) {
      await expectLater(
        peer.call(LinkMethods.read, {
          'project': '~/code/baocode',
          'path': blocked,
        }),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
        ),
      );
      await expectLater(
        peer.call(LinkMethods.download, {
          'project': '~/code/baocode',
          'path': blocked,
        }),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
        ),
      );
    }
    final ok = await peer.call(LinkMethods.read, {
      'project': '~/code/baocode',
      'path': '/tmp/a.log',
    }) as Map;
    expect(ok['text'], 'started');
    await peer.close();
  });

  test('a phone away is pushed what its agents did, in its words', () async {
    final peer = await pair();
    final token = 'ab' * 32;
    await peer.call(LinkMethods.push, {
      'token': token,
      'needsInput': '在 {device} 上等你处理',
      'done': '在 {device} 上完成了',
    });
    // Kept with the phone.
    expect(host.phones.single.push?.token, token);
    expect(
      ((platform.kept['phones']! as List).single as Map)['push'],
      containsPair('token', token),
    );
    final state = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    final session = state.sessions.firstWhere(
      (s) => s.title == 'Sticky user message on scroll',
    );
    final thread = workspace.threads.firstWhere(
      (t) => t.title == session.title,
    );
    Future<void> turn(String text) async {
      await peer.call(LinkMethods.send, {'session': session.id, 'text': text});
      await _until(() => thread.shownStatus == ThreadStatus.running);
      // Done with it sooner than its script would be.
      await peer.call(LinkMethods.stop, {'session': session.id});
      await _until(() => thread.shownStatus != ThreadStatus.running);
    }

    // In front: the phone tells of it itself.
    await turn('one');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(platform.posted, isEmpty);

    // In the background: pushed, once.
    await peer.call(LinkMethods.away, {'away': true});
    await turn('two');
    await _until(() => platform.posted.isNotEmpty);
    final (url, body) = platform.posted.single;
    expect(url.toString(), 'https://push.baocode.dev/v1/push');
    final key = '${host.id}/${session.id}';
    expect(body, {
      'token': token,
      'id': notificationIdOf(key),
      'key': key,
      'title': 'Sticky user message on scroll',
      'body': '在 Test Mac 上完成了',
    });

    // Gone from the phone: forgotten, nothing more sent.
    platform.answer = (_, _) => (410, {'gone': true});
    await turn('three');
    await _until(() => host.phones.single.push == null);
    final sent = platform.posted.length;
    await turn('four');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(platform.posted, hasLength(sent));
  });

  test('a notification\'s number is the phone\'s', () {
    // FNV-1a of the key's UTF-8, 31 bits: as the phone counts it.
    expect(notificationIdOf(''), 0x811c9dc5 & 0x7fffffff);
    expect(notificationIdOf('a'), 0xe40c292c & 0x7fffffff);
    expect(notificationIdOf('bot:桌面/1'), notificationIdOf('bot:桌面/1'));
  });

  test('unpaired on the desktop, the phone is told and let go', () async {
    final peer = await pair();
    final told = peer.events.firstWhere((e) => e.name == LinkEvents.unpaired);
    host.unpair(host.phones.single);
    await told;
    await peer.done;
    expect(host.phones, isEmpty);
  });

  test('auto mode self-heals a wedged relay endpoint when probe succeeds, '
      'and skips rebind when relay is genuinely unreachable', () async {
    final probePlatform = _ProbeOverridePlatform();
    final autoHost = LinkHost(
      workspace: workspace,
      platform: probePlatform,
      relayHeal: const Duration(milliseconds: 30),
    );
    addTearDown(autoHost.dispose);
    await autoHost.load();
    await autoHost.setEnabled(true);
    expect(probePlatform.binds, 1);

    // Relay genuinely down: endpoint reports offline AND HTTP probe fails ->
    // do not churn/rebind the endpoint.
    probePlatform.network.relaysDown.addAll(defaultLinkRelays);
    probePlatform.probeResult = false;
    await probePlatform.node!.changed();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(probePlatform.probed, isNotEmpty);
    expect(probePlatform.binds, 1);

    // Relay is actually reachable via HTTP while the endpoint is wedged
    // offline -> rebind automatically and recover online state.
    probePlatform.probeResult = true;
    probePlatform.onBind = () => probePlatform.network.relaysDown.clear();
    await _until(
      () => probePlatform.binds == 2 && autoHost.info?.online == true,
    );
    expect(probePlatform.binds, 2);
    expect(autoHost.info?.online, isTrue);
  });

  test('portmap toggle persists, rebinds endpoint, and reloads', () async {
    await host.setEnabled(true);
    expect(host.portmap, isTrue);
    expect(platform.boundPortmap, isTrue);
    final binds = platform.binds;

    await host.setPortmap(false);
    expect(host.portmap, isFalse);
    expect(platform.boundPortmap, isFalse);
    expect(platform.binds, binds + 1);
    expect(platform.kept['portmap'], isFalse);

    // Persisted across reload.
    final again = LinkHost(workspace: workspace, platform: platform);
    addTearDown(again.dispose);
    await host.setEnabled(false);
    platform.kept['enabled'] = true;
    await again.load();
    expect(again.portmap, isFalse);
    expect(platform.boundPortmap, isFalse);
  });

  test('public address / DDNS configures externalAddrs for IPs and advertises domains', () async {
    await host.setEnabled(true);
    await host.setRelayMode(LinkRelayMode.direct);
    final bindsAfterDirect = platform.binds;

    // Invalid address rejected without change.
    expect(await host.setPublicAddress('https://home.example.com'), isFalse);
    expect(host.publicAddress, isNull);

    // Domain without explicit port uses current linkPort and does not rebind.
    expect(await host.setPublicAddress('Home.Example.COM'), isTrue);
    expect(host.publicAddress, 'home.example.com');
    expect(host.effectivePublicAddress, 'home.example.com:$defaultLinkPort');
    expect(host.directAddresses, contains('home.example.com:$defaultLinkPort'));
    expect(platform.boundExternalAddrs, isEmpty);
    expect(platform.binds, bindsAfterDirect);
    expect(platform.kept['publicAddress'], 'home.example.com');

    // Changing linkPort updates effective address for portless domain.
    expect(await host.setLinkPort(51000), isTrue);
    expect(host.effectivePublicAddress, 'home.example.com:51000');
    final offer = (await host.beginPairing())!;
    expect(offer.addrs, contains('home.example.com:51000'));

    // Literal IP passes externalAddrs to bind() and rebinds.
    final bindsBeforeIp = platform.binds;
    expect(await host.setPublicAddress('203.0.113.7:52000'), isTrue);
    expect(platform.boundExternalAddrs, ['203.0.113.7:52000']);
    expect(platform.binds, bindsBeforeIp + 1);
    expect(host.directAddresses, contains('203.0.113.7:52000'));

    // Clearing removes it and rebinds without externalAddrs.
    expect(await host.setPublicAddress(''), isTrue);
    expect(host.publicAddress, isNull);
    expect(platform.boundExternalAddrs, isEmpty);
    expect(platform.kept.containsKey('publicAddress'), isFalse);
  });

  test('tellAddrs reserves slots for manual and public addresses when many LAN interfaces exist', () async {
    await host.setEnabled(true);
    platform.node!.addrs = [
      for (var i = 1; i <= 10; i++) '172.18.0.$i:47100',
      '203.0.113.9:47100',
    ];
    await platform.node!.changed();
    expect(await host.setPublicAddress('10.home.ddns.net:47100'), isTrue);

    final offer = (await host.beginPairing())!;
    expect(offer.addrs, hasLength(8));
    expect(offer.addrs, contains('10.home.ddns.net:47100'));
    expect(offer.addrs, contains('203.0.113.9:47100'));
    // LAN addresses remain first.
    expect(isLanAddress(offer.addrs.first), isTrue);
  });

  test(
    'LinkMethods.ping is rejected before auth and replies after auth',
    () async {
      await host.setEnabled(true);
      final offer = (await host.beginPairing())!;
      final client = await connect(phone);
      addTearDown(client.close);

      // Unauthenticated peer cannot ping.
      await expectLater(
        client.call(LinkMethods.ping),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.unpaired,
          ),
        ),
      );

      // Pair the phone and verify ping succeeds with canonical payload.
      await client.call(LinkMethods.hello, {
        'name': 'iPhone',
        'system': 'iOS 26',
        'token': encodeKey(offer.token),
      });
      await client.call(LinkMethods.confirm);
      await _until(() => host.isConnected(phone.id));

      final reply = await client.call(LinkMethods.ping) as Map<String, Object?>;
      expect(reply['ok'], isTrue);
      expect(reply['ts'], isA<int>());
      final rtt = await client.ping();
      expect(rtt, isA<Duration>());
    },
  );

  test('holdOpen is only enabled after authentication completes', () async {
    final holdPlatform = _HoldOpenPlatform();
    final holdHost = LinkHost(
      workspace: workspace,
      platform: holdPlatform,
      pathSettle: const Duration(hours: 1),
    );
    addTearDown(holdHost.dispose);
    await holdHost.load();
    await holdHost.setEnabled(true);
    final offer = (await holdHost.beginPairing())!;

    // During nearby pairing request, holdOpen must remain untouched.
    final nearbyPhone = LinkIdentity.generate();
    final nearbyClient = await LinkPeer.connect(
      await holdPlatform.phone(nearbyPhone).connect(offer.address),
    );
    addTearDown(nearbyClient.close);
    await nearbyClient.call(LinkMethods.hello, {
      'name': 'Nearby',
      'system': 'iOS 26',
      'request': true,
    });
    expect(holdPlatform.holdOpenCalls, isEmpty);

    // Once approved and paired, holdOpen must be enabled.
    final confirmFuture = nearbyClient.call(LinkMethods.confirm);
    await _until(() => holdHost.pending != null);
    holdHost.approvePending();
    await confirmFuture;
    expect(holdPlatform.holdOpenCalls, [true]);

    // A returning paired phone gets holdOpen enabled after hello.
    holdPlatform.holdOpenCalls.clear();
    await nearbyClient.close();
    await _until(() => !holdHost.isConnected(nearbyPhone.id));
    final returningClient = await LinkPeer.connect(
      await holdPlatform.phone(nearbyPhone).connect(offer.address),
    );
    addTearDown(returningClient.close);
    await returningClient.call(LinkMethods.hello, {
      'name': 'Nearby',
      'system': 'iOS 26',
    });
    expect(holdPlatform.holdOpenCalls, [true]);
  });

  test('proxy change callback triggers gentle rebind, queues reentrant '
      'changes, and recovers from failed status', () async {
    final gate = Completer<void>();
    var failFirst = true;
    var blockSecond = false;
    var secondStarted = false;
    final proxyPlatform = _ProxyAwarePlatform(
      onBind: () async {
        if (failFirst) {
          failFirst = false;
          throw StateError('proxy unreachable');
        }
        if (blockSecond) {
          blockSecond = false;
          secondStarted = true;
          await gate.future;
        }
      },
    );
    final proxyHost = LinkHost(
      workspace: workspace,
      platform: proxyPlatform,
      pathSettle: const Duration(hours: 1),
    );
    addTearDown(proxyHost.dispose);
    await proxyHost.load();
    await proxyHost.setEnabled(true);
    expect(proxyHost.status, LinkHostStatus.failed);

    // Recover from failed status via proxy update.
    proxyPlatform.triggerProxyChange();
    await _until(() => proxyHost.status == LinkHostStatus.listening);

    // Trigger two overlapping proxy changes: the second must rerun after the
    // first completes instead of being dropped.
    final before = proxyPlatform.binds;
    blockSecond = true;
    proxyPlatform.triggerProxyChange();
    await _until(() => secondStarted);
    proxyPlatform.triggerProxyChange();
    gate.complete();
    await _until(() => proxyPlatform.binds == before + 2);
  });

  test('notifyNetworkChanged respects denied guard, routes multi-pinned relays '
      'to fallback, and reruns after in-flight heal probe', () async {
    // 1) Denied relay must not trigger heal probing.
    final deniedPlatform = _ProbeOverridePlatform();
    deniedPlatform.network.relaysDenying[defaultLinkRelays.first] = 'banned';
    final deniedHost = LinkHost(
      workspace: workspace,
      platform: deniedPlatform,
      relayHeal: const Duration(hours: 1),
    );
    addTearDown(deniedHost.dispose);
    await deniedHost.load();
    await deniedHost.setEnabled(true);
    await deniedHost.setPinnedRelays([defaultLinkRelays.first]);
    deniedPlatform.probed.clear();
    deniedHost.notifyNetworkChanged();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(deniedPlatform.probed, isEmpty);

    // 2) Multiple pinned relays must route to _fallBack (probing standby, not
    // the active relay).
    const r1 = 'https://relay-a.example.com';
    const r2 = 'https://relay-b.example.com';
    final multiPlatform = _ProbeOverridePlatform()..probeResult = false;
    multiPlatform.network.relaysDown.add(r1);
    final multiHost = LinkHost(
      workspace: workspace,
      platform: multiPlatform,
      relayFailover: const Duration(hours: 1),
      relayRecheck: const Duration(hours: 1),
    );
    addTearDown(multiHost.dispose);
    await multiHost.load();
    await multiHost.setEnabled(true);
    await multiHost.setPinnedRelays([r1, r2]);
    multiPlatform.probed.clear();
    multiHost.notifyNetworkChanged();
    await _until(() => multiPlatform.probed.contains(r2));
    expect(multiPlatform.probed, isNot(contains(r1)));

    // 3) Wake arriving mid-probe must trigger a fresh probe after the stale
    // probe returns.
    final firstProbe = Completer<bool>();
    var calls = 0;
    final stalePlatform = _GatedProbePlatform(
      probe: (url) {
        calls++;
        if (calls == 1) return firstProbe.future;
        return Future.value(false);
      },
    );
    stalePlatform.network.relaysDown.add(defaultLinkRelays.first);
    final staleHost = LinkHost(
      workspace: workspace,
      platform: stalePlatform,
      relayHeal: const Duration(hours: 1),
    );
    addTearDown(staleHost.dispose);
    await staleHost.load();
    await staleHost.setEnabled(true);
    await staleHost.setPinnedRelays([defaultLinkRelays.first]);
    staleHost.notifyNetworkChanged();
    expect(calls, 1, reason: 'first probe should start immediately');
    staleHost.notifyNetworkChanged();
    firstProbe.complete(false);
    await _until(() => calls >= 2);
  });

  test(
    'clock jump triggers networkChanged and immediate offline probe',
    () async {
      var now = DateTime(2026, 1, 1, 12);
      final wakePlatform = _ProbeOverridePlatform();
      wakePlatform.network.relaysDown.add(defaultLinkRelays.first);
      final wakeHost = LinkHost(
        workspace: workspace,
        platform: wakePlatform,
        relayHeal: const Duration(hours: 1),
        wakeCheckInterval: const Duration(milliseconds: 20),
        wakeJumpThreshold: const Duration(seconds: 45),
        clock: () => now,
      );
      addTearDown(wakeHost.dispose);
      await wakeHost.load();
      await wakeHost.setEnabled(true);
      await wakeHost.setPinnedRelays([defaultLinkRelays.first]);
      expect(wakePlatform.node!.networkChanges, 0);

      // Simulate a 2-minute system sleep jump.
      now = now.add(const Duration(minutes: 2));
      await _until(() => wakePlatform.node!.networkChanges >= 1);
      await _until(() => wakePlatform.probed.isNotEmpty);
    },
  );

  test('save failure records a structured link event', () async {
    final logDir = await Directory.systemTemp.createTemp('link_event_test');
    addTearDown(() => logDir.delete(recursive: true));
    final previous = EventLog.current;
    final log = EventLog(logDir.path);
    EventLog.current = log;
    addTearDown(() {
      EventLog.current = previous;
      log.close();
    });

    final failingPlatform = _FailingWritePlatform();
    final failingHost = LinkHost(
      workspace: workspace,
      platform: failingPlatform,
    );
    addTearDown(failingHost.dispose);
    await failingHost.load();
    log.flush();

    final events = await File(log.path).readAsString();
    expect(events, contains('[link] save mobile.json failed:'));
    expect(events, contains('disk full'));
  });
}

class _ProbeOverridePlatform extends FakeLinkPlatform {
  bool probeResult = true;
  void Function()? onBind;

  @override
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  }) {
    onBind?.call();
    return super.bind(
      identity,
      relays: relays,
      port: port,
      strictPort: strictPort,
      portmap: portmap,
      externalAddrs: externalAddrs,
    );
  }

  @override
  Future<bool> probeRelay(String url) async {
    probed.add(url);
    return probeResult;
  }
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

/// Files kept in memory, by absolute path; null for a binary one.
class _MemoryFiles implements IdeFileService {
  _MemoryFiles(this.files);

  final Map<String, String?> files;

  @override
  Future<List<IdeFile>> list(String directory) async {
    final entries = <String, bool>{};
    for (final path in files.keys) {
      if (!p.posix.isWithin(directory, path)) continue;
      final rest = p.posix.relative(path, from: directory).split('/');
      entries[rest.first] = rest.length > 1;
    }
    return [
      for (final MapEntry(key: name, value: directory_) in entries.entries)
        IdeFile(p.posix.join(directory, name), name, isDirectory: directory_),
    ];
  }

  @override
  Future<String> read(String path, {bool force = false}) async {
    if (!files.containsKey(path)) throw IdeFileNotFoundException(path);
    return files[path] ?? (throw IdeBinaryFileException(path));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _RecordingScreenHost extends ScreenHostService {
  final List<String> stoppedPeers = [];

  @override
  Future<void> stopForPeer(String peerId) async {
    stoppedPeers.add(peerId);
  }
}

/// Workspaces' folders under /data/workspaces, nothing written.
class _WorkspaceDirectories extends ProjectWorkspaceDirectories {
  @override
  String? get root => '/data/workspaces';

  @override
  void write(ProjectWorkspace workspace) {}
}

class _ProxyAwarePlatform extends FakeLinkPlatform implements LinkProxyUpdates {
  _ProxyAwarePlatform({this.onBind});

  final Future<void> Function()? onBind;
  void Function()? _onProxyChanged;

  @override
  set onProxyChanged(void Function()? callback) => _onProxyChanged = callback;

  void triggerProxyChange() => _onProxyChanged?.call();

  @override
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  }) async {
    await onBind?.call();
    return super.bind(
      identity,
      relays: relays,
      port: port,
      strictPort: strictPort,
      portmap: portmap,
      externalAddrs: externalAddrs,
    );
  }
}

class _GatedProbePlatform extends FakeLinkPlatform {
  _GatedProbePlatform({required this.probe});

  final Future<bool> Function(String url) probe;

  @override
  Future<bool> probeRelay(String url) {
    probed.add(url);
    return probe(url);
  }
}

class _FailingWritePlatform extends FakeLinkPlatform {
  @override
  Future<void> write(Map<String, Object?> json) async {
    throw const FileSystemException('disk full');
  }
}

class _HoldOpenPlatform extends FakeLinkPlatform {
  final List<bool> holdOpenCalls = [];

  @override
  Future<LinkNode> bind(
    LinkIdentity identity, {
    required List<String> relays,
    required int port,
    bool strictPort = false,
    bool portmap = true,
    List<String> externalAddrs = const [],
  }) async {
    final inner = await super.bind(
      identity,
      relays: relays,
      port: port,
      strictPort: strictPort,
      portmap: portmap,
      externalAddrs: externalAddrs,
    );
    return _HoldOpenNode(inner, holdOpenCalls);
  }
}

class _HoldOpenNode implements LinkNode {
  _HoldOpenNode(this._inner, this.calls);

  final LinkNode _inner;
  final List<bool> calls;

  @override
  String get id => _inner.id;

  @override
  late final Stream<LinkConnection> incoming = _inner.incoming.map(
    (conn) => _HoldOpenConnection(conn, calls),
  );

  @override
  Future<LinkConnection> connect(
    LinkAddress address, {
    Duration timeout = const Duration(seconds: 15),
  }) => _inner.connect(address, timeout: timeout);

  @override
  Future<LinkNodeInfo> info() => _inner.info();

  @override
  Stream<LinkNodeInfo> get changes => _inner.changes;

  @override
  void networkChanged() => _inner.networkChanged();

  @override
  Future<void> close() => _inner.close();
}

class _HoldOpenConnection implements LinkConnection, LinkConnectionHoldOpen {
  _HoldOpenConnection(this._inner, this.calls);

  final LinkConnection _inner;
  final List<bool> calls;

  @override
  void setHoldOpen(bool enabled) => calls.add(enabled);

  @override
  String get remote => _inner.remote;

  @override
  Future<LinkStream> open() => _inner.open();

  @override
  Stream<LinkStream> get incoming => _inner.incoming;

  @override
  Future<String> get closed => _inner.closed;

  @override
  bool get isClosed => _inner.isClosed;

  @override
  Future<LinkPath> path() => _inner.path();

  @override
  Stream<LinkPath> get paths => _inner.paths;

  @override
  void close([int code = 0]) => _inner.close(code);
}
