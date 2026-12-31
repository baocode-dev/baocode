// Ported from CLIProxyAPI's internal/translator/common (MIT License; see
// NOTICE.md beside this file): what the translators use of it.

import 'dart:convert';

import 'json_value.dart';
import 'util.dart';

/// One server-sent event: its name and JSON data, and the blank line that
/// ends it.
String sseEvent(String event, Object? data) =>
    'event: $event\ndata: ${data is String ? data : jsonEncode(data)}\n\n';

/// Sentinel placeholder tool Claude Code sends when all tools are deferred;
/// never forwarded as a real function declaration to non-Anthropic upstreams.
const deferredToolPlaceholderName = 'DeferredToolPlaceholder';

/// Maximum UTF-8 byte length accepted for function/tool names by OpenAI
/// Responses and Gemini/Antigravity upstreams.
const maxUpstreamToolNameBytes = 64;

/// Cuts [text] to at most [maxBytes] UTF-8 bytes on a valid character boundary.
String truncateUtf8Bytes(String text, int maxBytes) {
  if (maxBytes <= 0) return '';
  final encoded = utf8.encode(text);
  if (encoded.length <= maxBytes) return text;
  var end = maxBytes;
  while (end > 0 && (encoded[end] & 0xC0) == 0x80) {
    end--;
  }
  return utf8.decode(encoded.sublist(0, end));
}

/// Shortens [name] to at most [maxBytes] UTF-8 bytes; an MCP tool name
/// (`mcp__<server>__<tool>`) keeps its `mcp__<tool>` form when over the limit.
String shortenToolNameIfNeeded(
  String name, {
  int maxBytes = maxUpstreamToolNameBytes,
}) {
  if (utf8.encode(name).length <= maxBytes) return name;
  if (name.startsWith('mcp__')) {
    final index = name.lastIndexOf('__');
    if (index > 0) {
      return truncateUtf8Bytes('mcp__${name.substring(index + 2)}', maxBytes);
    }
  }
  return truncateUtf8Bytes(name, maxBytes);
}

/// Maps each distinct non-empty name in [names] to a unique upstream name
/// produced by [normalize], resolving collisions with `_1`, `_2`, … within
/// [maxBytes] UTF-8 bytes.
Map<String, String> buildUniqueToolNameMap(
  Iterable<String> names,
  String Function(String name) normalize, {
  int maxBytes = maxUpstreamToolNameBytes,
}) {
  final used = <String>{};
  final map = <String, String>{};
  String unique(String candidate) {
    if (!used.contains(candidate)) return candidate;
    for (var i = 1; ; i++) {
      final suffix = '_$i';
      final allowed = (maxBytes - suffix.length).clamp(0, maxBytes);
      final name = truncateUtf8Bytes(candidate, allowed) + suffix;
      if (!used.contains(name)) return name;
    }
  }

  for (final name in names) {
    if (name.isEmpty || map.containsKey(name)) continue;
    final mapped = unique(normalize(name));
    used.add(mapped);
    map[name] = mapped;
  }
  return map;
}

/// Whether [type] is one of Anthropic's built-in web search tool types.
bool isClaudeWebSearchToolType(String type) =>
    type == 'web_search_20250305' || type == 'web_search_20260209';

/// Whether [tool] is Claude Code's `DeferredToolPlaceholder` sentinel.
bool isDeferredToolPlaceholder(JsonValue tool) =>
    tool.isObject && tool.get('name').string == deferredToolPlaceholderName;

/// Whether [tool] is marked `defer_loading: true`.
bool isDeferredClaudeTool(JsonValue tool) =>
    tool.isObject && tool.get('defer_loading').value == true;

/// Whether [block] is an Anthropic `tool_reference` block (returned inside
/// `ToolSearch`'s `tool_result`).
bool isToolReferenceBlock(JsonValue block) =>
    block.isObject && block.get('type').string == 'tool_reference';

