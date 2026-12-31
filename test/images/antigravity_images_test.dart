import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/ide/ide_menu.dart';
import 'package:baocode/images/image_picks.dart';
import 'package:baocode/images/image_steps.dart';
import 'package:baocode/images/image_tools.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel/fake_antigravity_plugin_manager.dart';

const _ref = '@plugin:antigravity/image-generator';
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _label = 'Antigravity ACP · Image Generator (Experimental)';

class _Plugin extends FakeAntigravityPluginManager {
  _Plugin()
    : super(
        installed: [
          FakeAntigravityPluginManager.defaultAntigravityRecord.copyWith(
            version: '0.1.9',
          ),
        ],
        models: {'antigravity': FakeAntigravityPluginManager.defaultModels},
      );

  PluginSetupStage? stage = PluginSetupStage.ready;
  String? account;
  bool apiKeyMode = false;
  var calls = 0;
  (String, String, String?)? action;
  Map<String, Object?>? params;
  var result = const PluginActionResult(
    ok: true,
    data: {'mediaType': 'image/png', 'data': _png},
  );
  bool hold = false;
  bool cancelled = false;

  void publish({bool? enabled, String? version}) {
    installed[0] = installed.single.copyWith(
      enabled: enabled,
      version: version,
    );
    notifyListeners();
  }

  @override
  Map<String, Object?> configOf(String id) => {
    if (apiKeyMode) 'authMode': 'apiKey',
  };

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) => stage == null
      ? null
      : PluginStatusPanel(setupStage: stage, account: account);

  var probes = 0;

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    probes++;
    stage ??= PluginSetupStage.ready;
    notifyListeners();
    return statusOf(id);
  }

  @override
  Future<PluginActionResult> runPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    action = (id, actionId, host);
    calls++;
    this.params = params;
    if (hold) {
      await cancel!;
      cancelled = true;
      return const PluginActionResult(ok: false);
    }
    return result;
  }
}

