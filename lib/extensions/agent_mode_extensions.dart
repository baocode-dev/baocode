// Agent modes contributed by installed extensions: declarative entries of
// `contributes.baoAgentModes` (also accepted under `bao.agentModes` for a
// namespaced layout) in an extension's package.json, each pointing at a
// markdown prompt file inside the extension. As with themes, no extension
// code runs — the entries are data, applied by the kernel when its
// process starts.
//
// The registry being static, the feature comes and goes with the scans:
// an extension disabled or uninstalled drops out of the mode picker, and
// a kernel whose pick is gone falls back to Agent (see
// AgentModeContributions).
//
// Example (package.json of an extension `me.ctf`):
//
//   "contributes": {
//     "baoAgentModes": [{
//       "id": "ctf",
//       "label": "CTF Agent",
//       "description": "CTF 渗透模式，独立系统提示词",
//       "icon": "shield",
//       "prompt": "prompts/ctf.md",
//       "promptMode": "append",
//       "permissionMode": "bypassPermissions",
//       "folderInstructions": false,
//       "kernels": ["claude-code"]
//     }]
//   }
//
// Its picker id becomes `plugin:me.ctf/ctf` — namespaced, so two
// extensions' modes cannot collide, and a stale pick of a removed mode
// stops matching anything.

import 'dart:convert';

import 'package:flutter/material.dart';

import '../kernel/agent_mode_contributions.dart';
import 'gallery/extension_management_backend.dart';
import 'vsix/extension_files.dart';

/// Parses and applies the agent modes of installed extensions.
///
/// One scan reads each enabled extension's manifest, resolves every
/// declared mode's prompt file (within the extension, never outside it),
/// and replaces the registry entries of those extensions — cheap enough
/// to rerun on every install/enablement change.
abstract final class AgentModeExtensions {
  /// The most bytes of a prompt file read: generous for a system prompt,
  /// small enough to keep a corrupt or hostile extension from stalling
  /// the scan.
  static const maxPromptBytes = 256 * 1024;

  /// Scans [installed] (as `ThemeExtensions.getInstalled()` lists them)
  /// and syncs the registry: modes of enabled extensions are registered,
  /// those of the rest (disabled, uninstalled, unparsable) removed.
  ///
  /// [openFolder] reads an extension's folder, injectable for tests;
  /// errors of one extension skip it without failing the scan.
  static Future<List<AgentModeContribution>> scan(
    List<InstalledExtension> installed, {
    Future<ExtensionFiles> Function(String folder)? openFolder,
  }) async {
    openFolder ??= _defaultOpen;
    final wanted = <String, AgentModeContribution>{};
    final sources = <String>{};
    for (final extension in installed) {
      // Sources are keyed even when the extension parses to no modes, so
      // a mode it had in a version since uninstalled is dropped.
      sources.add(extension.id);
      if (!extension.enabled) continue;
      final entries = _declarationsOf(extension.manifest.manifest);
      if (entries.isEmpty) continue;
      final files = await openFolder(extension.location);
      try {
        for (final entry in entries) {
          final mode = await _modeOf(extension.id, entry, files);
          if (mode != null) wanted[mode.id] = mode;
        }
      } finally {
        await files.close();
      }
    }
    _sync(wanted, sources);
    return wanted.values.toList();
  }

  /// The modes [scan] would register for one extension folder, without
  /// touching the registry: for tests and previews.
  static Future<List<AgentModeContribution>> scanFolder(
    String id,
    ExtensionFiles files, {
    required Map<String, Object?> manifest,
  }) async {
    final out = <AgentModeContribution>[];
    for (final entry in _declarationsOf(manifest)) {
      final mode = await _modeOf(id, entry, files);
      if (mode != null) out.add(mode);
    }
    return out;
  }

