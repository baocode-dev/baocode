import 'package:path/path.dart' as p;

import '../mcp/mcp_manager.dart';
import '../permissions/rules.dart';
import '../util/processes.dart';
import 'extensions.dart';
import 'paths.dart';
import 'settings.dart';

/// Standalone [McpHost] for foreign agent transports (such as Antigravity ACP)
/// that reuse BaoCode's Claude Code MCP configuration and `ExtensionSwitches`
/// MCP server/tool deny switches.
class ForeignMcpHost implements McpHost {
  ForeignMcpHost({
    required Map<String, String> environment,
    required String cwd,
    List<String> additional = const [],
    Map<String, Object?> flagSettings = const {},
    this.strictMcpConfig = false,
    Future<Map<String, Object?>> Function(
      String subtype,
      Map<String, Object?> fields,
    )?
    hostRequest,
  }) : _baseEnvironment = Map<String, String>.of(environment),
       cwd = p.normalize(cwd),
       _additional = [for (final dir in additional) p.normalize(dir)],
       hostRequest = hostRequest ?? _noopHostRequest {
    paths = AgentPaths.from(_baseEnvironment);
    settings = AgentSettings(paths: paths, cwd: this.cwd, flag: flagSettings);
    plugins = loadPlugins(paths, settings);
  }

  static Future<Map<String, Object?>> _noopHostRequest(
    String subtype,
    Map<String, Object?> fields,
  ) => Future.value(const <String, Object?>{});

  final Map<String, String> _baseEnvironment;
  final List<String> _additional;

  @override
  final Future<Map<String, Object?>> Function(
    String subtype,
    Map<String, Object?> fields,
  )
  hostRequest;

  @override
  late final AgentPaths paths;

  @override
  late final AgentSettings settings;

  @override
  final String cwd;

  @override
  late final List<Plugin> plugins;

  @override
  final bool strictMcpConfig;

  @override
  List<String> get sdkServers => const [];

  @override
  List<String> get workingDirectories => [cwd, ..._additional];

  Map<String, String>? _environment;
  List<PermissionRule>? _rules;

  @override
  Map<String, String> get environment => _environment ??= caseFoldedEnvironment(
    {..._baseEnvironment, ...settings.env},
  );

  @override
  Map<String, String> get commandEnvironment => environment;

  @override
  Future<bool> elicitationBlocked(
    String server,
    Map<String, Object?> payload,
  ) async => false;

  @override
  void elicitationAnswered(String server, Map<String, Object?> payload) {}

  /// Updates the flag settings layer (e.g. on `apply_flag_settings`), clearing
  /// cached environment and parsed MCP deny rules.
  void applyFlagSettings(Map<String, Object?> next) {
    settings.applyFlag(next);
    _environment = null;
    _rules = null;
  }

  List<PermissionRule> get _permissionRules => _rules ??= [
    for (final rule in settings.rules) PermissionRule.parse(rule),
  ];

  /// Whether all tools of MCP [server] are denied by a `permissions.deny` rule
  /// (`mcp__<server>` or `mcp__<server>__*`).
  bool isMcpServerDenied(String server) {
    final normalized = 'mcp__${mcpNormalize(server)}';
    return _permissionRules.any(
      (rule) =>
          rule.behavior == 'deny' && rule.wholeTool && rule.isFor(normalized),
    );
  }

  /// Whether [tool] of MCP [server] is denied by a `permissions.deny` rule
  /// (either the whole server or `mcp__<server>__<tool>`).
  bool isMcpToolDenied(String server, String tool) {
    final full = mcpToolName(server, tool);
    return _permissionRules.any(
      (rule) => rule.behavior == 'deny' && rule.wholeTool && rule.isFor(full),
    );
  }

  /// Sorted `mcp__<server>__<tool>` deny rule names targeting tools of
  /// [server] (used to detect MCP tool-list changes for SDK servers).
  List<String> deniedMcpToolsFor(String server) {
    final prefix = 'mcp__${mcpNormalize(server)}__';
    return [
      for (final rule in _permissionRules)
        if (rule.behavior == 'deny' &&
            rule.wholeTool &&
            rule.tool.startsWith(prefix))
          rule.tool,
    ]..sort();
  }
}
