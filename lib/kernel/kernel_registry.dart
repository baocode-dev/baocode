import 'dart:collection';

import 'package:flutter/material.dart';

import 'agent_kernel.dart';
import 'claude_code/claude_code_kernel.dart';
import '../remote/remote_claude.dart';

/// The kernels the user can pick from. Another kernel is an adapter and a
/// line here.
abstract final class KernelRegistry {
  static final KernelDescriptor claudeCode = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: 'Anthropic’s coding agent',
    create: (context) => ClaudeCodeKernel(
      claudeCode,
      context,
      // On the project's host: this machine, or a remote one's.
      start: startClaude,
      readHistory: readClaudeHistory,
      readHistoryPage: readClaudeHistoryPage,
      readHistoryUntil: (session, {required turns, before, required until}) =>
          readClaudeHistoryPage(
            session,
            turns: turns,
            before: before,
            until: until,
          ),
      searchEarlierHistory: searchClaudeEarlierHistory,
      readGoal: readClaudeGoal,
      forkSession: forkClaudeSession,
      usageOffBy: () => claudeUsageOffByAt(context.cwd),
      rejectTooOld: rejectTooOldClaude,
    ),
    catalog: const ClaudeCatalog(),
  );

  static List<KernelDescriptor> _builtins = [claudeCode];
  static final List<KernelDescriptor> _plugins = [];
  static final Set<String> _disabledIds = {};
  static final List<KernelDescriptor> _all = [claudeCode];
  static final List<KernelDescriptor> _allView = UnmodifiableListView(_all);
  static final ValueNotifier<int> _changes = ValueNotifier(0);

  /// Live unmodifiable view of available kernels. Plugin kernels enjoy full
  /// parity with fallback built-ins: a plugin with the same `id` directly
  /// replaces any fallback entry in-place, and any id in [disabledIds] is
  /// hidden regardless of source. Because the backing list is updated in place,
  /// holders such as [Workspace] and [ChatSession] see changes without
  /// recreating their lists.
  static List<KernelDescriptor> get all => _allView;

  /// Fallback built-in (or test-injected via [use]) kernels only.
  static List<KernelDescriptor> get builtins => List.unmodifiable(_builtins);

  /// Dynamically registered plugin kernels only.
  static List<KernelDescriptor> get plugins => List.unmodifiable(_plugins);

  /// Kernel ids explicitly disabled by user configuration (e.g.
  /// `plugins.disabled`), hiding both plugin and fallback entries.
  static Set<String> get disabledIds => Set.unmodifiable(_disabledIds);

  /// Notifies listeners whenever the available kernels change.
  static Listenable get changes => _changes;

  /// Finds a registered kernel by [id], or null if none matches.
  static KernelDescriptor? find(String id) {
    for (final descriptor in _all) {
      if (descriptor.id == id) return descriptor;
    }
    return null;
  }

  /// Replaces the fallback built-in kernels on offer, e.g. with mock ones
  /// under test, and clears any previously registered plugin kernels and
  /// disabled ids.
  static void use(List<KernelDescriptor> kernels) {
    _builtins = [...kernels];
    _plugins.clear();
    _disabledIds.clear();
    _rebuild();
  }

  /// Restores the default fallback kernel list and clears plugin kernels and
  /// disabled ids.
  static void reset() {
    _builtins = [claudeCode];
    _plugins.clear();
    _disabledIds.clear();
    _rebuild();
  }

  /// Updates the set of disabled kernel ids (hiding matching plugins and
  /// fallback built-ins equally).
  static void setDisabledIds(Iterable<String> ids) {
    final next = {
      for (final id in ids)
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (next.length == _disabledIds.length && _disabledIds.containsAll(next)) {
      return;
    }
    _disabledIds
      ..clear()
      ..addAll(next);
    _rebuild();
  }

  /// Replaces all dynamically registered plugin kernels with [descriptors].
  /// Plugins have zero built-in privilege restriction: any plugin may register
  /// or override any `kernelId` (including `'claude-code'`). When duplicate
  /// ids appear in [descriptors], the later descriptor wins.
  static void setPlugins(
    Iterable<KernelDescriptor> descriptors, {
    Iterable<String>? disabledIds,
  }) {
    final byId = <String, KernelDescriptor>{};
    for (final descriptor in descriptors) {
      byId[descriptor.id] = descriptor;
    }
    _plugins
      ..clear()
      ..addAll(byId.values);
    if (disabledIds != null) {
      _disabledIds
        ..clear()
        ..addAll(
          disabledIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
        );
    }
    _rebuild();
  }

  /// Registers or replaces a single plugin kernel descriptor by
  /// [descriptor.id], including overriding any same-id fallback built-in.
  static bool registerPlugin(KernelDescriptor descriptor) {
    final index = _plugins.indexWhere((k) => k.id == descriptor.id);
    if (index >= 0) {
      _plugins[index] = descriptor;
    } else {
      _plugins.add(descriptor);
    }
    _rebuild();
    return true;
  }

  /// Unregisters the plugin kernel with [id]. Returns whether one was removed.
  static bool unregisterPlugin(String id) {
    final before = _plugins.length;
    _plugins.removeWhere((k) => k.id == id);
    if (_plugins.length == before) return false;
    _rebuild();
    return true;
  }

  /// Removes all dynamically registered plugin kernels.
  static void clearPlugins({bool clearDisabled = false}) {
    final hadPlugins = _plugins.isNotEmpty;
    final hadDisabled = clearDisabled && _disabledIds.isNotEmpty;
    if (!hadPlugins && !hadDisabled) return;
    _plugins.clear();
    if (clearDisabled) {
      _disabledIds.clear();
    }
    _rebuild();
  }

  static void _rebuild() {
    final pluginById = <String, KernelDescriptor>{
      for (final plugin in _plugins)
        if (!_disabledIds.contains(plugin.id)) plugin.id: plugin,
    };
    final emitted = <String>{};
    _all.clear();
    for (final builtin in _builtins) {
      if (_disabledIds.contains(builtin.id)) continue;
      final pluginOverride = pluginById[builtin.id];
      if (pluginOverride != null) {
        _all.add(pluginOverride);
        emitted.add(builtin.id);
      } else {
        _all.add(builtin);
        emitted.add(builtin.id);
      }
    }
    for (final plugin in _plugins) {
      if (_disabledIds.contains(plugin.id)) continue;
      if (emitted.add(plugin.id)) {
        _all.add(plugin);
      }
    }
    _changes.value++;
  }
}
