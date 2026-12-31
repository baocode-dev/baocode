import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/content_image.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/images/image_picks.dart';
import 'package:baocode/images/image_steps.dart';
import 'package:baocode/images/image_tools.dart';
import 'package:baocode/models/image_api.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _first = '@a/gpt-image-2';
const _second = '@b/gpt-image-2';
const _remote = (cwd: 'ssh://project/home/work', sessionId: 'original');
const _input = {
  'prompt': 'a fox\nin winter',
  'model': _first,
  'reference_images': ['ref.png'],
  'path': 'out/fox.jpg',
  'count': 2,
  'size': '1536x1024',
  'aspect_ratio': '3:2',
  'quality': 'high',
  'background': 'opaque',
};

void main() {
  late ModelProviders before;
  setUp(() async {
    before = ModelProviders.current;
    ModelProviders.current = ModelProviders.memory(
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
    await ModelProviders.current.setImageModel(_second);
  });
  tearDown(() {
    ImagePicks.instance.clear();
    ModelProviders.current = before;
  });

  testWidgets('retry uses the original workspace, request and save logic', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final folder = Directory.systemTemp.createTempSync('retry-images');
      addTearDown(() => folder.deleteSync(recursive: true));
      final bytes = base64Decode(_png);
      File(p.join(folder.path, 'ref.png')).writeAsBytesSync(bytes);
      final session = (cwd: folder.path, sessionId: 'original');
      final result = await ImageTools.retry(
        _input,
        session: session,
        ref: _second,
        generate: (provider, model, request, {session, onAccount}) async {
          expect(session, 'original');
          expect(modelRef(provider.id, model.id), _second);
          expect(request.prompt, _input['prompt']);
          expect(request.quality, 'high');
          expect(request.background, 'opaque');
          expect(request.size, '1536x1024');
          expect(request.aspectRatio, '3:2');
          expect(request.count, 2);
          expect(request.references.single.bytes, bytes);
          onAccount!(
            const ProviderAccount(id: '1', email: 'alice.smith@gmail.com'),
          );
          return [GeneratedImage(bytes: bytes), GeneratedImage(bytes: bytes)];
        },
      );
      expect(result.source.label, 'Second · Alternative · al***th@gmail.com');
      expect(result.saved.map((s) => s.path), [
        p.join(folder.path, 'out', 'fox-1.png'),
        p.join(folder.path, 'out', 'fox-2.png'),
      ]);
      expect(result.saved.first.preview, _png);
      expect(File(result.saved.first.path).readAsBytesSync(), bytes);
      expect(_input['model'], _first);
    });
  });

  test('does not fall back from a missing channel or workspace', () async {
    var sent = false;
    for (final (cwd, ref) in [
      ('relative', _first),
      (_remote.cwd, '@gone/gpt-image-2'),
      (_remote.cwd, 'gpt-image-2'),
    ]) {
      await expectLater(
        ImageTools.retry(
          const {'prompt': 'a fox'},
          session: (cwd: cwd, sessionId: null),
          ref: ref,
          generate: (_, _, _, {session, onAccount}) async {
            sent = true;
            return [];
          },
        ),
        throwsA(isA<ImageToolError>()),
      );
    }
    expect(sent, isFalse);
  });

  final retry = find.byWidgetPredicate(
    (w) => w is IdeActionButton && w.icon == Icons.refresh_rounded,
  );
  String retryTooltip(WidgetTester tester) =>
      tester.widget<IdeActionButton>(retry).tooltip;

  testWidgets('only offers retry with the original request and session', (
    tester,
  ) async {
    Future<void> show({
      ToolStatus status = ToolStatus.failed,
      ImageSession? session = _remote,
      Map<String, Object?> input = _input,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatItemView(
            imageSession: session,
            item: ToolCallItem(
              kind: ToolKind.image,
              target: 'fox',
              status: status,
              input: input,
            ),
          ),
        ),
      ),
    );
    await show(session: null);
    expect(retry, findsNothing);
    await show(input: const {'prompt': ' '});
    expect(retry, findsNothing);
    await show(status: ToolStatus.denied);
    expect(retry, findsNothing);
    await show(status: ToolStatus.succeeded);
    expect(retry, findsNothing);
    await show(input: const {'prompt': 'fox', 'model': '@gone/gpt-image-2'});
    expect(tester.widget<IdeActionButton>(retry).onPressed, isNull);
    expect(retryTooltip(tester), 'Pick the model to generate it with');
    await show();
    expect(tester.widget<ImageStep>(find.byType(ImageStep)).session, _remote);
    expect(find.text('First · Original'), findsNothing);
    expect(retryTooltip(tester), contains('First · Original'));
    expect(
      tester.getSize(find.byType(ImageStep)).height,
      lessThanOrEqualTo(30),
    );
    expect(tester.widget<IdeActionButton>(retry).onPressed, isNotNull);
  });

  testWidgets(
    'retry is explicit, single-flight and independent of the original result',
    (tester) async {
      const item = ToolCallItem(
        kind: ToolKind.image,
        target: 'fox',
        callId: 'failed',
        status: ToolStatus.failed,
        input: _input,
        output: 'First · Original ($_first) failed: HTTP 400',
      );
      final calls = <String>[];
      final first = Completer<ImageGeneration>();
      var toggles = 0;
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImageStep(
                item: item,
                expanded: true,
                session: _remote,
                onToggle: () => toggles++,
                generate: (input, {required session, required ref}) async {
                  calls.add(ref);
                  expect(session, _remote);
                  expect(input, _input);
                  if (calls.length == 1) return first.future;
                  return const (
                    source: ImageRunSource(
                      providerName: 'Second',
                      modelName: 'Alternative',
                      providerId: 'b',
                      account: 'al***th@gmail.com',
                    ),
                    saved: [
                      SavedImage(
                        path: '/home/work/out/fox.png',
                        width: 1,
                        height: 1,
                        preview: _png,
                        previewType: 'image/png',
                      ),
                    ],
                    revisedPrompt: null,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await show();
      expect(calls, isEmpty);
      final picker = find.byType(ComposerPicker);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(500, 500));
      expect(retry.hitTestable(), findsNothing);
      expect(picker.hitTestable(), findsNothing);
      final slot = tester.getRect(retry);
      await mouse.moveTo(slot.center);
      await tester.pumpAndSettle();
      expect(tester.getRect(retry), slot);
      expect(retry.hitTestable(), findsOneWidget);
      expect(picker.hitTestable(), findsOneWidget);
      expect(find.textContaining('ref.png'), findsNothing);
      expect(retryTooltip(tester), contains('to First:\nref.png'));
      await tester.tap(retry);
      await tester.tap(retry);
      await tester.pump();
      expect(calls, [_first]);
      expect(retry, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await show();
      await mouse.moveTo(tester.getCenter(picker));
      await tester.pump();
      expect(find.byType(ComposerPicker), findsOneWidget);
      first.completeError(const ImageToolError('HTTP 429'));
      await tester.pumpAndSettle();
      expect(find.text('HTTP 429'), findsOneWidget);
      expect(find.text(item.output!), findsOneWidget);
      await tester.tap(find.byType(ComposerPicker));
      await tester.pumpAndSettle();
      expect(tester.widget<ComposerPicker>(picker).title, 'Image model');
      await tester.tap(find.text('Alternative'));
      await tester.pumpAndSettle();
      expect(calls, [_first]);
      expect(retryTooltip(tester), contains('to Second:\nref.png'));
      await ModelProviders.current.setImageModel(_first);
      await tester.pump();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(calls, [_first, _second]);
      expect(ModelProviders.current.imageModel, _first);
      expect(toggles, 0);
      expect(find.text(item.output!), findsOneWidget);
      expect(
        find.text('Generated image fox', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('al***th@gmail.com'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is IdeHover &&
              w.message == 'Second · Alternative · al***th@gmail.com',
        ),
        findsOneWidget,
      );
      expect(find.byType(ContentImage), findsOneWidget);
      expect(find.text('/home/work/out/fox.png'), findsOneWidget);
      expect(retry, findsNothing);
      expect(ImagePicks.instance.runOf(item.callId), isNull);
      expect(item.status, ToolStatus.failed);
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(picker.hitTestable(), findsNothing);
    },
  );
}