/// Extracts the referenced Claude tool name from a `tool_reference` [block],
/// supporting `"tool_name": "..."` as well as nested object shapes
/// (`{"tool_name": {"name": "..."}}`, `{"tool": {"name": "..."}}`, or
/// `{"name": "..."}`); null when not a named `tool_reference`.
String? extractToolReferenceName(JsonValue block) {
  if (!isToolReferenceBlock(block)) return null;
  String? nonEmptyString(JsonValue value) {
    if (!value.isString) return null;
    final trimmed = value.string.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  final toolName = block.get('tool_name');
  if (nonEmptyString(toolName) case final name?) return name;
  if (toolName.isObject) {
    if (nonEmptyString(toolName.get('name')) case final name?) return name;
  }
  if (nonEmptyString(block.get('name')) case final name?) return name;
  final tool = block.get('tool');
  if (tool.isObject) {
    if (nonEmptyString(tool.get('name')) case final name?) return name;
  }
  return null;
}

/// Translates a `tool_reference` [block] into readable non-empty text for
/// non-Anthropic upstreams. When [resolveName] is given, emits the exact
/// upstream tool name the model must invoke.
String formatToolReferenceText(
  JsonValue block, {
  String Function(String name)? resolveName,
}) {
  final original = extractToolReferenceName(block);
  if (original == null) return 'Tool loaded.';
  final resolved = resolveName?.call(original).trim() ?? '';
  final display = resolved.isNotEmpty ? resolved : original;
  return 'Tool loaded: $display';
}

/// Collects tool names activated in [request] in deterministic first-seen
/// order:
/// 1. `tool_use` blocks and `tool_reference` blocks (inside `tool_result`
///    content, including nested arrays/objects, or directly in message
///    content) scanned chronologically across `messages`;
/// 2. an explicit `tool_choice: {"type": "tool", "name": "..."}`.
List<String> collectActivatedDeferredToolNames(JsonValue request) {
  final seen = <String>{};
  final ordered = <String>[];

  void add(String? raw) {
    if (raw == null) return;
    final name = raw.trim();
    if (name.isEmpty || name == deferredToolPlaceholderName) return;
    if (seen.add(name)) ordered.add(name);
  }

  void collectToolReferences(JsonValue value) {
    if (!value.exists || value.isNull) return;
    if (value.isArray) {
      for (final item in value.array) {
        collectToolReferences(item);
      }
      return;
    }
    if (!value.isObject) return;
    if (isToolReferenceBlock(value)) {
      add(extractToolReferenceName(value));
      return;
    }
    final nested = value.get('content');
    if (nested.exists && (nested.isArray || nested.isObject)) {
      collectToolReferences(nested);
    }
  }

  final messages = request.get('messages');
  if (messages.isArray) {
    for (final message in messages.array) {
      final content = message.get('content');
      if (content.isArray) {
        for (final block in content.array) {
          if (!block.isObject) continue;
          switch (block.get('type').string) {
            case 'tool_use':
              add(block.get('name').string);
            case 'tool_result':
              collectToolReferences(block.get('content'));
            case 'tool_reference':
              add(extractToolReferenceName(block));
          }
        }
      } else if (content.isObject) {
        switch (content.get('type').string) {
          case 'tool_use':
            add(content.get('name').string);
          case 'tool_result':
            collectToolReferences(content.get('content'));
          case 'tool_reference':
            add(extractToolReferenceName(content));
        }
      }
    }
  }

  final choice = request.get('tool_choice');
  if (choice.isObject && choice.get('type').string == 'tool') {
    add(choice.get('name').string);
  }

  return ordered;
}

/// Filters and orders [request]'s `tools` for non-Anthropic upstreams:
/// - Skips `DeferredToolPlaceholder` entries.
/// - Keeps non-deferred (eager) tools first in their original order.
/// - Omits inactive `defer_loading: true` tools and appends activated deferred
///   tools after eager tools in deterministic first-seen activation order so
///   earlier prompt-cache prefixes stay stable across turns.
/// - Fallback protection: when a request declares no eager function tools
///   (e.g. only deferred tools, or only built-in `web_search` plus deferred
///   tools) and no deferred tool is activated, keeps all non-placeholder
///   deferred tools in original order alongside any eager entries rather than
///   dropping every function declaration.
List<JsonValue> selectActiveClaudeTools(JsonValue request) {
  final tools = request.get('tools');
  if (!tools.isArray) return const [];

  final eager = <JsonValue>[];
  final deferred = <JsonValue>[];
  final deferredByName = <String, List<JsonValue>>{};

  for (final tool in tools.array) {
    if (isDeferredToolPlaceholder(tool)) continue;
    if (isDeferredClaudeTool(tool)) {
      deferred.add(tool);
      final name = tool.get('name').string.trim();
      if (name.isNotEmpty) {
        deferredByName.putIfAbsent(name, () => []).add(tool);
      }
    } else {
      eager.add(tool);
    }
  }

  if (deferred.isEmpty) return eager;

  final activatedNames = collectActivatedDeferredToolNames(request);
  final activated = <JsonValue>[];
  for (final name in activatedNames) {
    if (deferredByName[name] case final matched?) {
      activated.addAll(matched);
    }
  }

  final hasEagerFunction = eager.any(
    (tool) => !isClaudeWebSearchToolType(tool.get('type').string),
  );
  if (!hasEagerFunction && activated.isEmpty) {
    return [...eager, ...deferred];
  }
  return [...eager, ...activated];
}

/// `count_tokens`' answer.
Map<String, Object?> claudeInputTokens(int count) => {'input_tokens': count};

/// Wraps [text] as Claude Code wraps instructions in a message, so that
/// another provider takes a system message moved into the conversation as
/// a directive rather than as the user's words.
String systemReminderText(String text) =>
    '<system-reminder>\n$text\n</system-reminder>';

/// A Claude message-level `system` content as reminder text for providers
/// whose conversations hold no system messages; null when it has no text.
String? claudeMessageSystemReminderText(JsonValue content) {
  final parts = _claudeSystemTextParts(content);
  if (parts.isEmpty) return null;
  final text = parts.join('\n');
  if (text.trim().isEmpty) return null;
  return systemReminderText(text);
}

List<String> _claudeSystemTextParts(JsonValue content) {
  if (!content.exists) return const [];
  if (content.isString) {
    final text = content.string;
    if (text.isEmpty || isClaudeCodeAttributionSystemText(text)) {
      return const [];
    }
    return [text];
  }
  if (!content.isArray) return const [];
  return [
    for (final item in content.array)
      if (item.get('type').string == 'text')
        if (item.get('text').string case final text
            when text.isNotEmpty && !isClaudeCodeAttributionSystemText(text))
          text,
  ];
}

/// [content]'s `tool_result` blocks in the order of [toolUseIds], the
/// other blocks where they were. As it was when they do not match one to
/// one.
JsonValue alignClaudeToolResults(JsonValue content, List<String> toolUseIds) {
  if (!content.isArray || toolUseIds.isEmpty) return content;
  final parts = content.array;
  final results = <JsonValue>[];
  final slots = <int>[];
  for (final (i, part) in parts.indexed) {
    if (part.get('type').string == 'tool_result') {
      results.add(part);
      slots.add(i);
    }
  }
  if (results.length != toolUseIds.length) return content;
  final reordered = <JsonValue>[];
  final used = List.filled(results.length, false);
  for (final id in toolUseIds) {
    var matched = -1;
    for (final (i, result) in results.indexed) {
      if (!used[i] && id.isNotEmpty && result.get('tool_use_id').string == id) {
        matched = i;
        break;
      }
    }
    if (matched < 0) return content;
    used[matched] = true;
    reordered.add(results[matched]);
  }
  final ordered = [for (final part in parts) part.value];
  for (final (i, slot) in slots.indexed) {
    ordered[slot] = reordered[i].value;
  }
  return JsonValue(ordered);
}

/// Moves each `tool` message to just after the assistant message whose
/// `tool_calls` it answers, by `tool_call_id`, keeping the order
/// otherwise. Histories that are ambiguous, orphaned or incomplete are left
/// as they are.
List<Map<String, Object?>> alignOpenAIToolCallMessages(
  List<Map<String, Object?>> messages, [
  List<String> extraAmbiguousIds = const [],
]) {
  if (messages.length <= 1) return messages;
  final assistants = <({int index, List<String> ids, bool invalid})>[];
  final assistantByCallId = <String, int>{};
  final ambiguous = <String>{
    for (final id in extraAmbiguousIds)
      if (id.trim().isNotEmpty) id.trim(),
  };
  final toolIndexesByCallId = <String, List<int>>{};
  for (final (i, message) in messages.indexed) {
    final value = JsonValue(message);
    switch (value.get('role').string) {
      case 'assistant':
        final calls = value.get('tool_calls');
        if (!calls.isArray || calls.array.isEmpty) continue;
        final ids = <String>[];
        var hasEmpty = false;
        for (final call in calls.array) {
          final id = call.get('id').string;
          if (id.isEmpty) {
            ambiguous.add('');
            hasEmpty = true;
            continue;
          }
          if (assistantByCallId.containsKey(id)) ambiguous.add(id);
          assistantByCallId[id] = i;
          ids.add(id);
        }
        if (ids.isNotEmpty || hasEmpty) {
          assistants.add((index: i, ids: ids, invalid: hasEmpty));
        }
      case 'tool':
        final id = value.get('tool_call_id').string;
        if (id.isEmpty) {
          ambiguous.add('');
        } else {
          final indexes = toolIndexesByCallId.putIfAbsent(id, () => []);
          indexes.add(i);
          if (indexes.length > 1) ambiguous.add(id);
        }
    }
  }
  if (assistants.isEmpty) return messages;
  final groups = <int, List<int>>{};
  for (final assistant in assistants) {
    if (assistant.invalid) continue;
    final matched = <int>[];
    var eligible = true;
    for (final id in assistant.ids) {
      final indexes = toolIndexesByCallId[id] ?? const [];
      if (ambiguous.contains(id) ||
          indexes.length != 1 ||
          indexes.first <= assistant.index) {
        eligible = false;
        break;
      }
      matched.add(indexes.first);
    }
    if (!eligible) continue;
    matched.sort();
    var adjacent = true;
    for (final (offset, index) in matched.indexed) {
      if (index != assistant.index + offset + 1) {
        adjacent = false;
        break;
      }
    }
    if (!adjacent) groups[assistant.index] = matched;
  }
  if (groups.isEmpty) return messages;
  final moved = {for (final indexes in groups.values) ...indexes};
  return [
    for (final (i, message) in messages.indexed)
      if (!moved.contains(i)) ...[
        message,
        for (final index in groups[i] ?? const <int>[]) messages[index],
      ],
  ];
}
