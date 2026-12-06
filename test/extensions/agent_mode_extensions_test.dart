// The agent modes an extension contributes: parsing its package.json's
// `contributes.baoAgentModes`, resolving prompt files within the
// extension (never outside), syncing the registry with what is installed
// and enabled — and the kernel falling back to Agent once a mode is gone.

import 'dart:async' show Completer;
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:baocode/extensions/agent_mode_extensions.dart';
import 'package:baocode/extensions/gallery/extension_management_backend.dart';
import 'package:baocode/extensions/vsix/extension_files.dart';
import 'package:baocode/extensions/vsix/extension_manifest.dart';
import 'package:baocode/kernel/agent_mode_contributions.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _MemoryFiles implements ExtensionFiles {
  _MemoryFiles(this.files);

  final Map<String, String> files;

  @override
  String get location => '/mem';

  @override
  Future<Uint8List?> read(String path, {int? maxBytes}) async {
    final text = files[path];
    if (text == null) return null;
    var bytes = utf8.encode(text);
    if (maxBytes != null && bytes.length > maxBytes) {
      bytes = bytes.sublist(0, maxBytes);
    }
    return bytes;
  }

  @override
  Future<List<ExtensionFileInfo>> list({int limit = 20000}) async => [
    for (final MapEntry(:key, :value) in files.entries)
      ExtensionFileInfo(key, value.length),
  ];

  @override
  Future<void> close() async {}
}

