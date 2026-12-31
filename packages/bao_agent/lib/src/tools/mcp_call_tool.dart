import 'dart:convert';

import '../engine/agent_loop.dart';
import '../mcp/mcp_manager.dart';
import '../permissions/decision.dart';
import '../util/json.dart';
import 'mcp_tools.dart';
import 'tool.dart';
import 'tool_search_tool.dart';

/// Result of resolving and validating an [McpCallTool] invocation against the
/// agent's active [ToolSet].
sealed class McpCallResolution {
  const McpCallResolution();
}

/// Target [McpTool] resolved and its [arguments] coerced & schema-validated.
class McpCallResolved extends McpCallResolution {
  const McpCallResolved(this.target, this.arguments);

  final McpTool target;
  final Map<String, Object?> arguments;
}

/// Resolution or argument validation failed with an actionable [message].
class McpCallInvalid extends McpCallResolution {
  const McpCallInvalid(this.message);

  final String message;
}

/// Generic, cache-preserving proxy tool for invoking deferred MCP tools.
///
/// Security invariant: `AgentLoop` ALWAYS unwraps `McpCall` into the resolved
/// target [McpTool] and unpacked `arguments` BEFORE running `PermissionEngine`,
/// `HookRunner` (`PreToolUse`, `PermissionRequest`, `PostToolUse`,
/// `PostToolUseFailure`, `PermissionDenied`, `PostToolBatch`), or execution.
/// Allowing one MCP tool NEVER allows another via `McpCall`.
class McpCallTool extends Tool {
  const McpCallTool();

  static const toolName = 'McpCall';

  @override
  String get name => toolName;

  @override
  String get description =>
      'Invokes a deferred MCP tool discovered via ToolSearch. Pass its full '
      'name (e.g. "mcp__server__tool") — or server and tool separately — '
      'together with an arguments object matching its input_schema.';

  @override
  Map<String, Object?> get inputSchema => const {
    'type': 'object',
    'properties': {
      'name': {
        'type': 'string',
        'description':
            'Full MCP tool name (e.g. "mcp__server__tool"). Alternatively '
            'pass server and tool separately.',
      },
      'server': {
        'type': 'string',
        'description': 'MCP server name (used with tool when name is omitted)',
      },
      'tool': {
        'type': 'string',
        'description': 'Tool name on the MCP server (used with server)',
      },
      'arguments': {
        'type': 'object',
        'description': 'Arguments object matching the target tool input_schema',
      },
    },
    'additionalProperties': false,
  };

