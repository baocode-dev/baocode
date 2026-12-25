import '../../models/secret_store.dart';
import '../../settings/user_settings.dart';
import '../kernel_types.dart';
import 'kernel_plugin_manager.dart';

KernelPluginManager createKernelPluginManager({
  UserSettings? settings,
  SecretStore? secrets,
  BunRuntime? bun,
  String? kernelsDir,
  String? logsDir,
  String? dataDir,
  String? hostDirOverride,
  String Function()? readLocale,
  bool autoCheckRegistry = false,
}) => _StubKernelPluginManager(bun ?? BunRuntime.instance);

class _StubKernelPluginManager extends KernelPluginManager {
  _StubKernelPluginManager(this.bun);

  @override
  final BunRuntime bun;

  @override
  List<InstalledPluginRecord> get installed => const [];

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  Future<void> initialize() async {}

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) =>
      Future.error(UnsupportedError('Plugins are only available on desktop.'));

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) =>
      Future.error(UnsupportedError('Plugins are only available on desktop.'));

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}

  @override
  Future<void> setEnabled(String id, bool enabled) async {}

  @override
  Future<void> reload(String id) async {}

  @override
  Map<String, Object?> configOf(String id) => const {};

  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}

  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: 'Plugins are only available on desktop.',
      );

  @override
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}
