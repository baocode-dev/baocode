import 'dart:convert';

import '../permissions/decision.dart';
import '../util/json.dart';
import 'mcp_tools.dart';
import 'tool.dart';

/// Pure in-memory lookup over deferred MCP tools: returns descriptions and
/// JSON `input_schema` slices without mutating the frozen top-level API
/// `tools` array (preserving Prompt Cache across all protocols).
class ToolSearchTool extends Tool {
  const ToolSearchTool(
    this._resolveDeferred, {
    this._resolveEagerMcp,
    this._hasResourceTool = false,
  });

  static const toolName = 'ToolSearch';
  static const defaultMaxResults = 5;
  static const maxAllowedResults = 10;
  static const _maxServerInstructionsChars = 2000;

  final List<McpTool> Function() _resolveDeferred;
  final List<McpTool> Function()? _resolveEagerMcp;
  final bool _hasResourceTool;

  @override
  String get name => toolName;

  @override
  String get description =>
      'Searches deferred MCP tools in memory and returns matching tool '
      'descriptions and input_schema definitions so you can invoke them via '
      'McpCall. Use keywords (e.g. "github issue" or "+github list") or '
      '"select:mcp__server__tool1,mcp__server__tool2" to fetch exact tools.';

  @override
  Map<String, Object?> get inputSchema => const {
    'type': 'object',
    'properties': {
      'query': {
        'type': 'string',
        'description':
            'Keywords to match tool names/descriptions (prefix a term with + '
            'to require it), or "select:name1,name2" to fetch exact tools',
      },
      'max_results': {
        'type': 'integer',
        'description': 'Maximum tools to return (default 5, max 10)',
        'minimum': 1,
        'maximum': 10,
      },
    },
    'required': ['query'],
    'additionalProperties': false,
  };

  @override
  bool isReadOnly(Map<String, Object?> input) => true;

  @override
  bool isConcurrencySafe(Map<String, Object?> input) => true;

