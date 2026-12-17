import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;
import 'package:bao_remote/lsp_install.dart' show extractTar;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/bun_runtime_io.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets_io.dart';
import 'package:baocode/kernel/plugins/plugin_skill.dart';
import 'package:baocode/kernel/plugins/plugin_tools.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:flutter/material.dart' show Colors, FileImage, Icon, Image;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

String? _locateBun() {
  final candidates = [
    ?Platform.environment['BAOCODE_BUN_PATH'],
    ?Platform.environment['BUN'],
    '/Users/leokun/.bun/bin/bun',
    for (final dir in (Platform.environment['PATH'] ?? '').split(':'))
      if (dir.isNotEmpty) p.join(dir, 'bun'),
    '/opt/homebrew/bin/bun',
    '/usr/local/bin/bun',
  ];
  for (final candidate in candidates) {
    if (candidate.isNotEmpty && File(candidate).existsSync()) return candidate;
  }
  return null;
}

String? _locateLiveAntigravity() {
  final candidates = [
    ?Platform.environment['BAOCODE_AGY_TEST_BINARY'],
    '/Users/leokun/Library/Application Support/baocode/antigravity/bin/1.5.32/antigravity',
    '/Users/leokun/Library/Application Support/baocode/antigravity/bin/1.5.32/agy',
  ];
  for (final candidate in candidates) {
    if (candidate.isNotEmpty && File(candidate).existsSync()) return candidate;
  }
  return null;
}

bool _isExecutable(String path) => File(path).existsSync();

Map<String, String> _envWithCommonBins() {
  final env = Map<String, String>.of(Platform.environment);
  final home = env['HOME'] ?? '';
  final extra = [
    if (home.isNotEmpty) p.join(home, '.local', 'bin'),
    if (home.isNotEmpty) p.join(home, '.bun', 'bin'),
    '/opt/homebrew/bin',
    '/usr/local/bin',
  ];
  final current = (env['PATH'] ?? '').split(':').where((s) => s.isNotEmpty);
  env['PATH'] = {...current, ...extra}.join(':');
  return env;
}

IoKernelPluginManager _createManager({
  required Directory temp,
  required String hostDir,
  required String bunPath,
  String? dataDir,
  Map<String, String>? environment,
  String Function()? readLocale,
  Duration modelRefreshTimeout = const Duration(seconds: 12),
}) {
  final kernelsDir = p.join(temp.path, 'kernels');
  final logsDir = p.join(temp.path, 'logs');
  final bunRoot = p.join(temp.path, 'bun-root');
  final env = environment ?? _envWithCommonBins();
  final bun = IoBunRuntime(root: bunRoot, environment: () async => env)
    ..configuredPath = bunPath;
  final assets = IoPluginRuntimeAssets(
    kernelsDir: kernelsDir,
    environment: {...env, PluginRuntimeAssets.envOverrideKey: hostDir},
  );
  return IoKernelPluginManager(
    kernelsDir: kernelsDir,
    logsDir: logsDir,
    dataDir: dataDir,
    secrets: MemorySecretStore(),
    bun: bun,
    runtimeAssets: assets,
    readLocale: readLocale,
    environment: () async => env,
    modelRefreshTimeout: modelRefreshTimeout,
  );
}

