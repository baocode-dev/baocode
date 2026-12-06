// 模式插件只提供声明和提示词资源，不执行扩展代码。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../kernel/agent_mode_contributions.dart';
import 'gallery/extension_management_backend.dart';
import 'vsix/agent_mode_manifest.dart';
import 'vsix/extension_files.dart';

/// 将完整的已安装扩展快照同步到模式注册表。
abstract final class AgentModeExtensions {
  static const maxPromptBytes = 256 * 1024;
  static final Set<String> _ownedIds = {};
  static int _generation = 0;

  /// 只清理本加载器注册的条目；卸载后的扩展不再出现在 [installed] 中，
  /// 因此必须用上次拥有的 ID，而不能用本次扫描的来源集合清理。
  /// 单个坏包只影响自身；并发扫描只允许最新一次发布结果。
  static Future<List<AgentModeContribution>> scan(
    List<InstalledExtension> installed, {
    Future<ExtensionFiles> Function(String folder)? openFolder,
    void Function(String extensionId, Object error)? onError,
  }) async {
    final generation = ++_generation;
    final wanted = <String, AgentModeContribution>{};
    for (final extension in installed) {
      if (!extension.enabled) continue;
      ExtensionFiles? files;
      try {
        if (agentModeDeclarations(extension.manifest.manifest).isEmpty) {
          continue;
        }
        files = await (openFolder ?? _defaultOpen)(extension.location);
        for (final mode in await scanFolder(
          extension.key,
          files,
          manifest: extension.manifest.manifest,
          onError: (error) => onError?.call(extension.id, error),
        )) {
          wanted.putIfAbsent(mode.id, () => mode);
        }
      } on Object catch (error) {
        onError?.call(extension.id, error);
      } finally {
        try {
          await files?.close();
        } on Object catch (error) {
          onError?.call(extension.id, error);
        }
      }
    }
    if (generation == _generation) {
      for (final id in _ownedIds.difference(wanted.keys.toSet())) {
        AgentModeContributions.unregister(id);
      }
      for (final mode in wanted.values) {
        AgentModeContributions.register(mode);
      }
      _ownedIds
        ..clear()
        ..addAll(wanted.keys);
    }
    return wanted.values.toList();
  }

  /// 预览或测试一个包，不修改注册表，文件生命周期仍由调用方管理。
  static Future<List<AgentModeContribution>> scanFolder(
    String id,
    ExtensionFiles files, {
    required Map<String, Object?> manifest,
    void Function(Object error)? onError,
  }) async {
    final out = <String, AgentModeContribution>{};
    for (final entry in agentModeDeclarations(manifest)) {
      try {
        final mode = await _modeOf(id.toLowerCase(), entry, files);
        if (mode != null) out.putIfAbsent(mode.id, () => mode);
      } on Object catch (error) {
        onError?.call(error);
      }
    }
    return out.values.toList();
  }

  static Future<AgentModeContribution?> _modeOf(
    String extensionId,
    Map<String, Object?> declaration,
    ExtensionFiles files,
  ) async {
    final promptPath = agentModePromptPath(declaration['prompt']! as String)!;
    if (files is FolderExtensionFiles) {
      // 字符串路径合法仍可能经符号链接离开扩展目录；以实际目标再检查一次。
      final root = await Directory(files.location).resolveSymbolicLinks();
      final target = await File(p.join(root, promptPath))
          .resolveSymbolicLinks();
      if (!p.isWithin(root, target)) return null;
    }
    // 多读一字节来检测超长，而不是静默截断提示词或半个 UTF-8 字符。
    final bytes = await files.read(promptPath, maxBytes: maxPromptBytes + 1);
    if (bytes == null || bytes.length > maxPromptBytes) return null;
    final prompt = utf8.decode(bytes).trim();
    if (prompt.isEmpty) return null;
    return AgentModeContribution(
      id: 'plugin:$extensionId/${declaration['id']}',
      label: (declaration['label']! as String).trim(),
      icon: iconForAgentMode(declaration['icon'] as String?),
      description: declaration['description'] as String? ?? '',
      prompt: prompt,
      promptMode: declaration['promptMode'] == 'replace'
          ? AgentPromptMode.replace
          : AgentPromptMode.append,
      source: extensionId,
      permissionMode: declaration['permissionMode'] as String?,
      tools: (declaration['tools'] as List?)?.cast<String>(),
      userServers: declaration['userServers'] as bool?,
      folderInstructions: declaration['folderInstructions'] as bool?,
      appliesTo: (declaration['kernels'] as List?)?.cast<String>() ?? const [],
    );
  }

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
