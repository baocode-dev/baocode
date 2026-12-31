import 'dart:math' as math;

import '../config/extensions.dart';
import '../tools/agent_tool.dart';
import '../tools/bash_tool.dart';
import '../tools/edit_tools.dart';
import '../tools/mcp_call_tool.dart';
import '../tools/mcp_tools.dart';
import '../tools/read_tool.dart';
import '../tools/schedule_tools.dart';
import '../tools/session_tools.dart';
import '../tools/skill_tool.dart';
import '../tools/team_tools.dart';
import '../tools/tool.dart';
import '../tools/tool_search_tool.dart';
import '../tools/web_tools.dart';
import '../tools/worktree_tools.dart';
import 'agent_loop.dart';
import 'session.dart';
import 'transcript.dart';

/// How deferred MCP tool loading (`ENABLE_TOOL_SEARCH`) is gated.
enum ToolSearchMode {
  /// Disabled (`false` / `0`): every MCP tool stays eager in top-level `tools`.
  disabled,

  /// Forced (`true` / `1`): every non-`alwaysLoad` MCP tool is deferred.
  forced,

  /// Threshold-based (`auto` / `auto:N`, default `auto:10`): defers non-`alwaysLoad`
  /// MCP tools once their estimated schema tokens reach `N%` of the reference
  /// context window.
  auto,
}

/// Parsed `ENABLE_TOOL_SEARCH` policy.
class ToolSearchPolicy {
  const ToolSearchPolicy._(this.mode, this.autoPercent);

  static const defaultAutoPercent = 10.0;

  /// Caps the reference window used by `auto:N` so 1M-window models still
  /// defer large MCP tool catalogs (e.g. 20k tokens at `auto:10`) instead of
  /// flooding up to 100k tokens of eager tool schemas.
  static const maxAutoReferenceWindow = 200000;

  final ToolSearchMode mode;
  final double autoPercent;

  static ToolSearchPolicy parse(String? raw) {
    final value = raw?.trim().toLowerCase();
    if (value == null || value.isEmpty || value == 'auto') {
      return const ToolSearchPolicy._(ToolSearchMode.auto, defaultAutoPercent);
    }
    if (value == 'false' || value == '0' || value == 'off') {
      return const ToolSearchPolicy._(ToolSearchMode.disabled, 0);
    }
    if (value == 'true' || value == '1' || value == 'on') {
      return const ToolSearchPolicy._(ToolSearchMode.forced, 0);
    }
    if (value.startsWith('auto:')) {
      final parsed = double.tryParse(value.substring('auto:'.length).trim());
      if (parsed != null && parsed.isFinite && parsed >= 0) {
        return ToolSearchPolicy._(ToolSearchMode.auto, parsed);
      }
    }
    return const ToolSearchPolicy._(ToolSearchMode.auto, defaultAutoPercent);
  }

  /// Whether [deferrableTokens] of non-`alwaysLoad` MCP tool schemas should be
  /// deferred for [contextWindow].
  bool shouldDefer({
    required int deferrableTokens,
    required int contextWindow,
  }) => switch (mode) {
    ToolSearchMode.disabled => false,
    ToolSearchMode.forced => true,
    ToolSearchMode.auto =>
      autoPercent <= 0 ||
          deferrableTokens * 100 >=
              math.min(contextWindow, maxAutoReferenceWindow) * autoPercent,
  };
}

/// The session's tools: the agent's own, and the MCP servers'.
class Toolbox {
  Toolbox(this.session);

  final AgentSession session;

  /// One for the session: it keeps the pages it fetched.
  final WebFetchTool _webFetch = WebFetchTool();

  /// In the order the model is offered them: by name.
  late final List<Tool> builtIn = [
    const AgentTool(),
    const AskUserQuestionTool(),
    const BashTool(),
    const CronCreateTool(),
    const CronDeleteTool(),
    const CronListTool(),
    EditTool(),
    const EnterPlanModeTool(),
    const EnterWorktreeTool(),
    const ExitPlanModeTool(),
    const ExitWorktreeTool(),
    const ListAgentsTool(),
    const ListMcpResourcesTool(),
    NotebookEditTool(),
    const ReadTool(),
    const ReadMcpResourceTool(),
    const ReportFindingsTool(),
    const ScheduleWakeupTool(),
    const SendMessageTool(),
    const SkillTool(),
    const TaskStopTool(),
    _webFetch,
    const WebSearchTool(),
    WriteTool(),
  ];

  /// The MCP servers' tools, as connected now.
  List<McpTool> get mcpTools => [
    for (final server in session.mcp.servers.values)
      if (server.connected)
        for (final tool in server.tools) McpTool(server, tool),
  ];

  /// Active `ENABLE_TOOL_SEARCH` policy for this session.
  ToolSearchPolicy get toolSearchPolicy =>
      ToolSearchPolicy.parse(session.environment['ENABLE_TOOL_SEARCH']);

