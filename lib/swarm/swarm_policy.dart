import '../kernel/kernel_types.dart' show KernelOption;
import 'swarm_texts.dart';

/// What of a swarm the plugins catalog says (its entry's `feature`), so that
/// it changes without a new app: the texts, and what workers may have. The
/// app's own where the catalog has none, or one for another engine.
class SwarmPolicy {
  const SwarmPolicy({
    this.workerTools = _tools,
    this.coordinator = SwarmTexts.coordinator,
    this.worker = SwarmTexts.worker,
  });

  /// [feature] over the app's own, what is missing or not as it should be
  /// left as the app has it.
  factory SwarmPolicy.of(Map<String, Object?>? feature) {
    const own = SwarmPolicy();
    if (feature == null || feature['api'] != api) return own;
    List<String>? words(String key) => switch (feature[key]) {
      final List<Object?> list
          when list.isNotEmpty && list.every((item) => item is String) =>
        list.cast<String>(),
      _ => null,
    };
    String? text(String key) => words(key)?.join('\n');
    return SwarmPolicy(
      workerTools:
          words('workerTools')
              ?.where((tool) => tool != 'Agent' && tool != 'Task')
              .toList() ??
          own.workerTools,
      coordinator: text('coordinator') ?? own.coordinator,
      worker: text('worker') ?? own.worker,
    );
  }

  /// The engine the texts are for: raised when what they tell of changes.
  static const api = 5;

  /// Helpers stay in the swarm via `add`. Exclude the standalone agent
  /// tool and its previous name even for a custom catalog.
  final List<String> workerTools;

  /// The `/swarm` skill's text, and a worker's system prompt
  /// ([SwarmTexts.workerFor]).
  final String coordinator, worker;

  // A common SDK lookup runs find over the home directory and trips macOS
  // privacy dialogs for unrelated libraries. Catch that specific pattern,
  // leaving searches of a project or a named subdirectory alone.
  static final _homeSearch = RegExp(
    r'(?:^|[;&|\n(])\s*(?:/usr/bin/)?find(?=\s)[^;&|\n]*?\s'
    r'(?:"?\$(?:HOME|\{HOME\})"?|~|"?/Users/[^/"\s]+"?)/?(?=\s|[;&|)]|$)',
  );

  static String? refuseHomeScan(String command) =>
      _homeSearch.hasMatch(command) ? SwarmTexts.searchScope : null;

  static const _tools = [
    'Bash',
    'Read',
    'Edit',
    'Write',
    'NotebookEdit',
    'Glob',
    'Grep',
    'WebFetch',
    'WebSearch',
    'TodoWrite',
    'ToolSearch',
    'Skill',
  ];

  /// The one of [options] that [name] means: its id, its label, or its id
  /// without who serves it (`opencode/big-pickle`).
  static KernelOption? named(String name, List<KernelOption> options) {
    final wanted = name.toLowerCase();
    return options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        options.where((o) => o.label.toLowerCase() == wanted).firstOrNull ??
        options
            .where((o) => o.id.toLowerCase().endsWith('/$wanted'))
            .firstOrNull;
  }
}
