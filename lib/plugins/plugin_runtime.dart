// Global plugin host runtime mounted at app startup: discovers plugins under
// DataDirectory.current.pluginsDir with zero overhead when none are enabled,
// lazily boots the single resident Bun host when enabled plugins exist, and
// synchronizes registered kernels and model bridges into BaoCode.
// None of it runs on the web.

import '../settings/user_settings.dart';
import 'plugin_runtime_stub.dart'
    if (dart.library.io) 'plugin_runtime_io.dart'
    as platform;

export 'plugin_models.dart';
export 'plugin_runtime_stub.dart'
    if (dart.library.io) 'plugin_runtime_io.dart'
    show PluginRuntime;

/// Starts the global plugin runtime asynchronously without blocking the first
/// frame. When zero plugins are enabled in `DataDirectory.current.pluginsDir`,
/// Bun is never resolved, downloaded, or spawned.
void startPluginRuntime({UserSettings? settings}) =>
    platform.startPluginRuntime(settings: settings);

/// Reloads the global plugin host (rescanning plugins and restarting Bun if
/// enabled plugins exist).
Future<void> reloadPluginHost() => platform.reloadPluginHost();

/// Stops the global plugin host and releases all plugin resources on app exit.
Future<void> stopPluginHost() => platform.stopPluginHost();
