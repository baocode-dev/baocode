import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_remote/claude.dart' show ClaudeHistoryPage;
import 'package:baocode/chat/chat_session.dart'
    show ChatSession, ComposerMessage, UserPlace;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/composer/composer_polish.dart'
    show composerPolishAsker;
import 'package:baocode/chat/reply_suggestions.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_groups.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_haiku.dart'
    show ClaudeHaikuCancelled;
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart'
    show LocalizedText, PluginAccountActionResult;
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/link/link_quota.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli;

/// A conversation of six turns (a prompt and an answer each), read three
/// at a time from its end: u4..u6, then u1..u3.
void main() {
  Map<String, Object?> prompt(String id) => {
    'type': 'user',
    'uuid': id,
    'message': {'role': 'user', 'content': id},
  };

  Map<String, Object?> answer(String id) => {
    'type': 'assistant',
    'uuid': 'a-$id',
    'message': {
      'id': 'm-$id',
      'role': 'assistant',
      'model': 'claude-opus-5-5',
      'content': [
        {'type': 'text', 'text': 'answer $id'},
      ],
    },
  };

  ClaudeHistoryPage page(List<String> ids, {String? earlier}) =>
      ClaudeHistoryPage([
        for (final id in ids) ...[prompt(id), answer(id)],
      ], earlier: earlier);

  final asked = <String?>[];

  late Workspace workspace;
  late ClaudeCodeKernel kernel;
  late FakeCli cli;
  late WorkspaceBridge bridge;
  late LinkPeer phone;
  late String id;
  final updates = <LinkSessionUpdate>[];

  setUp(() async {
    asked.clear();
    updates.clear();
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      catalog: _KeptCatalog(),
      create: (context) => kernel = ClaudeCodeKernel(
        descriptor,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's',
            title: 't',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => cli = FakeCli(),
        readHistoryPage: (session, {required turns, before}) async {
          asked.add(before);
          return switch (before) {
            null => page(['u4', 'u5', 'u6'], earlier: 'u4'),
            'u4' => page(['u1', 'u2', 'u3']),
            _ => page(const []),
          };
        },
      ),
    );
    workspace = Workspace(
      projects: const [Project('p', '/p')],
      kernels: [descriptor],
    );
    final thread = workspace.startAgent(workspace.projects.first);
    thread.session.attach();
    await pumpEventQueue();
    id = WorkspaceBridge.idOf(thread);

    final LinkPeer desktop;
    (phone, desktop) = await peers();
    bridge = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      quota: LinkQuota(
        providers: ModelProviders.memory(),
        codex: CodexUnavailable(),
      ),
      throttle: const Duration(milliseconds: 10),
    )..start();
    final sub = phone.events
        .where((e) => e.name == LinkEvents.session)
        .listen(
          (e) => updates.add(
            LinkSessionUpdate.fromJson(e.data! as Map<String, Object?>),
          ),
        );
    addTearDown(sub.cancel);
  });

  tearDown(() {
    bridge.dispose();
    workspace.dispose();
  });

  Future<LinkSessionUpdate> open([int? window]) async =>
      LinkSessionUpdate.fromJson(
        (await bridge.handle(LinkMethods.open, {
              'session': id,
              'window': ?window,
            }))!
            as Map<String, Object?>,
      );

  List<String> texts(List<Object?> items) => [
    for (final json in items)
      switch (ChatCodec.decode(json)) {
        UserMessageItem(:final text) => text,
        _ => '-',
      },
  ];

  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await pumpEventQueue();
  }

  group('without a window', () {
    test('gives everything, and says nothing of earlier', () async {
      final opened = await open();
      expect(opened.start, 0);
      expect(opened.count, 6);
      expect(opened.earlier, isNull);
      expect(opened.toJson().containsKey('earlier'), isFalse);
    });

    test('an earlier call is refused', () async {
      await open();
      expect(
        bridge.handle(LinkMethods.earlier, {'session': id}),
        throwsA(isA<LinkRemoteException>()),
      );
    });

    test(
      'is sent all again from the start once the desktop prepends',
      () async {
        await open();
        final session = workspace.threads.first.session;
        await session.loadEarlier();
        await settle();
        final update = updates.last;
        expect(update.start, 0);
        expect(update.count, 12);
        expect(update.earlier, isNull);
      },
    );
  });

  group('with a window', () {
    test('gives the last items, counted from the first of them', () async {
      final opened = await open(4);
      expect(opened.start, 0);
      expect(opened.count, 4);
      expect(texts(opened.items), ['u5', '-', 'u6', '-']);
      expect(opened.earlier, isTrue);
    });

    test(
      'opened again with what the phone has: only what is new comes',
      () async {
        final first = await open(4);
        final have = [for (final item in first.items) linkDigest(item)];
        final session = workspace.threads.first.session;
        session.send(const ComposerMessage(text: 'more'));
        await settle();
        final again = LinkSessionUpdate.fromJson(
          (await bridge.handle(LinkMethods.open, {
                'session': id,
                'window': 4,
                'have': have,
              }))!
              as Map<String, Object?>,
        );
        // From where the phone's first item is: its four left out.
        expect(again.start, 4);
        expect(again.count, greaterThan(4));
        expect(texts(again.items).first, 'more');
        expect(again.earlier, isTrue);
        // What the desktop does not have (another conversation's): all of it.
        final other = LinkSessionUpdate.fromJson(
          (await bridge.handle(LinkMethods.open, {
                'session': id,
                'window': 4,
                'have': [linkDigest('elsewhere')],
              }))!
              as Map<String, Object?>,
        );
        expect(other.start, 0);
        expect(other.count, 4);
      },
    );

    test('a window beyond the items has all, and no earlier', () async {
      final opened = await open(100);
      expect(opened.count, 6);
      // u3's history is not read yet.
      expect(opened.earlier, isTrue);
    });

    test('a new item is a delta counted from the first', () async {
      await open(4);
      final session = workspace.threads.first.session;
      session.send(const ComposerMessage(text: 'more'));
      await settle();
      final update = updates.last;
      expect(update.start, 4);
      expect(update.count, greaterThan(4));
      expect(texts(update.items).first, 'more');
    });

    test(
      'the desktop reading earlier changes nothing but what is known',
      () async {
        await open(4);
        final session = workspace.threads.first.session;
        await session.loadEarlier();
        await settle();
        // Nothing of the phone's items changed: no update, or one of nothing.
        for (final update in updates) {
          expect(update.items, isEmpty);
          expect(update.count, 4);
        }
        // Its next item lands after the window, not at the shifted index.
        session.send(const ComposerMessage(text: 'more'));
        await settle();
        expect(updates.last.start, 4);
      },
    );

    test('earlier gives the items before, oldest first', () async {
      await open(4);
      final reply =
          (await bridge.handle(LinkMethods.earlier, {
                'session': id,
                'count': 2,
              }))!
              as Map<String, Object?>;
      expect(texts(reply['items']! as List), ['u4', '-']);
      expect(reply['earlier'], isTrue);
      final more =
          (await bridge.handle(LinkMethods.earlier, {'session': id}))!
              as Map<String, Object?>;
      // The window reached the start: the desktop read earlier ones.
      expect(asked, [null, 'u4']);
      expect(texts(more['items']! as List), [
        'u1', '-', 'u2', '-', 'u3', '-', //
      ]);
      expect(more['earlier'], isFalse);
    });

    test('deltas stay right after earlier', () async {
      await open(2);
      await bridge.handle(LinkMethods.earlier, {'session': id, 'count': 4});
      updates.clear();
      final session = workspace.threads.first.session;
      session.send(const ComposerMessage(text: 'more'));
      await settle();
      // 2 + 4 items now; the new one comes right after them.
      expect(updates.last.start, 6);
      expect(texts(updates.last.items).first, 'more');
    });

    test(
      'earlier reads the history when the window reaches the first',
      () async {
        await open(6);
        expect(asked, [null]);
        final reply =
            (await bridge.handle(LinkMethods.earlier, {
                  'session': id,
                  'count': 4,
                }))!
                as Map<String, Object?>;
        expect(asked, [null, 'u4']);
        expect(texts(reply['items']! as List), ['u2', '-', 'u3', '-']);
        expect(reply['earlier'], isTrue);
      },
    );

    test('earlier of a session not followed is refused', () async {
      expect(
        bridge.handle(LinkMethods.earlier, {'session': id}),
        throwsA(isA<LinkRemoteException>()),
      );
    });
  });

  test('a new agent keeps its id here, its session\'s as its alias', () async {
    late final KernelDescriptor descriptor;
    late FakeCli fake;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        descriptor,
        context,
        start: (_) async => fake = FakeCli(),
      ),
    );
    final fresh = Workspace(
      projects: const [Project('p', '/p')],
      kernels: [descriptor],
    );
    addTearDown(fresh.dispose);
    final thread = fresh.startAgent(fresh.projects.first);
    thread.session.attach();
    // Given work, as session_new does: listed from then on.
    thread.session.send(ComposerMessage(text: 'go'));
    await pumpEventQueue();
    final (_, desktop) = await peers();
    final newBridge = WorkspaceBridge(
      workspace: fresh,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
    );
    addTearDown(newBridge.dispose);
    // Nothing said in it yet: the phone is told of it by an id given here.
    final phoneId = WorkspaceBridge.idOf(thread);
    expect(thread.id, isNull);
    expect(phoneId, startsWith('new-'));
    expect(newBridge.state().sessions.single.alias, isNull);

    // Its session's own id, once its process gives one: what the agents'
    // tools call it, and so what a bot's card names it by. The phone's id
    // does not change under it.
    fake.push({'type': 'system', 'subtype': 'init', 'session_id': 'k1'});
    await pumpEventQueue();
    expect(thread.id, 'k1');
    expect(WorkspaceBridge.idOf(thread), phoneId);
    final summary = newBridge.state().sessions.single;
    expect(summary.id, phoneId);
    expect(summary.alias, 'k1');
    expect(SessionSummary.fromJson(summary.toJson()).alias, 'k1');
  });

  test('a conversation read anew is followed anew, all of it sent', () async {
    await workspace.refresh();
    final kept = workspace.threads.firstWhere(
      (thread) => thread.record?.id == 'k',
    );
    final keptId = WorkspaceBridge.idOf(kept);
    await bridge.handle(LinkMethods.open, {'session': keptId, 'window': 2});
    await settle();
    final was = kept.session;
    updates.clear();

    workspace.reload(kept);
    await settle();
    expect(identical(kept.session, was), isFalse);
    // All of it again, of the conversation read anew: as it opened, its
    // history as it is read.
    expect(updates, isNotEmpty);
    expect(updates.map((update) => update.session), everyElement(keptId));
    expect(updates.first.start, 0);
    expect(texts(updates.last.items), ['u4', '-', 'u5', '-', 'u6', '-']);
    // Earlier ones from the conversation read anew.
    final earlier = await bridge.handle(LinkMethods.earlier, {
      'session': keptId,
      'count': 2,
    });
    expect(earlier, isNotNull);
  });

  test('a message from the phone tells the agent so, unseen', () async {
    await bridge.handle(LinkMethods.send, {'session': id, 'text': 'go'});
    await settle();
    final content = (cli.users.last['message']! as Map)['content']! as List;
    expect(
      [for (final block in content) (block as Map)['text']],
      // The user's, as one written at the computer is: suggestions asked
      // for too.
      [UserPlace.phone.note, ReplySuggestions.on, 'go'],
    );
  });

  test('streamed text goes as what was added, and adds up the same', () async {
    final mirror = LinkSessionMirror()
      ..opened(
        jsonDecode(
          jsonEncode(await bridge.handle(LinkMethods.open, {'session': id})),
        ) as Map<String, Object?>,
      );
    final wire = <Map<String, Object?>>[];
    final sub = phone.events
        .where((e) => e.name == LinkEvents.session)
        .listen((e) => wire.add(e.data! as Map<String, Object?>));
    addTearDown(sub.cancel);
    await bridge.handle(LinkMethods.send, {'session': id, 'text': 'go'});
    await settle();
    Future<void> stream(Map<String, Object?> event) async {
      cli.push({'type': 'stream_event', 'event': event});
      await settle();
    }

    await stream({
      'type': 'message_start',
      'message': {
        'id': 'm-live',
        'usage': {'input_tokens': 1},
      },
    });
    await stream({
      'type': 'content_block_start',
      'index': 0,
      'content_block': {'type': 'text', 'text': ''},
    });
    for (final words in ['Once ', 'upon ', 'a ', 'time']) {
      await stream({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': words},
      });
    }
    final whole = [for (final update in wire) mirror.apply(update)];
    expect(whole, everyElement(isNotNull));
    expect(wire.where((w) => w['append'] != null), isNotEmpty);
    expect(wire.skip(1).where((w) => w['partial'] != true), isEmpty);

    final fresh = await open();
    final last = whole.last!;
    expect(last['count'], fresh.count);
    final items = last['items']! as List;
    expect(
      jsonEncode(items),
      jsonEncode(fresh.items.sublist(fresh.count - items.length)),
    );
    expect(jsonEncode(fresh.items), contains('Once upon a time'));
  });

  test('a task\'s output is watched: what was added, then all again', () async {
    var text = 'one\n';
    final sent = <LinkOutput>[];
    final watch = OutputWatch(
      session: 's',
      task: 't',
      text: text,
      read: () async => text,
      emit: sent.add,
      every: const Duration(milliseconds: 5),
    );
    addTearDown(watch.dispose);
    text += 'two\n';
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent.single.text, 'two\n');
    expect(sent.single.offset, text.length);
    expect(sent.single.reset, isFalse);

    // Cut and written again: the phone is sent its tail whole.
    text = 'fresh\n';
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent.last.reset, isTrue);
    expect(sent.last.text, 'fresh\n');

    // More at once than the phone keeps: its tail, whole.
    text += 'x' * (LinkLimits.output + 10);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent.last.reset, isTrue);
    expect(sent.last.text.length, LinkLimits.output);
    final count = sent.length;
    watch.dispose();
    text += 'more';
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent, hasLength(count));
  });

  test('a plan is not started while none awaits', () async {
    await open();
    expect(
      bridge.handle(LinkMethods.startPlan, {'session': id}),
      throwsA(
        isA<LinkRemoteException>().having(
          (e) => e.code,
          'code',
          LinkErrors.notFound,
        ),
      ),
    );
  });

  group('edit', () {
    final notFound = throwsA(
      isA<LinkRemoteException>().having(
        (e) => e.code,
        'code',
        LinkErrors.notFound,
      ),
    );

    test(
      'an image edit follows the same prompt when the desktop prepends history',
      () async {
        // The phone sees a5, u6, a6. Its index 1 is the desktop's 4.
        await open(3);
        final session = workspace.threads.first.session;
        expect(session.itemIdAt(4), 'u6');
        final edit = bridge.handle(LinkMethods.edit, {
          'session': id,
          'index': 1,
          'text': 'u6 edited',
          'images': [
            {
              'type': 'image/png',
              'data': base64Encode([137, 80, 78, 71]),
            },
          ],
        });
        // Deliver history synchronously while image preparation is pending.
        for (final n in [3, 2, 1]) {
          kernel.emit(
            HistoryPrepended(kernel.nextSeq, [
              ('u$n', UserMessageItem(text: 'u$n')),
              ('a-$n', AssistantTextItem('answer $n')),
            ]),
          );
        }
        expect(session.itemIdAt(4), 'u3');
        await edit;
        await pumpEventQueue();
        expect(
          cli.requests('rewind_conversation').single['target_message_uuid'],
          'u6',
        );
        expect(session.itemIdAt(8), 'u5');
      },
    );

    test(
      'an edit cannot replace a different prompt at the old index',
      () async {
        await open(3);
        final edit = bridge.handle(LinkMethods.edit, {
          'session': id,
          'index': 1,
          'text': 'u6 edited',
        });
        kernel.emit(Rewound(kernel.nextSeq, itemId: 'u6'));
        kernel.emit(
          ItemUpserted(
            kernel.nextSeq,
            'other',
            const UserMessageItem(text: 'other'),
          ),
        );
        expect(workspace.threads.first.session.itemIdAt(4), 'other');
        await expectLater(edit, notFound);
        await pumpEventQueue();
        expect(cli.requests('rewind_conversation'), isEmpty);
      },
    );

    for (final method in [LinkMethods.edit, LinkMethods.rewindPlan]) {
      test(
        '$method rejects a conversation reloaded during the request',
        () async {
          await workspace.refresh();
          final kept = workspace.threads.firstWhere((t) => t.record?.id == 'k');
          final keptId = WorkspaceBridge.idOf(kept);
          await bridge.handle(LinkMethods.open, {'session': keptId});
          await pumpEventQueue();
          final before = kept.session;
          expect(before.itemIdAt(0), 'u4');
          final pending = bridge.handle(method, {
            'session': keptId,
            'index': 0,
            'text': 'u4 edited',
          });
          workspace.reload(kept);
          expect(kept.session, isNot(same(before)));
          await expectLater(pending, notFound);
        },
      );
    }

    test(
      'a missing or negative index cannot select a prompt before the window',
      () async {
        await open(3);
        for (final index in [null, -1]) {
          await expectLater(
            bridge.handle(LinkMethods.edit, {
              'session': id,
              'index': ?index,
              'text': 'outside the window',
            }),
            notFound,
          );
        }
      },
    );

    test('an answer is not a message to edit', () async {
      await open();
      expect(
        bridge.handle(LinkMethods.edit, {
          'session': id,
          'index': 1,
          'text': 'again',
        }),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.notFound,
          ),
        ),
      );
    });

    test('the index is counted from the phone\'s first item', () async {
      // a5, u6, a6: the phone's 1 is the session's u6.
      final first = await open(3);
      expect(texts(first.items), ['-', 'u6', '-']);
      await bridge.handle(LinkMethods.edit, {
        'session': id,
        'index': 1,
        'text': 'u6 again',
      });
      // Counted from the session's first, its 1 would be an answer.
      expect(
        bridge.handle(LinkMethods.edit, {
          'session': id,
          'index': 0,
          'text': 'a5 is no message',
        }),
        throwsA(isA<LinkRemoteException>()),
      );
    });

    test('what sending a message again would put back of the files is '
        'asked by the same index', () async {
      await open(3);
      // Nothing the agent changed is known: nothing to ask.
      expect(
        await bridge.handle(LinkMethods.rewindPlan, {
          'session': id,
          'index': 1,
        }),
        {'files': <Object?>[], 'setting': 'ask'},
      );
      expect(
        bridge.handle(LinkMethods.rewindPlan, {'session': id, 'index': 0}),
        throwsA(isA<LinkRemoteException>()),
      );
    });
  });

  group('image', () {
    test('a file that is not a picture is refused', () async {
      expect(
        bridge.handle(LinkMethods.image, {'project': '/p', 'path': 'a.txt'}),
        throwsA(isA<LinkRemoteException>()),
      );
    });

    test('a picture not there is not found', () async {
      expect(
        bridge.handle(LinkMethods.image, {'project': '/p', 'path': 'x.png'}),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.notFound,
          ),
        ),
      );
    });

    test(
      'returns unchanged when stamp matches and fresh bytes after overwrite',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'bridge_image_stamp_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final imgFile = File('${dir.path}/shot.png');
        final v1 = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
        final v2 = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 9, 8, 7, 6]);
        await imgFile.writeAsBytes(v1);

        final localWorkspace = Workspace(
          projects: [Project('tmp', dir.path)],
          kernels: workspace.kernels,
        );
        addTearDown(localWorkspace.dispose);
        final (_, desktop) = await peers();
        final localBridge = WorkspaceBridge(
          workspace: localWorkspace,
          peer: desktop,
          device: () =>
              const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        );
        addTearDown(localBridge.dispose);

        final first = await localBridge.handle(LinkMethods.image, {
          'project': dir.path,
          'path': 'shot.png',
        }) as Map<String, Object?>;
        expect(base64Decode(first['data']! as String), v1);
        final stamp1 = first['stamp'] as String?;
        expect(stamp1, isNotNull);

        final same = await localBridge.handle(LinkMethods.image, {
          'project': dir.path,
          'path': 'shot.png',
          'stamp': stamp1,
        }) as Map<String, Object?>;
        expect(same['unchanged'], isTrue);
        expect(same.containsKey('data'), isFalse);

        await imgFile.writeAsBytes(v2);
        final updated = await localBridge.handle(LinkMethods.image, {
          'project': dir.path,
          'path': 'shot.png',
          'stamp': stamp1,
        }) as Map<String, Object?>;
        expect(base64Decode(updated['data']! as String), v2);
        expect(updated['stamp'], isNot(stamp1));
      },
    );
  });

  test('a bot\'s agent: its model the user picks, not how it asks', () async {
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) =>
          ClaudeCodeKernel(descriptor, context, start: (_) async => FakeCli()),
    );
    final workspace = Workspace(kernels: [descriptor]);
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    final (_, desktop) = await peers();
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      bots: bots,
    );
    addTearDown(withBots.dispose);
    final assistant = bots.bots.single;
    final thread = bots.threadFor(assistant);
    final session = WorkspaceBridge.idOf(thread);
    expect(
      withBots.handle(LinkMethods.choose, {
        'session': session,
        'kind': 'permission',
        'option': 'bypassPermissions',
      }),
      throwsA(
        isA<LinkRemoteException>().having(
          (e) => e.code,
          'code',
          LinkErrors.unsupported,
        ),
      ),
    );
    final models = thread.session.models!;
    final other = models.options.firstWhere((o) => o != models.selected);
    await withBots.handle(LinkMethods.choose, {
      'session': session,
      'kind': 'model',
      'option': other.id,
    });
    expect(bots.byId('assistant')!.model, other.id);
    expect(
      withBots.state().bots.single,
      isA<LinkBot>().having((b) => b.model, 'model', other.label),
    );
  });

  test('a bot\'s picture: sent with it, asked for, kept', () async {
    final workspace = Workspace();
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    final (_, desktop) = await peers();
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      bots: bots,
    );
    addTearDown(withBots.dispose);
    final jpeg = base64.encode([255, 216, 255, 1, 2, 3]);
    final made = (await withBots.handle(LinkMethods.saveBot, {
      'name': 'Mia',
      'identity': '',
      'abilities': <String>[],
      'avatarImage': {'data': jpeg, 'type': 'image/jpeg'},
    }) as Map)['bot'];
    final mia = LinkBot.fromJson(made as Map<String, Object?>);
    expect(mia.hasAvatarImage, isTrue);
    expect(mia.avatar, endsWith('.jpg'));
    expect(await withBots.handle(LinkMethods.botAvatar, {'bot': mia.id}), {
      'type': 'image/jpeg',
      'data': jpeg,
    });
    // Kept by its name as other things change.
    await withBots.handle(LinkMethods.saveBot, {
      'bot': mia.id,
      'name': 'Mia B.',
      'avatar': mia.avatar,
      'identity': '',
      'abilities': <String>[],
    });
    expect(bots.byId(mia.id)!.avatar, mia.avatar);
    // What is not a picture, or too large, is refused.
    for (final image in [
      {'data': jpeg, 'type': 'text/html'},
      {
        'data': base64.encode(List.filled(LinkLimits.avatar + 1, 0)),
        'type': 'image/png',
      },
    ]) {
      expect(
        withBots.handle(LinkMethods.saveBot, {
          'bot': mia.id,
          'name': 'Mia',
          'identity': '',
          'abilities': <String>[],
          'avatarImage': image,
        }),
        throwsA(isA<LinkRemoteException>()),
      );
    }
    // None for one with an emoji.
    expect(
      withBots.handle(LinkMethods.botAvatar, {'bot': 'assistant'}),
      throwsA(
        isA<LinkRemoteException>().having(
          (e) => e.code,
          'code',
          LinkErrors.notFound,
        ),
      ),
    );
  });

  test('a group: made, its messages sent and read, its new ones as they '
      'come to a phone that has it open', () async {
    final workspace = Workspace();
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    bots.groups.tell = (_, _, _) {};
    final mia = bots.save(name: 'Mia', identity: '', abilities: {});
    final (phone, desktop) = await peers();
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      bots: bots,
    )..start();
    addTearDown(withBots.dispose);
    final made = LinkGroup.fromJson(
      ((await withBots.handle(LinkMethods.saveGroup, {
                'name': '江湖',
                'members': ['assistant', mia.id],
                'gap': 30,
              }))!
              as Map)['group']
          as Map<String, Object?>,
    );
    expect(made.members, ['assistant', mia.id]);
    expect(made.gap, 30);
    expect(withBots.state().groups.single.name, '江湖');
    final png = base64.encode([137, 80, 78, 71]);
    final send = {
      'group': made.id,
      'text': ' 你们好 ',
      'images': [
        {'data': png, 'type': 'image/png'},
      ],
      'id': 'm1',
    };
    expect(await withBots.handle(LinkMethods.sendGroup, send), {'seq': 1});
    // Sent again, as when the link dropped: once.
    expect(await withBots.handle(LinkMethods.sendGroup, send), {'seq': 1});
    expect(withBots.state().groups.single.unread, 0);
    // Mia has its conversation, as the phone sees.
    final room = withBots.state().groups.single;
    expect(['assistant', mia.id], contains(room.holder));
    expect(room.passesLeft, BotGroups.passes);
    final opened =
        (await withBots.handle(LinkMethods.openGroup, {'group': made.id}))!
            as Map;
    expect(opened['more'], isFalse);
    final first = LinkGroupMessage.fromJson(
      (opened['messages'] as List).single as Map<String, Object?>,
    );
    expect((first.text, first.mine), ('你们好', true));
    expect(
      await withBots.handle(LinkMethods.groupImage, {
        'group': made.id,
        'image': first.images.single,
      }),
      {'type': 'image/png', 'data': png},
    );
    // Mia told of it, and answers.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final came = phone.events
        .firstWhere((e) => e.name == LinkEvents.group)
        .timeout(const Duration(seconds: 5));
    bots.groups.turnEnded(made.id, mia.id, '<bot_say>嗨</bot_say>');
    final event = (await came).data! as Map;
    expect(event['group'], made.id);
    expect(
      [
        for (final m in event['messages'] as List)
          LinkGroupMessage.fromJson(m as Map<String, Object?>).from,
      ],
      [mia.id],
    );
    await withBots.handle(LinkMethods.deleteGroup, {'group': made.id});
    expect(withBots.state().groups, isEmpty);
  });

  test('a bot\'s files open from its chat: by their full path', () async {
    final workspace = Workspace();
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    final (_, desktop) = await peers();
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'PC', kind: 'pc', system: 'Win'),
      bots: bots,
    );
    addTearDown(withBots.dispose);
    final folder = Directory.systemTemp.createTempSync('bot_files');
    addTearDown(() => folder.deleteSync(recursive: true));
    final pdf = File('${folder.path}/简历.pdf')
      ..writeAsBytesSync([37, 80, 68, 70, 0, 1, 2]);
    final notes = File('${folder.path}/notes.md')..writeAsStringSync('# Hi');
    // As its reply links them, though the bot is in no project.
    expect(
      await withBots.handle(LinkMethods.read, {
        'bot': 'assistant',
        'path': notes.path,
      }),
      containsPair('text', '# Hi'),
    );
    expect(
      await withBots.handle(LinkMethods.read, {
        'bot': 'assistant',
        'path': pdf.path,
      }),
      {'binary': true},
    );
    final download = await withBots.handle(LinkMethods.download, {
      'bot': 'assistant',
      'path': pdf.path,
    }) as Map;
    expect(base64.decode(download['data'] as String), pdf.readAsBytesSync());
    // In pieces, of any size: a stretch at a time from the disk.
    final video = File('${folder.path}/clip.mp4')
      ..writeAsBytesSync([
        for (var i = 0; i < LinkLimits.download + 3; i++) i % 256,
      ]);
    final inPieces = await withBots.handle(LinkMethods.download, {
      'bot': 'assistant',
      'path': video.path,
      'pieces': true,
    }) as LinkPieces;
    expect(inPieces.size, video.lengthSync());
    expect(inPieces.offset, 0);
    expect(inPieces.totalSize, video.lengthSync());
    final parts = await inPieces.bytes.toList();
    expect(parts.every((p) => p.length <= LinkLimits.piece), isTrue);
    expect([for (final p in parts) ...p], video.readAsBytesSync());

    // Resumable download from mid-file offset with matching expectedSize.
    const resumeAt = 512 * 1024;
    final resumed = await withBots.handle(LinkMethods.download, {
      'bot': 'assistant',
      'path': video.path,
      'pieces': true,
      'offset': resumeAt,
      'expectedSize': video.lengthSync(),
    }) as LinkPieces;
    expect(resumed.offset, resumeAt);
    expect(resumed.totalSize, video.lengthSync());
    expect(resumed.size, video.lengthSync() - resumeAt);
    final tail = [for (final p in await resumed.bytes.toList()) ...p];
    expect(tail, video.readAsBytesSync().sublist(resumeAt));

    // Mismatched expectedSize falls back cleanly to offset 0 (full file).
    final reset = await withBots.handle(LinkMethods.download, {
      'bot': 'assistant',
      'path': video.path,
      'pieces': true,
      'offset': resumeAt,
      'expectedSize': video.lengthSync() + 99,
    }) as LinkPieces;
    expect(reset.offset, 0);
    expect(reset.size, video.lengthSync());
    expect([
      for (final p in await reset.bytes.toList()) ...p,
    ], video.readAsBytesSync());
    expect(
      withBots.handle(LinkMethods.download, {
        'bot': 'assistant',
        'path': '${folder.path}/none.mp4',
        'pieces': true,
      }),
      throwsA(isA<LinkRemoteException>()),
    );
    expect(
      withBots.handle(LinkMethods.read, {'bot': 'nobody', 'path': pdf.path}),
      throwsA(
        isA<LinkRemoteException>().having(
          (e) => e.code,
          'code',
          LinkErrors.notFound,
        ),
      ),
    );
  });

  test('a file from the phone: kept for the agent, by its name', () async {
    final workspace = Workspace();
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    final (_, desktop) = await peers();
    final uploads = Directory.systemTemp.createTempSync('phone_uploads');
    addTearDown(() => uploads.deleteSync(recursive: true));
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'PC', kind: 'pc', system: 'Win'),
      bots: bots,
      uploadsOf: (_, _) => '${uploads.path}/phone',
    );
    addTearDown(withBots.dispose);
    final bytes = [80, 75, 3, 4, 0, 1, 2];
    Future<Map> upload(String name) async => await withBots.handle(
      LinkMethods.upload,
      {'bot': 'assistant', 'name': name, 'data': base64.encode(bytes)},
    ) as Map;
    final first = (await upload('报价单.xlsx'))['path'] as String;
    expect(first, startsWith('${uploads.path}/phone/'));
    expect(first, endsWith('/报价单.xlsx'));
    expect(File(first).readAsBytesSync(), bytes);
    // The same name again: a folder of its own, the first one kept.
    final second = (await upload('报价单.xlsx'))['path'] as String;
    expect(second, isNot(first));
    expect(File(first).existsSync(), isTrue);
    expect(
      await withBots.handle(LinkMethods.upload, {
        'bot': 'assistant',
        'name': 'big.bin',
        'data': base64.encode(Uint8List(LinkLimits.upload + 1)),
      }),
      containsPair('tooLarge', true),
    );
  });

  test('a file from the phone in pieces: of any size', () async {
    final workspace = Workspace();
    addTearDown(workspace.dispose);
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    final (phone, desktop) = await peers();
    final uploads = Directory.systemTemp.createTempSync('phone_uploads');
    addTearDown(() => uploads.deleteSync(recursive: true));
    final withBots = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'PC', kind: 'pc', system: 'Win'),
      bots: bots,
      uploadsOf: (_, _) => '${uploads.path}/phone',
    );
    addTearDown(withBots.dispose);
    desktop.onRequest = withBots.handle;
    final bytes = Uint8List.fromList([
      for (var i = 0; i < LinkLimits.upload + 5; i++) i % 253,
    ]);
    final answer = await phone.callWithPieces(
      LinkMethods.uploadPieces,
      {'bot': 'assistant', 'name': '录屏.mov'},
      bytes.length,
      Stream.fromIterable([
        Uint8List.sublistView(bytes, 0, 1000),
        Uint8List.sublistView(bytes, 1000),
      ]),
    ) as Map;
    final path = answer['path'] as String;
    expect(path, startsWith('${uploads.path}/phone/'));
    expect(path, endsWith('/录屏.mov'));
    expect(File(path).readAsBytesSync(), bytes);
    // Cut short: nothing of it left.
    final folders = uploads.listSync(recursive: true).whereType<File>().length;
    Stream<Uint8List> half() async* {
      yield Uint8List(10);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      throw const FileSystemException('gone');
    }

    await expectLater(
      phone.callWithPieces(
        LinkMethods.uploadPieces,
        {'bot': 'assistant', 'name': 'half.bin'},
        100,
        half(),
      ),
      throwsA(anything),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      uploads.listSync(recursive: true).whereType<File>(),
      hasLength(folders),
    );
  });

  test('a file from the phone keeps its name, not its folders', () {
    expect(WorkspaceBridge.uploadName('../../etc/passwd'), 'passwd');
    expect(WorkspaceBridge.uploadName(r'C:\x\a:b?.txt'), 'a_b_.txt');
    expect(WorkspaceBridge.uploadName('..'), 'file');
    expect(WorkspaceBridge.uploadName(null), 'file');
    expect(WorkspaceBridge.uploadName('合同 v2.docx'), '合同 v2.docx');
  });

  test('the plan\'s limits, as the phone reads them', () async {
    ClaudeCodeKernel.forgetAccount();
    addTearDown(ClaudeCodeKernel.forgetAccount);
    final opened = await open();
    expect(opened.quota, isNull);
    workspace.threads.first.session.send(const ComposerMessage(text: 'hi'));
    await settle();
    cli.push({
      'type': 'rate_limit_event',
      'rate_limit_info': {
        'status': 'allowed',
        'unifiedWindows': {
          'five_hour': {'utilization': 0.4, 'resetsAt': 4102444800},
          'seven_day': {'utilization': 1.0, 'resetsAt': 4102531200},
          'seven_day_opus': {'utilization': 0.25, 'resetsAt': 4102531200},
        },
      },
    });
    await settle();
    final quota = updates.last.quota!;
    expect(quota['provider'], isA<String>());
    expect(quota['back'], 4102531200000);
    expect((quota['accounts']! as List).single, {
      'windows': [
        {'minutes': 300, 'left': 60, 'resets': 4102444800000},
        {'minutes': 10080, 'left': 0, 'resets': 4102531200000},
        {'minutes': 10080, 'name': 'Opus', 'left': 75, 'resets': 4102531200000},
      ],
    });
  });

  test('with acks, a stalled phone never accumulates stale updates and jumps '
      'straight to the latest state once it acks', () async {
    // A fresh pair without a mirror so we control acks manually.
    final (rawPhone, rawDesktop) = await peers();
    final ackBridge = WorkspaceBridge(
      workspace: workspace,
      peer: rawDesktop,
      device: () => const DeviceInfo(name: 'M', kind: 'mac', system: 'macOS'),
      throttle: const Duration(milliseconds: 5),
      acks: true,
      maxInFlight: 1,
    )..start();
    addTearDown(() async {
      ackBridge.dispose();
      await rawPhone.close();
      await rawDesktop.close();
    });
    final received = <Map<String, Object?>>[];
    rawPhone.events
        .where((e) => e.name == LinkEvents.session)
        .listen((e) => received.add(e.data! as Map<String, Object?>));

    final id = WorkspaceBridge.idOf(workspace.threads.first);
    await ackBridge.handle(LinkMethods.open, {'session': id});

    final session = workspace.threads.first.session;
    session.send(const ComposerMessage(text: 'go'));
    await Future<void>.delayed(const Duration(milliseconds: 25));
    // First update went out (seq 1); without an ack, further chunks coalesce.
    expect(received, hasLength(1));
    expect(received.first['seq'], 1);

    for (final chunk in ['one ', 'two ', 'three ', 'four']) {
      cli.push({
        'type': 'stream_event',
        'event': {
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': chunk},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    cli.push({'type': 'result', 'is_error': false});
    await Future<void>.delayed(const Duration(milliseconds: 25));

    // Still paused at 1 unacked frame — zero queue buildup!
    expect(received, hasLength(1));

    // Phone catches up and acks seq 1 -> desktop sends ONE update with the
    // final finished state (live: false) instead of replaying every chunk.
    await rawPhone.emit(LinkEvents.ack, {'session': id, 'seq': 1});
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(received, hasLength(2));
    expect(received.last['seq'], 2);
    expect(received.last['live'], isFalse);
  });

  test('streaming thinking items use append patches', () {
    final slimmer = LinkSessionSlimmer();
    final t0 = DateTime(2026, 11, 27, 10, 0);
    final first = ChatCodec.encode(
      ThinkingItem(text: 'step 1', tokens: 10, startedAt: t0),
    );
    final second = ChatCodec.encode(
      ThinkingItem(text: 'step 1\nstep 2', tokens: 25, startedAt: t0),
    );
    final patch = jsonAppendPatch(first, second);
    expect(patch?.$1, ['text']);
    expect(patch?.$2, '\nstep 2');
    final wire = slimmer.encode(
      LinkSessionUpdate(
        session: 's',
        start: 0,
        count: 1,
        items: [second],
        live: true,
      ),
      before: first,
    );
    expect(wire['append'], {
      'index': 0,
      'path': ['text'],
      'text': '\nstep 2',
    });
  });

  test(
    'reopening with have snaps to the latest window when many items came since',
    () async {
      final id = WorkspaceBridge.idOf(workspace.threads.first);
      final session = workspace.threads.first.session;
      session.send(const ComposerMessage(text: 'm0'));
      cli.push({'type': 'result', 'is_error': false});
      await settle();
      final first = LinkSessionUpdate.fromJson(
        (await bridge.handle(LinkMethods.open, {'session': id, 'window': 2}))!
            as Map<String, Object?>,
      );
      final have = [for (final item in first.items) linkDigest(item)];

      // Add more turns than the window (2) so the gap exceeds window.
      for (var i = 1; i <= 4; i++) {
        session.send(ComposerMessage(text: 'm$i'));
        cli.push({'type': 'result', 'is_error': false});
        await settle();
      }
      final again = LinkSessionUpdate.fromJson(
        (await bridge.handle(LinkMethods.open, {
              'session': id,
              'window': 2,
              'have': have,
            }))!
            as Map<String, Object?>,
      );
      expect(again.start, 0);
      expect(again.count, 2);
      expect(again.items, hasLength(2));
      expect(again.earlier, isTrue);
    },
  );

  test('queued messages sync to the phone and can be moved, cancelled, or sent now', () async {
    final opened = await open();
    expect(opened.queued, isEmpty);

    // Start a turn, then send three messages with now: false so they queue
    // (q1 is handed to the CLI, q2 & q3 are held in the kernel queue).
    await bridge.handle(LinkMethods.send, {'session': id, 'text': 'turn 1'});
    final r1 =
        (await bridge.handle(LinkMethods.send, {
              'session': id,
              'text': 'queued 1',
              'now': false,
            }))!
            as Map<String, Object?>;
    final r2 =
        (await bridge.handle(LinkMethods.send, {
              'session': id,
              'text': 'queued 2',
              'now': false,
            }))!
            as Map<String, Object?>;
    final r3 =
        (await bridge.handle(LinkMethods.send, {
              'session': id,
              'text': 'queued 3',
              'now': false,
            }))!
            as Map<String, Object?>;
    final q1 = r1['turn'] as String;
    final q2 = r2['turn'] as String;
    final q3 = r3['turn'] as String;
    await settle();

    List<String> queuedTexts(LinkSessionUpdate u) => [
      for (final entry in u.queued ?? const <Map<String, Object?>>[])
        (ChatCodec.decode(entry['item']) as UserMessageItem).text,
    ];
    expect(queuedTexts(updates.last), ['queued 1', 'queued 2', 'queued 3']);

    // Reorder q3 ahead of q2.
    await bridge.handle(LinkMethods.moveQueued, {
      'session': id,
      'id': q3,
      'index': 1,
    });
    await settle();
    expect(queuedTexts(updates.last), ['queued 1', 'queued 3', 'queued 2']);

    // Cancel q2 (held in queue, so it cancels immediately).
    final cancelled =
        (await bridge.handle(LinkMethods.cancelQueued, {
              'session': id,
              'id': q2,
            }))!
            as Map<String, Object?>;
    expect(cancelled['cancelled'], isTrue);
    await settle();
    expect(queuedTexts(updates.last), ['queued 1', 'queued 3']);

    // Send q1 now (interrupts turn 1).
    await bridge.handle(LinkMethods.sendQueuedNow, {'session': id, 'id': q1});
    await settle();
    expect(
      cli.written.any(
        (m) =>
            m['type'] == 'control_request' &&
            (m['request'] as Map?)?['subtype'] == 'interrupt',
      ),
      isTrue,
    );
  });

  test(
    'queued messages can be marked held and resumed via setQueuedHeld',
    () async {
      await open();
      await bridge.handle(LinkMethods.send, {'session': id, 'text': 'turn 1'});
      final r1 =
          (await bridge.handle(LinkMethods.send, {
                'session': id,
                'text': 'queued 1',
                'now': false,
              }))!
              as Map<String, Object?>;
      final r2 =
          (await bridge.handle(LinkMethods.send, {
                'session': id,
                'text': 'queued 2',
                'now': false,
              }))!
              as Map<String, Object?>;
      final q2 = r2['turn'] as String;
      await settle();
      expect(r1['turn'], isA<String>());

      // Mark q2 (held in kernel queue, cancels synchronously) as held.
      final held =
          (await bridge.handle(LinkMethods.setQueuedHeld, {
                'session': id,
                'id': q2,
                'held': true,
              }))!
              as Map<String, Object?>;
      expect(held['changed'], isTrue);
      expect(held['id'], q2);
      await settle();
      final afterHold = updates.last.queued!;
      expect(afterHold, hasLength(2));
      expect(afterHold[0]['held'], isNull);
      expect(afterHold[1]['id'], q2);
      expect(afterHold[1]['held'], isTrue);

      // Missing id reports changed: false with no id.
      final missing =
          (await bridge.handle(LinkMethods.setQueuedHeld, {
                'session': id,
                'id': 'no-such-id',
                'held': true,
              }))!
              as Map<String, Object?>;
      expect(missing, {'changed': false});

      // Resume q2 back into the live queue and verify the new id is returned.
      final resumed =
          (await bridge.handle(LinkMethods.setQueuedHeld, {
                'session': id,
                'id': q2,
                'held': false,
              }))!
              as Map<String, Object?>;
      expect(resumed['changed'], isTrue);
      final resumedId = resumed['id'] as String;
      expect(resumedId, isNot(q2));
      await settle();
      final afterResume = updates.last.queued!;
      expect(afterResume, hasLength(2));
      expect(afterResume.every((e) => e['held'] != true), isTrue);
      expect(afterResume[1]['id'], resumedId);

      // Re-holding using the returned new id works without a stale-id miss.
      final reheld =
          (await bridge.handle(LinkMethods.setQueuedHeld, {
                'session': id,
                'id': resumedId,
                'held': true,
              }))!
              as Map<String, Object?>;
      expect(reheld['changed'], isTrue);
      expect(reheld['id'], resumedId);
      await settle();
      final afterRehold = updates.last.queued!;
      expect(afterRehold[1]['id'], resumedId);
      expect(afterRehold[1]['held'], isTrue);
    },
  );

  test(
    'background tasks propagate stoppable: false and stopTask RPC refuses them',
    () async {
      await open();
      await bridge.handle(LinkMethods.send, {'session': id, 'text': 'run bg'});
      await settle();

      cli.push({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'bg-unstoppable',
        'task_type': 'local_bash',
        'description': 'acp server',
        'is_backgrounded': true,
        'stoppable': false,
      });
      cli.push({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'bg-stoppable',
        'task_type': 'local_bash',
        'description': 'claude watcher',
        'is_backgrounded': true,
      });
      await settle();

      final tasks = updates.last.tasks;
      final unstoppable = tasks.firstWhere((t) => t.id == 'bg-unstoppable');
      final stoppable = tasks.firstWhere((t) => t.id == 'bg-stoppable');
      expect(unstoppable.stoppable, isFalse);
      expect(unstoppable.toJson()['stoppable'], isFalse);
      expect(LinkTask.fromJson(unstoppable.toJson()).stoppable, isFalse);

      expect(stoppable.stoppable, isTrue);
      expect(stoppable.toJson().containsKey('stoppable'), isFalse);
      expect(LinkTask.fromJson(stoppable.toJson()).stoppable, isTrue);

      // stopTask RPC must be a no-op for non-stoppable tasks.
      cli.written.clear();
      await bridge.handle(LinkMethods.stopTask, {
        'session': id,
        'task': 'bg-unstoppable',
      });
      await settle();
      expect(
        cli.written.where(
          (m) =>
              m['type'] == 'control_request' &&
              (m['request'] as Map?)?['subtype'] == 'stop_task',
        ),
        isEmpty,
      );

      // stopTask RPC still forwards stop_task for stoppable tasks.
      await bridge.handle(LinkMethods.stopTask, {
        'session': id,
        'task': 'bg-stoppable',
      });
      await settle();
      expect(
        cli.written.any(
          (m) =>
              m['type'] == 'control_request' &&
              (m['request'] as Map?)?['subtype'] == 'stop_task' &&
              (m['request'] as Map?)?['task_id'] == 'bg-stoppable',
        ),
        isTrue,
      );
    },
  );

  test('unchanged ImageAttachment bytes are base64-encoded once and offloaded when large', () async {
    WorkspaceBridge.resetSerializationStatsForTest();
    final bytes = Uint8List.fromList(
      List<int>.generate(96 * 1024, (i) => i & 0xff),
    );
    final attachment = ImageAttachment(
      bytes: bytes,
      mediaType: 'image/png',
      name: 'big.png',
    );
    final session = workspace.threads.first.session;
    await open();
    updates.clear();

    session.send(ComposerMessage(text: 'see pic', images: [attachment]));
    await settle();
    // Large image was offloaded to an isolate and encoded exactly once.
    expect(WorkspaceBridge.base64EncodeCount, 1);
    expect(WorkspaceBridge.isolateOffloadCount, greaterThanOrEqualTo(1));

    // Turn finishes -> UserMessageItem is replaced via copyWith (worked/usage)
    // sharing the same ImageAttachment bytes; must NOT re-run base64Encode.
    cli.push({'type': 'result', 'is_error': false});
    await settle();
    expect(WorkspaceBridge.base64EncodeCount, 1);

    // Verify wire payload matches ChatCodec.encode byte-for-byte (key order
    // and linkDigest parity) and image bytes round-trip cleanly.
    final firstOpen = await open();
    final userJson = firstOpen.items.last as Map<String, Object?>;
    final decoded = ChatCodec.decode(userJson) as UserMessageItem;
    expect(decoded.images.single.bytes, bytes);
    final lastItem = session.itemAt(session.itemCount - 1);
    expect(jsonEncode(userJson), jsonEncode(ChatCodec.encode(lastItem)));
    expect(WorkspaceBridge.base64EncodeCount, 1);

    // Reopen with `have` digests: still no redundant base64Encode.
    final have = [for (final item in firstOpen.items) linkDigest(item)];
    final reopened = LinkSessionUpdate.fromJson(
      (await bridge.handle(LinkMethods.open, {'session': id, 'have': have}))!
          as Map<String, Object?>,
    );
    expect(reopened.start, firstOpen.count);
    expect(reopened.items, isEmpty);
    expect(WorkspaceBridge.base64EncodeCount, 1);
  });

  test('large streaming updates offload slimming to Isolate.run without reordering', () async {
    WorkspaceBridge.resetSerializationStatsForTest();
    final mirror = LinkSessionMirror()
      ..opened(
        jsonDecode(
          jsonEncode(await bridge.handle(LinkMethods.open, {'session': id})),
        ) as Map<String, Object?>,
      );
    final wire = <Map<String, Object?>>[];
    final sub = phone.events
        .where((e) => e.name == LinkEvents.session)
        .listen((e) => wire.add(e.data! as Map<String, Object?>));
    addTearDown(sub.cancel);

    await bridge.handle(LinkMethods.send, {'session': id, 'text': 'big'});
    await settle();

    Future<void> stream(Map<String, Object?> event) async {
      cli.push({'type': 'stream_event', 'event': event});
      await settle();
    }

    await stream({
      'type': 'message_start',
      'message': {
        'id': 'm-big',
        'usage': {'input_tokens': 1},
      },
    });
    await stream({
      'type': 'content_block_start',
      'index': 0,
      'content_block': {'type': 'text', 'text': ''},
    });

    final bigChunk = 'A' * (72 * 1024);
    for (final chunk in [bigChunk, '-part2', '-part3', '-part4']) {
      await stream({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': chunk},
      });
    }

    expect(WorkspaceBridge.isolateOffloadCount, greaterThanOrEqualTo(1));
    final applied = [for (final update in wire) mirror.apply(update)];
    expect(applied, everyElement(isNotNull));
    expect(wire.where((w) => w['append'] != null), isNotEmpty);

    final fresh = await open();
    final last = applied.last!;
    expect(last['count'], fresh.count);
    final mirroredItems = last['items']! as List;
    expect(
      jsonEncode(mirroredItems),
      jsonEncode(fresh.items.sublist(fresh.count - mirroredItems.length)),
    );
    expect(jsonEncode(fresh.items), contains('$bigChunk-part2-part3-part4'));
  });

  test('startAsync with offloaded slimming defers concurrent session deltas until open returns', () async {
    final (fastPhone, fastDesktop) = await peers();
    final fastBridge = WorkspaceBridge(
      workspace: workspace,
      peer: fastDesktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      throttle: Duration.zero,
    )..start();
    addTearDown(fastBridge.dispose);

    // Start an active turn and queue a large message (> 64 KiB) so
    // `startAsync()` offloads `_slimEncode(update, full: true)` to Isolate.run.
    await fastBridge.handle(LinkMethods.send, {'session': id, 'text': 'go'});
    await fastBridge.handle(LinkMethods.send, {
      'session': id,
      'text': 'Q' * (80 * 1024),
      'now': false,
    });
    await settle();

    WorkspaceBridge.resetSerializationStatsForTest();
    var openCompleted = false;
    final eventsBeforeOpen = <Map<String, Object?>>[];
    final wire = <Map<String, Object?>>[];
    final sub = fastPhone.events
        .where((e) => e.name == LinkEvents.session)
        .listen((e) {
          final data = e.data! as Map<String, Object?>;
          if (!openCompleted) eventsBeforeOpen.add(data);
          wire.add(data);
        });
    addTearDown(sub.cancel);

    final openFuture = fastBridge.handle(LinkMethods.open, {'session': id});
    // Mark completion on the exact microtask `handle(open)` resolves (when
    // LinkPeer writes the `open` reply), not after the test's own delay.
    openFuture.whenComplete(() => openCompleted = true);

    // Fire live session notifications while `startAsync` is awaiting Isolate.run.
    cli.push({
      'type': 'stream_event',
      'event': {
        'type': 'message_start',
        'message': {
          'id': 'm-open-race',
          'usage': {'input_tokens': 1},
        },
      },
    });
    cli.push({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      },
    });
    cli.push({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'during-open-1 '},
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 1));
    cli.push({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'during-open-2'},
      },
    });

    final openedRaw = (await openFuture)! as Map<String, Object?>;

    expect(WorkspaceBridge.isolateOffloadCount, greaterThanOrEqualTo(1));
    expect(eventsBeforeOpen, isEmpty);

    final mirror = LinkSessionMirror()
      ..opened(jsonDecode(jsonEncode(openedRaw)) as Map<String, Object?>);

    // Push one more delta after open completes and verify everything applies
    // cleanly in order with zero slimmer corruption.
    cli.push({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': ' after-open'},
      },
    });
    await settle();

    final applied = [for (final update in wire) mirror.apply(update)];
    expect(applied, isNotEmpty);
    expect(applied, everyElement(isNotNull));
    expect(
      jsonEncode(applied.last!['items']),
      contains('during-open-1 during-open-2 after-open'),
    );
  });

  test(
    'earlier does not spin in a microtask loop while a session emit is pending',
    () async {
      // Regression for R3QVH36T: `_flushAsync` used to call
      // `preparing.complete()` before `await emitFuture` while leaving
      // `_preparing` non-null until `finally`. An `earlier()` call arriving
      // during `await emitFuture` then spun forever in
      // `while (_preparing != null) { await _preparing; }`, starving the event
      // loop so `emitFuture` could never finish.
      final (a, b) = MemoryLinkConnection.pair(
        a: LinkIdentity.generate().id,
        b: LinkIdentity.generate().id,
      );
      Completer<void>? emitStarted;
      Completer<void>? releaseEmit;
      final gatedDesktopConn = _GateLinkConnection(
        b,
        onSend: (bytes) async {
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is Map &&
              decoded['ev'] == LinkEvents.session &&
              emitStarted != null &&
              !emitStarted.isCompleted) {
            emitStarted.complete();
            await releaseEmit!.future;
          }
        },
      );
      final accepted = LinkPeer.accept(gatedDesktopConn);
      final gatedPhone = await LinkPeer.connect(a);
      final gatedDesktop = await accepted;
      addTearDown(gatedPhone.close);
      addTearDown(gatedDesktop.close);

      final gatedBridge = WorkspaceBridge(
        workspace: workspace,
        peer: gatedDesktop,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        throttle: Duration.zero,
      )..start();
      addTearDown(gatedBridge.dispose);

      // Seed enough turns so `window: 2` leaves earlier items available.
      final session = workspace.threads.first.session;
      for (var i = 0; i < 3; i++) {
        session.send(ComposerMessage(text: 'turn-$i'));
        cli.push({'type': 'result', 'is_error': false});
        await settle();
      }

      final opened = LinkSessionUpdate.fromJson(
        (await gatedBridge.handle(LinkMethods.open, {
              'session': id,
              'window': 2,
            }))!
            as Map<String, Object?>,
      );
      expect(opened.earlier, isTrue);

      final emitted = <Map<String, Object?>>[];
      final sub = gatedPhone.events
          .where((e) => e.name == LinkEvents.session)
          .listen((e) => emitted.add(e.data! as Map<String, Object?>));
      addTearDown(sub.cancel);

      // Hold the next session emit in flight inside `_flushAsync`.
      emitStarted = Completer<void>();
      releaseEmit = Completer<void>();
      session.send(const ComposerMessage(text: 'live-turn'));
      await emitStarted.future;

      // Call `earlier` while `emitFuture` is still blocked. Must complete
      // without waiting for `releaseEmit` or spinning the microtask queue.
      final reply =
          (await gatedBridge.handle(LinkMethods.earlier, {
                'session': id,
                'count': 2,
              }))!
              as Map<String, Object?>;
      expect(reply['items'] as List, hasLength(2));

      // Release the held emit and confirm subsequent deltas keep flowing.
      releaseEmit.complete();
      await settle();
      expect(emitted, isNotEmpty);

      cli.push({'type': 'result', 'is_error': false});
      await settle();
      expect(emitted.last['live'], isFalse);
    },
  );

  test('polishPrompt uses desktop auxiliary model with session context and preserves markers', () async {
    String? seenPrompt;
    String? seenLocation;
    composerPolishAsker =
        (system, prompt, {cancel, model, exact = false, location}) async {
          seenPrompt = prompt;
          seenLocation = location;
          return '请重构 ⟦1⟧ 中的登录校验逻辑并补充测试';
        };
    addTearDown(() => composerPolishAsker = null);

    final result =
        (await bridge.handle(LinkMethods.polishPrompt, {
              'text': '改一下 `/src/auth.dart` 的登录',
              'session': id,
              'id': 'req-1',
            }))!
            as Map<String, Object?>;

    expect(result['text'], '请重构 `/src/auth.dart` 中的登录校验逻辑并补充测试');
    expect(seenPrompt, contains('⟦1⟧'));
    expect(seenLocation, workspace.threads.first.session.kernelContext.cwd);
  });

  test(
    'cancelPolishPrompt cancels an in-flight polishPrompt request',
    () async {
      final started = Completer<void>();
      final cancelled = Completer<void>();
      composerPolishAsker =
          (system, prompt, {cancel, model, exact = false, location}) async {
            started.complete();
            await cancel;
            cancelled.complete();
            throw const ClaudeHaikuCancelled();
          };
      addTearDown(() => composerPolishAsker = null);

      final pending = bridge.handle(LinkMethods.polishPrompt, {
        'text': '优化接口',
        'id': 'req-cancel',
      });
      final rejected = expectLater(
        pending,
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      await started.future;

      await bridge.handle(LinkMethods.cancelPolishPrompt, {'id': 'req-cancel'});
      await cancelled.future;
      await rejected;
    },
  );

  test(
    'cold session open waits for loadingHistory before matching have',
    () async {
      final replayReady = Completer<ClaudeHistoryPage>();
      var cliStarts = 0;
      late final KernelDescriptor coldDescriptor;
      coldDescriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: _KeptCatalog(),
        create: (context) => ClaudeCodeKernel(
          coldDescriptor,
          KernelContext(
            cwd: '/p',
            resume: SessionRecord(
              id: 'cold-s',
              title: 'cold',
              updatedAt: DateTime(2026),
              cwd: '/p',
            ),
          ),
          start: (_) async {
            cliStarts++;
            return FakeCli();
          },
          readHistoryPage: (session, {required turns, before}) =>
              replayReady.future,
        ),
      );
      final coldWorkspace = Workspace(
        projects: const [Project('p', '/p')],
        kernels: [coldDescriptor],
      );
      final coldThread = coldWorkspace.startAgent(coldWorkspace.projects.first);
      final (client, server) = await peers();
      final coldBridge = WorkspaceBridge(
        workspace: coldWorkspace,
        peer: server,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        throttle: const Duration(milliseconds: 20),
      )..start();
      addTearDown(() async {
        coldBridge.dispose();
        coldWorkspace.dispose();
        await client.close();
        await server.close();
      });

      final coldId = WorkspaceBridge.idOf(coldThread);
      final opening = coldBridge.handle(LinkMethods.open, {
        'session': coldId,
        'window': 10,
      });
      var settled = false;
      unawaited(opening.then((_) => settled = true));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(settled, isFalse);
      // Read-only browsing must not spawn the CLI process.
      expect(cliStarts, 0);

      replayReady.complete(page(['u4', 'u5', 'u6'], earlier: 'u4'));
      final raw = (await opening)! as Map<String, Object?>;
      final update = LinkSessionUpdate.fromJson(raw);
      expect(update.items, hasLength(6));
      expect(cliStarts, 0);

      // Interactive action activates the session and starts the CLI on demand.
      await coldBridge.handle(LinkMethods.choose, {
        'session': coldId,
        'kind': 'mode',
        'option': 'default',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cliStarts, 1);

      // Re-opening with `have` digests after replay skips already-cached items.
      final have = [for (final item in update.items) linkDigest(item)];
      final reopen = LinkSessionUpdate.fromJson(
        (await coldBridge.handle(LinkMethods.open, {
              'session': coldId,
              'window': 10,
              'have': have,
            }))!
            as Map<String, Object?>,
      );
      expect(reopen.start, update.items.length);
      expect(reopen.items, isEmpty);
      await pumpEventQueue();
    },
  );

  test(
    'cold session open times out cleanly when loadingHistory stalls',
    () async {
      final neverReady = Completer<ClaudeHistoryPage>();
      late final KernelDescriptor stalledDescriptor;
      stalledDescriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: _KeptCatalog(),
        create: (context) => ClaudeCodeKernel(
          stalledDescriptor,
          KernelContext(
            cwd: '/p',
            resume: SessionRecord(
              id: 'stalled-s',
              title: 'stalled',
              updatedAt: DateTime(2026),
              cwd: '/p',
            ),
          ),
          start: (_) async => FakeCli(),
          readHistoryPage: (session, {required turns, before}) =>
              neverReady.future,
        ),
      );
      final stalledWorkspace = Workspace(
        projects: const [Project('p', '/p')],
        kernels: [stalledDescriptor],
      );
      final stalledThread = stalledWorkspace.startAgent(
        stalledWorkspace.projects.first,
      );
      final (client, server) = await peers();
      final stalledBridge = WorkspaceBridge(
        workspace: stalledWorkspace,
        peer: server,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        historyWaitTimeout: const Duration(milliseconds: 60),
      )..start();
      addTearDown(() async {
        stalledBridge.dispose();
        stalledWorkspace.dispose();
        await client.close();
        await server.close();
      });

      final stalledId = WorkspaceBridge.idOf(stalledThread);
      final raw =
          (await stalledBridge.handle(LinkMethods.open, {
                'session': stalledId,
              }))!
              as Map<String, Object?>;
      expect(LinkSessionUpdate.fromJson(raw).items, isEmpty);
    },
  );

  test('setAway pauses group and state pushes until returning', () async {
    final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    addTearDown(bots.dispose);
    bots.groups.tell = (_, _, _) {};
    final bot = bots.save(name: 'A', identity: '', abilities: {});
    final group = bots.groups.save(name: 'G', members: [bot.id]);
    final (client, server) = await peers();
    final events = <LinkEvent>[];
    final sub = client.events.listen(events.add);
    final groupBridge = WorkspaceBridge(
      workspace: workspace,
      peer: server,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      bots: bots,
      throttle: const Duration(milliseconds: 20),
    )..start();
    addTearDown(() async {
      await sub.cancel();
      groupBridge.dispose();
      await client.close();
      await server.close();
    });

    await groupBridge.handle(LinkMethods.openGroup, {'group': group.id});
    events.clear();

    groupBridge.setAway(true);
    bots.groups.send(group.id, text: 'hello while away');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      events.where(
        (e) => e.name == LinkEvents.group || e.name == LinkEvents.state,
      ),
      isEmpty,
    );

    groupBridge.setAway(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(events.any((e) => e.name == LinkEvents.group), isTrue);
    expect(events.any((e) => e.name == LinkEvents.state), isTrue);
    expect(bots.groups.unread(group.id), 0);
  });

  test('isSensitiveExternalPath blocks keys, state, and credentials', () {
    final stateMobile = '${DataDirectory.current.stateDir}/mobile.json';
    final secretFile = '${DataDirectory.current.path}/secrets/openai.key';
    for (final blocked in [
      stateMobile,
      secretFile,
      '/home/alice/.ssh/id_rsa',
      '/HOME/ALICE/.SSH/ID_ED25519',
      '/Users/alice/.gnupg/secring.gpg',
      '/Users/alice/.aws/credentials',
      '/Users/alice/.kube/config',
      '/Users/alice/.docker/config.json',
      '/Users/alice/.netrc',
      '/Users/alice/Library/Application Support/baocode/state/mobile.json',
      '/Users/alice/Library/Keychains/login.keychain-db',
      r'C:\Users\alice\AppData\Roaming\baocode\state\mobile.json',
      r'C:\Users\alice\AppData\Roaming\Microsoft\Credentials\abc',
      r'C:\Windows\System32\config\SAM',
      '/etc/shadow',
      '/proc/self/environ',
      '/Users/alice/.config/gcloud/application_default_credentials.json',
      '/Users/alice/.claude/.credentials.json',
      '/Users/alice/.codex/auth.json',
      '/Users/alice/.config/gh/hosts.yml',
      '/Users/alice/Library/Cookies/Cookies.binarycookies',
      '/Users/alice/.mozilla/firefox/abc/cookies.sqlite',
      '/private/etc/sudoers',
      '/private/etc/master.passwd',
      r'\\?\C:\Users\alice\AppData\Roaming\baocode\state\mobile.json',
      r'C:\Users\alice\.ssh\id_rsa::$DATA',
      r'\\server\share\state\mobile.json::$DATA',
      r'C:.ssh\id_rsa',
      r'C:foo\.ssh\id_rsa',
      r'C:state\mobile.json::$DATA',
      r'C:baocode\state\mobile.json::$DATA',
      '/Users/alice/dir:2026/.ssh/id_rsa',
    ]) {
      expect(
        WorkspaceBridge.isSensitiveExternalPath(blocked, isWindows: false),
        isTrue,
        reason: 'expected blocked: $blocked',
      );
    }
    expect(
      WorkspaceBridge.isSensitiveExternalPath(
        r'.baocode/state/mobile.json::$DATA',
        isWindows: true,
      ),
      isTrue,
    );
    for (final allowed in [
      '/tmp/a.log',
      '/Users/alice/Documents/notes.md',
      '/var/log/system.log',
      // POSIX directory and file names may legitimately contain `:`.
      '/Users/alice/project:2026/notes.md',
      '/tmp/build:1/output.log',
    ]) {
      expect(
        WorkspaceBridge.isSensitiveExternalPath(allowed, isWindows: false),
        isFalse,
        reason: 'expected allowed: $allowed',
      );
    }
  });

  test('LinkMethods.ping returns ok and timestamp', () async {
    final ws = Workspace.mock();
    final (client, server) = await peers();
    final b = WorkspaceBridge(
      workspace: ws,
      peer: server,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
    )..start();
    addTearDown(() async {
      b.dispose();
      ws.dispose();
      await client.close();
      await server.close();
    });

    final reply =
        await b.handle(LinkMethods.ping, const {}) as Map<String, Object?>;
    expect(reply['ok'], isTrue);
    expect(reply['ts'], isA<int>());
  });

  test('urgent interaction during deferred away reload emits clean full '
      'snapshot without slimmer race', () async {
    FakeCli? activeCli;
    late final KernelDescriptor desc;
    desc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      catalog: _KeptCatalog(),
      create: (context) => ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's-urgent',
            title: 'urgent',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async => activeCli = FakeCli(),
        readHistoryPage: (session, {required turns, before}) async =>
            page(['u1', 'u2']),
      ),
    );
    final ws = Workspace(projects: const [Project('p', '/p')], kernels: [desc]);
    await ws.refresh();
    final thread = ws.threads.firstWhere((t) => t.record?.id == 'k');
    final (client, server) = await peers();
    final events = <LinkEvent>[];
    final sub = client.events.listen(events.add);
    final b = WorkspaceBridge(
      workspace: ws,
      peer: server,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      hasPushToken: () => false,
      throttle: const Duration(milliseconds: 10),
    )..start();
    addTearDown(() async {
      await sub.cancel();
      b.dispose();
      ws.dispose();
      await client.close();
      await server.close();
    });

    final sid = WorkspaceBridge.idOf(thread);
    await b.handle(LinkMethods.open, {'session': sid});
    await b.handle(LinkMethods.choose, {
      'session': sid,
      'kind': 'mode',
      'option': 'default',
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    events.clear();

    // Reload while away creates a deferred `_pendingFull` follow.
    b.setAway(true);
    ws.reload(thread);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(events.where((e) => e.name == LinkEvents.session), isEmpty);
    expect(activeCli, isNotNull);

    // An urgent permission prompt arrives without a push token: must bypass
    // away suppression as a clean full snapshot (`start == 0`) with the
    // interaction included.
    activeCli!.push({
      'type': 'control_request',
      'request_id': 'req-1',
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': 'Bash',
        'input': {'command': 'ls', 'description': 'List'},
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(thread.session.pendingInteraction, isNotNull);

    b.setAway(false);
    await Future<void>.delayed(const Duration(milliseconds: 60));

    final updates = events
        .where((e) => e.name == LinkEvents.session)
        .map((e) => LinkSessionUpdate.fromJson(e.data! as Map<String, Object?>))
        .toList();
    expect(updates, isNotEmpty);
    expect(updates.first.start, 0);
    expect(updates.first.interaction, isNotNull);
    await pumpEventQueue();
  });

  test(
    'symlink inside project or /tmp targeting sensitive file is blocked',
    () async {
      final root = await Directory.systemTemp.createTemp('bridge_sym_test');
      addTearDown(() => root.delete(recursive: true));
      final secretDir = Directory('${root.path}/.ssh')..createSync();
      final secretFile = File('${secretDir.path}/id_ed25519')
        ..writeAsStringSync('TOP-SECRET');
      final projDir = Directory('${root.path}/proj')..createSync();
      final projLink = Link('${projDir.path}/leak.txt')
        ..createSync(secretFile.path);
      final extLink = Link('${root.path}/ext_leak.txt')
        ..createSync(secretFile.path);

      final symWorkspace = Workspace(projects: [Project('proj', projDir.path)]);
      addTearDown(symWorkspace.dispose);
      final (client, server) = await peers();
      final symBridge = WorkspaceBridge(
        workspace: symWorkspace,
        peer: server,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      )..start();
      addTearDown(() async {
        symBridge.dispose();
        await client.close();
        await server.close();
      });

      for (final attempt in [projLink.path, 'leak.txt', extLink.path]) {
        await expectLater(
          symBridge.handle(LinkMethods.read, {
            'project': projDir.path,
            'path': attempt,
          }),
          throwsA(
            isA<LinkRemoteException>().having(
              (e) => e.code,
              'code',
              'notFound',
            ),
          ),
          reason: 'expected symlink blocked: $attempt',
        );
      }
      await pumpEventQueue();
    },
  );

  test('reopening the same session preserves attachment and away refollow emits '
      'full snapshot on resume', () async {
    var cliStarts = 0;
    late final KernelDescriptor desc;
    desc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      catalog: _KeptCatalog(),
      create: (context) => ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/p',
          resume: SessionRecord(
            id: 's-re',
            title: 're',
            updatedAt: DateTime(2026),
            cwd: '/p',
          ),
        ),
        start: (_) async {
          cliStarts++;
          return FakeCli();
        },
        readHistoryPage: (session, {required turns, before}) async =>
            page(['u4', 'u5']),
      ),
    );
    final ws = Workspace(projects: const [Project('p', '/p')], kernels: [desc]);
    await ws.refresh();
    final thread = ws.threads.firstWhere((t) => t.record?.id == 'k');
    final (client, server) = await peers();
    final events = <LinkEvent>[];
    final sub = client.events.listen(events.add);
    final b = WorkspaceBridge(
      workspace: ws,
      peer: server,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      throttle: const Duration(milliseconds: 20),
    )..start();
    addTearDown(() async {
      await sub.cancel();
      b.dispose();
      ws.dispose();
      await client.close();
      await server.close();
    });

    final sid = WorkspaceBridge.idOf(thread);
    await b.handle(LinkMethods.open, {'session': sid});
    expect(cliStarts, 0);
    await b.handle(LinkMethods.choose, {
      'session': sid,
      'kind': 'mode',
      'option': 'default',
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cliStarts, 1);

    // Re-opening the same session must inherit attachment (no premature detach).
    await b.handle(LinkMethods.open, {'session': sid});
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Reload while away must defer the full snapshot without poisoning slimmer.
    events.clear();
    b.setAway(true);
    ws.reload(thread);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(events.where((e) => e.name == LinkEvents.session), isEmpty);

    b.setAway(false);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final resumed = events
        .where((e) => e.name == LinkEvents.session)
        .map((e) => LinkSessionUpdate.fromJson(e.data! as Map<String, Object?>))
        .toList();
    expect(resumed, isNotEmpty);
    expect(resumed.first.start, 0);
    await pumpEventQueue();
  });

  test('uploadPieces inline bytesBase64 caps at 23 MiB and pre-checks Base64 length before decoding', () async {
    expect(WorkspaceBridge.maxInlineUploadPiecesBytes, 23 * 1024 * 1024);

    // Oversized declaredSize returns tooLarge immediately without decoding.
    final declaredTooLarge = await bridge.handle(LinkMethods.uploadPieces, {
      'project': '/p',
      'name': 'big.bin',
      'size': WorkspaceBridge.maxInlineUploadPiecesBytes + 1,
      'bytesBase64': 'not-even-valid-base64!!!',
    });
    expect(declaredTooLarge, {
      'tooLarge': true,
      'size': WorkspaceBridge.maxInlineUploadPiecesBytes + 1,
    });

    // Oversized Base64 string (> 23 MiB encoded chars) returns tooLarge
    // BEFORE attempting Base64 decode (no FormatException thrown).
    const maxChars =
        ((WorkspaceBridge.maxInlineUploadPiecesBytes + 2) ~/ 3) * 4;
    final hugeInvalidBase64 = '!' * (maxChars + 4);
    final encodedTooLarge = await bridge.handle(LinkMethods.uploadPieces, {
      'project': '/p',
      'name': 'huge.bin',
      'bytesBase64': hugeInvalidBase64,
    });
    expect(encodedTooLarge, isA<Map<String, Object?>>());
    expect((encodedTooLarge! as Map)['tooLarge'], isTrue);
    expect(
      (encodedTooLarge as Map)['size'],
      greaterThan(WorkspaceBridge.maxInlineUploadPiecesBytes),
    );
  });

  test(
    'choose supports account activation and balance strategy updates',
    () async {
      final quota = _FakeLinkQuota();
      final (client, server) = await peers();
      final customBridge = WorkspaceBridge(
        workspace: workspace,
        peer: server,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        quota: quota,
        throttle: const Duration(milliseconds: 10),
      )..start();
      addTearDown(() async {
        customBridge.dispose();
        await client.close();
        await server.close();
      });

      final sid = id;
      await customBridge.handle(LinkMethods.choose, {
        'session': sid,
        'kind': 'account',
        'option': 'acc_2',
      });
      expect(quota.activated, ['acc_2']);

      await customBridge.handle(LinkMethods.choose, {
        'session': sid,
        'kind': 'balance',
        'option': 'fill-first',
      });
      expect(quota.balances, ['fill-first']);

      quota.nextResult = const PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain('Missing token'),
      );
      await expectLater(
        customBridge.handle(LinkMethods.choose, {
          'session': sid,
          'kind': 'account',
          'option': 'acc_bad',
        }),
        throwsA(
          isA<LinkRemoteException>()
              .having((e) => e.code, 'code', 'failed')
              .having((e) => e.message, 'message', 'Missing token'),
        ),
      );

      quota.nextResult = null;
      await expectLater(
        customBridge.handle(LinkMethods.choose, {
          'session': sid,
          'kind': 'balance',
          'option': 'manual',
        }),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.unsupported,
          ),
        ),
      );
    },
  );
}

