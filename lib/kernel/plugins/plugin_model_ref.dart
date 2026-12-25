/// Helpers for encoding and parsing plugin-routed model refs inside
/// `ClaudeCodeKernel` (`@plugin:<pluginId>/<modelId>`) and their corresponding
/// option group ids (`plugin:<pluginId>`).
library;

/// Prefix of model option ids routed to a local agent plugin.
const pluginModelPrefix = '@plugin:';

/// Placeholder model id representing a plugin's default model before specific
/// models are loaded or when the user has not chosen one.
const pluginDefaultModelId = 'default';

const _pluginGroupPrefix = 'plugin:';

/// Builds a model ref selecting [modelId] on [pluginId].
String pluginModelRef(
  String pluginId, [
  String modelId = pluginDefaultModelId,
]) => '$pluginModelPrefix$pluginId/$modelId';

/// Parses [ref] when it is a [pluginModelRef], returning null otherwise.
///
/// Model ids may themselves contain `/` (e.g. `provider/model`).
({String pluginId, String modelId})? parsePluginModelRef(String? ref) {
  if (ref == null || !ref.startsWith(pluginModelPrefix)) return null;
  final rest = ref.substring(pluginModelPrefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0 || slash == rest.length - 1) return null;
  return (
    pluginId: rest.substring(0, slash),
    modelId: rest.substring(slash + 1),
  );
}

/// Builds the option group id for [pluginId].
String pluginGroupId(String pluginId) => '$_pluginGroupPrefix$pluginId';

/// Returns the plugin id encoded by [groupId], or null when it is not a plugin
/// option group id.
String? parsePluginGroupId(String? groupId) {
  if (groupId == null || !groupId.startsWith(_pluginGroupPrefix)) return null;
  final id = groupId.substring(_pluginGroupPrefix.length);
  return id.isEmpty ? null : id;
}
