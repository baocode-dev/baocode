import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';
import 'plugin_models.dart';

/// No-op web stub for the global plugin host runtime.
class PluginRuntime implements PluginController {
  PluginRuntime._();

  static final PluginRuntime instance = PluginRuntime._();

  static const disabledSettingKey = 'plugins.disabled';
  static const configSettingKey = 'plugins.config';
  static const registryUrlSettingKey = 'plugins.registryUrl';
  static const bundledPluginsEnvVar = 'BAOCODE_BUNDLED_PLUGINS_DIR';

  static String? defaultBundledPluginsDir({
    Map<String, String>? environment,
    String? executable,
    String? current,
  }) => null;

  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  @override
  Listenable get changes => _revision;

  @override
  bool get supported => false;

  bool get isStarted => false;
  bool get isRunning => false;
  bool get hasEnabledPlugins => false;

  @override
  PluginHostStatus get status => PluginHostStatus.idle;

  @override
  bool get isReloading => false;

  @override
  String? get lastError => null;

  @override
  Map<String, String> get manifestErrors => const {};

  @override
  String? get userPluginsDir => null;

  @override
  String? get bundledPluginsDir => null;

  @override
  List<ManagedPlugin> get managedPlugins => const [];

  @override
  String? get registryUrl => null;

  void start({UserSettings? settings}) {}

  Future<void> discoverOnly({UserSettings? settings}) async {}

  Future<void> initialize({UserSettings? settings}) async {}

  Future<void> reload({UserSettings? settings}) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled) async {}

  @override
  Future<void> setPluginConfigField(
    String pluginId,
    String key,
    Object? value,
  ) async {}

  @override
  Future<void> resetPluginConfig(String pluginId) async {}

  @override
  Future<ManagedPlugin> installFromDirectory(String sourcePath) async {
    throw UnsupportedError('Plugins are not supported on the web.');
  }

  @override
  Future<void> uninstallPlugin(String pluginId) async {}

  @override
  Future<void> setRegistryUrl(String? url) async {}

  Future<void> dispose() async {}
}

void startPluginRuntime({UserSettings? settings}) {}

Future<void> reloadPluginHost() async {}

Future<void> stopPluginHost() async {}
