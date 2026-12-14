import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'kernel_types.dart';

/// What an agent mode contributed from outside the kernel itself adds to
/// the mode picker: e.g. an installed plugin's "CTF Agent" beside the
/// built-in Agent / Ask / Plan. A contribution is declarative — it carries
/// a prompt and launch adjustments, never code; the kernel applies it when
/// its process starts (see claude_code_kernel.dart).
class AgentModeContribution {
  const AgentModeContribution({
    required this.id,
    required this.label,
    required this.icon,
    required this.description,
    required this.prompt,
    this.promptMode = AgentPromptMode.append,
    this.source = '',
    this.permissionMode,
    this.tools,
    this.userServers,
    this.folderInstructions,
    this.appliesTo = const [],
  });

  /// Its picker id, namespaced by the contributor (`plugin:x.y/mode`): it
  /// never collides with the kernel's own modes, and once the contributor
  /// is gone it stops matching — the pick falls back to Agent on its own.
  final String id;
  final String label;
  final IconData icon;
  final String description;

  /// The system prompt the mode injects, already read from wherever the
  /// contributor keeps it (a plugin's markdown file).
  final String prompt;

  /// Whether [prompt] is added after the agent's own system prompt, or is
  /// all of it (the mode's agent does not code, or deliberately works
  /// without the built-in prompt).
  final AgentPromptMode promptMode;

  /// What it came from (the plugin's id), shown so a user can tell a
  /// mode apart from the kernel's own.
  final String source;

  /// Legacy manifest metadata, not an authorization grant. Kernels keep
  /// the user's permission choice; selecting a contribution must not
  /// silently change approvals or leak them into a native mode.
  final String? permissionMode;

  /// The only built-in tools it has, as KernelWorkspace.tools; all when
  /// null. Paired with [userServers] as there.
  final List<String>? tools;

  /// 未声明时继承工作区设置，不把一次模式选择变成全局 MCP 开关。
  final bool? userServers;

  /// Whether CLAUDE.md from additional workspace directories is loaded;
  /// the workspace's rule where null. This does not disable the working
  /// directory's CLAUDE.md, user instructions, or persisted memory.
  final bool? folderInstructions;

  /// The kernel ids it is offered on (`claude-code`); on all when empty.
  final List<String> appliesTo;

  KernelOption get option => KernelOption(id, label, icon, description);
}

enum AgentPromptMode { append, replace }

/// The runtime registry of contributed agent modes. Kernels read it when
/// their mode options build; contributors (the extensions layer) register
/// and unregister as plugins come and go — no kernel changes needed, and
/// none of it exists while nothing is registered.
abstract final class AgentModeContributions {
  static final Map<String, AgentModeContribution> _modes = {};
  static final StreamController<void> _changes =
      StreamController<void>.broadcast();

  /// Fires whenever the set of contributed modes changes, so an open
  /// kernel can offer the new pick (or drop a gone one).
  static Stream<void> get changes => _changes.stream;

  /// Every registered mode, in registration order.
  static List<AgentModeContribution> get all =>
      List.unmodifiable(_modes.values);

  /// Those offered on [kernelId]: the unspecific ones, and the ones
  /// naming it.
  static List<AgentModeContribution> forKernel(String kernelId) => [
    for (final mode in _modes.values)
      if (mode.appliesTo.isEmpty || mode.appliesTo.contains(kernelId)) mode,
  ];

  static AgentModeContribution? byId(String id) => _modes[id];

  /// Registers [mode]; an id already taken is replaced (a plugin update).
  static void register(AgentModeContribution mode) {
    final previous = _modes[mode.id];
    // 重扫未变更的包不更新实例：内核以启动快照判断是否要换进程。
    if (previous != null &&
        previous.label == mode.label &&
        previous.icon == mode.icon &&
        previous.description == mode.description &&
        previous.prompt == mode.prompt &&
        previous.promptMode == mode.promptMode &&
        previous.source == mode.source &&
        previous.permissionMode == mode.permissionMode &&
        previous.userServers == mode.userServers &&
        previous.folderInstructions == mode.folderInstructions &&
        listEquals(previous.tools, mode.tools) &&
        listEquals(previous.appliesTo, mode.appliesTo)) {
      return;
    }
    _modes[mode.id] = mode;
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Removes the mode [id]; a pick of it in a kernel's settings stops
  /// matching, so kernels built later fall back to their default.
  static void unregister(String id) {
    if (_modes.remove(id) == null) return;
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Everything of [source] (a plugin being disabled or uninstalled).
  static void unregisterSource(String source) {
    var changed = false;
    for (final id in _modes.keys.toList()) {
      if (_modes[id]?.source == source) {
        _modes.remove(id);
        changed = true;
      }
    }
    if (changed && !_changes.isClosed) _changes.add(null);
  }

  /// Drops every mode: tests, or the app shutting down.
  static void reset() {
    if (_modes.isEmpty) return;
    _modes.clear();
    if (!_changes.isClosed) _changes.add(null);
  }
}