  /// Defense-in-depth: `McpCall` must never be authorized as a generic wrapper.
  @override
  Future<PermissionDecision> checkPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) async => const PermissionDeny(
    'McpCall must be authorized through its resolved target MCP tool.',
    reasonType: 'other',
  );

  /// Defense-in-depth: `AgentLoop` dispatches directly to the resolved
  /// [McpTool] after authorization.
  @override
  Future<ToolOutput> call(
    Map<String, Object?> input,
    ToolContext context,
  ) async => ToolOutput.error('McpCall must be dispatched through AgentLoop.');

  /// Extracts a human-readable target tool name from raw `McpCall` [input],
  /// for progress reporting without requiring a `ToolSet` lookup.
  static String? targetNameFromInput(Map<String, Object?> input) {
    final rawName = asText(input['name'])?.trim();
    final rawServer = asText(input['server'])?.trim();
    final rawTool = asText(input['tool'])?.trim();
    if (rawName != null && rawName.isNotEmpty) {
      if (rawName.startsWith('mcp__')) return rawName;
      if (rawServer != null && rawServer.isNotEmpty) {
        return mcpToolName(rawServer, rawName);
      }
      return rawName;
    }
    if (rawServer != null &&
        rawServer.isNotEmpty &&
        rawTool != null &&
        rawTool.isNotEmpty) {
      return mcpToolName(rawServer, rawTool);
    }
    return null;
  }

  static const _allowedWrapperKeys = {'name', 'server', 'tool', 'arguments'};

  /// Resolves [input] to a permitted [McpTool] in [tools], unpacks and coerces
  /// `arguments`, and validates them against the target tool's `input_schema`.
  static McpCallResolution resolve(Map<String, Object?> input, ToolSet tools) {
    for (final key in const ['name', 'server', 'tool']) {
      if (input[key] != null && input[key] is! String) {
        return McpCallInvalid(
          'Invalid McpCall parameter: `$key` must be a string.',
        );
      }
    }

    final rawName = asText(input['name'])?.trim();
    final rawServer = asText(input['server'])?.trim();
    final rawTool = asText(input['tool'])?.trim();

    final hasName = rawName != null && rawName.isNotEmpty;
    final hasServer = rawServer != null && rawServer.isNotEmpty;
    final hasTool = rawTool != null && rawTool.isNotEmpty;

    McpTool? target;
    String? requested;

    if (hasName) {
      if (hasServer && hasTool) {
        final combined = mcpToolName(rawServer, rawTool);
        final matchesCombined =
            rawName == combined ||
            rawName == rawTool ||
            (!rawName.startsWith('mcp__') &&
                mcpToolName(rawServer, rawName) == combined);
        if (!matchesCombined) {
          return McpCallInvalid(
            'Conflicting McpCall parameters: `name` ("$rawName") conflicts '
            'with `server` ("$rawServer") and `tool` ("$rawTool"). Pass '
            'either `name` alone or `server` and `tool`.',
          );
        }
        requested = combined;
        target = tools.findMcp(combined);
      } else if (hasServer) {
        if (rawName.startsWith('mcp__')) {
          final serverPrefix = 'mcp__${mcpNormalize(rawServer)}__';
          if (!rawName.startsWith(serverPrefix)) {
            return McpCallInvalid(
              'Conflicting McpCall parameters: `name` ("$rawName") does not '
              'belong to `server` ("$rawServer"). Pass either `name` alone or '
              'matching `server` and `tool`.',
            );
          }
          requested = rawName;
          target = tools.findMcp(rawName);
        } else {
          // Server was explicitly pinned: look up ONLY on that server, never
          // fall back to bare-name matching across other servers.
          requested = mcpToolName(rawServer, rawName);
          target = tools.findMcp(requested);
        }
      } else if (hasTool) {
        if (rawName.startsWith('mcp__')) {
          final parts = rawName.split('__');
          final suffix = parts.length >= 3 ? parts.sublist(2).join('__') : '';
          if (suffix != rawTool && suffix != mcpNormalize(rawTool)) {
            return McpCallInvalid(
              'Conflicting McpCall parameters: `name` ("$rawName") conflicts '
              'with `tool` ("$rawTool"). Pass either `name` alone or `server` '
              'and `tool`.',
            );
          }
          requested = rawName;
          target = tools.findMcp(rawName);
        } else if (rawName != rawTool) {
          return McpCallInvalid(
            'Conflicting McpCall parameters: `name` ("$rawName") conflicts '
            'with `tool` ("$rawTool"). Pass either `name` alone or `server` '
            'and `tool`.',
          );
        } else {
          return const McpCallInvalid(
            'McpCall parameter `tool` requires `server`, or pass the full '
            '`name` (e.g. "mcp__server__tool") alone.',
          );
        }
      } else {
        // Neither `server` nor `tool` was given: try exact match, then unique
        // bare-name fallback ONLY when `name` is not already `mcp__`-prefixed.
        requested = rawName;
        target = tools.findMcp(rawName);
        if (target == null && !rawName.startsWith('mcp__')) {
          final bareMatches = [
            for (final t in tools.allMcpTools)
              if (t.toolName == rawName) t,
          ];
          if (bareMatches.length == 1) {
            target = bareMatches.single;
          } else if (bareMatches.length > 1) {
            return McpCallInvalid(
              'Ambiguous MCP tool name "$rawName". Specify the full name: '
              '${bareMatches.map((t) => t.name).join(', ')}.',
            );
          }
        }
      }
    } else if (hasServer && hasTool) {
      requested = mcpToolName(rawServer, rawTool);
      target = tools.findMcp(requested);
    } else {
      return const McpCallInvalid(
        'McpCall requires `name` (e.g. "mcp__server__tool") or both `server` '
        'and `tool`. Call ToolSearch to find available MCP tools.',
      );
    }

    if (target == null) {
      final available = tools.allMcpTools;
      if (available.isEmpty) {
        return McpCallInvalid(
          'MCP tool "$requested" is not available (no MCP tools are currently '
          'permitted or connected for this agent).',
        );
      }
      final suggestions = ToolSearchTool.closestTools(
        requested,
        available,
        limit: 5,
      );
      final hint = suggestions.isNotEmpty
          ? ' Closest available tools: '
                '${suggestions.map((t) => t.name).join(', ')}.'
          : '';
      return McpCallInvalid(
        'MCP tool "$requested" is not available (not found, server '
        'disconnected, or not permitted in this agent).$hint Call ToolSearch '
        'to inspect available MCP tools.',
      );
    }

    final extraKeys = [
      for (final key in input.keys)
        if (!_allowedWrapperKeys.contains(key)) key,
    ];
    if (extraKeys.isNotEmpty) {
      return McpCallInvalid(
        'Invalid McpCall parameters: unexpected top-level key(s) '
        '${extraKeys.map((k) => '`$k`').join(', ')}. Pass tool parameters '
        'inside `arguments: {...}` (e.g. {"name": "${target.name}", '
        '"arguments": {...}}).\nExpected input_schema: '
        '${compactSchema(target.inputSchema)}',
      );
    }

    final rawArgs = input['arguments'];
    Map<String, Object?> args;
    if (rawArgs == null) {
      args = const <String, Object?>{};
    } else if (rawArgs is Map) {
      args = rawArgs.cast<String, Object?>();
    } else if (rawArgs is String) {
      try {
        final decoded = jsonDecode(rawArgs);
        if (decoded is Map) {
          args = decoded.cast<String, Object?>();
        } else {
          return McpCallInvalid(
            'Invalid arguments for ${target.name}: `arguments` must be a JSON '
            'object.\nExpected input_schema: '
            '${compactSchema(target.inputSchema)}',
          );
        }
      } on FormatException {
        return McpCallInvalid(
          'Invalid arguments for ${target.name}: `arguments` must be a valid '
          'JSON object.\nExpected input_schema: '
          '${compactSchema(target.inputSchema)}',
        );
      }
    } else {
      return McpCallInvalid(
        'Invalid arguments for ${target.name}: `arguments` must be an object.\n'
        'Expected input_schema: ${compactSchema(target.inputSchema)}',
      );
    }

    final schema = target.inputSchema;
    final coerced = coerceInput(schema, args);
    final schemaError =
        validateSchema(schema, coerced) ??
        _validateAdditionalProperties(schema, coerced);
    if (schemaError != null) {
      return McpCallInvalid(
        'Invalid arguments for ${target.name}: $schemaError.\n'
        'Expected input_schema: ${compactSchema(schema)}',
      );
    }

    return McpCallResolved(target, coerced);
  }

  static String? _validateAdditionalProperties(
    Map<String, Object?> schema,
    Map<String, Object?> input,
  ) {
    if (schema['additionalProperties'] != false) return null;
    final properties = asMap(schema['properties']);
    for (final key in input.keys) {
      if (!properties.containsKey(key)) {
        final allowed = properties.keys.isEmpty
            ? '(none)'
            : properties.keys.join(', ');
        return 'Unknown parameter `$key`. Allowed parameters: $allowed';
      }
    }
    return null;
  }

  /// Compact JSON serialization of [schema] for actionable error feedback.
  /// If the full schema exceeds [maxChars], strips long property descriptions
  /// first so required keys, parameter names, types, and enums stay intact.
  static String compactSchema(
    Map<String, Object?> schema, {
    int maxChars = 2000,
  }) {
    final full = jsonEncode(schema);
    if (full.length <= maxChars) return full;
    final stripped = jsonEncode(_stripDescriptions(schema));
    if (stripped.length <= maxChars) return stripped;
    return '${stripped.substring(0, maxChars)}…';
  }

  static Object? _stripDescriptions(Object? node) => switch (node) {
    final Map<Object?, Object?> map => {
      for (final MapEntry(:key, :value) in map.entries)
        if (key != 'description') '$key': _stripDescriptions(value),
    },
    final List<Object?> list => [
      for (final item in list) _stripDescriptions(item),
    ],
    _ => node,
  };
}
