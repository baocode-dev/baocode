import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/widgets/content_image.dart';
import 'package:baocode/chat/widgets/copy_button.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/images/image_picks.dart';
import 'package:baocode/images/image_steps.dart';
import 'package:baocode/images/image_tools.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// A 1×1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  group('a call of generate_image', () {
    setUp(() => ClaudeSdkTools.register(ImageTools.tool(const [])));
    tearDown(() => ClaudeSdkTools.unregister(ImageTools.name));

    late Transcript transcript;
    late ClaudeTranslator translator;
    setUp(() {
      transcript = Transcript();
      var seq = 0;
      translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
    });

    test('is a picture step; its files are where the tool saved them', () {
      translator.translate({
        'type': 'assistant',
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'g1',
              'name': 'mcp__baocode__generate_image',
              'input': {'prompt': 'A red fox\nin snow', 'aspect_ratio': '16:9'},
            },
          ],
        },
      });
      var step = transcript.itemAt(0) as ToolCallItem;
      expect(step.kind, ToolKind.image);
      expect(step.callId, 'g1', reason: 'what its call is asked by');
      expect(step.status, ToolStatus.running);
      expect(step.target, 'A red fox');
      translator.translate({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'g1',
              'content': [
                {
                  'type': 'text',
                  'text':
                      'Generated an image with X, saved to:\n'
                      '- /p/fox.png (1×1)\n'
                      'The user sees it in the conversation already.',
                },
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'data': _png,
                    'media_type': 'image/png',
                  },
                },
              ],
            },
          ],
        },
      });
      step = transcript.itemAt(0) as ToolCallItem;
      expect(step.status, ToolStatus.succeeded);
      expect(step.images.single.bytes, base64Decode(_png));
      expect(step.imageFiles, ['/p/fox.png']);
    });

    test('keeps saved image path when tool_result is plain text with offloaded marker', () {
      translator.translate({
        'type': 'assistant',
        'message': {
          'id': 'm2',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'g2',
              'name': 'mcp__baocode__generate_image',
              'input': {'prompt': 'A golden mascot'},
            },
          ],
        },
      });
      translator.translate({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'g2',
              'content':
                  'Generated an image with Model (@p/m), saved to:\n'
                  '- /Users/me/Library/Application Support/baocode/images/2026-12-24/mascot.png (1024×1024)\n'
                  'The user sees it in the conversation already.\n'
                  '[Resource offloaded to file:///Users/me/brain/media_0.png]',
            },
          ],
        },
      });
      final step = transcript.itemAt(0) as ToolCallItem;
      expect(step.images, isEmpty);
      expect(step.imageFiles, [
        '/Users/me/Library/Application Support/baocode/images/2026-12-24/mascot.png',
      ]);
    });

    test(
      'extracts offloaded image file URI into imageFiles for other tools',
      () {
        translator.translate({
          'type': 'assistant',
          'message': {
            'id': 'm3',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'm_snap',
                'name': 'mcp__figma__render',
                'input': {'node': '1:2'},
              },
            ],
          },
        });
        translator.translate({
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'm_snap',
                'content':
                    'Rendered frame\n'
                    '[Resource offloaded to file:///Users/me/Application%20Support/baocode/brain/media_0.png]',
              },
            ],
          },
        });
        final step = transcript.itemAt(0) as ToolCallItem;
        expect(step.imageFiles, [
          '/Users/me/Application Support/baocode/brain/media_0.png',
        ]);
      },
    );
  });

  group('the step', () {
    Future<void> pump(WidgetTester tester, ToolCallItem item) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ImageStep(item: item, onToggle: () {}),
              ),
            ),
          ),
        );

    testWidgets('holds the places of the pictures being made', (tester) async {
      await pump(
        tester,
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          status: ToolStatus.running,
          input: {'prompt': 'a fox', 'size': '1600x900', 'count': 2},
        ),
      );
      expect(find.text('Generating image a fox', findRichText: true), findsOne);
      final places = find.byType(ContentImagePlaceholder);
      expect(places, findsNWidgets(2));
      final size = tester.getSize(places.first);
      expect(size.width / size.height, closeTo(16 / 9, .01));
      // The light sweeps across them.
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ImageShimmer), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows them whole once made', (tester) async {
      await pump(
        tester,
        ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          input: const {'prompt': 'a fox'},
          output: 'Generated an image with X, saved to:\n- /p/fox.png',
          images: [
            ImageAttachment(bytes: base64Decode(_png), mediaType: 'image/png'),
          ],
          imageFiles: const ['/p/fox.png'],
        ),
      );
      expect(find.text('Generated image a fox', findRichText: true), findsOne);
      expect(find.byType(ContentImagePlaceholder), findsNothing);
      expect(find.byType(ContentImage), findsOneWidget);
      // What it answered, only as it opens.
      expect(find.textContaining('saved to'), findsNothing);
    });

    testWidgets(
      'loads saved imageFiles from disk when inline images are absent',
      (tester) async {
        ChatFileImageCache.clear();
        const imagesDir =
            '/Users/me/Library/Application Support/baocode/images';
        const savedPath = '$imagesDir/2026-12-24/fox.png';
        final bytes = base64Decode(_png);
        final existence = FileExistence((_) async => true);
        addTearDown(existence.dispose);
        final read = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FileOpenScope(
                root: '/p',
                onOpen: (_) {},
                existence: existence,
                shownRoots: const [imagesDir],
                readBytes: (path) async {
                  read.add(path);
                  return bytes;
                },
                child: const SingleChildScrollView(
                  child: ImageStep(
                    item: ToolCallItem(
                      kind: ToolKind.image,
                      target: 'a fox',
                      input: {'prompt': 'a fox'},
                      output:
                          'Generated an image with X, saved to:\n- $savedPath',
                      imageFiles: [savedPath],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(read, [savedPath]);
        expect(find.byType(ToolFileImages), findsOneWidget);
        expect(find.byType(ContentImage), findsOneWidget);
      },
    );

    testWidgets('copies its prompt from a button shown while hovered', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pump(
        tester,
        ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          input: const {'prompt': 'a fox\nin snow, at dusk'},
          output: 'Generated an image with X, saved to:\n- /p/fox.png',
          images: [
            ImageAttachment(bytes: base64Decode(_png), mediaType: 'image/png'),
          ],
        ),
      );
      final button = find.byType(CopyButton);
      double opacity() => tester
          .widget<AnimatedOpacity>(
            find.ancestor(of: button, matching: find.byType(AnimatedOpacity)),
          )
          .opacity;
      expect(opacity(), 0, reason: 'out of sight till hovered');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(find.byType(ImageStep)),
      );
      await tester.pumpAndSettle();
      expect(opacity(), 1);
      await tester.tap(button);
      await tester.pump();
      expect(copied, 'a fox\nin snow, at dusk', reason: 'the whole prompt');
      await mouse.removePointer();
      await tester.pumpAndSettle();
    });

    testWidgets('says it failed, and opens to why', (tester) async {
      await pump(
        tester,
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          status: ToolStatus.failed,
          output: 'GPT Image 2 failed: HTTP 400: rejected',
        ),
      );
      expect(
        find.text('Image not generated a fox', findRichText: true),
        findsOne,
      );
      expect(find.byType(ContentImagePlaceholder), findsNothing);
    });
  });

  group('saving', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('images-test'));
    tearDown(() => folder.deleteSync(recursive: true));

    testWidgets('at the path asked, its extension the picture\'s, never over '
        'a file', (tester) async {
      await tester.runAsync(() async {
        final host = ImageHost(folder.path);
        final bytes = base64Decode(_png);
        final first = await host.save(
          bytes,
          asked: 'assets/fox.jpg',
          prompt: 'a fox',
        );
        expect(first.path, p.join(folder.path, 'assets', 'fox.png'));
        expect(File(first.path).readAsBytesSync(), bytes);
        expect((first.width, first.height), (1, 1));
        expect(first.preview, _png);
        final second = await host.save(
          bytes,
          asked: 'assets/fox.png',
          prompt: 'a fox',
        );
        expect(second.path, p.join(folder.path, 'assets', 'fox-2.png'));
        final numbered = await host.save(
          bytes,
          asked: 'assets/fox.png',
          prompt: 'a fox',
          index: 2,
        );
        expect(numbered.path, p.join(folder.path, 'assets', 'fox-2-2.png'));
      });
    });
  });

  group('the model', () {
    const openai = ModelProvider(
      id: 'oa',
      name: 'OpenAI',
      protocol: ProviderProtocol.openaiChat,
      baseUrl: 'https://api.openai.com/v1',
      models: [
        ProviderModel(id: 'gpt-5.4'),
        ProviderModel(id: 'gpt-image-1'),
        ProviderModel(id: 'gpt-image-2'),
      ],
    );
    late ModelProviders before;
    setUp(() {
      before = ModelProviders.current;
      ModelProviders.current = ModelProviders.memory(providers: [openai]);
    });
    tearDown(() => ModelProviders.current = before);

    Future<String> pick({
      String? named,
      String? callId,
      Future<void>? stop,
    }) async {
      final (:provider, :model) = await ImageTools.modelFor(
        ModelProviders.current.imageModels,
        named: named,
        call: ClaudeSdkCall(cwd: '/p', toolUseId: callId, cancelled: stop),
      );
      return modelRef(provider.id, model.id);
    }

    test('named by the agent, or the default, is not asked', () async {
      expect(await pick(named: 'gpt-image-2', callId: 'a'), '@oa/gpt-image-2');
      await ModelProviders.current.setImageModel('@oa/gpt-image-2');
      expect(
        ModelProviders.current.imageModels.first.model.id,
        'gpt-image-2',
        reason: 'the default first',
      );
      expect(await pick(callId: 'b'), '@oa/gpt-image-2');
      expect(ImagePicks.instance.waiting('b'), isFalse);
    });

    test('of the same id at two upstreams, is told by its ref', () async {
      const relay = ModelProvider(
        id: 'relay',
        name: 'Relay',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: 'https://relay.example/v1',
        models: [ProviderModel(id: 'gpt-image-1')],
      );
      ModelProviders.current = ModelProviders.memory(
        providers: [openai, relay],
      );
      expect(
        await pick(named: '@relay/gpt-image-1', callId: 'r1'),
        '@relay/gpt-image-1',
      );
      // Its id alone: only where one upstream has it.
      expect(await pick(named: 'gpt-image-2', callId: 'r2'), '@oa/gpt-image-2');
      await expectLater(
        pick(named: 'gpt-image-1', callId: 'r3'),
        throwsA(
          isA<ImageToolError>().having(
            (e) => e.message,
            'message',
            allOf(contains('@oa/gpt-image-1'), contains('@relay/gpt-image-1')),
          ),
        ),
      );
    });

    test('else waits for the user to pick it in the step', () async {
      final picked = pick(callId: 'c');
      await Future<void>.delayed(Duration.zero);
      expect(ImagePicks.instance.waiting('c'), isTrue);
      ImagePicks.instance.pick('c', '@oa/gpt-image-1');
      expect(await picked, '@oa/gpt-image-1');
      expect(ImagePicks.instance.waiting('c'), isFalse);
      expect(ImagePicks.instance.picked('c'), '@oa/gpt-image-1');
    });

    test('and fails as the user declines, or the turn stops', () async {
      final declined = pick(callId: 'd');
      await Future<void>.delayed(Duration.zero);
      ImagePicks.instance.decline('d');
      await expectLater(declined, throwsA(isA<ImageToolError>()));
      final stop = Completer<void>();
      final stopped = pick(callId: 'e', stop: stop.future);
      await Future<void>.delayed(Duration.zero);
      stop.complete();
      await expectLater(stopped, throwsA(isA<ImageToolError>()));
      expect(ImagePicks.instance.waiting('e'), isFalse);
    });

    testWidgets('is asked for as the step shows, before its call comes', (
      tester,
    ) async {
      Future<void> show(ToolCallItem item) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ImageStep(item: item)),
        ),
      );
      // Its line streamed in, its input not yet: nothing under it.
      await show(
        const ToolCallItem(
          kind: ToolKind.image,
          target: '',
          status: ToolStatus.running,
          callId: 'early',
        ),
      );
      expect(find.text('Pick the model to generate it with'), findsNothing);
      expect(find.byType(ContentImagePlaceholder), findsNothing);
      // Its input in, its call not yet come to the tool.
      await show(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          status: ToolStatus.running,
          callId: 'early',
          input: {'prompt': 'a fox'},
        ),
      );
      expect(find.text('Pick the model to generate it with'), findsOneWidget);
      expect(find.byType(ContentImagePlaceholder), findsNothing);
      await tester.tap(find.text('Generate'));
      await tester.pump();
      expect(find.byType(ContentImagePlaceholder), findsOneWidget);
      // The call, as it comes, takes what was picked.
      expect(await ImagePicks.instance.ask('early'), '@oa/gpt-image-1');
      // Named by the agent, or with a default, nothing is asked.
      await show(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          status: ToolStatus.running,
          callId: 'named',
          input: {'prompt': 'a fox', 'model': '@oa/gpt-image-2'},
        ),
      );
      expect(find.text('Pick the model to generate it with'), findsNothing);
      expect(find.byType(ContentImagePlaceholder), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    test('declined before its call comes, the call fails at once', () async {
      ImagePicks.instance.decline('gone');
      expect(await ImagePicks.instance.ask('gone'), isNull);
    });

    testWidgets('is picked in the step, then offered as the default', (
      tester,
    ) async {
      Future<void> show(ToolCallItem item) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ImageStep(item: item)),
        ),
      );
      const waiting = ToolCallItem(
        kind: ToolKind.image,
        target: 'a fox',
        status: ToolStatus.running,
        callId: 'w1',
        input: {'prompt': 'a fox'},
      );
      final asked = ImagePicks.instance.ask('w1');
      await show(waiting);
      expect(find.text('Pick the model to generate it with'), findsOneWidget);
      expect(find.text('OpenAI · GPT-Image-1'), findsNothing);
      expect(find.byType(ContentImagePlaceholder), findsNothing);
      await tester.tap(find.text('Generate'));
      await tester.pump();
      expect(await asked, '@oa/gpt-image-1');
      // Being made.
      expect(find.byType(ContentImagePlaceholder), findsOneWidget);
      expect(find.text('Set as default'), findsOneWidget);
      await tester.tap(find.text('Set as default'));
      await tester.pump();
      await tester.pump();
      expect(ModelProviders.current.imageModel, '@oa/gpt-image-1');
      expect(find.text('Set as default image model'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('channel, model, and masked subscription account', () {
    late ModelProviders before;
    setUp(() {
      before = ModelProviders.current;
      ImagePicks.instance.clear();
    });
    tearDown(() {
      ImagePicks.instance.clear();
      ModelProviders.current = before;
    });

    test('masks subscription account emails and identifiers', () {
      expect(
        maskSubscriptionAccount('alice.smith@gmail.com'),
        'al***th@gmail.com',
      );
      expect(maskSubscriptionAccount('alice@gmail.com'), 'a***e@gmail.com');
      expect(maskSubscriptionAccount('john@openai.com'), 'j***n@openai.com');
      expect(maskSubscriptionAccount('bob@openai.com'), 'b***@openai.com');
      expect(maskSubscriptionAccount('a@openai.com'), 'a***@openai.com');
      expect(maskSubscriptionAccount('al***th@gmail.com'), 'al***th@gmail.com');
      expect(maskSubscriptionAccount('8f3a9c1b2d4e'), '8f***4e');
      expect(maskSubscriptionAccount('alice'), 'a***e');
      expect(maskSubscriptionAccount('user'), 'u***r');
      expect(maskSubscriptionAccount('usr'), 'u***');
      expect(maskSubscriptionAccount(''), '');
    });

    test('maskedImageAccountFor skips disabled, signed-out, and limited accounts and returns null when none are available', () {
      const model = ProviderModel(id: 'gpt-image-2', label: 'GPT Image 2');
      const disabled = ProviderAccount(
        id: 'a1',
        email: 'disabled.user@openai.com',
        enabled: false,
      );
      const signedOut = ProviderAccount(
        id: 'a2',
        email: 'signedout.user@openai.com',
      );
      const limited = ProviderAccount(
        id: 'a3',
        email: 'limited.user@openai.com',
      );
      const active = ProviderAccount(id: 'a4', email: 'active.user@openai.com');
      const provider = ModelProvider(
        id: 'codex',
        name: 'Codex',
        protocol: ProviderProtocol.codex,
        accounts: [disabled, signedOut, limited],
        models: [model],
      );
      final noneService = _FakeCodexService(
        signedOutIds: const {'codex:a2'},
        limitedIds: const {'codex:a3'},
      );
      expect(
        maskedImageAccountFor(provider, model, accounts: noneService),
        isNull,
      );

      final withActive = provider.copyWith(
        accounts: [disabled, signedOut, limited, active],
      );
      expect(
        maskedImageAccountFor(withActive, model, accounts: noneService),
        'ac***er@openai.com',
      );
    });

    test('imageSourceOf echoes legacy formats without attaching the current active account to historical steps', () {
      const codex = ModelProvider(
        id: 'codex',
        name: 'Codex',
        protocol: ProviderProtocol.codex,
        accounts: [ProviderAccount(id: 'a1', email: 'current.user@openai.com')],
        models: [ProviderModel(id: 'gpt-image-2', label: 'GPT Image 2')],
      );
      final providers = ModelProviders.memory(providers: [codex]);
      final accounts = _FakeCodexService(
        selectedByProvider: {'codex': codex.accounts.single},
      );

      // Legacy output with model ref only (no provider prefix, no account).
      final legacyModelOnly = imageSourceOf(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          callId: 'old-1',
          input: {'prompt': 'a fox', 'model': '@codex/gpt-image-2'},
          output: 'Generated an image with GPT Image 2 (@codex/gpt-image-2), saved to:\n- /p/fox.png',
        ),
        providers,
        accounts: accounts,
      );
      expect(legacyModelOnly?.label, 'Codex · GPT Image 2');
      expect(legacyModelOnly?.account, isNull);

      // Legacy output with provider · model but no account.
      final legacyTwoParts = imageSourceOf(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          callId: 'old-2',
          input: {'prompt': 'a fox', 'model': '@codex/gpt-image-2'},
          output: 'Generated an image with Codex · GPT Image 2 (@codex/gpt-image-2), saved to:\n- /p/fox.png',
        ),
        providers,
        accounts: accounts,
      );
      expect(legacyTwoParts?.label, 'Codex · GPT Image 2');
      expect(legacyTwoParts?.account, isNull);

      // Historical step with output lacking (@provider/model) and explicit
      // input model must not attribute the current live account.
      final legacyNoRef = imageSourceOf(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          callId: 'old-3',
          input: {'prompt': 'a fox', 'model': '@codex/gpt-image-2'},
          output:
              'Generated an image with GPT Image 2, saved to:\n- /p/fox.png',
        ),
        providers,
        accounts: accounts,
      );
      expect(legacyNoRef?.label, 'Codex · GPT Image 2');
      expect(legacyNoRef?.account, isNull);

      // Historical step with no output and explicit input model also omits
      // the current live account.
      final historicalNoOutput = imageSourceOf(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          callId: 'old-4',
          status: ToolStatus.failed,
          input: {'prompt': 'a fox', 'model': '@codex/gpt-image-2'},
        ),
        providers,
        accounts: accounts,
      );
      expect(historicalNoOutput?.label, 'Codex · GPT Image 2');
      expect(historicalNoOutput?.account, isNull);

      // Running step with explicit input model still previews active account.
      final running = imageSourceOf(
        const ToolCallItem(
          kind: ToolKind.image,
          target: 'a fox',
          callId: 'live-1',
          status: ToolStatus.running,
          input: {'prompt': 'a fox', 'model': '@codex/gpt-image-2'},
        ),
        providers,
        accounts: accounts,
      );
      expect(running?.account, 'cu***er@openai.com');
    });

    testWidgets(
      'picker menu group heading truncates long masked email without overflow',
      (tester) async {
        const longEmail =
            'alexandra.bartholomew@very-long-enterprise-workspace-domain.example.com';
        const codex = ModelProvider(
          id: 'codex',
          name: 'Codex',
          protocol: ProviderProtocol.codex,
          accounts: [ProviderAccount(id: 'a1', email: longEmail)],
          models: [ProviderModel(id: 'gpt-image-2', label: 'GPT Image 2')],
        );
        ModelProviders.current = ModelProviders.memory(providers: [codex]);
        final accounts = _FakeCodexService(
          selectedByProvider: {'codex': codex.accounts.single},
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: ImageStep(
                  item: const ToolCallItem(
                    kind: ToolKind.image,
                    target: 'a fox',
                    status: ToolStatus.running,
                    callId: 'long-email-1',
                    input: {'prompt': 'a fox'},
                  ),
                  accounts: accounts,
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byType(ComposerPicker));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final masked = maskSubscriptionAccount(longEmail);
        expect(find.text(masked), findsWidgets);
        expect(find.textContaining(longEmail), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    void expectSourceHover(String label) {
      expect(find.text(label), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is IdeHover && w.message == label),
        findsOneWidget,
      );
    }

    testWidgets(
      'the source icon changes future defaults, not the recorded run',
      (tester) async {
        final providers = ModelProviders.current = ModelProviders.memory(
          providers: const [
            ModelProvider(
              id: 'a',
              name: 'First',
              protocol: ProviderProtocol.openaiChat,
              baseUrl: 'https://a.example/v1',
              models: [ProviderModel(id: 'gpt-image-2', label: 'Original')],
            ),
            ModelProvider(
              id: 'b',
              name: 'Second',
              protocol: ProviderProtocol.openaiChat,
              baseUrl: 'https://b.example/v1',
              models: [ProviderModel(id: 'gpt-image-2', label: 'Alternative')],
            ),
          ],
        );
        await providers.setImageModel('@a/gpt-image-2');
        var toggled = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ImageStep(
                item: const ToolCallItem(
                  kind: ToolKind.image,
                  target: 'a fox',
                  callId: 'previous',
                  input: {'prompt': 'a fox'},
                  status: ToolStatus.failed,
                  output: 'First · Original (@a/gpt-image-2) failed: HTTP 400',
                ),
                onToggle: () => toggled = true,
              ),
            ),
          ),
        );
        const source = 'First · Original';
        expectSourceHover(source);
        final trigger = find.byType(ComposerPicker);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        expect(trigger.hitTestable(), findsNothing);
        await mouse.moveTo(tester.getCenter(trigger));
        await tester.pump();
        expect(trigger.hitTestable(), findsOneWidget);
        await mouse.moveBy(const Offset(1, 0));
        await tester.pump(ideHoverDelay);
        await tester.pumpAndSettle();
        expect(find.text(source), findsOneWidget);
        await mouse.moveTo(tester.getCenter(find.byType(ImageStep)));
        await tester.pumpAndSettle();
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        expect(find.text('Second'), findsOneWidget);
        await tester.tap(find.text('Alternative'));
        await tester.pumpAndSettle();
        expect(providers.imageModel, '@b/gpt-image-2');
        expectSourceHover(source);
        expect(toggled, isFalse);
        expect(ImagePicks.instance.answered('previous'), isFalse);
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ask each time'));
        await tester.pumpAndSettle();
        expect(providers.imageModel, isNull);
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(trigger.hitTestable(), findsNothing);
        expectSourceHover(source);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'offers source hover while generating and after completion for API upstreams',
      (tester) async {
        const openrouter = ModelProvider(
          id: 'or',
          name: 'OpenRouter',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'https://openrouter.ai/api/v1',
          models: [
            ProviderModel(
              id: 'google/gemini-2.5-flash-image',
              label: 'Nano Banana',
            ),
          ],
        );
        ModelProviders.current = ModelProviders.memory(providers: [openrouter]);
        await ModelProviders.current.setImageModel(
          '@or/google/gemini-2.5-flash-image',
        );

        Future<void> show(ToolCallItem item) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: ImageStep(item: item)),
          ),
        );

        // Generating: the channel and model are only in the hover.
        await show(
          const ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            status: ToolStatus.running,
            callId: 'api-1',
            input: {'prompt': 'a fox'},
          ),
        );
        expectSourceHover('OpenRouter · Nano Banana');
        expect(find.byType(ContentImagePlaceholder), findsOneWidget);

        // Switching back to Ask each time cannot interrupt an active request.
        ImagePicks.instance.noteRun(
          'api-1',
          const ImageRunSource(
            providerName: 'OpenRouter',
            modelName: 'Nano Banana',
            providerId: 'or',
            modelRef: '@or/google/gemini-2.5-flash-image',
          ),
        );
        await ModelProviders.current.setImageModel(null);
        await tester.pump();
        expectSourceHover('OpenRouter · Nano Banana');
        expect(find.byType(ContentImagePlaceholder), findsOneWidget);
        expect(find.text('Pick the model to generate it with'), findsNothing);

        // Reloaded from transcript output after app restart: still displays it.
        ImagePicks.instance.clear();
        await show(
          ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            callId: 'api-1',
            input: const {'prompt': 'a fox'},
            output: describeSaved(
              const [
                SavedImage(
                  path: '/p/fox.png',
                  width: 1,
                  height: 1,
                  preview: _png,
                  previewType: 'image/png',
                ),
              ],
              model: 'OpenRouter · Nano Banana (@or/google/gemini-2.5-flash-image)',
            ),
            images: [
              ImageAttachment(
                bytes: base64Decode(_png),
                mediaType: 'image/png',
              ),
            ],
            imageFiles: const ['/p/fox.png'],
          ),
        );
        expectSourceHover('OpenRouter · Nano Banana');
        expect(find.byType(ContentImage), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'shows channel, model, and masked account for subscription providers in picker, while running, on failover, and after reload',
      (tester) async {
        const codex = ModelProvider(
          id: 'codex',
          name: 'Codex',
          protocol: ProviderProtocol.codex,
          accounts: [
            ProviderAccount(id: 'a1', email: 'alice.smith@gmail.com'),
            ProviderAccount(id: 'a2', email: 'carol.wang@openai.com'),
          ],
          models: [ProviderModel(id: 'gpt-image-2', label: 'GPT Image 2')],
        );
        const antigravity = ModelProvider(
          id: 'agy',
          name: 'Antigravity',
          protocol: ProviderProtocol.antigravity,
          accounts: [ProviderAccount(id: 'g1', email: 'bob.jones@gmail.com')],
          models: [
            ProviderModel(
              id: 'gemini-3-pro-image',
              label: 'Gemini 3 Pro Image',
              kind: ModelKind.image,
            ),
          ],
        );
        ModelProviders.current = ModelProviders.memory(
          providers: [codex, antigravity],
        );
        final accounts = _FakeCodexService(
          selectedByProvider: {
            'codex': codex.accounts[1],
            'agy': antigravity.accounts.first,
          },
        );

        Future<void> show(ToolCallItem item) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ImageStep(item: item, accounts: accounts),
            ),
          ),
        );

        // 1. Model picker card (no default set): shows masked active account,
        // never raw email.
        await show(
          const ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            status: ToolStatus.running,
            callId: 'sub-1',
            input: {'prompt': 'a fox'},
          ),
        );
        expect(find.text('Pick the model to generate it with'), findsOneWidget);
        expect(
          find.text('Codex · GPT Image 2 · ca***ng@openai.com'),
          findsOneWidget,
        );
        expect(find.textContaining('carol.wang@openai.com'), findsNothing);
        expect(find.textContaining('alice.smith@gmail.com'), findsNothing);

        // 2. User clicks Generate: step shows channel · model · masked account
        // while generating.
        await tester.tap(find.text('Generate'));
        await tester.pump();
        expectSourceHover('Codex · GPT Image 2 · ca***ng@openai.com');
        expect(find.byType(ContentImagePlaceholder), findsOneWidget);

        // 3. Live failover to another account updates the step immediately.
        ImagePicks.instance.noteRun(
          'sub-1',
          const ImageRunSource(
            providerName: 'Codex',
            modelName: 'GPT Image 2',
            modelRef: '@codex/gpt-image-2',
            providerId: 'codex',
            modelId: 'gpt-image-2',
            account: 'al***th@gmail.com',
          ),
        );
        await tester.pump();
        expectSourceHover('Codex · GPT Image 2 · al***th@gmail.com');
        expect(find.textContaining('alice.smith@gmail.com'), findsNothing);

        // 4. Reloaded finished and failed subscription steps preserve
        // channel · model · masked account even without in-memory picks.
        ImagePicks.instance.clear();
        ModelProviders.current = ModelProviders.memory();
        await show(
          ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            callId: 'sub-done',
            input: const {'prompt': 'a fox'},
            output: describeSaved(
              const [
                SavedImage(
                  path: '/p/fox.png',
                  width: 1,
                  height: 1,
                  preview: _png,
                  previewType: 'image/png',
                ),
              ],
              model:
                  'Antigravity · Gemini 3 Pro Image · bo***es@gmail.com '
                  '(@agy/gemini-3-pro-image)',
            ),
            images: [
              ImageAttachment(
                bytes: base64Decode(_png),
                mediaType: 'image/png',
              ),
            ],
          ),
        );
        expectSourceHover(
          'Antigravity · Gemini 3 Pro Image · bo***es@gmail.com',
        );
        expect(find.textContaining('bob.jones@gmail.com'), findsNothing);

        await show(
          const ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            callId: 'sub-failed',
            status: ToolStatus.failed,
            input: {'prompt': 'a fox'},
            output:
                'Antigravity · Gemini 3 Pro Image · bo***es@gmail.com '
                '(@agy/gemini-3-pro-image) failed: HTTP 429: quota exceeded',
          ),
        );
        expectSourceHover(
          'Antigravity · Gemini 3 Pro Image · bo***es@gmail.com',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}

class _FakeCodexService extends CodexService {
  _FakeCodexService({
    this.selectedByProvider = const {},
    this.signedOutIds = const {},
    this.limitedIds = const {},
  });

  final Map<String, ProviderAccount?> selectedByProvider;
  final Set<String> signedOutIds;
  final Set<String> limitedIds;

  @override
  Future<CodexLogin> login(String providerId) async =>
      throw const CodexException('unused');

  @override
  Future<void> refreshUsage(
    ModelProvider provider, {
    bool force = true,
  }) async {}

  @override
  ProviderAccount? accountFor(ModelProvider provider, {String? session}) =>
      selectedByProvider[provider.id];

  @override
  DateTime? backAt(ModelProvider provider) => null;

  @override
  CodexUsage? usage(String providerId, String accountId) => null;

  @override
  String? error(String providerId, String accountId) => null;

  @override
  DateTime? limitedUntil(String providerId, String accountId) =>
      limitedIds.contains('$providerId:$accountId') ? DateTime(2030) : null;

  @override
  bool signedOut(String providerId, String accountId) =>
      signedOutIds.contains('$providerId:$accountId');

  @override
  Future<void> removeAccount(String providerId, String accountId) async {}
}