void main() {
  late _Plugin plugin;
  late ModelProviders providers;
  setUp(() {
    final oldProviders = ModelProviders.current;
    final oldManager = KernelPluginManager.current;
    providers = ModelProviders.current = ModelProviders.memory();
    plugin = _Plugin();
    KernelPluginManager.current = plugin;
    addTearDown(() {
      ImagePicks.instance.clear();
      KernelPluginManager.current = oldManager;
      ModelProviders.current = oldProviders;
      plugin.dispose();
      providers.dispose();
    });
  });

  ClaudeSdkTool tool() => ImageTools.tool(providers.imageModels);
  Future<Object> run({
    Map<String, Object?> input = const {},
    Future<void>? cancel,
    String? id,
    String cwd = '/unused',
  }) => tool().run({
    'prompt': 'a fox',
    ...input,
  }, ClaudeSdkCall(cwd: cwd, toolUseId: id, cancelled: cancel));

  test('only the enabled, ready native action is offered; no chat models', () {
    expect(providers.providers, isEmpty);
    expect(providers.resolve(_ref), isNull);
    final options = imageModelOptions(providers.imageModels);
    expect(options.single.id, _ref);
    final schema = tool().inputSchema['properties'] as Map;
    expect((schema['model'] as Map)['enum'], [_ref]);
    expect(tool().description, contains('one image'));
    plugin.publish(version: '0.1.8');
    expect(providers.imageModels, isEmpty);
    plugin.publish(version: '0.1.9-beta.1');
    expect(providers.imageModels, isEmpty);
    plugin.publish(version: '0.1.10', enabled: false);
    expect(providers.imageModels, isEmpty);
    plugin.publish(enabled: true);
    expect(providers.imageModels, hasLength(1));
    plugin.apiKeyMode = true;
    plugin.publish();
    expect(providers.imageModels, isEmpty);
    KernelPluginManager.current = null;
    expect(providers.imageModels, isEmpty);
  });

  test('probes an enabled plugin without opening its status panel', () async {
    final cold = _Plugin()..stage = null;
    KernelPluginManager.current = cold;
    expect(providers.imageModels, isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(providers.imageModels.single.model.id, 'image-generator');
    expect(cold.probes, 1);
    KernelPluginManager.current = null;
    cold.dispose();
  });

  testWidgets(
    'settings pick persists through sign-out and reappears after login',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ModelsSettingsPage(
              providers: providers,
              featured: Future.value(const []),
            ),
          ),
        ),
      );
      await tester.pump();
      SettingsDropdown dropdown() => tester
          .widgetList<SettingsDropdown>(find.byType(SettingsDropdown))
          .singleWhere((entry) => entry.semanticLabel.contains('Image model'));
      expect(dropdown().current, 'Ask each time');
      final group = dropdown().entries().whereType<IdeMenuAction>().singleWhere(
        (entry) => entry.label == 'Antigravity ACP',
      );
      final action = group.submenu!.single as IdeMenuAction;
      expect(action.label, 'Image Generator (Experimental)');
      action.onSelected!();
      await tester.pump();
      expect(providers.imageModel, _ref);
      expect(dropdown().current, _label);
      plugin.stage = PluginSetupStage.needsSignIn;
      plugin.publish();
      await tester.pump();
      expect(dropdown().current, 'None turned on');
      expect(
        dropdown().entries().whereType<IdeMenuAction>().single.enabled,
        isTrue,
      );
      expect(providers.imageModels, isEmpty);
      plugin.stage = PluginSetupStage.ready;
      plugin.publish();
      await tester.pump();
      expect(dropdown().current, _label);
      expect(plugin.calls, 0);
    },
  );

  test('never silently routes an unattended call to the plugin', () async {
    await expectLater(run(), throwsA(isA<ImageToolError>()));
    await expectLater(
      run(input: {'model': _ref}),
      throwsA(isA<ImageToolError>()),
    );
    await providers.save(
      const ModelProvider(
        id: 'direct',
        name: 'Direct',
        baseUrl: 'https://example.com',
        models: [ProviderModel(id: 'gpt-image-1')],
      ),
    );
    expect(providers.imageModels.first.provider.id, 'direct');
    await providers.setImageModel(_ref);
    expect(providers.imageModels.first.provider.id, 'plugin:antigravity');
    plugin.publish(enabled: false);
    await expectLater(run(), throwsA(isA<ImageToolError>()));
    expect(plugin.calls, 0);
  });

  testWidgets('even an explicit agent request waits for a click in the step', (
    tester,
  ) async {
    plugin.account = 'alice.smith@gmail.com';
    plugin.publish();
    const item = ToolCallItem(
      kind: ToolKind.image,
      target: 'a fox',
      status: ToolStatus.running,
      callId: 'confirm',
      input: {'prompt': 'a fox', 'model': _ref},
    );
    final pending = run(id: item.callId, input: item.input);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ImageStep(item: item)),
      ),
    );
    expect(find.text('$_label · al***th@gmail.com'), findsOneWidget);
    expect(find.textContaining('alice.smith@gmail.com'), findsNothing);
    expect(plugin.calls, 0);
    plugin.result = const PluginActionResult(
      ok: false,
      message: LocalizedText.plain('503 capacity'),
    );
    final failed = expectLater(
      pending,
      throwsA(
        isA<ImageToolError>().having(
          (e) => e.message,
          'message',
          contains('503 capacity'),
        ),
      ),
    );
    await tester.tap(find.text('Generate'));
    await failed;
    expect(plugin.calls, 1);
    expect(ImagePicks.instance.runOf('confirm')?.modelRef, _ref);
    expect(ImagePicks.instance.runOf('confirm')?.account, 'al***th@gmail.com');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'masks and preserves ACP account in step attribution and output',
    (tester) async {
      plugin.account = 'alice.smith@gmail.com';
      plugin.publish();
      await providers.setImageModel(_ref);
      late String textOutput;
      await tester.runAsync(() async {
        final folder = await Directory.systemTemp.createTemp('acp-account-');
        try {
          final blocks = await run(
            cwd: folder.path,
            id: 'acct',
            input: {'path': 'out.png'},
          ) as List;
          textOutput = blocks.whereType<Map>().first['text'] as String;
        } finally {
          await folder.delete(recursive: true);
        }
      });
      expect(textOutput, contains('$_label · al***th@gmail.com ($_ref)'));
      expect(textOutput, isNot(contains('alice.smith@gmail.com')));

      ImagePicks.instance.clear();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImageStep(
              item: ToolCallItem(
                kind: ToolKind.image,
                target: 'a fox',
                status: ToolStatus.succeeded,
                callId: 'acct',
                input: const {'prompt': 'a fox'},
                output: textOutput,
              ),
            ),
          ),
        ),
      );
      expect(find.text('$_label · al***th@gmail.com'), findsOneWidget);
    },
  );

  testWidgets(
    'local action receives bytes, not paths; saves and previews its result',
    (tester) async {
      await providers.setImageModel(_ref);
      await tester.runAsync(() async {
        final folder = await Directory.systemTemp.createTemp('acp-images-');
        try {
          await File(p.join(folder.path, 'input.png'))
              .writeAsBytes(base64Decode(_png));
          final blocks = await run(
            cwd: folder.path,
            id: 'native',
            input: {
              'reference_images': ['input.png'],
              'aspect_ratio': '16:9',
              'path': 'out.jpg',
            },
          ) as List;
          expect(plugin.calls, 1);
          expect(plugin.action, ('antigravity', 'generateImage', null));
          expect(plugin.params, {
            'prompt': 'a fox',
            'aspectRatio': '16:9',
            'references': [
              {'mediaType': 'image/png', 'data': _png},
            ],
          });
          final file = p.join(folder.path, 'out.png');
          expect(await File(file).readAsBytes(), base64Decode(_png));
          expect(blocks.first['text'], contains('$_label ($_ref)'));
          expect(blocks.first['text'], contains(file));
          expect(blocks.last, claudeSdkImage(_png, 'image/png'));
          // A matching magic number alone must not create a broken file.
          plugin.result = PluginActionResult(
            ok: true,
            data: {'mediaType': 'image/png', 'data': _png.substring(0, 12)},
          );
          await expectLater(
            run(cwd: folder.path, input: {'path': 'broken.png'}),
            throwsA(isA<ImageToolError>()),
          );
          expect(File(p.join(folder.path, 'broken.png')).existsSync(), isFalse);
        } finally {
          await folder.delete(recursive: true);
        }
      });
    },
  );

  test('unsupported options fail before any action', () async {
    await providers.setImageModel(_ref);
    for (final input in [
      {'count': 2},
      {'size': '1024x1024'},
      {'aspect_ratio': '1:0'},
      {'quality': 'high'},
      {'background': 'transparent'},
      {'reference_images': List.filled(9, 'input.png')},
    ]) {
      await expectLater(run(input: input), throwsA(isA<ImageToolError>()));
    }
    expect(plugin.calls, 0);
  });

  test(
    'rejects malformed or mislabeled plugin output without a retry',
    () async {
      await providers.setImageModel(_ref);
      for (final data in [
        null,
        {'mediaType': 'image/jpeg', 'data': _png},
        {'mediaType': 'image/png', 'data': '!invalid!'},
      ]) {
        plugin.result = PluginActionResult(ok: true, data: data);
        await expectLater(run(), throwsA(isA<ImageToolError>()));
      }
      expect(plugin.calls, 3);
    },
  );

  for (final timeout in [false, true]) {
    testWidgets(
      '${timeout ? 'deadline' : 'cancellation'} aborts the active plugin action',
      (tester) async {
        await providers.setImageModel(_ref);
        plugin.hold = true;
        final cancel = Completer<void>();
        final stopped = expectLater(
          run(cancel: cancel.future),
          throwsA(
            isA<ImageToolError>().having(
              (e) => e.message,
              'message',
              contains(timeout ? 'timed out' : 'Cancelled'),
            ),
          ),
        );
        await tester.pump();
        expect(plugin.calls, 1);
        if (!timeout) cancel.complete();
        await tester.pump(timeout ? const Duration(minutes: 5) : Duration.zero);
        await stopped;
        expect(plugin.cancelled, isTrue);
      },
    );
  }
}
