// The agent modes an extension contributes: parsing its package.json's
// `contributes.baoAgentModes`, resolving prompt files within the
// extension (never outside), syncing the registry with what is installed
// and enabled — and the kernel falling back to Agent once a mode is gone.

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
        {
          'id': 'rev',
          'label': '逆向分析',
          'prompt': 'prompts/rev.md',
        },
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

  test('skips declarations with missing fields or escaping prompt paths',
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
  });

  test('truncates an oversized prompt instead of failing', () async {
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
    expect(modes.single.prompt.length, AgentModeExtensions.maxPromptBytes);
  });

  test('scan registers enabled modes and drops them once disabled',
      () async {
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
    InstalledExtension installed({required bool enabled}) =>
        InstalledExtension(
          manifest: info(packageJson),
          location: '/ext/me.ctf-agent-1.0.0',
          enabled: enabled,
        );
    // First scan: enabled — both modes registered.
    await AgentModeExtensions.scan(
      [installed(enabled: true)],
      openFolder: (_) async => files,
    );
    expect(
      AgentModeContributions.all.map((mode) => mode.id),
      containsAll(['plugin:me.ctf-agent/ctf', 'plugin:me.ctf-agent/rev']),
    );
    expect(
      AgentModeContributions.forKernel('claude-code')
          .map((mode) => mode.id),
      contains('plugin:me.ctf-agent/ctf'),
    );
    // rev declares no kernels: offered everywhere too.
    expect(
      AgentModeContributions.forKernel('anything').map((mode) => mode.id),
      contains('plugin:me.ctf-agent/rev'),
    );

    // Second scan with the extension disabled: its modes are gone.
    await AgentModeExtensions.scan(
      [installed(enabled: false)],
      openFolder: (_) async => files,
    );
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
}