  @override
  Future<PermissionDecision> checkPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) async => const PermissionAllow(reason: 'readOnly');

  @override
  Future<ToolOutput> call(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    await context.session.mcp.waitForPendingRefresh();
    final query = (asString(input['query']) ?? '').trim();
    final rawLimit = asInt(input['max_results']);
    final deferred = _resolveDeferred();
    final eagerMcp = _resolveEagerMcp?.call() ?? const <McpTool>[];

    if (deferred.isEmpty && eagerMcp.isEmpty) {
      return const ToolOutput(
        'No deferred MCP tools are currently available.',
        result: {'matches': <String>[], 'total_deferred': 0},
      );
    }

    final selectMatch = RegExp(
      r'^select\s*:\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(query);

    if (selectMatch != null) {
      final limit = (rawLimit ?? maxAllowedResults).clamp(1, maxAllowedResults);
      return _select(selectMatch[1]!.trim(), deferred, eagerMcp, limit);
    }

    final limit = (rawLimit ?? defaultMaxResults).clamp(1, maxAllowedResults);
    return _search(query, deferred, eagerMcp, limit);
  }

  ToolOutput _select(
    String rawNames,
    List<McpTool> deferred,
    List<McpTool> eagerMcp,
    int limit,
  ) {
    final requested = [
      for (final part in rawNames.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    if (requested.isEmpty) {
      return ToolOutput(
        'No tool names provided after "select:". ${_serverSummary(deferred)}',
        result: {'matches': <String>[], 'total_deferred': deferred.length},
      );
    }

    final byExact = {for (final t in deferred) t.name: t};
    final byLower = {for (final t in deferred) t.name.toLowerCase(): t};
    final eagerByExact = {for (final t in eagerMcp) t.name: t};
    final eagerByLower = {for (final t in eagerMcp) t.name.toLowerCase(): t};

    final matched = <McpTool>[];
    final alreadyEager = <McpTool>[];
    final missing = <String>[];
    final seen = <String>{};

    for (final name in requested) {
      if (matched.length >= limit) break;
      final lower = name.toLowerCase();
      final found =
          byExact[name] ?? byLower[lower] ?? _uniqueBareMatch(name, deferred);
      if (found != null) {
        if (seen.add(found.name)) matched.add(found);
        continue;
      }
      final eager =
          eagerByExact[name] ??
          eagerByLower[lower] ??
          _uniqueBareMatch(name, eagerMcp);
      if (eager != null) {
        if (seen.add(eager.name)) alreadyEager.add(eager);
        continue;
      }
      missing.add(name);
    }

    if (matched.isEmpty && alreadyEager.isEmpty) {
      final suggestions = closestTools(requested.join(' '), deferred, limit: 5);
      final lines = <String>[
        'No deferred MCP tools matched: ${missing.join(', ')}.',
        if (suggestions.isNotEmpty)
          'Closest available tools: ${suggestions.map((t) => t.name).join(', ')}.',
        _serverSummary(deferred),
        'Use broader keywords or select:<exact_tool_name>.',
      ];
      return ToolOutput(
        lines.join('\n'),
        result: {
          'matches': <String>[],
          'not_found': missing,
          'total_deferred': deferred.length,
        },
      );
    }

    return _formatMatches(
      matched,
      deferred: deferred,
      eagerMcp: eagerMcp,
      alreadyEager: alreadyEager,
      missing: missing,
    );
  }

  ToolOutput _search(
    String query,
    List<McpTool> deferred,
    List<McpTool> eagerMcp,
    int limit,
  ) {
    if (query.isEmpty || query == '*' || query.toLowerCase() == 'all') {
      final slice = deferred.take(limit).toList();
      return _formatMatches(
        slice,
        deferred: deferred,
        eagerMcp: eagerMcp,
        note: deferred.length > slice.length
            ? 'Showing first ${slice.length} of ${deferred.length} deferred '
                  'MCP tools. Narrow with keywords or server name. '
                  '${_serverSummary(deferred)}'
            : null,
      );
    }

    final requiredTerms = <String>[];
    final optionalTerms = <String>[];
    for (final raw in query.split(RegExp(r'\s+'))) {
      final token = raw.trim().toLowerCase();
      if (token.isEmpty) continue;
      if (token.startsWith('+') && token.length > 1) {
        requiredTerms.add(token.substring(1));
      } else {
        optionalTerms.add(token);
      }
    }
    final allTerms = [...requiredTerms, ...optionalTerms];
    final lowerQuery = query.toLowerCase();

    final scored = <(int, McpTool)>[];
    for (final tool in deferred) {
      final score = _scoreTool(tool, lowerQuery, requiredTerms, allTerms);
      if (score > 0) scored.add((score, tool));
    }

    if (scored.isEmpty) {
      final suggestions = closestTools(query, deferred, limit: 5);
      final lines = <String>[
        'No deferred MCP tools matched "$query".',
        if (suggestions.isNotEmpty)
          'Closest available tools: ${suggestions.map((t) => t.name).join(', ')}.',
        _serverSummary(deferred),
        'Try broader keywords, a server name, or select:<exact_tool_name>.',
      ];
      return ToolOutput(
        lines.join('\n'),
        result: {'matches': <String>[], 'total_deferred': deferred.length},
      );
    }

    scored.sort((a, b) {
      final cmp = b.$1.compareTo(a.$1);
      if (cmp != 0) return cmp;
      final len = a.$2.name.length.compareTo(b.$2.name.length);
      return len != 0 ? len : a.$2.name.compareTo(b.$2.name);
    });

    final matches = [for (final (_, tool) in scored.take(limit)) tool];
    return _formatMatches(matches, deferred: deferred, eagerMcp: eagerMcp);
  }

  static McpTool? _uniqueBareMatch(String name, List<McpTool> pool) {
    final lower = name.toLowerCase();
    final hits = [
      for (final tool in pool)
        if (tool.toolName.toLowerCase() == lower) tool,
    ];
    return hits.length == 1 ? hits.single : null;
  }

  static int _scoreTool(
    McpTool tool,
    String lowerQuery,
    List<String> requiredTerms,
    List<String> allTerms,
  ) {
    final fullName = tool.name.toLowerCase();
    final serverName = tool.server.name.toLowerCase();
    final rawToolName = tool.toolName.toLowerCase();
    final desc = tool.description.toLowerCase();
    final nameParts = {
      ...serverName.split(RegExp(r'[_\-\s.:/]+')),
      ...rawToolName.split(RegExp(r'[_\-\s.:/]+')),
    }..remove('');
    final propNames = [
      for (final key in asMap(tool.inputSchema['properties']).keys)
        key.toLowerCase(),
    ];

    bool containsTerm(String term) =>
        fullName.contains(term) ||
        serverName.contains(term) ||
        rawToolName.contains(term) ||
        desc.contains(term) ||
        propNames.any((prop) => prop.contains(term));

    for (final req in requiredTerms) {
      if (!containsTerm(req)) return 0;
    }

    var score = 0;
    if (lowerQuery == fullName || lowerQuery == rawToolName) {
      score += 1000;
    } else if (fullName.contains(lowerQuery)) {
      score += 250;
    }

    var matchedTerms = 0;
    for (final term in allTerms) {
      var termScore = 0;
      if (rawToolName == term || fullName == term) {
        termScore = 220;
      } else if (serverName == term) {
        termScore = 160;
      } else if (nameParts.contains(term)) {
        termScore = 130;
      } else if (rawToolName.startsWith(term) || serverName.startsWith(term)) {
        termScore = 95;
      } else if (fullName.contains(term)) {
        termScore = 70;
      } else if (desc.contains(term)) {
        termScore = 30;
      } else if (propNames.any((prop) => prop.contains(term))) {
        termScore = 15;
      }
      if (termScore > 0) {
        matchedTerms++;
        score += termScore;
      }
    }

    if (allTerms.length > 1 && matchedTerms == allTerms.length) {
      score += 100;
    }
    return score;
  }

  /// Ranks up to [limit] closest tools in [pool] for actionable error hints
  /// when exact/keyword matching finds nothing. Strictly operates on [pool] so
  /// disallowed or hidden tools are never disclosed.
  static List<McpTool> closestTools(
    String query,
    List<McpTool> pool, {
    int limit = 5,
  }) {
    if (pool.isEmpty) return const [];
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return pool.take(limit).toList();
    final qTokens = q
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 2)
        .toSet();
    final qBigrams = _bigrams(q);

    final scored = <(double, McpTool)>[];
    for (final tool in pool) {
      final candidate = '${tool.name} ${tool.toolName} ${tool.server.name}'
          .toLowerCase();
      var score = 0.0;
      for (final token in qTokens) {
        if (candidate.contains(token)) score += 3.0;
      }
      final cBigrams = _bigrams(tool.name.toLowerCase());
      if (qBigrams.isNotEmpty && cBigrams.isNotEmpty) {
        final overlap = qBigrams.intersection(cBigrams).length;
        score += (2.0 * overlap) / (qBigrams.length + cBigrams.length);
      }
      if (score > 0.15) scored.add((score, tool));
    }
    if (scored.isEmpty) return const [];
    scored.sort((a, b) {
      final cmp = b.$1.compareTo(a.$1);
      return cmp != 0 ? cmp : a.$2.name.compareTo(b.$2.name);
    });
    return [for (final (_, t) in scored.take(limit)) t];
  }

  static Set<String> _bigrams(String s) {
    final clean = s.replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (clean.length < 2) return const {};
    return {
      for (var i = 0; i < clean.length - 1; i++) clean.substring(i, i + 2),
    };
  }

  ToolOutput _formatMatches(
    List<McpTool> matches, {
    required List<McpTool> deferred,
    required List<McpTool> eagerMcp,
    List<McpTool> alreadyEager = const [],
    List<String> missing = const [],
    String? note,
  }) {
    final out = StringBuffer();
    if (matches.isNotEmpty) {
      out.writeln(
        'Found ${matches.length} deferred MCP '
        '${matches.length == 1 ? 'tool' : 'tools'}. '
        'Invoke via McpCall(name: "<tool_name>", arguments: {...}).',
      );
    }
    if (note != null) out.writeln(note);

    for (final tool in matches) {
      final payload = <String, Object?>{
        'name': tool.name,
        'server': tool.server.name,
        'description': tool.description,
        'input_schema': tool.inputSchema,
        if (tool.isReadOnly(const {})) 'read_only': true,
      };
      out.writeln();
      out.writeln(jsonEncode(payload));
    }

    // Surface server instructions on demand for matched deferred-only servers
    // whose instructions were omitted from the top-level system prompt.
    final eagerServers = {for (final t in eagerMcp) t.server.name};
    final shownInstructions = <String>{};
    for (final tool in matches) {
      final server = tool.server;
      if (eagerServers.contains(server.name)) continue;
      if (_hasResourceTool && server.resources.isNotEmpty) continue;
      if (!shownInstructions.add(server.name)) continue;
      final instructions = server.instructions?.trim();
      if (instructions == null || instructions.isEmpty) continue;
      final clipped = instructions.length > _maxServerInstructionsChars
          ? '${instructions.substring(0, _maxServerInstructionsChars)}…'
          : instructions;
      out.writeln();
      out.writeln('Server instructions (${server.name}):\n$clipped');
    }

    if (alreadyEager.isNotEmpty) {
      out.writeln();
      out.writeln(
        'Already loaded directly as top-level tools (call directly or via '
        'McpCall): ${alreadyEager.map((t) => t.name).join(', ')}.',
      );
    }

    if (missing.isNotEmpty) {
      final suggestions = closestTools(missing.join(' '), deferred, limit: 5);
      out.writeln();
      out.write('Not found: ${missing.join(', ')}.');
      if (suggestions.isNotEmpty) {
        out.write(
          ' Closest available: ${suggestions.map((t) => t.name).join(', ')}.',
        );
      }
      out.writeln();
    }

    return ToolOutput(
      out.toString().trimRight(),
      result: {
        'matches': [for (final t in matches) t.name],
        if (alreadyEager.isNotEmpty)
          'already_loaded': [for (final t in alreadyEager) t.name],
        if (missing.isNotEmpty) 'not_found': missing,
        'total_deferred': deferred.length,
      },
    );
  }

  static String _serverSummary(List<McpTool> deferred) {
    if (deferred.isEmpty) return 'No deferred MCP servers are available.';
    final counts = <String, int>{};
    for (final tool in deferred) {
      counts[tool.server.name] = (counts[tool.server.name] ?? 0) + 1;
    }
    final names = counts.keys.toList()..sort();
    final parts = [
      for (final name in names)
        '$name (${counts[name]} ${counts[name] == 1 ? 'tool' : 'tools'})',
    ];
    return 'Available deferred MCP servers: ${parts.join(', ')}.';
  }
}
