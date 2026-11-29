import 'dart:convert';

import 'package:bao_link/bao_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a desktop\'s advert reads back, and others are left out', () {
    final key = LinkIdentity.generate().publicKey;
    final advert = LinkAdvert(
      name: 'Mac',
      key: key,
      port: 47100,
      pairing: true,
    );
    final found = LinkAdvert.parse(
      name: 'Mac',
      port: 47100,
      attributes: advert.attributes,
      addresses: ['fe80::1', '2408:8207::5', '192.168.1.5', 'fe80::2%en0'],
    )!;
    expect(found.id, advert.id);
    expect(found.pairing, isTrue);
    expect(found.sameAs(advert), isTrue);
    // IPv4 first; not link-local.
    expect(found.addrs, ['192.168.1.5:47100', '[2408:8207::5]:47100']);
    expect(
      LinkAdvert.parse(name: 'x', port: 1, attributes: {'v': '2', 'k': ''}),
      isNull,
    );
    expect(
      LinkAdvert.parse(name: 'x', port: 1, attributes: {'v': '1', 'k': 'abc'}),
      isNull,
    );
  });

  test('a session update tells of earlier items only when it is asked', () {
    const plain = LinkSessionUpdate(
      session: 's',
      start: 0,
      items: [],
      count: 0,
    );
    expect(plain.toJson().containsKey('earlier'), isFalse);
    expect(LinkSessionUpdate.fromJson(plain.toJson()).earlier, isNull);
    for (final earlier in [true, false]) {
      final update = LinkSessionUpdate(
        session: 's',
        start: 0,
        items: const [],
        count: 0,
        earlier: earlier,
      );
      expect(update.toJson()['earlier'], earlier);
      expect(LinkSessionUpdate.fromJson(update.toJson()).earlier, earlier);
    }
  });

  test('a session update carries how full the context is, when told', () {
    const plain = LinkSessionUpdate(
      session: 's',
      start: 0,
      items: [],
      count: 0,
    );
    expect(plain.toJson().containsKey('context'), isFalse);
    const context = {
      'window': 200000,
      'used': 52000,
      'parts': [
        {'part': 'messages', 'tokens': 40000},
      ],
      'compactAt': 167000,
    };
    const update = LinkSessionUpdate(
      session: 's',
      start: 0,
      items: [],
      count: 0,
      context: context,
    );
    expect(LinkSessionUpdate.fromJson(update.toJson()).context, context);
  });

  test('a bot\'s picture is told from an emoji by its file\'s name', () {
    expect(isAvatarImage('avatar-0a1b2c3d4e5f.jpg'), isTrue);
    expect(isAvatarImage('avatar-0a1b2c3d4e5f.PNG'), isFalse);
    expect(isAvatarImage('🌸'), isFalse);
    expect(isAvatarImage('../x.png'), isFalse);
    expect(isAvatarImage(null), isFalse);
    expect(
      const LinkBot(
        id: 'b',
        name: 'Mia',
        avatar: 'avatar-1.webp',
      ).hasAvatarImage,
      isTrue,
    );
  });

  test('the stickers the app comes with, each once', () {
    final ids = [for (final sticker in builtInStickers) sticker.id];
    expect(ids.toSet(), hasLength(ids.length));
    expect(builtInSticker('happy')?.zh, '开心');
    expect(builtInSticker('nope'), isNull);
  });

  test('the bots go to the phone, and back as they were', () {
    final state = LinkState.fromJson(
      jsonDecode(
        jsonEncode(
          LinkState(
            device: const DeviceInfo(name: 'mac', kind: 'mac', system: 'macos'),
            bots: [
              LinkBot(
                id: 'assistant',
                name: 'Bao',
                assistant: true,
                abilities: BotAbility.values.toSet(),
                session: 's-1',
                status: BotStatus.typing,
                unread: 2,
                last: 'Done.',
                updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
                notices: const [
                  LinkBotNotice(
                    id: 7,
                    kind: 'failed',
                    chat: 'c-1',
                    title: 'Fix the build',
                    project: 'monad',
                    detail: 'exit 1',
                  ),
                ],
              ),
              const LinkBot(
                id: 'b1',
                name: 'Mia',
                avatar: '🌸',
                gender: 'female',
                signature: 'Tea first.',
                identity: 'kind',
                style: 'short',
                proactive: BotProactive(perDay: 0),
                model: 'Opus',
              ),
            ],
          ).toJson(),
        ),
      ) as Map<String, Object?>,
    );
    final [bao, mia] = state.bots;
    expect(bao.assistant, isTrue);
    expect(bao.abilities, BotAbility.values.toSet());
    expect(
      (bao.session, bao.status, bao.unread, bao.last),
      ('s-1', BotStatus.typing, 2, 'Done.'),
    );
    expect(bao.updatedAt, DateTime.fromMillisecondsSinceEpoch(1000));
    expect(mia.abilities, isEmpty);
    expect((mia.avatar, mia.identity), ('🌸', 'kind'));
    expect(
      (mia.gender, mia.signature, mia.style, mia.model),
      ('female', 'Tea first.', 'short', 'Opus'),
    );
    expect(
      (bao.gender, bao.signature, bao.style, bao.model),
      ('', '', '', null),
    );
    expect(mia.proactive, const BotProactive(perDay: 0));
    final notice = bao.notices.single;
    expect(
      (notice.id, notice.kind, notice.chat, notice.title, notice.project),
      (7, 'failed', 'c-1', 'Fix the build', 'monad'),
    );
    expect(notice.detail, 'exit 1');
    expect(mia.notices, isEmpty);
    // None, from a desktop before them.
    expect(
      LinkState.fromJson(const {'device': <String, Object?>{}}).bots,
      isEmpty,
    );
  });

  test('quiet hours may span midnight, or be none', () {
    const night = BotProactive(quietFrom: 23 * 60, quietTo: 8 * 60);
    expect(night.isQuiet(23 * 60 + 30), isTrue);
    expect(night.isQuiet(7 * 60), isTrue);
    expect(night.isQuiet(12 * 60), isFalse);
    const lunch = BotProactive(quietFrom: 12 * 60, quietTo: 13 * 60);
    expect(lunch.isQuiet(12 * 60 + 30), isTrue);
    expect(lunch.isQuiet(13 * 60), isFalse);
    expect(const BotProactive(quietFrom: 0, quietTo: 0).isQuiet(0), isFalse);
  });

  test('screen capability goes through JSON and stays backward compatible', () {
    expect(LinkMethods.screenStream, 'screenStream');
    expect(LinkMethods.screenStatus, 'screenStatus');
    expect(LinkMethods.screenClipboardRead, 'screenClipboardRead');
    expect(LinkMethods.screenClipboardWrite, 'screenClipboardWrite');

    const device = DeviceInfo(name: 'mac', kind: 'mac', system: 'macOS');
    const plain = LinkState(device: device);
    expect(plain.toJson().containsKey('screen'), isFalse);
    expect(LinkState.fromJson(plain.toJson()).screen, isNull);

    const capability = LinkScreenCapability(
      enabled: true,
      canControl: true,
      permissionScreen: true,
      permissionInput: false,
      viewing: true,
    );
    const withScreen = LinkState(device: device, screen: capability);
    final json =
        jsonDecode(jsonEncode(withScreen.toJson())) as Map<String, Object?>;
    expect(json.containsKey('screen'), isTrue);
    final parsed = LinkState.fromJson(json);
    expect(parsed.screen, capability);
    expect(parsed.screen.hashCode, capability.hashCode);
    expect(
      capability.copyWith(viewing: false),
      const LinkScreenCapability(
        enabled: true,
        canControl: true,
        permissionScreen: true,
        permissionInput: false,
        viewing: false,
      ),
    );
    expect(
      LinkScreenCapability.fromJson(const {}),
      const LinkScreenCapability(),
    );
  });

  test(
    'isLanAddress validates IPv4 octets and does not misclassify domains',
    () {
      expect(isLanAddress('10.0.0.1:47100'), isTrue);
      expect(isLanAddress('192.168.1.5:47100'), isTrue);
      expect(isLanAddress('172.16.0.2:47100'), isTrue);
      expect(isLanAddress('100.64.0.1:47100'), isTrue);
      expect(isLanAddress('127.0.0.1:47100'), isTrue);
      expect(isLanAddress('[::1]:47100'), isTrue);
      expect(isLanAddress('[fd12::1]:47100'), isTrue);
      expect(isLanAddress('[fe80::1]:47100'), isTrue);

      expect(isLanAddress('203.0.113.7:47100'), isFalse);
      expect(isLanAddress('[2001:db8::7]:47100'), isFalse);
      expect(isLanAddress('10.home.ddns.net:47100'), isFalse);
      expect(isLanAddress('192.168.foo.bar:47100'), isFalse);
      expect(isLanAddress('10.300.0.1:47100'), isFalse);
      expect(isLanAddress('[::1'), isFalse);
    },
  );

  test(
    'PublicAddress parses IPv4, IPv6, and domain names with optional ports',
    () {
      final v4 = PublicAddress.parse('203.0.113.7')!;
      expect(
        (v4.host, v4.port, v4.isIp, v4.isIpv6),
        ('203.0.113.7', null, true, false),
      );
      expect(v4.withDefaultPort(47100), '203.0.113.7:47100');
      expect(v4.toString(), '203.0.113.7');

      final v4Port = PublicAddress.parse('203.0.113.7:51000')!;
      expect(
        (v4Port.host, v4Port.port, v4Port.isIp),
        ('203.0.113.7', 51000, true),
      );
      expect(v4Port.withDefaultPort(47100), '203.0.113.7:51000');

      final v6Bare = PublicAddress.parse('2001:DB8::7')!;
      expect(
        (v6Bare.host, v6Bare.port, v6Bare.isIp, v6Bare.isIpv6),
        ('2001:db8::7', null, true, true),
      );
      expect(v6Bare.withDefaultPort(47100), '[2001:db8::7]:47100');

      final v6Port = PublicAddress.parse('[2001:DB8::7]:443')!;
      expect(
        (v6Port.host, v6Port.port, v6Port.isIp, v6Port.isIpv6),
        ('2001:db8::7', 443, true, true),
      );
      expect(v6Port.toString(), '[2001:db8::7]:443');

      final domain = PublicAddress.parse('Home.Example.COM.')!;
      expect(
        (domain.host, domain.port, domain.isIp),
        ('home.example.com', null, false),
      );
      expect(domain.withDefaultPort(47100), 'home.example.com:47100');

      final domainPort = PublicAddress.parse('10.home.ddns.net:65535')!;
      expect(
        (domainPort.host, domainPort.port, domainPort.isIp),
        ('10.home.ddns.net', 65535, false),
      );
      expect(PublicAddress.parse('localhost:1')!.host, 'localhost');

      for (final bad in const [
        '',
        '   ',
        'https://home.example.com',
        'home.example.com/path',
        'home.example.com:0',
        'home.example.com:65536',
        'home.example.com:abc',
        '1.2.3.999:47100',
        '12345',
        'foo.123:47100',
        '-bad.example.com',
        '[2001:db8::7]:0',
        '[fe80::1%en0]:47100',
        '2001:db8::7:47100:extra',
      ]) {
        expect(
          PublicAddress.parse(bad),
          isNull,
          reason: 'should reject "$bad"',
        );
      }
    },
  );
}
