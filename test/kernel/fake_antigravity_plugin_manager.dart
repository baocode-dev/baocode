import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:flutter/material.dart' show ChangeNotifier, Icons, Listenable;

class _QuotaNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Minimal [KernelPluginManager] fake providing an enabled `antigravity`
/// plugin (`protocolMode: claude-stream`, `supportsRemote: true`) and optional
/// hooks for v2 RPCs in tests.
class FakeAntigravityPluginManager extends KernelPluginManager {
  FakeAntigravityPluginManager({
    List<InstalledPluginRecord>? installed,
    Map<String, List<KernelOption>> models = const {},
    this.onAuxiliaryPrompt,
    this.onForgetSession,
    this.onRestoreSwarm,
    this.onReadSwarmTranscript,
    this.onRefreshQuota,
  }) : installed = installed ?? [defaultAntigravityRecord],
       _models = Map.of(models);

  static final InstalledPluginRecord defaultAntigravityRecord =
      InstalledPluginRecord(
        id: 'antigravity',
        name: '@baocode/kernel-antigravity',
        version: '0.1.0',
        source: 'bundled:antigravity',
        enabled: true,
        installedAt: DateTime.utc(2026),
        manifest: const KernelPluginManifest(
          id: 'antigravity',
          name: '@baocode/kernel-antigravity',
          version: '0.1.0',
          label: 'Antigravity',
          description: 'Antigravity plugin',
          entry: './src/index.ts',
          apiVersion: 2,
          protocolMode: KernelPluginManifest.claudeStreamProtocolMode,
          supportsRemote: true,
          legacyKernelIds: ['antigravity-acp'],
          capabilities: {
            KernelCapability.model,
            KernelCapability.mode,
            KernelCapability.permission,
            KernelCapability.effort,
            KernelCapability.context,
            KernelCapability.usage,
            KernelCapability.swarm,
            KernelCapability.subagents,
            KernelCapability.quota,
            KernelCapability.auxiliary,
            KernelCapability.remote,
            KernelCapability.auth,
            KernelCapability.actions,
            KernelCapability.statusPanel,
            KernelCapability.claudeStream,
          },
          platforms: [],
          configSchema: [],
          hasRuntimeDependencies: false,
        ),
      );

  static const List<KernelOption> defaultModels = [
    KernelOption('gemini-3-pro', 'Gemini 3 Pro', Icons.hub_outlined, ''),
    KernelOption('gemini-4-neon', 'Gemini 4 Neon', Icons.hub_outlined, ''),
  ];

  @override
  final List<InstalledPluginRecord> installed;
  final Map<String, List<KernelOption>> _models;
  final Map<(String, String?), PluginQuotaSnapshot?> _quotas = {};
  final _QuotaNotifier _quotaNotifier = _QuotaNotifier();

  Future<String?> Function(
    String id, {
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
  })?
  onAuxiliaryPrompt;

  Future<void> Function(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  })?
  onForgetSession;

  Future<Map<String, Object?>?> Function(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  })?
  onRestoreSwarm;

  Future<List<Map<String, Object?>>> Function(
    String id, {
    required String conversationId,
    String? cwd,
  })?
  onReadSwarmTranscript;

  Future<PluginQuotaSnapshot?> Function(
    String id, {
    required bool force,
    String? host,
  })?
  onRefreshQuota;

  void setQuota(String id, PluginQuotaSnapshot? snapshot, {String? host}) {
    _quotas[(id, host)] = snapshot;
    _quotaNotifier.notify();
  }

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) =>
      _quotas[(id, host)];

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async {
    final handler = onRefreshQuota;
    if (handler == null) return _quotas[(id, host)];
    final next = await handler(id, force: force, host: host);
    setQuota(id, next, host: host);
    return next;
  }

  @override
  Future<String?> auxiliaryPrompt(
    String id, {
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
  }) =>
      onAuxiliaryPrompt?.call(
        id,
        prompt: prompt,
        systemPrompt: systemPrompt,
        model: model,
        effort: effort,
        maxTokens: maxTokens,
        cwd: cwd,
        cancel: cancel,
      ) ??
      Future.value(null);

  @override
  Future<void> forgetSession(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) =>
      onForgetSession?.call(
        id,
        sessionId: sessionId,
        remoteSessionId: remoteSessionId,
        cwd: cwd,
      ) ??
      Future.value();

  @override
  Future<Map<String, Object?>?> restoreSwarm(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) =>
      onRestoreSwarm?.call(
        id,
        sessionId: sessionId,
        remoteSessionId: remoteSessionId,
        cwd: cwd,
      ) ??
      Future.value(null);

  @override
  Future<List<Map<String, Object?>>> readSwarmTranscript(
    String id, {
    required String conversationId,
    String? cwd,
  }) =>
      onReadSwarmTranscript?.call(
        id,
        conversationId: conversationId,
        cwd: cwd,
      ) ??
      Future.value(const []);

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      _models[pluginId] ??
      (pluginId == 'antigravity' ? defaultModels : const []);

  @override
  List<CatalogEntry> get catalog => const [];
  @override
  Map<String, PluginCliProbe> get cliProbes => const {};
  @override
  bool get initialized => true;
  @override
  BunRuntime get bun => BunRuntime.instance;
  @override
  Future<void> initialize() async {}
  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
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
      const PluginHealthCheck(status: KernelHealthStatus.ready);
  @override
  Future<void> probeClis() async {}
  @override
  Future<String> readLogs(String id) async => '';
  @override
  String? installDirOf(String id) => null;
  @override
  Future<void> disposeAll() async {}

  @override
  void dispose() {
    _quotaNotifier.dispose();
    super.dispose();
  }
}