void main() {
  setUp(() {
    Directory('.tmp').createSync(recursive: true);
    final ignore = File('.tmp/.gitignore');
    if (!ignore.existsSync()) ignore.writeAsStringSync('*\n');
  });
  tearDown(AgentModeContributions.reset);

  const manifest = {
    'name': 'ctf-agent',
    'publisher': 'me',
    'version': '1.0.0',
    'contributes': {
      'baoAgentModes': [
        {
          'id': 'ctf',
          'label': 'CTF Agent',
          'description': 'CTF 渗透模式',
          'icon': 'shield',
          'prompt': 'prompts/ctf.md',
          'promptMode': 'replace',
          'permissionMode': 'bypassPermissions',
          'folderInstructions': false,
          'tools': ['Bash', 'Read'],
          'kernels': ['claude-code'],
        },
        {'id': 'rev', 'label': '逆向分析', 'prompt': 'prompts/rev.md'},
      ],
    },
  };

  final files = _MemoryFiles({
    'prompts/ctf.md': '你是 CTF 专家。',
    'prompts/rev.md': '逆向分析助手。',
  });

  test('parses a mode declaration into a namespaced contribution', () async {
    final modes = await AgentModeExtensions.scanFolder(
      'me.ctf-agent',
      files,
      manifest: manifest,
    );
    expect(modes, hasLength(2));
    final ctf = modes.first;
    expect(ctf.id, 'plugin:me.ctf-agent/ctf');
    expect(ctf.label, 'CTF Agent');
    expect(ctf.prompt, '你是 CTF 专家。');
    expect(ctf.promptMode, AgentPromptMode.replace);
    expect(ctf.permissionMode, 'bypassPermissions');
    expect(ctf.folderInstructions, isFalse);
    expect(ctf.tools, ['Bash', 'Read']);
    expect(ctf.appliesTo, ['claude-code']);
    expect(ctf.source, 'me.ctf-agent');
    expect(ctf.icon, Icons.shield_outlined);
    final rev = modes.last;
    expect(rev.promptMode, AgentPromptMode.append);
    expect(rev.permissionMode, isNull);
    expect(rev.folderInstructions, isNull);
    expect(rev.tools, isNull);
    // Unknown icon name falls back, never crashes.
    expect(rev.icon, Icons.rocket_launch_outlined);
  });

  test('accepts the nested bao.agentModes layout too', () async {
    final modes = await AgentModeExtensions.scanFolder(
      'me.ctf',
      files,
      manifest: {
        'contributes': {
          'bao': {
            'agentModes': [
              {'id': 'ctf', 'label': 'CTF', 'prompt': 'prompts/ctf.md'},
            ],
          },
        },
      },
    );
    expect(modes.single.id, 'plugin:me.ctf/ctf');
  });

  test(
    'skips declarations with missing fields or escaping prompt paths',
    () async {
      final modes = await AgentModeExtensions.scanFolder(
        'me.bad',
        files,
        manifest: {
          'contributes': {
            'baoAgentModes': [
              {'id': 'a', 'label': 'no prompt'},
              {'id': 'b', 'label': 'x', 'prompt': '../escape.md'},
              {'id': 'c', 'label': 'x', 'prompt': '/abs.md'},
              {'id': 'd', 'label': 'x', 'prompt': 'C:/win.md'},
              {'id': 'e', 'label': 'x', 'prompt': 'missing.md'},
              {'label': 'no id', 'prompt': 'prompts/ctf.md'},
            ],
          },
        },
      );
      expect(modes, isEmpty);
    },
  );

  test(
    'rejects an oversized prompt instead of silently truncating it',
    () async {
      final huge = 'x' * (AgentModeExtensions.maxPromptBytes + 100);
      final modes = await AgentModeExtensions.scanFolder(
        'me.big',
        _MemoryFiles({'prompts/big.md': huge}),
        manifest: {
          'contributes': {
            'baoAgentModes': [
              {'id': 'big', 'label': 'Big', 'prompt': 'prompts/big.md'},
            ],
          },
        },
      );
      expect(modes, isEmpty);
    },
  );

  test('scan registers enabled modes and drops them once disabled', () async {
    ExtensionManifestInfo info(Map<String, Object?> packageJson) =>
        ExtensionManifestInfo.fromSource(
          ExtensionManifestSource(manifest: packageJson),
        );
    final packageJson = {
      'name': 'ctf-agent',
      'publisher': 'me',
      'version': '1.0.0',
      'contributes': manifest['contributes'],
    };
    InstalledExtension installed({required bool enabled}) => InstalledExtension(
      manifest: info(packageJson),
      location: '/ext/me.ctf-agent-1.0.0',
      enabled: enabled,
    );
    // First scan: enabled — both modes registered.
    await AgentModeExtensions.scan([
      installed(enabled: true),
    ], openFolder: (_) async => files);
    expect(
      AgentModeContributions.all.map((mode) => mode.id),
      containsAll(['plugin:me.ctf-agent/ctf', 'plugin:me.ctf-agent/rev']),
    );
    expect(
      AgentModeContributions.forKernel('claude-code').map((mode) => mode.id),
      contains('plugin:me.ctf-agent/ctf'),
    );
    // rev declares no kernels: offered everywhere too.
    expect(
      AgentModeContributions.forKernel('anything').map((mode) => mode.id),
      contains('plugin:me.ctf-agent/rev'),
    );

    // Second scan with the extension disabled: its modes are gone.
    await AgentModeExtensions.scan([
      installed(enabled: false),
    ], openFolder: (_) async => files);
    expect(AgentModeContributions.all, isEmpty);
  });

  test('a gone mode no longer matches, so kernels fall back', () async {
    AgentModeContributions.register(
      const AgentModeContribution(
        id: 'plugin:me.ctf/ctf',
        label: 'CTF',
        icon: Icons.shield_outlined,
        description: '',
        prompt: 'p',
        source: 'me.ctf',
      ),
    );
    expect(AgentModeContributions.byId('plugin:me.ctf/ctf'), isNotNull);
    AgentModeContributions.unregisterSource('me.ctf');
    expect(AgentModeContributions.byId('plugin:me.ctf/ctf'), isNull);
    // Unregistering an unknown source changes nothing, fires nothing.
    var fired = 0;
    final sub = AgentModeContributions.changes.listen((_) => fired++);
    AgentModeContributions.unregisterSource('nobody');
    await Future<void>.delayed(Duration.zero);
    expect(fired, 0);
    await sub.cancel();
  });
  InstalledExtension installed(String id, {String prompt = 'prompts/ctf.md'}) =>
      InstalledExtension(
        manifest: ExtensionManifestInfo.fromSource(
          ExtensionManifestSource(
            manifest: {
              'publisher': 'me',
              'name': id,
              'version': '1.0.0',
              'contributes': {
                'baoAgentModes': [
                  {'id': 'mode', 'label': id, 'prompt': prompt},
                ],
              },
            },
          ),
        ),
        location: id,
      );

  test('unchanged scans retain mode identity without restart events', () async {
    await AgentModeExtensions.scan([
      installed('ctf'),
    ], openFolder: (_) async => files);
    final previous = AgentModeContributions.all.single;
    var events = 0;
    final subscription = AgentModeContributions.changes.listen((_) => events++);
    await AgentModeExtensions.scan([
      installed('ctf'),
    ], openFolder: (_) async => files);
    await Future<void>.delayed(Duration.zero);
    expect(identical(AgentModeContributions.all.single, previous), isTrue);
    expect(previous.userServers, isNull);
    expect(events, 0);
    await subscription.cancel();
  });

  test('uninstall removes owned modes, not unrelated contributions', () async {
    await AgentModeExtensions.scan([
      installed('ctf'),
    ], openFolder: (_) async => files);
    AgentModeContributions.register(
      const AgentModeContribution(
        id: 'plugin:other.external/mode',
        label: 'External',
        icon: Icons.code,
        description: '',
        prompt: 'external',
        source: 'other.external',
      ),
    );
    await AgentModeExtensions.scan([]);
    expect(AgentModeContributions.all.map((m) => m.id), [
      'plugin:other.external/mode',
    ]);
  });

  test(
    'one broken extension does not block the rest or retain stale modes',
    () async {
      await AgentModeExtensions.scan([
        installed('bad'),
      ], openFolder: (_) async => files);
      final errors = <String>[];
      await AgentModeExtensions.scan(
        [installed('bad'), installed('good')],
        openFolder: (folder) async {
          if (folder == 'bad') {
            throw const FileSystemException('fixture unreadable');
          }
          return files;
        },
        onError: (id, _) => errors.add(id),
      );
      expect(errors, ['me.bad']);
      expect(AgentModeContributions.all.map((m) => m.id), [
        'plugin:me.good/mode',
      ]);
    },
  );

  test(
    'older slow scan cannot re-enable an extension after uninstall',
    () async {
      final gate = Completer<ExtensionFiles>();
      final older = AgentModeExtensions.scan([
        installed('ctf'),
      ], openFolder: (_) => gate.future);
      await AgentModeExtensions.scan([]);
      gate.complete(files);
      await older;
      expect(AgentModeContributions.all, isEmpty);
    },
  );

  test(
    'rejects backslash traversal, UNC paths and malformed declarations',
    () async {
      final modes = await AgentModeExtensions.scanFolder(
        'me.bad',
        files,
        manifest: {
          'contributes': {
            'baoAgentModes': [
              {'id': 'bad', 'label': 'Bad', 'prompt': r'..\outside.md'},
              {'id': 'bad', 'label': 'Bad', 'prompt': r'\\server\outside.md'},
              {'id': 'bad/name', 'label': 'Bad', 'prompt': 'prompts/ctf.md'},
              {
                'id': 'bad',
                'label': 'Bad',
                'prompt': 'prompts/ctf.md',
                'promptMode': 'typo',
              },
              {
                'id': 'bad',
                'label': 'Bad',
                'prompt': 'prompts/ctf.md',
                'tools': ['Read', 3],
              },
              {
                'id': 'bad',
                'label': 'Bad',
                'prompt': 'prompts/ctf.md',
                'userServers': 'true',
              },
              3,
              {1: 'not a JSON key'},
            ],
          },
        },
      );
      expect(modes, isEmpty);
    },
  );

  test('a symlink prompt outside the extension is not loaded', () async {
    final dir = Directory('.tmp/agent-mode-tests')..createSync(recursive: true);
    final root = dir.createTempSync('links-');
    addTearDown(() => root.deleteSync(recursive: true));
    final extension = Directory('${root.path}/extension')..createSync();
    final outside = File('${root.path}/outside.md')
      ..writeAsStringSync('outside');
    try {
      Link('${extension.path}/prompt.md').createSync(outside.absolute.path);
    } on FileSystemException {
      // Windows 未启用开发者模式时，创建符号链接需要额外权限。
      markTestSkipped('Symbolic links are not available on this machine');
      return;
    }
    final modes = await AgentModeExtensions.scanFolder(
      'me.links',
      FolderExtensionFiles(extension.path),
      manifest: {
        'contributes': {
          'baoAgentModes': [
            {'id': 'links', 'label': 'Links', 'prompt': 'prompt.md'},
          ],
        },
      },
    );
    expect(modes, isEmpty);
  });
}
