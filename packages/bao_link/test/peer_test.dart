import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts the streams its connection opens.
class _Counting implements LinkConnection {
  _Counting(this._inner);

  final LinkConnection _inner;
  int opened = 0;

  @override
  String get remote => _inner.remote;

  @override
  Future<LinkStream> open() {
    opened++;
    return _inner.open();
  }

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

void main() {
  Future<(LinkPeer, LinkPeer, _Counting)> pair({
    LinkRequestHandler? onRequest,
    LinkChannelHandler? onChannel,
    LinkSessionMirror? mirror,
  }) async {
    final (phoneEnd, desktopEnd) = MemoryLinkConnection.pair(
      a: 'phone',
      b: 'desktop',
    );
    final counting = _Counting(phoneEnd);
    final accepting = LinkPeer.accept(
      desktopEnd,
      onRequest: onRequest,
      onChannel: onChannel,
    );
    final phone = await LinkPeer.connect(counting, mirror: mirror);
    // The desktop sees the control stream once something is on it.
    unawaited(phone.call('ping').catchError((Object _) => null));
    final desktop = await accepting;
    return (phone, desktop, counting);
  }

  test('requests are answered, errors and events carried', () async {
    final (phone, desktop, _) = await pair(
      onRequest: (method, params) => switch (method) {
        'echo' => params['x'],
        'ping' => 'pong',
        _ => throw const LinkRemoteException('notFound', 'nope'),
      },
    );
    expect(phone.remote, 'desktop');
    expect(desktop.remote, 'phone');
    expect(await phone.call('echo', {'x': 42}), 42);
    await expectLater(
      phone.call('other'),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'notFound'),
      ),
    );
    final event = phone.events.first;
    desktop.emit('state', {'a': 1});
    expect((await event).data, {'a': 1});
  });

  test('a large request goes on a stream of its own', () async {
    final big = 'x' * (2 << 20);
    final (phone, _, counting) = await pair(
      onRequest: (method, params) => switch (method) {
        LinkMethods.read => {'text': big},
        LinkMethods.files => throw const LinkRemoteException('notFound', 'no'),
        _ => 'ok',
      },
    );
    expect(counting.opened, 1);
    final read = await phone.call(LinkMethods.read, {'path': 'a'});
    expect((read! as Map)['text'], big);
    expect(counting.opened, 2);
    await expectLater(
      phone.call(LinkMethods.files),
      throwsA(isA<LinkRemoteException>()),
    );
    expect(counting.opened, 3);
    // The control stream still answers.
    expect(await phone.call('state'), 'ok');
  });

  group('pieces', () {
    Uint8List bytesOf(int length) =>
        Uint8List.fromList([for (var i = 0; i < length; i++) i % 251]);

    Future<Uint8List> gather(Stream<Uint8List> pieces) async {
      final all = BytesBuilder(copy: false);
      await pieces.forEach(all.add);
      return all.takeBytes();
    }

    test('an answer of any size comes in pieces', () async {
      final file = bytesOf(LinkLimits.piece * 2 + 10);
      final (phone, _, counting) = await pair(
        onRequest: (method, params) => switch (method) {
          // One piece too large for a message: sent in parts.
          LinkMethods.download when params['pieces'] == true => LinkPieces(
            file.length,
            Stream.value(file),
          ),
          LinkMethods.download => {'tooLarge': true},
          _ => 'ok',
        },
      );
      final answer = await phone.fetch(LinkMethods.download, {'pieces': true});
      expect(answer, isA<LinkPieces>());
      final pieces = answer! as LinkPieces;
      expect(pieces.size, file.length);
      final parts = await pieces.bytes.toList();
      expect(parts, hasLength(3));
      expect(parts.every((p) => p.length <= LinkLimits.piece), isTrue);
      expect(
        Uint8List.fromList([for (final p in parts) ...p]),
        orderedEquals(file),
      );
      expect(counting.opened, 2);
      // An answer not in pieces (a desktop before them), as it is.
      expect(await phone.fetch(LinkMethods.download), {'tooLarge': true});
      expect(await phone.call('state'), 'ok');
    });

    test('pieces carry optional resume offset and totalSize', () async {
      final file = bytesOf(100);
      final (phone, _, _) = await pair(
        onRequest: (method, params) {
          final offset = (params['offset'] as num?)?.toInt() ?? 0;
          final tail = Uint8List.sublistView(file, offset);
          return LinkPieces(
            tail.length,
            tail.isEmpty ? const Stream.empty() : Stream.value(tail),
            offset: offset,
            totalSize: file.length,
          );
        },
      );

      final resumed = await phone.fetch(LinkMethods.download, {
        'pieces': true,
        'offset': 40,
      }) as LinkPieces;
      expect(resumed.offset, 40);
      expect(resumed.totalSize, 100);
      expect(resumed.size, 60);
      expect(await gather(resumed.bytes), orderedEquals(file.sublist(40)));

      final complete = await phone.fetch(LinkMethods.download, {
        'pieces': true,
        'offset': 100,
      }) as LinkPieces;
      expect(complete.offset, 100);
      expect(complete.totalSize, 100);
      expect(complete.size, 0);
      expect(await gather(complete.bytes), isEmpty);
    });

    test('fewer pieces than said is an error', () async {
      final (phone, _, _) = await pair(
        onRequest: (method, params) => LinkPieces(10, Stream.value(bytesOf(4))),
      );
      final pieces = await phone.fetch(LinkMethods.download) as LinkPieces;
      await expectLater(gather(pieces.bytes), throwsA(anything));
    });

    test('a request comes with pieces', () async {
      final file = bytesOf(LinkLimits.piece + 5);
      Uint8List? got;
      final (phone, _, _) = await pair(
        onRequest: (method, params) async {
          final pieces = LinkPeer.piecesOf(params);
          if (pieces == null) return 'none';
          got = await gather(pieces.bytes);
          return {'path': params['name'], 'size': pieces.size};
        },
      );
      final answer = await phone.callWithPieces(
        LinkMethods.uploadPieces,
        {'name': 'a.bin'},
        file.length,
        Stream.fromIterable([
          Uint8List.sublistView(file, 0, 3),
          Uint8List.sublistView(file, 3),
        ]),
      );
      expect(answer, {'path': 'a.bin', 'size': file.length});
      expect(got, orderedEquals(file));
      // None sent with a plain request, whatever its params say.
      expect(await phone.fetch(LinkMethods.upload, {r'$pieces': 'x'}), 'none');
    });

    test('a request with pieces turned down stops sending', () async {
      final (phone, _, _) = await pair(
        onRequest: (method, params) =>
            throw const LinkRemoteException('unknown', 'No such request'),
      );
      var asked = 0;
      Stream<Uint8List> endless() async* {
        while (true) {
          asked++;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          yield bytesOf(1000);
        }
      }

      await expectLater(
        phone.callWithPieces(
          LinkMethods.uploadPieces,
          const {},
          1 << 30,
          endless(),
        ),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'unknown'),
        ),
      );
      expect(asked, lessThan(1000));
    });
  });

  test('the end of the connection fails what waits on it', () async {
    final never = Completer<Object?>();
    final (phone, desktop, _) = await pair(
      onRequest: (method, params) => method == 'ping' ? 'pong' : never.future,
    );
    final waiting = expectLater(
      phone.call('slow'),
      throwsA(isA<LinkClosedException>()),
    );
    final bulk = expectLater(
      phone.call(LinkMethods.image),
      throwsA(isA<LinkClosedException>()),
    );
    await Future<void>.delayed(Duration.zero);
    await desktop.close();
    await phone.done;
    await waiting;
    await bulk;
    expect(phone.isClosed, isTrue);
  });

  test('a desktop with no control stream from the phone gives up', () async {
    final (_, desktopEnd) = MemoryLinkConnection.pair();
    await expectLater(
      LinkPeer.accept(desktopEnd, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    expect(desktopEnd.isClosed, isTrue);
  });

  group('session updates', () {
    Map<String, Object?> message(String text, {String id = 'm'}) => {
      'type': 'assistant',
      'id': id,
      'blocks': [
        {'kind': 'text', 'text': text},
      ],
    };

    LinkSessionUpdate update(
      int start,
      List<Object?> items,
      int count, {
      bool live = true,
      List<Map<String, Object?>> changes = const [],
      bool? earlier,
      Map<String, Object?>? context,
    }) => LinkSessionUpdate(
      session: 's',
      start: start,
      items: items,
      count: count,
      live: live,
      changes: changes,
      earlier: earlier,
      context: context,
    );

    test('a message streaming in goes as what is added', () async {
      final slimmer = LinkSessionSlimmer();
      final mirror = LinkSessionMirror();
      final first = slimmer.encode(
        update(0, [message('hi'), message('Hel', id: 'r')], 2),
        full: true,
      );
      mirror.opened(first);

      final wire = slimmer.encode(
        update(1, [message('Hello', id: 'r')], 2),
        before: message('Hel', id: 'r'),
      );
      expect(wire['items'], isEmpty);
      expect(wire['append'], {
        'index': 1,
        'path': ['blocks', 0, 'text'],
        'text': 'lo',
      });
      // Nothing else changed: not sent again.
      expect(wire.containsKey('changes'), isFalse);
      expect(wire.containsKey('live'), isFalse);

      final whole = LinkSessionUpdate.fromJson(mirror.apply(wire)!);
      expect(whole.start, 1);
      expect(whole.count, 2);
      expect(whole.items, [message('Hello', id: 'r')]);
      expect(whole.live, isTrue);
    });

    test('the line after a message streaming in still goes whole', () {
      final slimmer = LinkSessionSlimmer();
      final mirror = LinkSessionMirror()
        ..opened(
          slimmer.encode(
            update(0, [message('Hel', id: 'r'), message('…', id: 'l')], 2),
            full: true,
          ),
        );
      final wire = slimmer.encode(
        update(0, [message('Hello', id: 'r'), message('… 2', id: 'l')], 2),
        before: message('Hel', id: 'r'),
      );
      expect(wire['start'], 1);
      expect(wire['items'], [message('… 2', id: 'l')]);
      expect((wire['append']! as Map)['index'], 0);
      final whole = LinkSessionUpdate.fromJson(mirror.apply(wire)!);
      expect(whole.start, 0);
      expect(whole.items, [message('Hello', id: 'r'), message('… 2', id: 'l')]);
    });

    test('what is not text added goes whole, and the rest when it changes', () {
      final slimmer = LinkSessionSlimmer();
      final mirror = LinkSessionMirror()
        ..opened(slimmer.encode(update(0, [message('a')], 1), full: true));

      final changes = [
        {'path': 'a.dart', 'added': 1, 'removed': 0},
      ];
      final wire = slimmer.encode(
        update(1, [message('b', id: 'n')], 2, changes: changes),
      );
      expect(wire['partial'], isTrue);
      expect(wire['changes'], changes);
      final whole = LinkSessionUpdate.fromJson(mirror.apply(wire)!);
      expect(whole.start, 1);
      expect(whole.items, [message('b', id: 'n')]);
      expect(whole.changes, changes);

      // The turn ends: live goes, the changes stay as they were.
      final ended = slimmer.encode(
        update(2, const [], 2, live: false, changes: changes),
      );
      expect(ended.keys, containsAll(['live']));
      expect(ended.containsKey('changes'), isFalse);
      final after = LinkSessionUpdate.fromJson(mirror.apply(ended)!);
      expect(after.live, isFalse);
      expect(after.changes, changes);
      expect(after.items, isEmpty);
    });

    test('something gone is told as null', () {
      final slimmer = LinkSessionSlimmer();
      final mirror = LinkSessionMirror()
        ..opened(
          slimmer.encode(update(0, const [], 0, earlier: true), full: true),
        );
      final wire = slimmer.encode(update(0, const [], 0));
      expect(wire.containsKey('earlier'), isTrue);
      expect(wire['earlier'], isNull);
      expect(LinkSessionUpdate.fromJson(mirror.apply(wire)!).earlier, isNull);
    });

    test('how full the context is stays, and goes when it changes', () {
      final slimmer = LinkSessionSlimmer();
      const half = {'window': 200000, 'used': 100000};
      final mirror = LinkSessionMirror()
        ..opened(
          slimmer.encode(
            update(0, [message('a')], 1, context: half),
            full: true,
          ),
        );

      // A message streaming in: the context as it was, not sent again.
      final wire = slimmer.encode(
        update(0, [message('ab')], 1, context: half),
        before: message('a'),
      );
      expect(wire.containsKey('context'), isFalse);
      expect(LinkSessionUpdate.fromJson(mirror.apply(wire)!).context, half);

      const more = {'window': 200000, 'used': 150000};
      final grown = slimmer.encode(update(1, const [], 1, context: more));
      expect(grown['context'], more);
      expect(LinkSessionUpdate.fromJson(mirror.apply(grown)!).context, more);
    });

    test('earlier items move what follows along', () {
      final slimmer = LinkSessionSlimmer();
      final mirror = LinkSessionMirror()
        ..opened(slimmer.encode(update(0, [message('c')], 1), full: true))
        ..earlier('s', [message('a', id: 'x'), message('b', id: 'y')]);
      final wire = slimmer.encode(
        update(2, [message('cd')], 3),
        before: message('c'),
      );
      final whole = LinkSessionUpdate.fromJson(mirror.apply(wire)!);
      expect(whole.start, 2);
      expect(whole.items, [message('cd')]);
    });

    test('opened again, only what changed comes; made whole', () async {
      final mirror = LinkSessionMirror();
      final asked = <Object?>[];
      var answer = <String, Object?>{};
      final (phone, _, _) = await pair(
        mirror: mirror,
        onRequest: (method, params) {
          if (method == LinkMethods.open) asked.add(params['have']);
          return method == LinkMethods.open ? answer : null;
        },
      );
      final events = <LinkEvent>[];
      phone.events.listen(events.add);

      answer = {
        'session': 's',
        'start': 0,
        'count': 3,
        'items': ['a', 'b', 'c'],
      };
      await phone.call(LinkMethods.open, {'session': 's'});
      await phone.call(LinkMethods.close, {'session': 's'});
      // The phone has a, b, c: c changed since, d came.
      answer = {
        'session': 's',
        'start': 2,
        'count': 4,
        'items': ['C', 'd'],
      };
      await phone.call(LinkMethods.open, {'session': 's'});
      expect(asked, [
        null,
        [
          for (final item in ['a', 'b', 'c']) linkDigest(item),
        ],
      ]);
      final whole = events.last;
      expect(whole.name, LinkEvents.session);
      expect(whole.data, containsPair('start', 0));
      expect(whole.data, containsPair('items', ['a', 'b', 'C', 'd']));

      // One that does not fit what was offered: read again, whole.
      answer = {
        'session': 's',
        'start': 9,
        'count': 10,
        'items': ['z'],
      };
      await phone.call(LinkMethods.open, {'session': 's'});
      expect(events.last.name, LinkEvents.resync);
      answer = {
        'session': 's',
        'start': 0,
        'count': 1,
        'items': ['z'],
      };
      await phone.call(LinkMethods.open, {'session': 's'});
      expect(asked.last, isNull);

      // What the app kept from before is offered too.
      mirror.keep('t', ['x']);
      answer = {'session': 't', 'start': 1, 'count': 1, 'items': const []};
      await phone.call(LinkMethods.open, {'session': 't'});
      expect(asked.last, [linkDigest('x')]);
      expect(events.last.data, containsPair('items', ['x']));
    });

    test('the same JSON, the same digest', () {
      final digest = linkDigest({'kind': 'user', 'text': '你好', 'n': 1.5});
      expect(digest, hasLength(16));
      expect(linkDigest({'kind': 'user', 'text': '你好', 'n': 1.5}), digest);
      expect(
        linkDigest({'kind': 'user', 'text': '你好!', 'n': 1.5}),
        isNot(digest),
      );
    });

    test('an update that does not fit asks for the session again', () {
      final mirror = LinkSessionMirror();
      // Not opened: only a whole one from the start will do.
      expect(
        mirror.apply({
          'session': 's',
          'start': 1,
          'count': 2,
          'items': const [],
          'partial': true,
        }),
        isNull,
      );
      mirror.opened({
        'session': 's',
        'start': 0,
        'count': 1,
        'items': ['a'],
      });
      // Past what it has.
      expect(
        mirror.apply({
          'session': 's',
          'start': 3,
          'count': 4,
          'items': ['d'],
          'partial': true,
        }),
        isNull,
      );
      // Text added to what is not text.
      expect(
        mirror.apply({
          'session': 's',
          'start': 1,
          'count': 1,
          'items': const [],
          'partial': true,
          'append': {
            'index': 0,
            'path': ['x'],
            'text': '!',
          },
        }),
        isNull,
      );
    });

    test('the phone\'s peer makes whole updates as they come', () async {
      final mirror = LinkSessionMirror();
      final slimmer = LinkSessionSlimmer();
      final (phone, desktop, _) = await pair(
        mirror: mirror,
        onRequest: (method, params) => switch (method) {
          LinkMethods.open => slimmer.encode(
            update(0, [message('Hel')], 1),
            full: true,
          ),
          _ => null,
        },
      );
      final events = <LinkEvent>[];
      phone.events.listen(events.add);
      await phone.call(LinkMethods.open, {'session': 's'});
      desktop
        ..emit(
          LinkEvents.session,
          slimmer.encode(
            update(0, [message('Hello')], 1),
            before: message('Hel'),
          ),
        )
        // Not fitting: past the end.
        ..emit(LinkEvents.session, {
          'session': 's',
          'start': 5,
          'count': 6,
          'items': ['z'],
          'partial': true,
        });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // The answer first, as the app is to apply it: among the updates.
      expect(events.map((e) => e.name), [
        LinkEvents.session,
        LinkEvents.session,
        LinkEvents.resync,
      ]);
      expect(
        LinkSessionUpdate.fromJson(events[0].data! as Map<String, Object?>)
            .items,
        [message('Hel')],
      );
      expect(
        LinkSessionUpdate.fromJson(events[1].data! as Map<String, Object?>)
            .items,
        [message('Hello')],
      );
    });

    test('earlier items and updates come to the app in the order sent, '
        'what a closed session still sent let go', () async {
      final mirror = LinkSessionMirror();
      final slimmer = LinkSessionSlimmer();
      late LinkPeer desktop;
      final (phone, desktopEnd, _) = await pair(
        mirror: mirror,
        onRequest: (method, params) {
          switch (method) {
            case LinkMethods.open:
              return slimmer.encode(update(0, [message('c')], 1), full: true);
            case LinkMethods.earlier:
              // An update goes out just before the answer, the earlier
              // items not counted in it yet.
              desktop.emit(
                LinkEvents.session,
                slimmer.encode(update(1, [message('d', id: 'n')], 2)),
              );
              return {
                'items': [message('a', id: 'x'), message('b', id: 'y')],
                'earlier': false,
              };
          }
          return null;
        },
      );
      desktop = desktopEnd;
      final events = <LinkEvent>[];
      phone.events.listen(events.add);
      await phone.call(LinkMethods.open, {'session': 's'});
      await phone.call(LinkMethods.earlier, {'session': 's', 'count': 2});
      // And one after it, counting them.
      desktop.emit(
        LinkEvents.session,
        slimmer.encode(update(3, [message('e', id: 'o')], 4)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(events.map((e) => e.name), [
        LinkEvents.session,
        LinkEvents.session,
        LinkEvents.earlier,
        LinkEvents.session,
      ]);
      expect(
        LinkSessionUpdate.fromJson(events[1].data! as Map<String, Object?>)
            .start,
        1,
      );
      expect(events[2].data, {
        'session': 's',
        'items': [message('a', id: 'x'), message('b', id: 'y')],
        'earlier': false,
      });
      final last = LinkSessionUpdate.fromJson(
        events[3].data! as Map<String, Object?>,
      );
      expect((last.start, last.count), (3, 4));

      // Closed: what was on its way is not asked for again.
      unawaited(phone.call(LinkMethods.close, {'session': 's'}));
      desktop.emit(
        LinkEvents.session,
        slimmer.encode(update(4, [message('f', id: 'p')], 5)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(events, hasLength(4));
    });

    test(
      'sequenced session updates are acknowledged back to the desktop',
      () async {
        final mirror = LinkSessionMirror();
        final slimmer = LinkSessionSlimmer();
        final (phone, desktop, _) = await pair(
          mirror: mirror,
          onRequest: (method, params) => switch (method) {
            LinkMethods.open => slimmer.encode(
              update(0, [message('Hel')], 1),
              full: true,
            ),
            _ => null,
          },
        );
        final acks = <LinkEvent>[];
        desktop.events.where((e) => e.name == LinkEvents.ack).listen(acks.add);
        await phone.call(LinkMethods.open, {'session': 's'});
        await desktop.emit(LinkEvents.session, {
          ...slimmer.encode(
            update(0, [message('Hello')], 1),
            before: message('Hel'),
          ),
          'seq': 7,
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(acks, hasLength(1));
        expect(acks.single.data, {'session': 's', 'seq': 7});
      },
    );
  });

  group('JSON append patches', () {
    test('find the one string that grew', () {
      expect(jsonAppendPatch('ab', 'abc')?.$2, 'c');
      expect(jsonAppendPatch('ab', 'abc')?.$1, isEmpty);
      final (path, text) = jsonAppendPatch(
        {
          'a': 1,
          'b': ['x', 'y'],
        },
        {
          'a': 1,
          'b': ['x', 'yz'],
        },
      )!;
      expect(path, ['b', 1]);
      expect(text, 'z');
      // Two changes, a change that is not an addition, nothing changed.
      expect(
        jsonAppendPatch({'a': 'x', 'b': 'y'}, {'a': 'x1', 'b': 'y1'}),
        null,
      );
      expect(jsonAppendPatch('abc', 'abd'), null);
      expect(jsonAppendPatch({'a': 'x'}, {'a': 'x'}), null);
      expect(jsonAppendPatch({'a': 'x'}, {'a': 'x', 'b': 'y'}), null);
    });

    test('apply where they say, copying only the path', () {
      final shared = {'k': 'v'};
      final before = {
        'a': shared,
        'b': [
          {'t': 'x'},
        ],
      };
      final after = applyAppend(before, ['b', 0, 't'], 'yz')! as Map;
      expect((after['b'] as List)[0], {'t': 'xyz'});
      expect(identical(after['a'], shared), isTrue);
      expect(before['b'], [
        {'t': 'x'},
      ]);
      expect(applyAppend(before, ['b', 3, 't'], 'y'), isNull);
      expect(applyAppend(before, ['a'], 'y'), isNull);
    });
  });

  test('outputs go through JSON', () {
    const output = LinkOutput(
      session: 's',
      task: 't',
      offset: 10,
      text: 'abc',
      reset: true,
    );
    final again = LinkOutput.fromJson(output.toJson())!;
    expect(
      (again.session, again.task, again.offset, again.text, again.reset),
      ('s', 't', 10, 'abc', true),
    );
    expect(LinkOutput.fromJson({'session': 's'}), isNull);
  });

  test('memory streams carry bytes as sent', () async {
    final (a, b) = MemoryLinkConnection.pair();
    final stream = await a.open();
    final theirs = b.incoming.first;
    await stream.send(Uint8List.fromList([1, 2, 3]));
    await stream.finish();
    expect(await (await theirs).messages.toList(), [
      [1, 2, 3],
    ]);
  });

  group('duplex channels', () {
    test('openChannel handshakes and carries raw binary frames both ways '
        'concurrently with control RPCs', () async {
      late LinkChannel serverChannel;
      final serverReceived = <Uint8List>[];
      final (phone, desktop, counting) = await pair(
        onRequest: (method, params) => switch (method) {
          'ping' => 'pong',
          'echo' => params['v'],
          _ => throw const LinkRemoteException('unknown', 'nope'),
        },
        onChannel: (method, params, channel) async {
          expect(method, LinkMethods.screenStream);
          expect(params, {'mode': 'preview', 'fps': 8});
          expect(channel.handshake, {'mode': 'preview', 'fps': 8});
          serverChannel = channel;
          channel.incoming.listen(serverReceived.add, onError: (Object _) {});
          // Queue a frame immediately before returning the handshake reply:
          // LinkChannel must still emit the JSON reply first on the wire.
          unawaited(channel.sendRaw(Uint8List.fromList([0x01, 0x00, 0x01])));
          return {'ok': true, 'codec': 'h264', 'canControl': true};
        },
      );

      final clientChannel = await phone.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
        'fps': 8,
      });
      expect(counting.opened, 2);
      expect(clientChannel.isClosed, isFalse);
      expect(clientChannel.handshake, {
        'ok': true,
        'codec': 'h264',
        'canControl': true,
      });

      final clientReceived = <Uint8List>[];
      final sub = clientChannel.incoming.listen(
        clientReceived.add,
        onError: (Object _) {},
      );

      await serverChannel.sendRaw(Uint8List.fromList([0x01, 0x00, 0x02]));
      await clientChannel.sendRaw(Uint8List.fromList([0x10, 0x01, 0x42]));
      await clientChannel.send(Uint8List.fromList([0x11, 0x7b, 0x7d]));

      // Control RPCs continue unaffected while the channel is active.
      expect(await phone.call('echo', {'v': 99}), 99);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(clientReceived, [
        Uint8List.fromList([0x01, 0x00, 0x01]),
        Uint8List.fromList([0x01, 0x00, 0x02]),
      ]);
      expect(serverReceived, [
        Uint8List.fromList([0x10, 0x01, 0x42]),
        Uint8List.fromList([0x11, 0x7b, 0x7d]),
      ]);

      await clientChannel.close();
      expect(clientChannel.isClosed, isTrue);
      await expectLater(
        clientChannel.sendRaw(Uint8List.fromList([1])),
        throwsA(isA<LinkClosedException>()),
      );
      await serverChannel.done.timeout(const Duration(seconds: 2));
      expect(serverChannel.isClosed, isTrue);
      await sub.cancel();

      // Control stream still works after the channel closes.
      expect(await phone.call('echo', {'v': 100}), 100);
      await desktop.close();
    });

    test('openChannel falls back to unknown when onChannel is unset', () async {
      final (phone, desktop, _) = await pair(
        onRequest: (method, params) => 'ok',
      );
      await expectLater(
        phone.openChannel(LinkMethods.screenStream, {'mode': 'preview'}),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.unknown,
          ),
        ),
      );
      expect(await phone.call('state'), 'ok');
      await desktop.close();
    });

    test('openChannel propagates LinkRemoteException from handler', () async {
      final (phone, desktop, _) = await pair(
        onRequest: (method, params) => 'ok',
        onChannel: (method, params, channel) {
          throw const LinkRemoteException('denied', 'Screen sharing disabled');
        },
      );
      await expectLater(
        phone.openChannel(LinkMethods.screenStream),
        throwsA(
          isA<LinkRemoteException>()
              .having((e) => e.code, 'code', 'denied')
              .having((e) => e.message, 'message', 'Screen sharing disabled'),
        ),
      );
      expect(await phone.call('state'), 'ok');
      await desktop.close();
    });

    test('closing peer closes active channels', () async {
      late LinkChannel serverChannel;
      final (phone, desktop, _) = await pair(
        onRequest: (method, params) => 'ok',
        onChannel: (method, params, channel) {
          serverChannel = channel;
          return {'ok': true};
        },
      );
      final clientChannel = await phone.openChannel(LinkMethods.screenStream);
      expect(clientChannel.isClosed, isFalse);
      expect(serverChannel.isClosed, isFalse);
      await desktop.close();
      await clientChannel.done.timeout(const Duration(seconds: 2));
      expect(clientChannel.isClosed, isTrue);
      expect(serverChannel.isClosed, isTrue);
    });
  });

  group('m0 protocol quick wins', () {
    test('ping measures RTT against minimal ok/ts reply', () async {
      final (phone, desktop, _) = await pair(
        onRequest: (method, params) => switch (method) {
          LinkMethods.ping => linkPingReply(ts: 123456),
          _ => 'ok',
        },
      );
      expect(await phone.call(LinkMethods.ping), {'ok': true, 'ts': 123456});
      final rtt = await phone.ping();
      expect(rtt, isA<Duration>());
      await desktop.close();
    });

    test('shouldSendRawPiece detects compressed/binary without flagging UTF-8 CJK text', () {
      expect(
        shouldSendRawPiece(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        ),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0x1F, 0x8B, 0x08, 0x00])),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0x28, 0xB5, 0x2F, 0xFD])),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0x50, 0x4B, 0x03, 0x04])),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0x25, 0x50, 0x44, 0x46])),
        isTrue,
      );
      expect(
        shouldSendRawPiece(Uint8List.fromList([0x61, 0x00, 0x62])),
        isTrue,
      );
      // UTF-8 Chinese text must stay compressible.
      final cjk = Uint8List.fromList(utf8.encode('你好世界，这是一段普通中文文本。\n'));
      expect(shouldSendRawPiece(cjk), isFalse);
      final utf8Cjk = Uint8List.fromList([0xE4, 0xBD, 0xA0, 0xE5, 0xA5, 0xBD]);
      expect(shouldSendRawPiece(utf8Cjk), isFalse);
    });

    test(
      'LinkPieces and callWithPieces route binary payloads through sendRaw',
      () async {
        final (a, b) = MemoryLinkConnection.pair(a: 'phone', b: 'desktop');
        final recorded = _RecordingConnection(a);
        final accepting = LinkPeer.accept(
          b,
          onRequest: (method, params) {
            switch (method) {
              case LinkMethods.download:
                final png = Uint8List.fromList([
                  0x89,
                  0x50,
                  0x4E,
                  0x47,
                  0x0D,
                  0x0A,
                  0x1A,
                  0x0A,
                  1,
                  2,
                  3,
                  4,
                ]);
                return LinkPieces(png.length, Stream.value(png), raw: true);
              case LinkMethods.uploadPieces:
                final pieces = LinkPeer.piecesOf(params)!;
                return pieces.bytes.toList().then(
                  (list) => {'count': list.length},
                );
            }
            return 'ok';
          },
        );
        final phone = await LinkPeer.connect(recorded);
        unawaited(phone.call('warmup').catchError((Object _) => null));
        final desktop = await accepting;

        final down = await phone.fetch(LinkMethods.download) as LinkPieces;
        final downBytes = await down.bytes.toList();
        expect(downBytes.single.length, 12);

        final beforeRaw = recorded.rawSends;
        final payload = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
        final up = await phone.callWithPieces(
          LinkMethods.uploadPieces,
          const {},
          payload.length,
          Stream.fromIterable([Uint8List(0), payload]),
        );
        expect(up, {'count': 2});
        expect(recorded.rawSends, beforeRaw + 1);
        await desktop.close();
      },
    );
  });
}

class _RecordingConnection implements LinkConnection {
  _RecordingConnection(this._inner);

  final LinkConnection _inner;
  int rawSends = 0;

  @override
  String get remote => _inner.remote;

  @override
  Future<LinkStream> open() async =>
      _RecordingStream(await _inner.open(), () => rawSends++);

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

class _RecordingStream implements LinkStream {
  _RecordingStream(this._inner, this._onRaw);

  final LinkStream _inner;
  final void Function() _onRaw;

  @override
  Stream<Uint8List> get messages => _inner.messages;

  @override
  Future<void> send(Uint8List message) => _inner.send(message);

  @override
  Future<void> sendRaw(Uint8List message) {
    _onRaw();
    return _inner.sendRaw(message);
  }

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}