  /// Puts the registry in sync with [wanted] for the extensions in
  /// [sources] only: modes of extensions outside the scan (none today,
  /// but e.g. another data directory's) are left alone.
  static void _sync(
    Map<String, AgentModeContribution> wanted,
    Set<String> sources,
  ) {
    for (final mode in AgentModeContributions.all) {
      if (!wanted.containsKey(mode.id) &&
          mode.source.isNotEmpty &&
          sources.contains(mode.source)) {
        AgentModeContributions.unregister(mode.id);
      }
    }
    for (final mode in wanted.values) {
      AgentModeContributions.register(mode);
    }
  }

  /// The raw mode declarations of a manifest, from either accepted key.
  static List<Map<String, Object?>> _declarationsOf(
    Map<String, Object?> manifest,
  ) {
    final contributes = manifest['contributes'];
    if (contributes is! Map) return const [];
    final direct = contributes['baoAgentModes'];
    final nested = switch (contributes['bao']) {
      final Map<Object?, Object?> bao => bao['agentModes'],
      _ => null,
    };
    return [
      for (final raw in [?direct, ?nested])
        if (raw is List)
          for (final entry in raw)
            if (entry is Map) entry.cast<String, Object?>(),
    ];
  }

  /// One declaration as a contribution; null when it is not usable —
  /// missing fields, an unusable prompt path, or an unreadable prompt.
  static Future<AgentModeContribution?> _modeOf(
    String extensionId,
    Map<String, Object?> declaration,
    ExtensionFiles files,
  ) async {
    String? text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value.trim() : null;
    final id = text(declaration['id']);
    final label = text(declaration['label']);
    final promptPath = text(declaration['prompt']);
    if (id == null || label == null || promptPath == null) return null;
    // No path tricks: the prompt is inside the extension, `/`-separated.
    if (promptPath.split('/').contains('..') ||
        promptPath.startsWith('/') ||
        RegExp(r'^[a-zA-Z]:').hasMatch(promptPath)) {
      return null;
    }
    final bytes = await files.read(promptPath, maxBytes: maxPromptBytes);
    if (bytes == null) return null;
    final prompt = utf8.decode(bytes, allowMalformed: true).trim();
    if (prompt.isEmpty) return null;
    return AgentModeContribution(
      id: 'plugin:$extensionId/$id',
      label: label,
      icon: iconForAgentMode(text(declaration['icon'])),
      description: text(declaration['description']) ?? '',
      prompt: prompt,
      promptMode: declaration['promptMode'] == 'replace'
          ? AgentPromptMode.replace
          : AgentPromptMode.append,
      source: extensionId,
      permissionMode: text(declaration['permissionMode']),
      tools: switch (declaration['tools']) {
        final List list => [for (final tool in list) if (tool is String) tool],
        _ => null,
      },
      userServers: declaration['userServers'] == true,
      folderInstructions: declaration['folderInstructions'] is bool
          ? declaration['folderInstructions'] as bool
          : null,
      appliesTo: switch (declaration['kernels']) {
        final List list => [
          for (final kernel in list)
            if (kernel is String) kernel,
        ],
        _ => const [],
      },
    );
  }

  /// The icon a declaration names; codicon-ish names fall back to a
  /// rocket, the "not the kernel's own" marker.
  static IconData iconForAgentMode(String? name) => switch (name) {
    'shield' => Icons.shield_outlined,
    'bug' || 'debug' => Icons.bug_report_outlined,
    'terminal' => Icons.terminal_rounded,
    'search' || 'recon' => Icons.travel_explore_rounded,
    'lock' || 'crypto' => Icons.lock_outline_rounded,
    'web' || 'globe' => Icons.public_rounded,
    'flag' => Icons.flag_outlined,
    'code' => Icons.code_rounded,
    'star' => Icons.star_outline_rounded,
    _ => Icons.rocket_launch_outlined,
  };

  static Future<ExtensionFiles> _defaultOpen(String folder) async =>
      FolderExtensionFiles(folder);
}
