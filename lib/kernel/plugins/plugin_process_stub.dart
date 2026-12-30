import '../agent_kernel.dart';
import 'plugin_channel.dart';
import 'plugin_runtime_assets.dart';
import 'plugin_status.dart';

/// Callbacks delivered to one attached `PluginKernel` session instance.
class PluginSessionHooks {
  const PluginSessionHooks({
    required this.onEvent,
    required this.onState,
    required this.onProcessExit,
    this.onBeforeEdit,
    this.onAfterEdit,
    this.onStream,
    this.onMcpCall,
    this.onStoreNote,
    this.onReadStoreChain,
  });

  final void Function(Object? event) onEvent;
  final void Function(Object? state) onState;
  final void Function(String message, String detail) onProcessExit;
  final Future<void> Function(String path)? onBeforeEdit;
  final Future<void> Function(String path)? onAfterEdit;
  final void Function(Map<String, Object?> message)? onStream;
  final Future<Map<String, Object?>?> Function(
    String server,
    Map<String, Object?> message,
  )?
  onMcpCall;
  final void Function(String op, Map<String, Object?> entry)? onStoreNote;
  final Future<PluginStoreChainSnapshot> Function()? onReadStoreChain;
}

Future<void> reapKernelPluginProcesses() async {}

Future<void> disposeAllPluginProcesses() async {}

class PluginProcess {
  PluginProcess({
    required this.pluginId,
    required this.pluginDir,
    required this.entryPath,
    Future<String> Function()? resolveBun,
    Future<KernelHostRuntimePaths> Function()? resolveRuntime,
    required String pluginDataDir,
    required String logsDir,
    PluginChannelFactory? channelFactory,
    Future<RemotePluginLaunch> Function()? remoteLauncher,
    PluginHostInfo? hostInfo,
    Map<String, Object?> Function()? readConfig,
    Future<Map<String, String>> Function()? readSecrets,
    String Function()? readLocale,
    Future<Map<String, String>> Function()? readEnvironment,
    Future<Map<String, String>> Function()? readProxyEnvironment,
    Future<bool> Function(Uri url)? onOpenUrl,
    void Function(Set<KernelCapability> capabilities)? onCapabilities,
    Future<String?> Function(String key)? onGetSecret,
    Future<void> Function(String key, String value)? onSetSecret,
    Future<void> Function(String key)? onDeleteSecret,
    Future<PluginDownloadAssetResult> Function(
      PluginDownloadAssetRequest request,
    )?
    onDownloadAsset,
    Future<PluginLoopbackForward> Function(int remotePort)? onForwardLoopback,
    Future<void> Function(String id)? onCloseLoopback,
    Future<Map<String, Object?>?> Function()? onReadLocalCredentials,
    Future<String?> Function(PluginPromptRequest request)? onPromptInput,
    Future<Map<String, Object?>?> Function(PluginPromptFormRequest request)?
    onPromptForm,
    Future<Map<String, Object?>?> Function({required bool prompt})?
    onModelProxy,
    Future<Map<String, Object?>?> Function(
      String server,
      Map<String, Object?> message,
    )?
    onMcpCall,
    void Function(String instanceId, String op, Map<String, Object?> entry)?
    onStoreNote,
    Future<PluginStoreChainSnapshot> Function(String instanceId)?
    onReadStoreChain,
    void Function(PluginActionProgress progress)? onActionProgress,
    void Function(PluginQuotaSnapshot? quota)? onQuotaUpdated,
    void Function(PluginAccountsSnapshot? accounts)? onAccountsUpdated,
    void Function(PluginStatusPanel status)? onStatusUpdated,
    void Function(PluginModelListResult result)? onModelsUpdated,
    Duration idleTtl = const Duration(seconds: 60),
    Duration shutdownGrace = const Duration(seconds: 3),
    Duration initializeTimeout = const Duration(seconds: 15),
    Object? processRegistry,
    String? dataDir,
    String? appVersion,
  });

  static const protocolVersion = 2;

  static List<String> buildRunnerArgs(
    KernelHostRuntimePaths runtime, {
    required String pluginDir,
    required String entryPath,
  }) => [
    'run',
    '--smol',
    runtime.runnerPath,
    '--plugin',
    pluginDir,
    '--entry',
    entryPath,
    '--sdk',
    runtime.sdkPath,
    '--acp',
    runtime.acpPath,
  ];

  static bool isValidSecretKey(String key) =>
      key.isNotEmpty &&
      key.length <= 256 &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(key);

  final String pluginId;
  final String pluginDir;
  final String entryPath;

  bool get isRunning => false;
  int get negotiatedProtocolVersion => 1;
  PluginHostInfo? get hostInfo => null;
  int get activeInstances => 0;
  List<String> get recentLogs => const [];
  String stderrTail([int maxLines = 40]) => '';

  void attachSession(String instanceId, PluginSessionHooks hooks) {}
  void detachSession(String instanceId) {}

  static Future<T> _unsupported<T>() =>
      Future.error(UnsupportedError('Plugins are only available on desktop.'));

  Future<void> ensureStarted() => _unsupported();

  Future<Object?> request(
    String method, [
    Object? params,
    Duration? timeout,
    Future<void>? cancel,
  ]) => _unsupported();

  void notify(String method, [Object? params]) {}

  Future<PluginStatusPanel?> getStatus({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<PluginActionResult> runAction(
    String actionId, {
    Map<String, Object?> params = const {},
    Future<void>? cancel,
    Duration? timeout,
  }) => _unsupported();

  Future<PluginModelListResult?> getModels({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<PluginQuotaSnapshot?> getQuota({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<PluginAccountsSnapshot?> getAccounts({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<PluginAccountActionResult> runAccountAction({
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    Future<void>? cancel,
    Duration? timeout,
  }) => _unsupported();

  Future<PluginAccountSelectResult?> selectAccount({
    String? sessionId,
    String? model,
    String? strategy,
    List<String>? exclude,
    bool peek = false,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<({String text, Map<String, Object?>? usage})?> auxiliaryPrompt({
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
    Duration? timeout,
  }) => _unsupported();

  Future<void> forgetSession({
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<PluginCredentialSyncResult?> syncCredentials({
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<void> warm({
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<Map<String, Object?>?> restoreSwarm({
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<List<Map<String, Object?>>> readSwarmTranscript({
    required String conversationId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<Map<String, Object?>?> exportLocalCredentials({
    Duration timeout = const Duration(seconds: 15),
  }) => _unsupported();

  Future<Map<String, Object?>?> rawControl(
    String instanceId,
    String subtype,
    Map<String, Object?> requestPayload, {
    String? requestId,
    Duration? timeout,
  }) => _unsupported();

  Future<void> rawMessage(
    String instanceId,
    Map<String, Object?> message, {
    Duration? timeout,
  }) => _unsupported();

  Future<Map<String, Object?>?> contextUsage(
    String instanceId, {
    Duration timeout = const Duration(seconds: 10),
  }) => _unsupported();

  Future<void> notifyConfigUpdated(
    Map<String, Object?> config,
    Map<String, String> secrets, {
    Map<String, String>? proxyEnv,
  }) async {}

  Future<void> notifyProxyUpdated(Map<String, String> proxyEnv) async {}

  Future<void> stop({String? reason}) async {}

  static Future<void> disposeAllPluginProcesses() async {}
}
