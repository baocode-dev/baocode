import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/plugins/plugin_model_ref.dart';
import '../models/magpie.dart';
import '../models/model_provider.dart' show parseModelRef;
import 'swarm_texts.dart';

/// What of a swarm the plugins catalog says (its entry's `feature`), so that
/// it changes without a new app: the texts, and what workers may have. The
/// app's own where the catalog has none, or one for another engine.
class SwarmPolicy {
  const SwarmPolicy({
    this.maxLiveWorkers = 8,
    this.workerTools = _tools,
    this.denyModels = _notForWorkers,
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
      maxLiveWorkers: switch (feature['maxLiveWorkers']) {
        final int most when most > 0 => most,
        _ => own.maxLiveWorkers,
      },
      workerTools: words('workerTools') ?? own.workerTools,
      denyModels: words('denyModels') ?? own.denyModels,
      coordinator: text('coordinator') ?? own.coordinator,
      worker: text('worker') ?? own.worker,
    );
  }

  /// The engine the texts are for: raised when what they tell of changes.
  static const api = 1;

  /// How many workers may be alive at once.
  final int maxLiveWorkers;

  /// The built-in tools a worker has: none to start agents of its own with,
  /// nor `Skill`, whose list of all the user has is read at every step (a
  /// brief names the file of one it is to follow).
  final List<String> workerTools;

  /// Words the models not for workers have in their names.
  final List<String> denyModels;

  /// The `/swarm` skill's text, and a worker's system prompt
  /// ([SwarmTexts.workerFor]).
  final String coordinator, worker;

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
  ];

  static const _notForWorkers = ['opus', 'gpt', 'neon', 'carbon'];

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

  /// Why [option] is not a worker's to be on; null where it is. One that is
  /// but a name for another (`haiku`, set to it) is as good as that; a
  /// routing group, as the models it picks from, [groups] (see
  /// [Magpie.groupsOf]): their own names may say nothing of them.
  String? refuses(KernelOption option, Map<String, List<String>> groups) {
    final KernelOption(:id, :label, :standsFor) = option;
    final named =
        parsePluginModelRef(id)?.modelId ?? parseModelRef(id)?.model ?? id;
    if (_denies('$id $label ${standsFor ?? ''}') case final word?) {
      return _denied(label, word);
    }
    if (named == pluginDefaultModelId) {
      return '$label does not say which model it is: not for workers.';
    }
    final model = standsFor ?? named;
    if (!Magpie.isGroup(model)) return null;
    if (_inside(model, groups, {}) case final why?) {
      return '$label is not for workers: $why.';
    }
    return null;
  }

  /// Why a model of this [name], whether there is one or not, is not a
  /// worker's to be on; null where nothing in it says so.
  String? refusesName(String name) => switch (_denies(name)) {
    final word? => _denied(name, word),
    null => null,
  };

  static String _denied(String model, String word) =>
      '$model is not for workers ("$word" models are not).';

  String? _denies(String name) {
    final lower = name.toLowerCase();
    return denyModels
        .where((word) => lower.contains(word.toLowerCase()))
        .firstOrNull;
  }

  /// What is wrong inside [group], and the groups in it; null for nothing.
  String? _inside(
    String group,
    Map<String, List<String>> groups,
    Set<String> seen,
  ) {
    // One found by magpie for a model is named for it.
    if (!group.startsWith('group/') || !seen.add(group)) return null;
    final members = groups[group.substring('group/'.length)];
    if (members == null) return 'what is in $group is not known';
    for (final member in members) {
      if (_denies(member) != null) return 'it may use $member';
      if (_inside(member, groups, seen) case final why?) return why;
    }
    return null;
  }
}