class _FakeLinkQuota extends LinkQuota {
  _FakeLinkQuota()
    : super(providers: ModelProviders.memory(), codex: CodexUnavailable());

  final List<String> activated = [];
  final List<String> balances = [];
  PluginAccountActionResult? nextResult = const PluginAccountActionResult(
    ok: true,
  );

  @override
  Future<PluginAccountActionResult?> activateAccount(
    ChatSession session,
    String accountId,
  ) async {
    activated.add(accountId);
    return nextResult;
  }

  @override
  Future<PluginAccountActionResult?> setBalance(
    ChatSession session,
    String strategy,
  ) async {
    balances.add(strategy);
    return nextResult;
  }
}

class _GateLinkConnection implements LinkConnection {
  _GateLinkConnection(this._inner, {required this.onSend})
    : _incoming = _inner.incoming
          .map((stream) => _GateLinkStream(stream, onSend: onSend))
          .asBroadcastStream();

  final LinkConnection _inner;
  final Future<void> Function(Uint8List bytes) onSend;
  final Stream<LinkStream> _incoming;

  @override
  String get remote => _inner.remote;

  @override
  Future<LinkStream> open() async =>
      _GateLinkStream(await _inner.open(), onSend: onSend);

  @override
  Stream<LinkStream> get incoming => _incoming;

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

class _GateLinkStream implements LinkStream {
  _GateLinkStream(this._inner, {required this.onSend});

  final LinkStream _inner;
  final Future<void> Function(Uint8List bytes) onSend;

  @override
  Stream<Uint8List> get messages => _inner.messages;

  @override
  Future<void> send(Uint8List message) async {
    await onSend(message);
    await _inner.send(message);
  }

  @override
  Future<void> sendRaw(Uint8List message) async {
    await onSend(message);
    await _inner.sendRaw(message);
  }

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}

/// A phone's end and a desktop's, connected.
Future<(LinkPeer, LinkPeer)> peers() async {
  final (a, b) = MemoryLinkConnection.pair(
    a: LinkIdentity.generate().id,
    b: LinkIdentity.generate().id,
  );
  final accepted = LinkPeer.accept(b);
  final connected = await LinkPeer.connect(a);
  return (connected, await accepted);
}

/// Lists one kept session in the project.
class _KeptCatalog implements SessionCatalog {
  @override
  Future<List<ProjectRecord>> projects() async => [
    ProjectRecord(
      path: '/p',
      sessions: [
        SessionRecord(
          id: 'k',
          title: 'kept',
          updatedAt: DateTime(2026),
          cwd: '/p',
        ),
      ],
    ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}