Future<Map<String, Object?>> _sendTransportTurn(
  PluginClaudeTransport transport,
  String uuid,
  String text, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final done = transport.messages
      .firstWhere((m) => m['type'] == 'result')
      .timeout(timeout);
  transport.write({
    'type': 'user',
    'uuid': uuid,
    'message': {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });
  return done;
}

Future<String> _runPluginTurn(
  IoKernelPluginManager manager,
  String pluginId,
  String text, {
  required String cwd,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final kernel = manager.createSession(pluginId, KernelContext(cwd: cwd))!;
  final buffer = StringBuffer();
  final errors = <String>[];
  String? completedText;
  var interrupted = false;
  final turnId = 'turn-${DateTime.now().microsecondsSinceEpoch}';
  final done = Completer<void>();
  final sub = kernel.events.listen((event) {
    if (event is TextDelta) {
      buffer.write(event.text);
    } else if (event is ItemCompleted && event.item is AssistantTextItem) {
      completedText = (event.item as AssistantTextItem).text;
    } else if (event is ItemUpserted &&
        event.item is AssistantTextItem &&
        (event.item as AssistantTextItem).text.isNotEmpty) {
      completedText ??= (event.item as AssistantTextItem).text;
    } else if (event is ItemUpserted &&
        event.item is NoticeItem &&
        (event.item as NoticeItem).kind == NoticeKind.error) {
      errors.add((event.item as NoticeItem).text);
    } else if (event is TurnEnded &&
        event.turnId == turnId &&
        !done.isCompleted) {
      interrupted = event.interrupted;
      done.complete();
    }
  });
  try {
    kernel.send(KernelTurn(id: turnId, text: text));
    await done.future.timeout(timeout);
    expect(errors, isEmpty, reason: 'Plugin $pluginId emitted error notices');
    expect(interrupted, isFalse, reason: 'Plugin $pluginId turn interrupted');
    return completedText ?? buffer.toString();
  } finally {
    await sub.cancel();
    kernel.dispose();
    await kernel.stopped.timeout(const Duration(seconds: 5));
  }
}

void _verifySvgCompiles(File file, String label) {
  final xml = file.readAsStringSync();
  expect(xml, isNotEmpty, reason: '$label is empty');
  expect(
    xml,
    isNot(matches(RegExp(r'<foreignObject\b', caseSensitive: false))),
    reason: '$label must not contain <foreignObject>',
  );
  expect(
    xml,
    isNot(matches(RegExp(r'data:image/', caseSensitive: false))),
    reason: '$label must not embed data:image/',
  );
  final instructions = vgc.parseWithoutOptimizers(
    xml,
    key: label,
    warningsAsErrors: true,
  );
  expect(
    instructions.width > 0 && instructions.height > 0,
    isTrue,
    reason: '$label has non-positive dimensions',
  );
  expect(
    instructions.paths.length + instructions.vertices.length,
    greaterThan(0),
    reason: '$label produced empty vector instructions',
  );
  final encoded = vgc.encodeSvg(
    xml: xml,
    debugName: label,
    enableClippingOptimizer: false,
    enableMaskingOptimizer: false,
    enableOverdrawOptimizer: false,
    warningsAsErrors: true,
  );
  expect(encoded, isNotEmpty, reason: '$label encoded empty vector bytes');
}

void main() {
  final bunPath = _locateBun();
  final repoRoot = Directory.current.path;
  final hostDir = p.join(repoRoot, 'assets', 'kernel_host');
  final bunSkip = bunPath == null
      ? 'bun binary not found on this machine'
      : (!Directory(hostDir).existsSync()
            ? 'assets/kernel_host missing at $hostDir'
            : null);

  test('PluginSkill installs to temp dir, is idempotent, updates when marked, and preserves edits without marker', () async {
    final temp = Directory.systemTemp.createTempSync('plg-skill-e2e-');
    addTearDown(() => temp.deleteSync(recursive: true));

    final skillFile = File(
      p.join(temp.path, 'skills', PluginSkill.name, 'SKILL.md'),
    );
    expect(skillFile.existsSync(), isFalse);

    // Initial write.
    await PluginTools.installSkill(configDir: temp.path);
    expect(skillFile.existsSync(), isTrue);
    final expected = PluginSkill.text();
    expect(expected, contains(PluginSkill.marker));
    expect(skillFile.readAsStringSync(), expected);
    final firstStat = skillFile.statSync();

    // Idempotent second call does not rewrite the file.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await PluginTools.installSkill(configDir: temp.path);
    expect(skillFile.readAsStringSync(), expected);
    expect(skillFile.statSync().modified, firstStat.modified);

    // Managed stale file (marker intact) is refreshed.
    skillFile.writeAsStringSync('${PluginSkill.marker}\noutdated\n');
    await PluginTools.installSkill(configDir: temp.path);
    expect(skillFile.readAsStringSync(), expected);

    // User-owned file (marker removed) is preserved verbatim.
    const custom = '---\nname: baocode-plugins\n---\n# My custom edits\n';
    skillFile.writeAsStringSync(custom);
    await PluginTools.installSkill(configDir: temp.path);
    expect(skillFile.readAsStringSync(), custom);
  });

  group('Real bundled host + real Bun E2E', skip: bunSkip, () {
    late Directory temp;
    late IoKernelPluginManager manager;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('plg-e2e-live-');
      manager = _createManager(temp: temp, hostDir: hostDir, bunPath: bunPath!);
      await manager.initialize();
    });

    tearDown(() async {
      await manager.disposeAll();
      manager.dispose();
      await disposeAllPluginProcesses();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('loads assets/kernel_host via BAOCODE_KERNEL_HOST_DIR, installs bundled:codex offline, and validates all 19 icons + SVGs', () async {
      // Verify required bundled host artifacts exist on disk.
      for (final name in const [
        'runner.js',
        'sdk.js',
        'acp.js',
        'bundled.tar.gz',
        'catalog.json',
        'VERSION',
      ]) {
        expect(
          File(p.join(hostDir, name)).existsSync(),
          isTrue,
          reason: 'Missing assets/kernel_host/$name',
        );
      }
      expect(
        File(p.join(hostDir, 'VERSION')).readAsStringSync().trim(),
        isNotEmpty,
      );

      // Verify IoPluginRuntimeAssets resolves BAOCODE_KERNEL_HOST_DIR.
      final assets = IoPluginRuntimeAssets(
        kernelsDir: p.join(temp.path, 'assets-check'),
        environment: {PluginRuntimeAssets.envOverrideKey: hostDir},
      );
      final paths = await assets.ensureExtracted();
      expect(paths, isNotNull);
      expect(File(paths!.runnerPath).existsSync(), isTrue);
      expect(File(paths.sdkPath).existsSync(), isTrue);
      expect(File(paths.acpPath).existsSync(), isTrue);
      expect(paths.bundledArchivePath, p.join(hostDir, 'bundled.tar.gz'));
      expect(paths.catalogPath, p.join(hostDir, 'catalog.json'));

      // Catalog contains all 19 official plugins.
      expect(manager.catalog, hasLength(19));
      final iconDir = manager.catalogIconDir;
      expect(iconDir, isNotNull);
      expect(Directory(iconDir!).existsSync(), isTrue);

      // Install bundled:codex completely offline (no network, no runtime deps).
      final codexRecord = await manager.install(
        const BundledPluginSource('codex'),
      );
      expect(codexRecord.id, 'codex');
      expect(codexRecord.enabled, isTrue);
      final codexDir = manager.installDirOf('codex');
      expect(codexDir, isNotNull);
      expect(File(p.join(codexDir!, 'package.json')).existsSync(), isTrue);

      // catalogIconOf returns valid icon widgets for all 19 plugins on
      // both dark (light foreground) and light (dark foreground) themes.
      var darkVariantCount = 0;
      var svgIconCount = 0;
      for (final entry in manager.catalog) {
        final builder = manager.catalogIconOf(entry);
        expect(
          builder,
          isNotNull,
          reason: 'catalogIconOf returned null for ${entry.id}',
        );
        final fileSpec = entry.icon! as FilePluginIcon;
        final onLight = builder!(24, Colors.black);
        final onDark = builder(24, Colors.white);
        expect(onLight, isNot(isA<Icon>()));
        expect(onDark, isNot(isA<Icon>()));
        if (!fileSpec.isSvg) {
          expect(onLight, isA<Image>(), reason: '${entry.id} light image icon');
          expect(onDark, isA<Image>(), reason: '${entry.id} dark image icon');
          final lightImage = (onLight as Image).image as FileImage;
          final darkImage = (onDark as Image).image as FileImage;
          expect(lightImage.file.existsSync(), isTrue);
          expect(darkImage.file.existsSync(), isTrue);
          continue;
        }
        svgIconCount++;
        expect(onLight, isA<SvgPicture>(), reason: '${entry.id} light icon');
        expect(onDark, isA<SvgPicture>(), reason: '${entry.id} dark icon');

        final lightLoader =
            (onLight as SvgPicture).bytesLoader as SvgFileLoader;
        final darkLoader = (onDark as SvgPicture).bytesLoader as SvgFileLoader;
        expect(lightLoader.file.existsSync(), isTrue);
        expect(darkLoader.file.existsSync(), isTrue);
        if (fileSpec.darkRelativePath != null) {
          darkVariantCount++;
          expect(
            darkLoader.file.path,
            contains('-dark'),
            reason: '${entry.id} should select dark SVG on light foreground',
          );
          expect(
            lightLoader.file.path,
            isNot(contains('-dark')),
            reason: '${entry.id} should select primary SVG on dark foreground',
          );
        }
      }
      expect(darkVariantCount, greaterThan(0));

      // Compile every extracted catalog SVG (<id>.svg and <id>-dark.svg).
      final extractedCatalogSvgs =
          Directory(iconDir)
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.svg'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      expect(extractedCatalogSvgs.length, svgIconCount + darkVariantCount);
      for (final file in extractedCatalogSvgs) {
        _verifySvgCompiles(file, 'catalog/${p.basename(file.path)}');
      }

      // Unpack bundled.tar.gz and verify every plugin icon (compiling SVGs).
      final unpackDir = Directory(p.join(temp.path, 'unpacked-bundle'))
        ..createSync(recursive: true);
      await extractTar(
        gzip.decode(File(paths.bundledArchivePath!).readAsBytesSync()),
        unpackDir.path,
      );
      var archiveIconCount = 0;
      for (final entry in manager.catalog) {
        final dir = p.join(unpackDir.path, entry.id);
        final fileSpec = entry.icon! as FilePluginIcon;
        if (!fileSpec.isSvg) {
          final rel = p.posix.normalize(fileSpec.path);
          final primary = File(p.join(dir, rel));
          expect(primary.existsSync(), isTrue, reason: '${entry.id}/$rel');
          expect(primary.lengthSync(), greaterThan(0));
          archiveIconCount++;
          continue;
        }
        final primary = File(p.join(dir, 'icon.svg'));
        expect(primary.existsSync(), isTrue, reason: '${entry.id}/icon.svg');
        _verifySvgCompiles(primary, 'bundle/${entry.id}/icon.svg');
        archiveIconCount++;
        final dark = File(p.join(dir, 'icon-dark.svg'));
        if (fileSpec.darkRelativePath != null) {
          expect(
            dark.existsSync(),
            isTrue,
            reason: '${entry.id}/icon-dark.svg missing from bundled.tar.gz',
          );
          _verifySvgCompiles(dark, 'bundle/${entry.id}/icon-dark.svg');
          archiveIconCount++;
        } else if (dark.existsSync()) {
          _verifySvgCompiles(dark, 'bundle/${entry.id}/icon-dark.svg');
          archiveIconCount++;
        }
      }
      expect(
        archiveIconCount,
        greaterThanOrEqualTo(manager.catalog.length + darkVariantCount),
      );
    });

    test('installs bundled:antigravity offline with icon.png, claude-stream, supportsRemote, and legacyKernelIds', () async {
      final record = await manager.install(
        const BundledPluginSource('antigravity'),
      );
      expect(record.id, 'antigravity');
      expect(record.enabled, isTrue);
      expect(record.manifest.apiVersion, 2);
      expect(record.manifest.protocolMode, 'claude-stream');
      expect(record.manifest.supportsRemote, isTrue);
      expect(record.manifest.legacyKernelIds, ['antigravity-acp']);
      expect(manager.findByKernelId('antigravity-acp')?.id, 'antigravity');

      final installDir = manager.installDirOf('antigravity');
      expect(installDir, isNotNull);
      final iconFile = File(p.join(installDir!, 'icon.png'));
      expect(
        iconFile.existsSync(),
        isTrue,
        reason: 'Expected extracted icon.png at ${iconFile.path}',
      );
      expect(iconFile.lengthSync(), greaterThan(0));

      final entry = manager.catalog.firstWhere((e) => e.id == 'antigravity');
      expect(entry.protocolMode, 'claude-stream');
      expect(entry.supportsRemote, isTrue);
      expect(entry.legacyKernelIds, ['antigravity-acp']);
      final iconWidget = manager.catalogIconOf(entry)!(24, Colors.white);
      expect(iconWidget, isA<Image>());
      expect(
        ((iconWidget as Image).image as FileImage).file.existsSync(),
        isTrue,
      );
    });

    test('migrates legacy antigravity once without re-installing after uninstall, resumes antigravity-session marker, and emits no spurious switch pill', () async {
      // 1. No legacy provider & no legacy dir -> stays uninstalled.
      await manager.ensureLegacyAntigravityMigrated(hasLegacyProvider: false);
      expect(manager.installedById('antigravity'), isNull);

      // 2. Legacy provider present -> auto-installs once.
      await manager.ensureLegacyAntigravityMigrated(hasLegacyProvider: true);
      expect(manager.installedById('antigravity')?.enabled, isTrue);

      // 3. Uninstall and retry -> must NOT auto-reinstall.
      await manager.uninstall('antigravity');
      expect(manager.installedById('antigravity'), isNull);
      await manager.ensureLegacyAntigravityMigrated(hasLegacyProvider: true);
      expect(manager.installedById('antigravity'), isNull);

      // 4. Legacy dataDir/antigravity folder -> also triggers one-time install.
      final legacyTemp = Directory.systemTemp.createTempSync('plg-legacy-dir-');
      final legacyData = Directory(p.join(legacyTemp.path, 'data'))
        ..createSync(recursive: true);
      Directory(p.join(legacyData.path, 'antigravity'))
          .createSync(recursive: true);
      final legacyMgr = _createManager(
        temp: legacyTemp,
        hostDir: hostDir,
        bunPath: bunPath!,
        dataDir: legacyData.path,
      );
      addTearDown(() async {
        await legacyMgr.disposeAll();
        legacyMgr.dispose();
        if (legacyTemp.existsSync()) legacyTemp.deleteSync(recursive: true);
      });
      await legacyMgr.initialize();
      await legacyMgr.ensureLegacyAntigravityMigrated();
      expect(legacyMgr.installedById('antigravity')?.enabled, isTrue);

      // 5. Resume a SessionStore seeded with legacy `antigravity-session`
      //    marker via real Bun stub plugin declaring legacyKernelIds.
      final agyLog = File(p.join(temp.path, 'agy-stub-calls.jsonl'));
      final agyStubDir = Directory(p.join(temp.path, 'agy-stub'))
        ..createSync(recursive: true);
      File(p.join(agyStubDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'test-antigravity-stub',
          'version': '0.1.0',
          'type': 'module',
          'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'antigravity',
            'legacyKernelIds': ['antigravity-acp'],
            'label': 'Antigravity',
            'description': 'Stub for legacy resume verification',
            'entry': './index.ts',
            'capabilities': [],
          },
        }),
      );
      File(p.join(agyStubDir.path, 'index.ts')).writeAsStringSync('''
import { defineKernel } from "@baocode/kernel-sdk";
import { appendFileSync } from "node:fs";

const LOG = ${jsonEncode(agyLog.path)};

export default defineKernel({
  capabilities: [],
  createSession(ctx) {
    const resumeId = ctx.resume?.id ?? null;
    return {
      async send(turn, emit) {
        appendFileSync(LOG, JSON.stringify({
          resumeId,
          text: turn.text,
          notes: turn.notes ?? [],
        }) + "\\n");
        emit.state({ sessionId: resumeId ?? "agy-new" });
        emit.turnStarted(turn.id);
        emit.assistantDone(`\${turn.id}:a`, `Resumed: \${turn.text}`, { final: true });
        emit.turnEnded(turn.id);
      },
    };
  },
});
''');
      await manager.install(LocalPluginSource(agyStubDir.path, link: true));
      final prevCurrent = KernelPluginManager.current;
      KernelPluginManager.current = manager;
      addTearDown(() => KernelPluginManager.current = prevCurrent);

      expect(
        ClaudeTranslator.canonicalKernelId('antigravity-acp'),
        'antigravity',
      );
      expect(
        ClaudeTranslator.sameKernel('antigravity-acp', 'antigravity'),
        isTrue,
      );

      final projectDir = Directory(p.join(temp.path, 'legacy-proj'))
        ..createSync(recursive: true);
      const sessionId = 'sess-legacy-agy';
      final sessionFile = p.join(temp.path, '$sessionId.jsonl');
      final seed = SessionStore(
        sessionId: sessionId,
        cwd: projectDir.path,
        file: sessionFile,
      );
      final u1 = seed.append({
        'type': 'user',
        'uuid': 'u-legacy-1',
        'message': {'role': 'user', 'content': 'Already synced legacy turn'},
      });
      seed.append({
        'type': 'assistant',
        'uuid': 'a-legacy-1',
        'kernelId': 'antigravity-acp',
        'message': {
          'id': 'msg_agy_1',
          'role': 'assistant',
          'model': 'gemini-3-pro',
          'content': [
            {'type': 'text', 'text': 'Legacy reply 1'},
          ],
        },
      });
      seed.note({
        'type': 'antigravity-session',
        'agySessionId': 'agy-legacy-42',
        'syncedUuid': 'a-legacy-1',
      });
      expect(u1['uuid'], 'u-legacy-1');

      final resumedStore = await SessionStore.resumeAsync(
        sessionId: sessionId,
        cwd: projectDir.path,
        file: sessionFile,
      );
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: projectDir.path,
          resume: sessionId,
          pluginId: 'antigravity',
        ),
        pluginId: 'antigravity',
        label: 'Antigravity',
        legacyKernelIds: const ['antigravity-acp'],
        handoffDir: p.join(temp.path, 'handoff-legacy'),
        store: resumedStore,
        createKernel: (ctx) => manager.createSession('antigravity', ctx)!,
      );
      final res = await _sendTransportTurn(
        transport,
        'u-legacy-2',
        'Continue after cutover',
      );
      expect(res['is_error'], isFalse);
      transport.close();
      await transport.exited;

      final calls = [
        for (final line in agyLog.readAsLinesSync())
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, Object?>,
      ];
      expect(calls, hasLength(1));
      expect(calls.single['resumeId'], 'agy-legacy-42');
      final notesJoined = (calls.single['notes'] as List).join('\n');
      expect(notesJoined, isNot(contains('Already synced legacy turn')));

      // Replay must emit ZERO spurious switch pills between antigravity-acp and antigravity.
      final entries = [
        for (final line in File(sessionFile).readAsLinesSync())
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, Object?>,
      ];
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      translator.prepareReplayKernels(entries);
      for (final entry in entries) {
        translator.translate(entry);
      }
      translator.endReplay();
      final switches = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final KernelSwitchItem item) item,
      ];
      expect(
        switches,
        isEmpty,
        reason:
            'Unexpected switch pills: '
            '${switches.map((s) => '${s.fromKernel}->${s.toKernel}').toList()}',
      );
    });

    test('forwards ForeignBrief and McpHttpServer pass-through over real Bun, exposes bundled skills in CustomizationStore, and resolves locales/zh.json %title%', () async {
      final noProxyEnv = _envWithCommonBins()
        ..removeWhere((k, _) => k.toLowerCase().endsWith('_proxy'))
        ..['NO_PROXY'] = '127.0.0.1,localhost'
        ..['no_proxy'] = '127.0.0.1,localhost';
      final localTemp = Directory.systemTemp.createTempSync('plg-brief-e2e-');
      final localMgr = _createManager(
        temp: localTemp,
        hostDir: hostDir,
        bunPath: bunPath!,
        environment: noProxyEnv,
        readLocale: () => 'zh',
      );
      final prevCurrent = KernelPluginManager.current;
      addTearDown(() async {
        KernelPluginManager.current = prevCurrent;
        await localMgr.disposeAll();
        localMgr.dispose();
        if (localTemp.existsSync()) localTemp.deleteSync(recursive: true);
      });
      await localMgr.initialize();

      final captureFile = File(p.join(localTemp.path, 'brief-mcp.json'));
      final fixtureDir = Directory(p.join(localTemp.path, 'brief-fixture'))
        ..createSync(recursive: true);
      Directory(p.join(fixtureDir.path, 'skills', 'hello-skill'))
          .createSync(recursive: true);
      File(p.join(fixtureDir.path, 'skills', 'hello-skill', 'SKILL.md'))
          .writeAsStringSync(
            '---\nname: hello-skill\ndescription: Says hello from plugin\n---\n# Hello Skill\n',
          );
      Directory(p.join(fixtureDir.path, 'locales')).createSync(recursive: true);
      File(p.join(fixtureDir.path, 'locales', 'en.json')).writeAsStringSync(
        jsonEncode({'title': 'Brief Demo', 'desc': 'Demo description'}),
      );
      File(p.join(fixtureDir.path, 'locales', 'zh.json'))
          .writeAsStringSync(jsonEncode({'title': '简报示例', 'desc': '示例插件描述'}));
      File(p.join(fixtureDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'test-brief-skill',
          'version': '0.1.0',
          'type': 'module',
          'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'brief-skill',
            'label': '%title%',
            'description': '%desc%',
            'entry': './index.ts',
            'skillsDir': 'skills',
            'capabilities': ['mcp'],
            'configSchema': {
              'greeting': {'type': 'string', 'title': '%title%'},
            },
          },
        }),
      );
      File(p.join(fixtureDir.path, 'index.ts')).writeAsStringSync('''
import { defineKernel } from "@baocode/kernel-sdk";
import { writeFileSync } from "node:fs";

const OUT = ${jsonEncode(captureFile.path)};

export default defineKernel({
  capabilities: ["mcp"],
  createSession(ctx) {
    return {
      async send(turn, emit) {
        const ep = (ctx.mcpServers ?? [])[0];
        let unauthStatus = null;
        let authStatus = null;
        let authBody = null;
        if (ep) {
          const r1 = await fetch(ep.url, { method: "POST", body: "{}" });
          unauthStatus = r1.status;
          const r2 = await fetch(ep.url, {
            method: "POST",
            headers: { ...(ep.headers ?? {}), "content-type": "application/json" },
            body: JSON.stringify({ jsonrpc: "2.0", id: 42, method: "tools/list" }),
          });
          authStatus = r2.status;
          authBody = await r2.json();
        }
        writeFileSync(OUT, JSON.stringify({
          brief: ctx.brief ?? null,
          mcpCount: (ctx.mcpServers ?? []).length,
          mcpName: ep?.name ?? null,
          mcpUrl: ep?.url ?? null,
          unauthStatus,
          authStatus,
          authBody,
        }));
        emit.turnStarted(turn.id);
        emit.assistantDone(`\${turn.id}:a`, "ok", { final: true });
        emit.turnEnded(turn.id);
      },
    };
  },
});
''');

      final record = await localMgr.install(
        LocalPluginSource(fixtureDir.path, link: true),
      );
      expect(record.manifest.localizedLabel.resolve('zh'), '简报示例');
      expect(record.manifest.labelFor('zh'), '简报示例');
      expect(record.manifest.labelFor('en'), 'Brief Demo');
      expect(record.manifest.descriptionFor('zh'), '示例插件描述');
      expect(record.manifest.configSchema.single.titleFor('zh'), '简报示例');

      KernelPluginManager.current = localMgr;
      final store = CustomizationStore(
        configDir: p.join(localTemp.path, 'claude-cfg'),
        homeDir: p.join(localTemp.path, 'claude-home'),
      );
      final skills = await store.list(CustomizationKind.skills);
      final hello = skills.where((s) => s.name == 'hello-skill').toList();
      expect(hello, hasLength(1));
      expect(hello.single.scope, CustomizationScope.plugin);
      expect(hello.single.editable, isFalse);
      expect(hello.single.removePath, isNull);

      final projectDir = Directory(p.join(localTemp.path, 'proj'))
        ..createSync(recursive: true);
      final sessionStore = SessionStore(
        sessionId: 'sess-brief-mcp',
        cwd: projectDir.path,
        file: p.join(localTemp.path, 'sess-brief-mcp.jsonl'),
      );
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: projectDir.path,
          sdkServers: const ['demo-mcp'],
          instructions: 'Follow repo conventions',
        ),
        pluginId: 'brief-skill',
        label: 'Brief Demo',
        store: sessionStore,
        brief: const ForeignBrief(
          text: 'Custom brief body',
          files: [(path: '/CLAUDE.md', type: 'project', text: 'Strict mode')],
          skills: [
            (
              name: 'hello-skill',
              text: '- hello-skill: Says hello (/skills/hello-skill/SKILL.md)',
            ),
          ],
        ),
        createKernel: (ctx) => localMgr.createSession('brief-skill', ctx)!,
      );
      final mcpCalls = <Map<String, Object?>>[];
      final sub = transport.messages.listen((msg) {
        if (msg['type'] != 'control_request') return;
        final req = msg['request']! as Map<String, Object?>;
        if (req['subtype'] != 'mcp_message') return;
        mcpCalls.add(req);
        transport.write({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': msg['request_id'],
            'response': {
              'mcp_response': {
                'jsonrpc': '2.0',
                'id': (req['message']! as Map)['id'],
                'result': {
                  'tools': ['hello_tool'],
                },
              },
            },
          },
        });
      });
      addTearDown(sub.cancel);

      final res = await _sendTransportTurn(transport, 'u-bm-1', 'check mcp');
      expect(res['is_error'], isFalse);
      transport.close();
      await transport.exited;

      expect(captureFile.existsSync(), isTrue);
      final captured =
          jsonDecode(captureFile.readAsStringSync()) as Map<String, Object?>;
      final brief = captured['brief']! as Map<String, Object?>;
      expect(brief['instructions'], 'Follow repo conventions');
      expect(brief['text'], 'Custom brief body');
      expect((brief['files'] as List).single['path'], '/CLAUDE.md');
      expect(
        (brief['skills'] as List).single['path'],
        '/skills/hello-skill/SKILL.md',
      );
      expect(captured['mcpCount'], 1);
      expect(captured['mcpName'], 'demo-mcp');
      expect(captured['mcpUrl'], startsWith('http://127.0.0.1:'));
      expect(captured['unauthStatus'], HttpStatus.notFound);
      expect(captured['authStatus'], HttpStatus.ok);
      expect(((captured['authBody']! as Map)['result']! as Map)['tools'], [
        'hello_tool',
      ]);
      expect(mcpCalls, hasLength(1));
      expect(mcpCalls.single['server_name'], 'demo-mcp');
    });

    test('matches SwarmSnapshot JSON parity between Bun swarm_model.ts and Dart SwarmSnapshot.fromJson', () async {
      const script = r'''
import {
  SwarmAttention,
  SwarmChannel,
  SwarmEdge,
  SwarmMember,
  SwarmMessage,
  SwarmOverviewData,
  SwarmPlan,
  SwarmPlanThread,
  SwarmSnapshot,
  SwarmWorkerStep,
  SwarmWorkstream,
} from "./kernels/plugins/antigravity/src/swarm_model.ts";

const updatedAt = new Date(1765900800123);
const snapshot = new SwarmSnapshot({
  swarmId: "swarm-parity-1",
  title: "Wave-2 Parity Check",
  brainDir: "/tmp/brain-parity",
  updatedAt,
  members: [
    new SwarmMember({
      name: "coordinator",
      conversationId: "conv-coord",
      role: "coordinator",
      status: "waiting",
      model: "gemini-3-pro",
      workspaceMode: "inherit",
      channels: ["main", "qa"],
      wakeMode: "mentions",
      waitSince: 2,
      lastReadSeq: 2,
      postsCount: 1,
      unreadCount: 0,
      stepsCount: 3,
      lastPostSeq: 1,
      lastPostTime: "2026-12-16 17:00:00",
      totalTokens: 1200,
    }),
    new SwarmMember({
      name: "worker-1",
      conversationId: "conv-w1",
      role: "worker",
      status: "working",
      model: "claude-sonnet-4-6",
      workspaceMode: "share",
      channels: ["qa"],
      waitSince: 0,
      lastReadSeq: 1,
      postsCount: 1,
      unreadCount: 0,
      stepsCount: 2,
      currentActivity: "Running E2E suite",
      brief: "Verify cross-runtime parity",
      totalTokens: 4500,
      steps: [
        new SwarmWorkerStep({
          index: 0,
          kind: "tool",
          title: "Read swarm_model.ts",
          detail: "lines 1-50",
          time: "17:01:00",
          model: "claude-sonnet-4-6",
          toolName: "read_file",
          path: "kernels/plugins/antigravity/src/swarm_model.ts",
          target: "swarm_model.ts",
          range: "1-50",
          inputTokens: 1000,
          cacheReadTokens: 200,
          outputTokens: 300,
        }),
        new SwarmWorkerStep({
          index: 1,
          kind: "error",
          title: "Transient timeout",
          isError: true,
        }),
      ],
    }),
    new SwarmMember({
      name: "worker-2",
      conversationId: "conv-w2",
      role: "worker",
      status: "stopped",
      failure: "RESOURCE_EXHAUSTED 429",
      failureIsQuota: true,
    }),
  ],
  messages: [
    new SwarmMessage({
      seq: 1,
      agent: "coordinator",
      text: "@worker-1 check @#qa",
      time: "2026-12-16 17:00:00",
      timestamp: new Date(1765900700000),
      kind: "brief",
      channel: "main",
      mentions: ["worker-1"],
      channelMentions: ["qa"],
    }),
    new SwarmMessage({
      seq: 2,
      agent: "worker-1",
      text: "@all [done] parity verified",
      time: "2026-12-16 17:02:00",
      timestamp: new Date(1765900750000),
      channel: "qa",
      isAll: true,
    }),
  ],
  channels: [
    new SwarmChannel({ name: "main", topic: "General", postCount: 1 }),
    new SwarmChannel({ name: "qa", topic: "Verification", archived: true, postCount: 1 }),
  ],
  edges: [
    new SwarmEdge({ from: "coordinator", to: "worker-1", directCount: 1, viaAllCount: 0 }),
    new SwarmEdge({ from: "worker-1", to: "coordinator", directCount: 0, viaAllCount: 1 }),
  ],
  plan: new SwarmPlan({
    goalTitle: "Ship Wave 2",
    goalLine: "All parity checks green",
    tasks: { "worker-1": "Run E2E", "worker-2": "Standby" },
    threads: [
      new SwarmPlanThread({
        id: "t-qa",
        title: "QA",
        goal: "Zero regressions",
        tasks: ["e2e", "shots"],
      }),
    ],
  }),
  overview: new SwarmOverviewData({
    headline: "Almost done",
    phaseLabel: "Verification",
    phaseIndex: 2,
    phaseTotal: 3,
    attention: [
      new SwarmAttention({
        id: "att-1",
        kind: "quota",
        severity: "high",
        title: "worker-2 exhausted",
        why: "429",
        member: "worker-2",
        refSeq: 2,
      }),
    ],
    workstreams: [
      new SwarmWorkstream({
        id: "ws-1",
        title: "Final QA",
        state: "active",
        owners: ["worker-1"],
        note: "In progress",
      }),
    ],
    milestones: ["Host bundled"],
    risks: ["Flaky network"],
  }),
});
process.stdout.write(JSON.stringify(snapshot.toJson()));
''';
      final proc = await Process.run(bunPath!, [
        '--eval',
        script,
      ], workingDirectory: repoRoot);
      expect(
        proc.exitCode,
        0,
        reason: 'bun failed: stderr=${proc.stderr} stdout=${proc.stdout}',
      );
      final decoded = jsonDecode(proc.stdout as String) as Map<String, Object?>;
      final snap = SwarmSnapshot.fromJson(decoded);
      expect(snap.swarmId, 'swarm-parity-1');
      expect(snap.title, 'Wave-2 Parity Check');
      expect(snap.brainDir, '/tmp/brain-parity');
      expect(snap.updatedAt?.millisecondsSinceEpoch, 1765900800123);

      expect(snap.members, hasLength(3));
      expect(snap.members[0].role, SwarmMemberRole.coordinator);
      expect(snap.members[0].status, SwarmMemberStatus.waiting);
      expect(snap.members[0].channels, ['main', 'qa']);
      expect(snap.members[1].name, 'worker-1');
      expect(snap.members[1].workspaceMode, 'share');
      expect(snap.members[1].currentActivity, 'Running E2E suite');
      expect(snap.members[1].totalTokens, 4500);
      expect(snap.members[1].steps, hasLength(2));
      expect(snap.members[1].steps[0].toolName, 'read_file');
      expect(snap.members[1].steps[0].range, '1-50');
      expect(snap.members[1].steps[0].inputTokens, 1000);
      expect(snap.members[1].steps[0].cacheReadTokens, 200);
      expect(snap.members[1].steps[0].outputTokens, 300);
      expect(snap.members[1].steps[1].isError, isTrue);
      expect(snap.members[2].failure, 'RESOURCE_EXHAUSTED 429');
      expect(snap.members[2].failureIsQuota, isTrue);

      expect(snap.messages, hasLength(2));
      expect(snap.messages[0].isBrief, isTrue);
      expect(snap.messages[0].mentions, ['worker-1']);
      expect(snap.messages[0].channelMentions, ['qa']);
      expect(snap.messages[0].timestamp?.millisecondsSinceEpoch, 1765900700000);
      expect(snap.messages[1].isAll, isTrue);
      expect(snap.messages[1].isDone, isTrue);

      expect(snap.channels, hasLength(2));
      expect(snap.channels[1].name, 'qa');
      expect(snap.channels[1].archived, isTrue);
      expect(snap.channels[1].topic, 'Verification');

      expect(snap.edges, hasLength(2));
      expect(snap.edges[0].directCount, 1);
      expect(snap.edges[1].viaAllCount, 1);

      expect(snap.plan?.goalTitle, 'Ship Wave 2');
      expect(snap.plan?.goalLine, 'All parity checks green');
      expect(snap.plan?.tasks, {'worker-1': 'Run E2E', 'worker-2': 'Standby'});
      expect(snap.plan?.threads.single.id, 't-qa');
      expect(snap.plan?.threads.single.tasks, ['e2e', 'shots']);

      expect(snap.overview?.headline, 'Almost done');
      expect(snap.overview?.phaseLabel, 'Verification');
      expect(snap.overview?.phaseIndex, 2);
      expect(snap.overview?.phaseTotal, 3);
      expect(snap.overview?.attention.single.refSeq, 2);
      expect(snap.overview?.workstreams.single.owners, ['worker-1']);
      expect(snap.overview?.milestones, ['Host bundled']);
      expect(snap.overview?.risks, ['Flaky network']);

      // Round-trip back to JSON preserves exact schema keys/values.
      expect(snap.toJson(), equals(decoded));
    });

    test('runs full multi-hop seamless handoff (claude-code -> alpha TS -> beta JS -> alpha -> beta) and replays KernelSwitchItem dividers', () async {
      final alphaLog = File(p.join(temp.path, 'alpha-calls.jsonl'));
      final betaLog = File(p.join(temp.path, 'beta-calls.jsonl'));

      // Temporary TS plugin (alpha, stateful with remoteSessionId).
      final alphaDir = Directory(p.join(temp.path, 'alpha'))
        ..createSync(recursive: true);
      File(p.join(alphaDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'test-alpha',
          'version': '0.1.0',
          'type': 'module',
          'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'alpha',
            'label': 'Alpha TS',
            'description': 'Stateful TS test plugin',
            'entry': './index.ts',
            'capabilities': ['model'],
          },
        }),
      );
      File(p.join(alphaDir.path, 'index.ts')).writeAsStringSync('''
import { defineKernel } from "@baocode/kernel-sdk";
import { appendFileSync } from "node:fs";

const LOG = ${jsonEncode(alphaLog.path)};

export default defineKernel({
  capabilities: ["model"],
  createSession(ctx) {
    const resumeId = ctx.resume?.id ?? null;
    const sessionId = resumeId ?? "alpha-remote-1";
    return {
      prepare(emit) {
        emit.state({ sessionId });
      },
      async send(turn, emit) {
        emit.state({ sessionId });
        appendFileSync(LOG, JSON.stringify({
          resumeId,
          sessionId,
          turnId: turn.id,
          text: turn.text,
          notes: turn.notes ?? [],
        }) + "\\n");
        emit.turnStarted(turn.id);
        emit.assistantDone(`\${turn.id}:a`, `Alpha reply: \${turn.text}`, { final: true });
        emit.turnEnded(turn.id);
      },
    };
  },
});
''');

      // Temporary JS plugin (beta, no SDK, stateless — never emits sessionId).
      final betaDir = Directory(p.join(temp.path, 'beta'))
        ..createSync(recursive: true);
      File(p.join(betaDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'test-beta',
          'version': '0.1.0',
          'type': 'module',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'beta',
            'label': 'Beta JS',
            'description': 'Stateless JS test plugin',
            'entry': './index.js',
            'capabilities': [],
          },
        }),
      );
      File(p.join(betaDir.path, 'index.js')).writeAsStringSync('''
import { appendFileSync } from "node:fs";

const LOG = ${jsonEncode(betaLog.path)};

export default {
  createSession(ctx) {
    const resumeId = ctx.resume?.id ?? null;
    return {
      async send(turn, emit) {
        appendFileSync(LOG, JSON.stringify({
          resumeId,
          turnId: turn.id,
          text: turn.text,
          notes: turn.notes ?? [],
        }) + "\\n");
        emit.turnStarted(turn.id);
        emit.assistantDone(`\${turn.id}:a`, `Beta reply: \${turn.text}`);
        emit.turnEnded(turn.id);
      },
    };
  },
};
''');

      await manager.install(LocalPluginSource(alphaDir.path, link: true));
      await manager.install(LocalPluginSource(betaDir.path, link: true));

      List<Map<String, Object?>> readCalls(File file) => [
        for (final line in file.readAsLinesSync())
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, Object?>,
      ];

      List<Map<String, Object?>> readSession(String path) => [
        for (final line in File(path).readAsLinesSync())
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, Object?>,
      ];

      final projectDir = Directory(p.join(temp.path, 'project'))
        ..createSync(recursive: true);
      const sessionId = 'sess-multihop';
      final sessionFile = p.join(temp.path, '$sessionId.jsonl');
      final handoffDir = p.join(temp.path, 'handoff');

      // 1. Seed SessionStore with 2 prior claude-code turns (including tool_use & tool_result).
      final seedStore = SessionStore(
        sessionId: sessionId,
        cwd: projectDir.path,
        file: sessionFile,
      );
      seedStore.append({
        'type': 'user',
        'uuid': 'u-1',
        'message': {'role': 'user', 'content': 'Turn1 inspect auth token'},
      });
      seedStore.append({
        'type': 'assistant',
        'uuid': 'a-1-tool',
        'message': {
          'id': 'msg_c_1a',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'content': [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'Read',
              'input': {'file_path': 'lib/auth.dart'},
            },
          ],
        },
      });
      seedStore.append({
        'type': 'user',
        'uuid': 'u-1-tr',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'toolu_1',
              'content': 'const tokenTtlSeconds = 3600;',
            },
          ],
        },
      });
      seedStore.append({
        'type': 'assistant',
        'uuid': 'a-1',
        'message': {
          'id': 'msg_c_1b',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'content': [
            {'type': 'text', 'text': 'Claude1 found tokenTtlSeconds is 3600.'},
          ],
        },
      });
      seedStore.append({
        'type': 'user',
        'uuid': 'u-2',
        'message': {'role': 'user', 'content': 'Turn2 lower TTL to 1800'},
      });
      seedStore.append({
        'type': 'assistant',
        'uuid': 'a-2',
        'message': {
          'id': 'msg_c_2',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'content': [
            {'type': 'text', 'text': 'Claude2 noted target TTL 1800.'},
          ],
        },
      });

      Future<PluginClaudeTransport> openTransport(
        String id,
        String label,
      ) async {
        final store = await SessionStore.resumeAsync(
          sessionId: sessionId,
          cwd: projectDir.path,
          file: sessionFile,
        );
        return PluginClaudeTransport.start(
          ClaudeLaunch(cwd: projectDir.path, resume: sessionId, pluginId: id),
          pluginId: id,
          label: label,
          store: store,
          handoffDir: handoffDir,
          createKernel: (ctx) => manager.createSession(id, ctx)!,
        );
      }

      // 2. Switch to alpha (TS): turn 3.
      final tAlpha1 = await openTransport('alpha', 'Alpha TS');
      final res3 = await _sendTransportTurn(
        tAlpha1,
        'u-3',
        'Turn3 alpha check edge cases',
      );
      expect(res3['is_error'], isFalse);
      tAlpha1.close();
      await tAlpha1.exited;

      final alphaCalls1 = readCalls(alphaLog);
      expect(alphaCalls1, hasLength(1));
      expect(alphaCalls1.single['resumeId'], isNull);
      final alphaNotes1 = (alphaCalls1.single['notes'] as List).cast<String>();
      expect(alphaNotes1, hasLength(1));
      final note1 = alphaNotes1.single;
      final handoff1 = File(p.join(handoffDir, sessionId, 'handoff-1.md'));
      expect(handoff1.existsSync(), isTrue);
      expect(note1, contains('handoff-1.md'));
      final handoff1Text = handoff1.readAsStringSync();
      expect(handoff1Text, contains('Turn1 inspect auth token'));
      expect(handoff1Text, contains('Claude1 found tokenTtlSeconds is 3600.'));
      expect(handoff1Text, contains('Turn2 lower TTL to 1800'));
      expect(handoff1Text, contains('Claude2 noted target TTL 1800.'));
      expect(handoff1Text, contains('Read'));
      expect(handoff1Text, contains('tokenTtlSeconds = 3600'));

      final entriesAfter3 = readSession(sessionFile);
      final alphaAssistant3 = entriesAfter3.where(
        (e) => e['type'] == 'assistant' && e['kernelId'] == 'alpha',
      );
      expect(alphaAssistant3, isNotEmpty);
      final alphaSync1 = entriesAfter3
          .where(
            (e) =>
                e['type'] == PluginClaudeTransport.syncType &&
                e['kernelId'] == 'alpha',
          )
          .toList();
      expect(alphaSync1, hasLength(1));
      expect(alphaSync1.single['remoteSessionId'], 'alpha-remote-1');
      expect(
        alphaSync1.single['syncedUuid'],
        isA<String>().having((s) => s.isNotEmpty, 'nonEmpty', isTrue),
      );

      // 3. Switch to beta (JS, stateless): turn 4.
      final tBeta1 = await openTransport('beta', 'Beta JS');
      final res4 = await _sendTransportTurn(
        tBeta1,
        'u-4',
        'Turn4 beta summarize',
      );
      expect(res4['is_error'], isFalse);
      tBeta1.close();
      await tBeta1.exited;

      final betaCalls1 = readCalls(betaLog);
      expect(betaCalls1, hasLength(1));
      expect(betaCalls1.single['resumeId'], isNull);
      final betaNotes1 = (betaCalls1.single['notes'] as List).cast<String>();
      expect(betaNotes1, hasLength(1));
      final betaNote1 = betaNotes1.single;
      final handoff2 = File(p.join(handoffDir, sessionId, 'handoff-2.md'));
      expect(handoff2.existsSync(), isTrue);
      final betaContext1 = '$betaNote1\n${handoff2.readAsStringSync()}';
      expect(betaContext1, contains('Turn1 inspect auth token'));
      expect(betaContext1, contains('Turn2 lower TTL to 1800'));
      expect(betaContext1, contains('Turn3 alpha check edge cases'));
      expect(
        betaContext1,
        contains('Alpha reply: Turn3 alpha check edge cases'),
      );
      // No kernel-session marker written for stateless beta.
      final entriesAfter4 = readSession(sessionFile);
      expect(
        entriesAfter4.where(
          (e) =>
              e['type'] == PluginClaudeTransport.syncType &&
              e['kernelId'] == 'beta',
        ),
        isEmpty,
      );

      // 4. Switch BACK to alpha: turn 5 (resumes remoteSessionId, incremental turn 4 only).
      final tAlpha2 = await openTransport('alpha', 'Alpha TS');
      final res5 = await _sendTransportTurn(
        tAlpha2,
        'u-5',
        'Turn5 alpha apply fix',
      );
      expect(res5['is_error'], isFalse);
      tAlpha2.close();
      await tAlpha2.exited;

      final alphaCalls2 = readCalls(alphaLog);
      expect(alphaCalls2, hasLength(2));
      expect(alphaCalls2[1]['resumeId'], 'alpha-remote-1');
      final alphaNotes2 = (alphaCalls2[1]['notes'] as List).cast<String>();
      expect(alphaNotes2, hasLength(1));
      final alphaNote2 = alphaNotes2.single;
      final handoff3 = File(p.join(handoffDir, sessionId, 'handoff-3.md'));
      expect(handoff3.existsSync(), isTrue);
      expect(alphaNote2, contains('handoff-3.md'));
      final handoff3Text = handoff3.readAsStringSync();
      expect(alphaNote2, contains('Turn4 beta summarize'));
      expect(alphaNote2, contains('Beta reply: Turn4 beta summarize'));
      expect(handoff3Text, contains('Turn4 beta summarize'));
      expect(handoff3Text, contains('Beta reply: Turn4 beta summarize'));
      // Incremental: must NOT repeat turn 1 or turn 2.
      expect(alphaNote2, isNot(contains('Turn1 inspect auth token')));
      expect(alphaNote2, isNot(contains('Turn2 lower TTL to 1800')));
      expect(handoff3Text, isNot(contains('Turn1 inspect auth token')));
      expect(handoff3Text, isNot(contains('Turn2 lower TTL to 1800')));

      // 5. Switch BACK to beta (new transport instance): receives full history turns 1–5.
      final tBeta2 = await openTransport('beta', 'Beta JS');
      final res6 = await _sendTransportTurn(
        tBeta2,
        'u-6',
        'Turn6 beta final check',
      );
      expect(res6['is_error'], isFalse);
      tBeta2.close();
      await tBeta2.exited;

      final betaCalls2 = readCalls(betaLog);
      expect(betaCalls2, hasLength(2));
      expect(betaCalls2[1]['resumeId'], isNull);
      final betaNotes2 = (betaCalls2[1]['notes'] as List).cast<String>();
      expect(betaNotes2, hasLength(1));
      final handoff4 = File(p.join(handoffDir, sessionId, 'handoff-4.md'));
      expect(handoff4.existsSync(), isTrue);
      final betaContext2 =
          '${betaNotes2.single}\n${handoff4.readAsStringSync()}';
      expect(betaContext2, contains('Turn1 inspect auth token'));
      expect(betaContext2, contains('Turn2 lower TTL to 1800'));
      expect(betaContext2, contains('Turn3 alpha check edge cases'));
      expect(
        betaContext2,
        contains('Alpha reply: Turn3 alpha check edge cases'),
      );
      expect(betaContext2, contains('Turn4 beta summarize'));
      expect(betaContext2, contains('Beta reply: Turn4 beta summarize'));
      expect(betaContext2, contains('Turn5 alpha apply fix'));
      expect(betaContext2, contains('Alpha reply: Turn5 alpha apply fix'));
      // Still no kernel-session marker for beta.
      final allEntries = readSession(sessionFile);
      expect(
        allEntries.where(
          (e) =>
              e['type'] == PluginClaudeTransport.syncType &&
              e['kernelId'] == 'beta',
        ),
        isEmpty,
      );

      // 6. ClaudeTranslator replay yields exact KernelSwitchItem dividers:
      //    claude-code -> alpha -> beta -> alpha -> beta.
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      translator.prepareReplayKernels(allEntries);
      for (final entry in allEntries) {
        translator.translate(entry);
      }
      translator.endReplay();

      final switches = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final KernelSwitchItem item)
            '${item.fromKernel} -> ${item.toKernel}',
      ];
      expect(switches, [
        'claude-code -> alpha',
        'alpha -> beta',
        'beta -> alpha',
        'alpha -> beta',
      ]);
    });

    test(
      'runs full in-chat plugin dev loop via PluginTools + real Bun',
      () async {
        final devDir = Directory(p.join(temp.path, 'dev-loop-src'))
          ..createSync(recursive: true);
        final entryFile = File(p.join(devDir.path, 'index.ts'));
        File(p.join(devDir.path, 'package.json')).writeAsStringSync(
          jsonEncode({
            'name': 'dev-loop-plugin',
            'version': '0.1.0',
            'type': 'module',
            'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
            'baocode': {
              'type': 'kernel',
              'apiVersion': 1,
              'id': 'dev-loop',
              'label': 'Dev Loop',
              'description': 'In-chat dev loop fixture',
              'entry': './index.ts',
              'capabilities': [],
            },
          }),
        );

        String pluginSource(String version) =>
            '''
import { defineKernel } from "@baocode/kernel-sdk";

console.log("dev-loop-log-$version via Bun engine");

export default defineKernel({
  capabilities: [],
  async checkHealth() {
    return { status: "ready", version: "$version", message: "ok-$version" };
  },
  createSession(ctx) {
    return {
      async send(turn, emit) {
        ctx.host.log("info", "serving-$version");
        emit.turnStarted(turn.id);
        emit.assistantDone(`\${turn.id}:a`, "$version", { final: true });
        emit.turnEnded(turn.id);
      },
    };
  },
});
''';

        // 1. Write fresh TS plugin returning "v1".
        entryFile.writeAsStringSync(pluginSource('v1'));

        final approvals = <ApprovalRequest>[];
        final approvedCall = ClaudeSdkCall(
          cwd: temp.path,
          ask: (req) async {
            approvals.add(req);
            return ApprovalDecision.allowOnce;
          },
        );
        final unattendedCall = ClaudeSdkCall(cwd: temp.path);

        // 2. plugin_validate -> valid: true.
        final validation = await PluginTools.validateOf({'path': devDir.path});
        expect(validation['valid'], isTrue, reason: 'validation=$validation');
        expect(validation['errors'], isEmpty);

        // Unattended install is blocked.
        final blocked = await PluginTools.installOf(
          {'source': devDir.path, 'link': true},
          unattendedCall,
          manager: manager,
        );
        expect(blocked['installed'], isFalse);
        expect(manager.installedById('dev-loop'), isNull);

        // 3. plugin_install(link: true) with approved call.ask -> installed & enabled.
        final installed = await PluginTools.installOf(
          {'source': devDir.path, 'link': true},
          approvedCall,
          manager: manager,
        );
        expect(installed['installed'], isTrue, reason: 'installed=$installed');
        final record = manager.installedById('dev-loop');
        expect(record, isNotNull);
        expect(record!.enabled, isTrue);
        expect(record.isLinked, isTrue);

        // 4. plugin_check -> ready.
        final health = await PluginTools.checkOf(
          {'id': 'dev-loop'},
          approvedCall,
          manager: manager,
        );
        expect(health['status'], 'ready', reason: 'health=$health');

        // 5. Run a turn -> "v1".
        final reply1 = await _runPluginTurn(
          manager,
          'dev-loop',
          'ping',
          cwd: temp.path,
        );
        expect(reply1, 'v1');

        // 6. Edit the .ts file on disk to return "v2".
        entryFile.writeAsStringSync(pluginSource('v2'));

        // 7. plugin_reload -> run a turn -> "v2".
        final reloaded = await PluginTools.reloadOf({
          'id': 'dev-loop',
        }, manager: manager);
        expect(reloaded['ok'], isTrue, reason: 'reloaded=$reloaded');
        final reply2 = await _runPluginTurn(
          manager,
          'dev-loop',
          'ping',
          cwd: temp.path,
        );
        expect(reply2, 'v2');

        // 8. plugin_logs -> returns captured log line without "Bun".
        // Allow async stderr/log sink flush.
        Map<String, Object?> logs = const {};
        for (var i = 0; i < 20; i++) {
          logs = await PluginTools.logsOf({'id': 'dev-loop'}, manager: manager);
          final lines = (logs['lines'] as List? ?? const []).cast<String>();
          if (lines.any((l) => l.contains('dev-loop-log-v2'))) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        final logLines = (logs['lines'] as List).cast<String>();
        final joinedLogs = logLines.join('\n');
        expect(joinedLogs, contains('dev-loop-log-v1'));
        expect(joinedLogs, contains('dev-loop-log-v2'));
        expect(
          joinedLogs,
          isNot(matches(RegExp(r'\bbun\b', caseSensitive: false))),
          reason: 'plugin_logs must sanitize Bun: $joinedLogs',
        );

        // 9. plugin_uninstall with approved call.ask -> removed, source intact.
        final uninstalled = await PluginTools.uninstallOf(
          {'id': 'dev-loop'},
          approvedCall,
          manager: manager,
        );
        expect(uninstalled['uninstalled'], isTrue);
        expect(manager.installedById('dev-loop'), isNull);
        expect(devDir.existsSync(), isTrue);
        expect(entryFile.existsSync(), isTrue);
        expect(entryFile.readAsStringSync(), contains('v2'));
        expect(approvals.map((a) => a.toolName), [
          PluginTools.install,
          PluginTools.uninstall,
        ]);
      },
    );

    group('Live installed CLI smoke checks', () {
      final liveAgy = _locateLiveAntigravity();
      test('antigravity: checkHealth, refreshPluginStatus, and raw ACP initialize in isolated temp dir', () async {
        final iso = Directory.systemTemp.createTempSync('plg-agy-iso-');
        final isoHome = Directory(p.join(iso.path, 'home'))
          ..createSync(recursive: true);
        final isoData = Directory(p.join(iso.path, 'data'))
          ..createSync(recursive: true);
        final isoXdgCfg = Directory(p.join(iso.path, 'xdg-config'))
          ..createSync(recursive: true);
        final isoXdgData = Directory(p.join(iso.path, 'xdg-data'))
          ..createSync(recursive: true);
        final isoXdgCache = Directory(p.join(iso.path, 'xdg-cache'))
          ..createSync(recursive: true);
        final isoGemini = Directory(p.join(iso.path, 'gemini'))
          ..createSync(recursive: true);
        final isoTmp = Directory(p.join(iso.path, 'tmp'))
          ..createSync(recursive: true);
        final isoEnv = <String, String>{
          'PATH':
              '/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:${p.dirname(bunPath!)}',
          'HOME': isoHome.path,
          'USER': 'nobody',
          'TMPDIR': isoTmp.path,
          'XDG_CONFIG_HOME': isoXdgCfg.path,
          'XDG_DATA_HOME': isoXdgData.path,
          'XDG_CACHE_HOME': isoXdgCache.path,
          'GEMINI_CLI_HOME': isoGemini.path,
          'BAOCODE_DATA_DIR': isoData.path,
          'BAOCODE_AGY_SKIP_LEGACY_ADOPT': '1',
          'BAOCODE_AGY_IGNORE_SYSTEM': '1',
          'AGY_CLI_DISABLE_AUTO_UPDATE': 'true',
          'AGY_CLI_FORCE_FILE_TOKEN_STORAGE': '1',
          'FLUTTER_TEST': '1',
        };
        final isoManager = _createManager(
          temp: iso,
          hostDir: hostDir,
          bunPath: bunPath,
          dataDir: isoData.path,
          environment: isoEnv,
        );
        addTearDown(() async {
          await isoManager.disposeAll();
          isoManager.dispose();
          await disposeAllPluginProcesses();
          if (iso.existsSync()) iso.deleteSync(recursive: true);
        });
        await isoManager.initialize();
        await isoManager.install(const BundledPluginSource('antigravity'));
        await isoManager.updateConfig('antigravity', {
          'binaryPath': liveAgy!,
          'autoWarm': false,
        });

        // 1. Plugin checkHealth reports installed version cleanly.
        final health = await isoManager.checkHealth('antigravity');
        expect(
          health.version,
          isA<String>().having(
            (s) => RegExp(r'\d+\.\d+\.\d+').hasMatch(s),
            'semver',
            isTrue,
          ),
          reason:
              'Unexpected antigravity version: status=${health.status} '
              'version=${health.version} message=${health.message}',
        );
        expect(health.status, KernelHealthStatus.ready);

        // 2. Plugin refreshPluginStatus returns a valid panel (accepting
        //    idle/needsSignIn/ready in an isolated logged-out temp dir).
        final panel = await isoManager.refreshPluginStatus(
          'antigravity',
          refresh: false,
        );
        expect(panel, isNotNull);
        expect(isoManager.statusError('antigravity'), isNull);
        expect(panel!.version, health.version);
        expect(panel.cards, isNotEmpty);
        expect(
          panel.setupStage,
          anyOf(
            PluginSetupStage.idle,
            PluginSetupStage.needsSignIn,
            PluginSetupStage.ready,
          ),
        );

        // 3. Raw `antigravity --version` and ACP `initialize` handshake.
        final verRes = await Process.run(
          liveAgy,
          const ['--version'],
          workingDirectory: isoTmp.path,
          environment: isoEnv,
          includeParentEnvironment: false,
        );
        expect(verRes.exitCode, 0, reason: 'stderr=${verRes.stderr}');
        expect((verRes.stdout as String).trim(), contains(health.version!));

        final acpProc = await Process.start(
          liveAgy,
          ['acp', '--disable-telemetry', '--gemini-dir', isoGemini.path],
          workingDirectory: isoTmp.path,
          environment: isoEnv,
          includeParentEnvironment: false,
        );
        try {
          final initDone = Completer<Map<String, Object?>>();
          final stdoutSub = acpProc.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .listen((line) {
                final trimmed = line.trim();
                if (!trimmed.startsWith('{') || initDone.isCompleted) return;
                final decoded = jsonDecode(trimmed);
                if (decoded is Map<String, Object?> && decoded['id'] == 1) {
                  initDone.complete(decoded);
                }
              });
          addTearDown(stdoutSub.cancel);
          acpProc.stdin.writeln(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
              'params': {
                'protocolVersion': 1,
                'clientCapabilities': {
                  'fs': {'readTextFile': false, 'writeTextFile': false},
                  'terminal': false,
                  'elicitation': <String, Object?>{'form': <String, Object?>{}},
                },
                'clientInfo': {
                  'name': 'baocode',
                  'title': 'BaoCode',
                  'version': '1',
                },
              },
            }),
          );
          await acpProc.stdin.flush();
          final response = await initDone.future.timeout(
            const Duration(seconds: 20),
          );
          final result = response['result']! as Map<String, Object?>;
          expect(result['protocolVersion'], 1);
          final agentInfo = result['agentInfo']! as Map<String, Object?>;
          expect(agentInfo['version'], health.version);
        } finally {
          await acpProc.stdin.close().catchError((Object _) {});
          acpProc.kill();
          await acpProc.exitCode.timeout(
            const Duration(seconds: 5),
            onTimeout: () {
              acpProc.kill(ProcessSignal.sigkill);
              return -1;
            },
          );
        }

        // ignore: avoid_print
        print(
          '[antigravity smoke] bin=${p.basename(liveAgy)} '
          'version=${health.version} stage=${panel.setupStage?.name}',
        );
      }, skip: liveAgy != null ? null : 'antigravity 1.5.32 binary absent');
      test(
        'codex: checkHealth ready with version and refreshPluginModels',
        () async {
          await manager.install(const BundledPluginSource('codex'));
          final health = await manager.checkHealth('codex');
          expect(
            health.isReady,
            isTrue,
            reason:
                'codex health failed: status=${health.status} '
                'message=${health.message} detail=${health.detail}',
          );
          expect(
            health.version,
            isA<String>().having(
              (s) => s.trim().isNotEmpty,
              'nonEmpty',
              isTrue,
            ),
          );
          await manager.refreshPluginModels('codex', cwd: temp.path);
          final models = manager.cachedModelsOf('codex');
          final err = manager.modelLoadError('codex');
          // Either returns a non-empty model list or finishes gracefully without error.
          expect(
            err,
            isNull,
            reason: 'codex refreshPluginModels errored: $err',
          );
          // ignore: avoid_print
          print(
            '[codex smoke] version=${health.version} models=${models.length}',
          );
        },
        skip: _isExecutable('/usr/local/bin/codex')
            ? null
            : '/usr/local/bin/codex absent',
      );

      test(
        'auggie: checkHealth ready',
        () async {
          await manager.install(const BundledPluginSource('auggie'));
          final health = await manager.checkHealth('auggie');
          expect(
            health.isReady,
            isTrue,
            reason:
                'auggie health failed: status=${health.status} '
                'message=${health.message} detail=${health.detail}',
          );
          // ignore: avoid_print
          print('[auggie smoke] version=${health.version}');
        },
        skip: _isExecutable('/usr/local/bin/auggie')
            ? null
            : '/usr/local/bin/auggie absent',
      );

      test(
        'amp: checkHealth ready',
        () async {
          await manager.install(const BundledPluginSource('amp'));
          final health = await manager.checkHealth('amp');
          expect(
            health.isReady,
            isTrue,
            reason:
                'amp health failed: status=${health.status} '
                'message=${health.message} detail=${health.detail}',
          );
          // ignore: avoid_print
          print('[amp smoke] version=${health.version}');
        },
        skip: _isExecutable('/usr/local/bin/amp')
            ? null
            : '/usr/local/bin/amp absent',
      );

      test(
        'droid: checkHealth ready',
        () async {
          await manager.install(const BundledPluginSource('droid'));
          final health = await manager.checkHealth('droid');
          expect(
            health.isReady,
            isTrue,
            reason:
                'droid health failed: status=${health.status} '
                'message=${health.message} detail=${health.detail}',
          );
          // ignore: avoid_print
          print('[droid smoke] version=${health.version}');
        },
        skip: _isExecutable('/Users/leokun/.local/bin/droid')
            ? null
            : '/Users/leokun/.local/bin/droid absent',
      );
    });
  });
}