  static bool _matchesMcpEntry(String entry, String toolName) {
    if (!entry.startsWith('mcp__') || !toolName.startsWith('mcp__')) {
      return false;
    }
    if (entry == 'mcp__' || entry == 'mcp__*') return true;
    if (toolName == entry) return true;
    final entryParts = entry.split('__');
    final toolParts = toolName.split('__');
    if (toolParts.length < 3) return false;
    // Align with PermissionRule.isFor: only server-level entries (`mcp__server`,
    // `mcp__server__`, `mcp__server__*`) match all tools of a server. Exact
    // 3+-segment tool names (`mcp__db__query`) match only exact equality above.
    final isServerLevel =
        (entryParts.length == 2 && entryParts[1].isNotEmpty) ||
        (entryParts.length == 3 &&
            entryParts[1].isNotEmpty &&
            (entryParts[2].isEmpty || entryParts[2] == '*'));
    return isServerLevel && toolParts[1] == entryParts[1];
  }

  bool _isWholeToolDenied(String toolName) => session.permissions.rules.any(
    (rule) => rule.behavior == 'deny' && rule.wholeTool && rule.isFor(toolName),
  );

  /// The tools the settings turn off (`permissions.deny` of a whole tool
  /// takes it from the model too), and those the session was not given.
  bool _offered(Tool tool) {
    if (!tool.isEnabled(session)) return false;
    if (session.options.tools case final only?
        when !only.contains(tool.name) &&
            !tool.aliases.any(only.contains) &&
            !only.any((name) => _matchesMcpEntry(name, tool.name))) {
      return false;
    }
    if (_isWholeToolDenied(tool.name)) return false;
    return true;
  }

  /// The main agent's tools.
  ToolSet main() => _buildToolSet(
    allowBuiltIn: _offered,
    allowMcp: _offered,
    allowMetaTools: true,
  );

  /// What no subagent has: it does not ask the user, or change the
  /// session's mode.
  static const _mainOnly = {
    'AskUserQuestion',
    'EnterPlanMode',
    'ExitPlanMode',
    'ScheduleWakeup',
  };

  static bool _named(Tool tool, List<String> names) => names.any(
    (name) =>
        name == tool.name ||
        tool.aliases.contains(name) ||
        _matchesMcpEntry(name, tool.name),
  );

  /// [agent]'s tools: those it names (all but the main agent's own when
  /// it names none), less those it may not use.
  ToolSet forAgent(AgentDefinition agent) {
    bool allow(Tool tool) =>
        !_mainOnly.contains(tool.name) &&
        _offered(tool) &&
        (agent.tools == null || _named(tool, agent.tools!)) &&
        !_named(tool, agent.disallowedTools);

    final metaAllowed =
        !agent.disallowedTools.contains(ToolSearchTool.toolName) &&
        !agent.disallowedTools.contains(McpCallTool.toolName);

    return _buildToolSet(
      allowBuiltIn: allow,
      allowMcp: allow,
      allowMetaTools: metaAllowed,
    );
  }

  ToolSet _buildToolSet({
    required bool Function(Tool tool) allowBuiltIn,
    required bool Function(McpTool tool) allowMcp,
    required bool allowMetaTools,
  }) {
    final offeredBuiltIn = [
      for (final tool in builtIn)
        if (allowBuiltIn(tool)) tool,
    ];
    final offeredMcp = [
      for (final tool in mcpTools)
        if (allowMcp(tool)) tool,
    ];

    final alwaysLoadMcp = <McpTool>[];
    final deferrableMcp = <McpTool>[];
    for (final tool in offeredMcp) {
      if (tool.alwaysLoad) {
        alwaysLoadMcp.add(tool);
      } else {
        deferrableMcp.add(tool);
      }
    }

    final canUseMeta =
        allowMetaTools &&
        !_isWholeToolDenied(ToolSearchTool.toolName) &&
        !_isWholeToolDenied(McpCallTool.toolName);

    final shouldDefer =
        deferrableMcp.isNotEmpty &&
        canUseMeta &&
        toolSearchPolicy.shouldDefer(
          deferrableTokens: estimateTokens([
            for (final tool in deferrableMcp) tool.toApi(session),
          ]),
          contextWindow: session.contextWindow,
        );

    if (!shouldDefer) {
      return ToolSet([...offeredBuiltIn, ...offeredMcp]);
    }

    alwaysLoadMcp.sort((a, b) => a.name.compareTo(b.name));
    final eagerMcpNames = {for (final tool in alwaysLoadMcp) tool.name};

    List<McpTool> resolveDeferred() {
      final out = [
        for (final tool in mcpTools)
          if (allowMcp(tool) && !eagerMcpNames.contains(tool.name)) tool,
      ];
      out.sort((a, b) => a.name.compareTo(b.name));
      return out;
    }

    List<McpTool> resolveEagerMcp() {
      final out = [
        for (final tool in mcpTools)
          if (allowMcp(tool) && eagerMcpNames.contains(tool.name)) tool,
      ];
      out.sort((a, b) => a.name.compareTo(b.name));
      return out;
    }

    final hasResourceTool = offeredBuiltIn.any(
      (tool) => tool.name == 'ListMcpResourcesTool',
    );
    final topLevel = <Tool>[
      ...offeredBuiltIn,
      const McpCallTool(),
      ToolSearchTool(
        resolveDeferred,
        resolveEagerMcp: resolveEagerMcp,
        hasResourceTool: hasResourceTool,
      ),
    ]..sort((a, b) => a.name.compareTo(b.name));
    topLevel.addAll(alwaysLoadMcp);

    return ToolSet(
      topLevel,
      resolveDeferred: resolveDeferred,
      resolveEagerMcp: resolveEagerMcp,
    );
  }
}
