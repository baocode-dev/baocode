import 'dart:async';

import 'plugin_execution_env.dart';
import 'plugin_host.dart';
import 'protocol.dart';

/// A selectable option offered by a plugin agent kernel (model, mode, or
/// permission level).
class PluginKernelOption {
  const PluginKernelOption({
    required this.id,
    required this.label,
    this.description = '',
    this.caution = false,
  });

  final String id;
  final String label;
  final String description;
  final bool caution;

  factory PluginKernelOption.fromJson(Map<String, Object?> json) =>
      PluginKernelOption(
        id: '${json['id'] ?? ''}',
        label: json['label'] is String && (json['label'] as String).isNotEmpty
            ? json['label'] as String
            : '${json['id'] ?? ''}',
        description: json['description'] is String
            ? json['description'] as String
            : '',
        caution: json['caution'] == true,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    if (description.isNotEmpty) 'description': description,
    if (caution) 'caution': true,
  };
}

/// A slash command advertised by a plugin kernel.
class PluginKernelCommand {
  const PluginKernelCommand({
    required this.name,
    this.description = '',
    this.argumentHint = '',
  });

  final String name;
  final String description;
  final String argumentHint;

  factory PluginKernelCommand.fromJson(Map<String, Object?> json) =>
      PluginKernelCommand(
        name: '${json['name'] ?? ''}',
        description: json['description'] is String
            ? json['description'] as String
            : '',
        argumentHint: json['argumentHint'] is String
            ? json['argumentHint'] as String
            : '',
      );

  Map<String, Object?> toJson() => {
    'name': name,
    if (description.isNotEmpty) 'description': description,
    if (argumentHint.isNotEmpty) 'argumentHint': argumentHint,
  };
}

/// Static capability declaration of a plugin agent kernel.
class PluginKernelCapabilities {
  const PluginKernelCapabilities({
    this.supportsImages = false,
    this.supportsThinking = false,
    this.supportsTools = false,
    this.supportsApproval = false,
    this.supportsQuestions = false,
    this.supportsHandoff = true,
    this.supportsCancel = true,
    this.supportsModelSelection = false,
    this.supportsModeSelection = false,
    this.supportsPermissionSelection = false,
    this.supportsFileEdits = false,
    this.contextWindow,
    this.models = const [],
    this.modes = const [],
    this.permissions = const [],
    this.commands = const [],
  });

  final bool supportsImages;
  final bool supportsThinking;
  final bool supportsTools;
  final bool supportsApproval;
  final bool supportsQuestions;
  final bool supportsHandoff;
  final bool supportsCancel;
  final bool supportsModelSelection;
  final bool supportsModeSelection;
  final bool supportsPermissionSelection;
  final bool supportsFileEdits;
  final int? contextWindow;
  final List<PluginKernelOption> models;
  final List<PluginKernelOption> modes;
  final List<PluginKernelOption> permissions;
  final List<PluginKernelCommand> commands;

  factory PluginKernelCapabilities.fromJson(Map<String, Object?> json) {
    List<PluginKernelOption> readOptions(Object? raw) {
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is Map) PluginKernelOption.fromJson(_asMap(item)),
      ];
    }

    List<PluginKernelCommand> readCommands(Object? raw) {
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is Map) PluginKernelCommand.fromJson(_asMap(item)),
      ];
    }

    final models = readOptions(json['models']);
    final modes = readOptions(json['modes']);
    final permissions = readOptions(json['permissions']);

    return PluginKernelCapabilities(
      supportsImages: json['supportsImages'] == true || json['images'] == true,
      supportsThinking:
          json['supportsThinking'] == true || json['thinking'] == true,
      supportsTools: json['supportsTools'] == true || json['tools'] == true,
      supportsApproval:
          json['supportsApproval'] == true || json['approval'] == true,
      supportsQuestions:
          json['supportsQuestions'] == true || json['questions'] == true,
      supportsHandoff:
          json['supportsHandoff'] != false && json['handoff'] != false,
      supportsCancel:
          json['supportsCancel'] != false && json['cancel'] != false,
      supportsModelSelection:
          json['supportsModelSelection'] == true || models.isNotEmpty,
      supportsModeSelection:
          json['supportsModeSelection'] == true || modes.isNotEmpty,
      supportsPermissionSelection:
          json['supportsPermissionSelection'] == true || permissions.isNotEmpty,
      supportsFileEdits:
          json['supportsFileEdits'] == true || json['fileEdits'] == true,
      contextWindow: json['contextWindow'] is num
          ? (json['contextWindow'] as num).toInt()
          : null,
      models: List.unmodifiable(models),
      modes: List.unmodifiable(modes),
      permissions: List.unmodifiable(permissions),
      commands: List.unmodifiable(readCommands(json['commands'])),
    );
  }

  Map<String, Object?> toJson() => {
    'supportsImages': supportsImages,
    'supportsThinking': supportsThinking,
    'supportsTools': supportsTools,
    'supportsApproval': supportsApproval,
    'supportsQuestions': supportsQuestions,
    'supportsHandoff': supportsHandoff,
    'supportsCancel': supportsCancel,
    'supportsModelSelection': supportsModelSelection,
    'supportsModeSelection': supportsModeSelection,
    'supportsPermissionSelection': supportsPermissionSelection,
    'supportsFileEdits': supportsFileEdits,
    if (contextWindow != null) 'contextWindow': contextWindow,
    if (models.isNotEmpty) 'models': [for (final o in models) o.toJson()],
    if (modes.isNotEmpty) 'modes': [for (final o in modes) o.toJson()],
    if (permissions.isNotEmpty)
      'permissions': [for (final o in permissions) o.toJson()],
    if (commands.isNotEmpty)
      'commands': [for (final c in commands) c.toJson()],
  };
}

/// Metadata for an agent kernel registered via `ctx.kernels.provide`.
class PluginKernelInfo {
  const PluginKernelInfo({
    required this.id,
    required this.pluginId,
    required this.label,
    this.icon,
    this.description,
    this.capabilities = const PluginKernelCapabilities(),
    this.metadata = const {},
  });

  final String id;
  final String pluginId;
  final String label;
  final String? icon;
  final String? description;
  final PluginKernelCapabilities capabilities;
  final Map<String, Object?> metadata;

  factory PluginKernelInfo.fromSpec({
    required String id,
    required String pluginId,
    required Map<String, Object?> spec,
  }) => PluginKernelInfo(
    id: id,
    pluginId: pluginId,
    label: spec['label'] is String && (spec['label'] as String).isNotEmpty
        ? spec['label'] as String
        : id,
    icon: spec['icon'] is String ? spec['icon'] as String : null,
    description: spec['description'] is String
        ? spec['description'] as String
        : null,
    capabilities: PluginKernelCapabilities.fromJson(_asMap(spec['capabilities'])),
    metadata: _asMap(spec['metadata']),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'pluginId': pluginId,
    'label': label,
    if (icon != null) 'icon': icon,
    if (description != null) 'description': description,
    'capabilities': capabilities.toJson(),
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

/// Parameters passed when starting a plugin kernel session.
class PluginKernelSessionOptions {
  const PluginKernelSessionOptions({
    required this.kernelId,
    this.cwd,
    this.handoffMarkdown,
    this.proxyUrl,
    this.proxyToken,
    this.settings = const {},
    this.workspaceFolders = const [],
    this.resumeSessionId,
    this.onAsk,
    this.environment,
  });

  final String kernelId;
  final String? cwd;
  final String? handoffMarkdown;
  final String? proxyUrl;
  final String? proxyToken;
  final Map<String, Object?> settings;
  final List<String> workspaceFolders;
  final String? resumeSessionId;

  /// Callback invoked whenever the plugin calls `session.ask(req)`.
  final PluginKernelAskHandler? onAsk;

  /// Optional explicit execution environment (local or SSH remote) overriding
  /// [KernelPluginBridge.environmentResolver] for this session.
  final PluginExecutionEnvironment? environment;

  Map<String, Object?> toJson() => {
    'kernelId': kernelId,
    if (cwd != null) 'cwd': cwd,
    if (handoffMarkdown != null) 'handoff': handoffMarkdown,
    if (proxyUrl != null) 'proxyUrl': proxyUrl,
    if (proxyToken != null) 'proxyToken': proxyToken,
    if (settings.isNotEmpty) 'settings': settings,
    if (workspaceFolders.isNotEmpty) 'workspaceFolders': workspaceFolders,
    if (resumeSessionId != null) 'resumeSessionId': resumeSessionId,
  };
}

/// Image attachment sent as part of a [PluginKernelTurn].
class PluginKernelImage {
  const PluginKernelImage({
    required this.mediaType,
    required this.base64Data,
    this.name,
  });

  final String mediaType;
  final String base64Data;
  final String? name;

  Map<String, Object?> toJson() => {
    'mediaType': mediaType,
    'base64Data': base64Data,
    if (name != null) 'name': name,
  };
}

/// One user turn sent to a plugin kernel session.
class PluginKernelTurn {
  const PluginKernelTurn({
    required this.id,
    required this.text,
    this.mentions = const [],
    this.notes = const [],
    this.images = const [],
    this.settings = const {},
  });

  final String id;
  final String text;
  final List<String> mentions;
  final List<String> notes;
  final List<PluginKernelImage> images;
  final Map<String, Object?> settings;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    if (mentions.isNotEmpty) 'mentions': mentions,
    if (notes.isNotEmpty) 'notes': notes,
    if (images.isNotEmpty) 'images': [for (final img in images) img.toJson()],
    if (settings.isNotEmpty) 'settings': settings,
  };
}

class PluginAskQuestionOption {
  const PluginAskQuestionOption({required this.label, this.description = ''});

  final String label;
  final String description;

  factory PluginAskQuestionOption.fromJson(Map<String, Object?> json) =>
      PluginAskQuestionOption(
        label: '${json['label'] ?? ''}',
        description: json['description'] is String
            ? json['description'] as String
            : '',
      );
}

class PluginAskQuestion {
  const PluginAskQuestion({
    required this.prompt,
    this.header = '',
    this.options = const [],
    this.allowMultiple = false,
    this.allowOther = true,
  });

  final String prompt;
  final String header;
  final List<PluginAskQuestionOption> options;
  final bool allowMultiple;
  final bool allowOther;

  factory PluginAskQuestion.fromJson(Map<String, Object?> json) {
    final rawOpts = json['options'];
    return PluginAskQuestion(
      prompt: '${json['prompt'] ?? ''}',
      header: json['header'] is String ? json['header'] as String : '',
      options: rawOpts is List
          ? [
              for (final item in rawOpts)
                if (item is Map)
                  PluginAskQuestionOption.fromJson(_asMap(item)),
            ]
          : const [],
      allowMultiple: json['allowMultiple'] == true,
      allowOther: json['allowOther'] != false,
    );
  }
}

/// Interactive approval or question request suspended by a plugin kernel via
/// `session.ask(req)`.
class PluginAskRequest {
  const PluginAskRequest({
    required this.requestId,
    required this.sessionId,
    required this.kind,
    required this.title,
    this.toolName,
    this.reason,
    this.command,
    this.diffPath,
    this.previewText,
    this.alwaysAllowLabel,
    this.questions = const [],
    this.metadata = const {},
  });

  final String requestId;
  final String sessionId;

  /// `'approval'` or `'question'`.
  final String kind;
  final String title;
  final String? toolName;
  final String? reason;
  final String? command;
  final String? diffPath;
  final String? previewText;
  final String? alwaysAllowLabel;
  final List<PluginAskQuestion> questions;
  final Map<String, Object?> metadata;

  factory PluginAskRequest.fromJson(Map<String, Object?> json) {
    final rawQuestions = json['questions'];
    return PluginAskRequest(
      requestId: '${json['requestId'] ?? ''}',
      sessionId: '${json['sessionId'] ?? ''}',
      kind: json['kind'] is String ? json['kind'] as String : 'approval',
      title: '${json['title'] ?? ''}',
      toolName: json['toolName'] is String ? json['toolName'] as String : null,
      reason: json['reason'] is String ? json['reason'] as String : null,
      command: json['command'] is String ? json['command'] as String : null,
      diffPath: json['diffPath'] is String ? json['diffPath'] as String : null,
      previewText: json['previewText'] is String
          ? json['previewText'] as String
          : null,
      alwaysAllowLabel: json['alwaysAllowLabel'] is String
          ? json['alwaysAllowLabel'] as String
          : null,
      questions: rawQuestions is List
          ? [
              for (final item in rawQuestions)
                if (item is Map) PluginAskQuestion.fromJson(_asMap(item)),
            ]
          : const [],
      metadata: _asMap(json['metadata']),
    );
  }
}

/// Host response resuming a suspended `session.ask(req)` inside the plugin.
class PluginAskResponse {
  const PluginAskResponse.approval({
    required this.decision,
    this.message,
  }) : kind = 'approval',
       picks = const [],
       skipped = false;

  const PluginAskResponse.question({
    required this.picks,
    this.skipped = false,
  }) : kind = 'question',
       decision = null,
       message = null;

  final String kind;

  /// `'allow_once'`, `'allow_always'`, or `'deny'`.
  final String? decision;
  final String? message;
  final List<List<String>> picks;
  final bool skipped;

  bool get approved => decision == 'allow_once' || decision == 'allow_always';

  Map<String, Object?> toJson() => switch (kind) {
    'question' => {
      'kind': 'question',
      'picks': picks,
      'skipped': skipped,
    },
    _ => {
      'kind': 'approval',
      'decision': decision ?? 'deny',
      'approved': approved,
      if (message != null) 'message': message,
    },
  };
}

typedef PluginKernelAskHandler =
    Future<PluginAskResponse> Function(PluginAskRequest request);

/// Standard strongly typed events emitted by a plugin kernel turn stream.
sealed class PluginKernelEvent {
  const PluginKernelEvent();

  Map<String, Object?> toJson();

  factory PluginKernelEvent.fromJson(Map<String, Object?> json) {
    final type = '${json['type'] ?? ''}';
    return switch (type) {
      'text' => PluginTextEvent(
        text: '${json['text'] ?? ''}',
        itemId: json['itemId'] is String ? json['itemId'] as String : null,
      ),
      'thinking' => PluginThinkingEvent(
        text: '${json['text'] ?? ''}',
        itemId: json['itemId'] is String ? json['itemId'] as String : null,
        tokens: json['tokens'] is num ? (json['tokens'] as num).toInt() : null,
      ),
      'tool_start' => PluginToolStartEvent(
        toolCallId: '${json['toolCallId'] ?? json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        input: _asMap(json['input']),
        title: json['title'] is String ? json['title'] as String : null,
      ),
      'tool_input_delta' => PluginToolInputDeltaEvent(
        toolCallId: '${json['toolCallId'] ?? json['id'] ?? ''}',
        partialJson: json['partialJson'] is String
            ? json['partialJson'] as String
            : null,
        input: json['input'] is Map ? _asMap(json['input']) : null,
        title: json['title'] is String ? json['title'] as String : null,
        outputDelta: json['outputDelta'] is String
            ? json['outputDelta'] as String
            : null,
      ),
      'tool_end' => PluginToolEndEvent(
        toolCallId: '${json['toolCallId'] ?? json['id'] ?? ''}',
        output: json['output'],
        isError: json['isError'] == true,
        metadata: _asMap(json['metadata']),
      ),
      'file_edit' || 'file_edited' => PluginFileEditEvent(
        path: '${json['path'] ?? ''}',
        kind: json['kind'] is String ? json['kind'] as String : 'modified',
        diff: json['diff'] is String ? json['diff'] as String : null,
        originalContent: json['originalContent'] is String
            ? json['originalContent'] as String
            : null,
      ),
      'plan_written' => PluginPlanWrittenEvent(
        path: json['path'] is String ? json['path'] as String : null,
        entries: json['entries'] is List
            ? [
                for (final item in json['entries'] as List)
                  if (item is Map) PluginPlanEntry.fromJson(_asMap(item)),
              ]
            : const [],
      ),
      'usage' => PluginUsageEvent.fromJson(json),
      'activity' => PluginActivityEvent(
        activity: json['activity'] is String
            ? json['activity'] as String
            : null,
      ),
      'session_id' => PluginSessionIdEvent(
        sessionId: '${json['sessionId'] ?? json['externalSessionId'] ?? ''}',
      ),
      'session_renamed' => PluginSessionRenamedEvent(
        title: '${json['title'] ?? ''}',
        automatic: json['automatic'] != false,
      ),
      'error' => PluginErrorEvent(
        message: '${json['message'] ?? 'Unknown kernel error'}',
        code: json['code'] is String ? json['code'] as String : null,
        recoverable: json['recoverable'] == true,
      ),
      'done' => PluginDoneEvent(
        interrupted: json['interrupted'] == true,
        durationMs: json['durationMs'] is num
            ? (json['durationMs'] as num).toInt()
            : null,
        usage: json['usage'] is Map
            ? PluginUsageEvent.fromJson(_asMap(json['usage']))
            : null,
      ),
      _ => PluginErrorEvent(
        code: 'UNKNOWN_EVENT',
        message: 'Unknown kernel event type "$type"',
        recoverable: true,
      ),
    };
  }
}

final class PluginTextEvent extends PluginKernelEvent {
  const PluginTextEvent({required this.text, this.itemId});

  final String text;
  final String? itemId;

  @override
  Map<String, Object?> toJson() => {
    'type': 'text',
    'text': text,
    if (itemId != null) 'itemId': itemId,
  };
}

final class PluginThinkingEvent extends PluginKernelEvent {
  const PluginThinkingEvent({required this.text, this.itemId, this.tokens});

  final String text;
  final String? itemId;
  final int? tokens;

  @override
  Map<String, Object?> toJson() => {
    'type': 'thinking',
    'text': text,
    if (itemId != null) 'itemId': itemId,
    if (tokens != null) 'tokens': tokens,
  };
}

final class PluginToolStartEvent extends PluginKernelEvent {
  const PluginToolStartEvent({
    required this.toolCallId,
    required this.name,
    this.input = const {},
    this.title,
  });

  final String toolCallId;
  final String name;
  final Map<String, Object?> input;
  final String? title;

  @override
  Map<String, Object?> toJson() => {
    'type': 'tool_start',
    'toolCallId': toolCallId,
    'name': name,
    if (input.isNotEmpty) 'input': input,
    if (title != null) 'title': title,
  };
}

final class PluginToolInputDeltaEvent extends PluginKernelEvent {
  const PluginToolInputDeltaEvent({
    required this.toolCallId,
    this.partialJson,
    this.input,
    this.title,
    this.outputDelta,
  });

  final String toolCallId;
  final String? partialJson;
  final Map<String, Object?>? input;
  final String? title;
  final String? outputDelta;

  @override
  Map<String, Object?> toJson() => {
    'type': 'tool_input_delta',
    'toolCallId': toolCallId,
    if (partialJson != null) 'partialJson': partialJson,
    if (input != null && input!.isNotEmpty) 'input': input,
    if (title != null) 'title': title,
    if (outputDelta != null) 'outputDelta': outputDelta,
  };
}

class PluginPlanEntry {
  const PluginPlanEntry({
    this.id,
    required this.content,
    this.status = 'pending',
    this.priority,
  });

  final String? id;
  final String content;
  final String status;
  final String? priority;

  factory PluginPlanEntry.fromJson(Map<String, Object?> json) =>
      PluginPlanEntry(
        id: json['id'] is String ? json['id'] as String : null,
        content: '${json['content'] ?? ''}',
        status: json['status'] is String ? json['status'] as String : 'pending',
        priority: json['priority'] is String
            ? json['priority'] as String
            : null,
      );

  Map<String, Object?> toJson() => {
    if (id != null) 'id': id,
    'content': content,
    'status': status,
    if (priority != null) 'priority': priority,
  };
}

final class PluginPlanWrittenEvent extends PluginKernelEvent {
  const PluginPlanWrittenEvent({
    this.path,
    this.entries = const [],
  });

  final String? path;
  final List<PluginPlanEntry> entries;

  @override
  Map<String, Object?> toJson() => {
    'type': 'plan_written',
    if (path != null) 'path': path,
    if (entries.isNotEmpty) 'entries': [for (final e in entries) e.toJson()],
  };
}

final class PluginToolEndEvent extends PluginKernelEvent {
  const PluginToolEndEvent({
    required this.toolCallId,
    this.output,
    this.isError = false,
    this.metadata = const {},
  });

  final String toolCallId;
  final Object? output;
  final bool isError;
  final Map<String, Object?> metadata;

  @override
  Map<String, Object?> toJson() => {
    'type': 'tool_end',
    'toolCallId': toolCallId,
    if (output != null) 'output': output,
    if (isError) 'isError': true,
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

final class PluginFileEditEvent extends PluginKernelEvent {
  const PluginFileEditEvent({
    required this.path,
    this.kind = 'modified',
    this.diff,
    this.originalContent,
  });

  final String path;
  final String kind;
  final String? diff;
  final String? originalContent;

  @override
  Map<String, Object?> toJson() => {
    'type': 'file_edit',
    'path': path,
    'kind': kind,
    if (diff != null) 'diff': diff,
    if (originalContent != null) 'originalContent': originalContent,
  };
}

final class PluginUsageEvent extends PluginKernelEvent {
  const PluginUsageEvent({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
    this.costUsd,
    this.contextWindow,
  });

  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final double? costUsd;
  final int? contextWindow;

  factory PluginUsageEvent.fromJson(Map<String, Object?> json) =>
      PluginUsageEvent(
        inputTokens: json['inputTokens'] is num
            ? (json['inputTokens'] as num).toInt()
            : 0,
        outputTokens: json['outputTokens'] is num
            ? (json['outputTokens'] as num).toInt()
            : 0,
        cacheReadTokens: json['cacheReadTokens'] is num
            ? (json['cacheReadTokens'] as num).toInt()
            : 0,
        cacheWriteTokens: json['cacheWriteTokens'] is num
            ? (json['cacheWriteTokens'] as num).toInt()
            : 0,
        costUsd: json['costUsd'] is num
            ? (json['costUsd'] as num).toDouble()
            : null,
        contextWindow: json['contextWindow'] is num
            ? (json['contextWindow'] as num).toInt()
            : null,
      );

  @override
  Map<String, Object?> toJson() => {
    'type': 'usage',
    'inputTokens': inputTokens,
    'outputTokens': outputTokens,
    if (cacheReadTokens != 0) 'cacheReadTokens': cacheReadTokens,
    if (cacheWriteTokens != 0) 'cacheWriteTokens': cacheWriteTokens,
    if (costUsd != null) 'costUsd': costUsd,
    if (contextWindow != null) 'contextWindow': contextWindow,
  };
}

final class PluginActivityEvent extends PluginKernelEvent {
  const PluginActivityEvent({this.activity});

  final String? activity;

  @override
  Map<String, Object?> toJson() => {
    'type': 'activity',
    'activity': activity,
  };
}

/// Reports the backend CLI's native session/thread identifier (e.g. Claude
/// `session_id`, ACP `sessionId`, Codex `threadId`) so the host asset store can
/// persist it in `kernelSessionRefs` for in-place same-kernel resume.
final class PluginSessionIdEvent extends PluginKernelEvent {
  const PluginSessionIdEvent({required this.sessionId});

  final String sessionId;

  @override
  Map<String, Object?> toJson() => {
    'type': 'session_id',
    'sessionId': sessionId,
  };
}

final class PluginSessionRenamedEvent extends PluginKernelEvent {
  const PluginSessionRenamedEvent({required this.title, this.automatic = true});

  final String title;
  final bool automatic;

  @override
  Map<String, Object?> toJson() => {
    'type': 'session_renamed',
    'title': title,
    'automatic': automatic,
  };
}

final class PluginErrorEvent extends PluginKernelEvent {
  const PluginErrorEvent({
    required this.message,
    this.code,
    this.recoverable = false,
  });

  final String message;
  final String? code;
  final bool recoverable;

  @override
  Map<String, Object?> toJson() => {
    'type': 'error',
    'message': message,
    if (code != null) 'code': code,
    if (recoverable) 'recoverable': true,
  };
}

final class PluginDoneEvent extends PluginKernelEvent {
  const PluginDoneEvent({
    this.interrupted = false,
    this.durationMs,
    this.usage,
  });

  final bool interrupted;
  final int? durationMs;
  final PluginUsageEvent? usage;

  @override
  Map<String, Object?> toJson() => {
    'type': 'done',
    if (interrupted) 'interrupted': true,
    if (durationMs != null) 'durationMs': durationMs,
    if (usage != null) 'usage': usage!.toJson(),
  };
}

/// Live handle to an active plugin kernel session.
class PluginKernelSessionHandle {
  PluginKernelSessionHandle(
    this._bridge, {
    required this.sessionId,
    required this.kernelId,
    required this.pluginId,
    this.metadata = const {},
    this._externalSessionId,
  });

  final KernelPluginBridge _bridge;
  final String sessionId;
  final String kernelId;
  final String pluginId;
  final Map<String, Object?> metadata;
  String? _externalSessionId;

  /// Backend-native session/thread id reported by the plugin (either eagerly
  /// via `KernelSession.externalSessionId` / `metadata['externalSessionId']` or
  /// dynamically via `{ type: 'session_id', sessionId }`).
  String? get externalSessionId => _externalSessionId;

  void _updateExternalSessionId(String id) {
    if (id.isNotEmpty) {
      _externalSessionId = id;
    }
  }

  Stream<PluginKernelEvent> sendTurn(
    PluginKernelTurn turn, {
    PluginCancellationToken? cancelToken,
  }) => _bridge
      .sendTurn(sessionId, turn, cancelToken: cancelToken)
      .map((event) {
        if (event is PluginSessionIdEvent) {
          _updateExternalSessionId(event.sessionId);
        }
        return event;
      });

  Future<void> updateSettings(Map<String, Object?> settings) =>
      _bridge.updateSessionSettings(sessionId, settings);

  Future<void> cancelTurn(String turnId, {String? reason}) =>
      _bridge.cancelTurn(sessionId, turnId, reason: reason);

  Future<void> dispose() => _bridge.disposeSession(sessionId);
}

/// Strongly typed bridge exposed to BaoCode's `lib/kernel/`.
class KernelPluginBridge {
  KernelPluginBridge(this._host, {this.environmentResolver}) {
    _host
      ..registerHostCallHandler('session.ask', _handleSessionAsk)
      ..registerHostCallHandler('env.which', _handleEnvWhich)
      ..registerHostCallHandler('env.spawn', _handleEnvSpawn)
      ..registerHostCallHandler('env.process.write', _handleEnvProcessWrite)
      ..registerHostCallHandler(
        'env.process.closeStdin',
        _handleEnvProcessCloseStdin,
      )
      ..registerHostCallHandler('env.process.kill', _handleEnvProcessKill)
      ..registerHostCallHandler('env.fs.readText', _handleEnvFsReadText)
      ..registerHostCallHandler('env.fs.writeText', _handleEnvFsWriteText)
      ..registerHostCallHandler('env.fs.exists', _handleEnvFsExists)
      ..registerHostCallHandler('env.fs.listDir', _handleEnvFsListDir)
      ..registerHostCallHandler('env.fs.stat', _handleEnvFsStat)
      ..registerHostCallHandler('env.fs.mkdir', _handleEnvFsMkdir)
      ..registerHostCallHandler('env.fs.remove', _handleEnvFsRemove);
  }

  final PluginHost _host;

  /// Resolves the [PluginExecutionEnvironment] (local or SSH remote) for each
  /// new session based on its `cwd`. When null, defaults to
  /// [LocalExecutionEnvironment].
  PluginExecutionEnvironmentResolver? environmentResolver;

  final Map<String, _SessionBinding> _sessions = {};
  final Map<String, PluginCancellationToken> _activeTurnTokens = {};
  final Map<String, _ManagedProcess> _processes = {};

  /// Synchronous snapshot of currently registered plugin kernels.
  List<PluginKernelInfo> get kernels => _host.registeredKernels;

  /// Number of currently tracked live sessions on this bridge.
  int get activeSessionCount => _sessions.length;

  /// Number of currently tracked live child processes spawned via `host.spawn`.
  int get activeProcessCount => _processes.length;

  /// Clears cached session bindings, cancels active turn tokens, and terminates
  /// any live spawned child processes when the underlying Bun process stops or
  /// crashes.
  void resetOnProcessStopped([String? reason]) {
    for (final binding in _sessions.values) {
      binding.disposing = true;
    }
    _sessions.clear();
    final tokens = List<PluginCancellationToken>.of(_activeTurnTokens.values);
    _activeTurnTokens.clear();
    for (final token in tokens) {
      token.cancel(reason ?? 'Plugin host stopped');
    }
    final liveProcesses = List<_ManagedProcess>.of(_processes.values);
    _processes.clear();
    for (final managed in liveProcesses) {
      unawaited(_terminateManagedProcess(managed));
    }
  }

  /// Ensures the plugin host is started (if enabled plugins exist) and returns
  /// all registered plugin kernels.
  Future<List<PluginKernelInfo>> listKernels() async {
    await _host.ensureStarted();
    return kernels;
  }

  /// Looks up a registered plugin kernel by [kernelId].
  PluginKernelInfo? findKernel(String kernelId) {
    for (final kernel in kernels) {
      if (kernel.id == kernelId) return kernel;
    }
    return null;
  }

  /// Creates a new plugin kernel session, wiring [PluginKernelSessionOptions.onAsk]
  /// to handle `session.ask(req)` approval/question suspensions and binding a
  /// location-transparent [PluginExecutionEnvironment] for `host.spawn` / `host.fs`.
  Future<PluginKernelSessionHandle> createSession(
    PluginKernelSessionOptions options, {
    PluginCancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    await _host.ensureStarted();
    cancelToken?.throwIfCancelled();

    final env =
        options.environment ??
        await (environmentResolver?.call(options.cwd) ??
            Future<PluginExecutionEnvironment>.value(
              LocalExecutionEnvironment(defaultCwd: options.cwd),
            ));
    cancelToken?.throwIfCancelled();

    final effectiveCwd = options.cwd != null
        ? env.normalizePath(options.cwd!)
        : null;
    final effectiveWorkspaceFolders = [
      for (final folder in options.workspaceFolders) env.normalizePath(folder),
    ];
    String? effectiveProxyUrl = options.proxyUrl;
    if (effectiveProxyUrl != null && effectiveProxyUrl.isNotEmpty) {
      effectiveProxyUrl = await env.resolveProxyUrl(effectiveProxyUrl);
      cancelToken?.throwIfCancelled();
    }

    final sessionId = _host.nextId('ksess_${options.kernelId}');
    final knownPluginId = findKernel(options.kernelId)?.pluginId ?? '';
    final binding = _SessionBinding(
      sessionId: sessionId,
      kernelId: options.kernelId,
      pluginId: knownPluginId,
      env: env,
      onAsk: options.onAsk,
    );
    // Register BEFORE calling kernels.createSession so plugins can invoke
    // `host.which`, `host.fs.*`, `host.spawn`, or `session.ask` during
    // `createSession(input)`.
    _sessions[sessionId] = binding;

    final params = <String, Object?>{
      ...options.toJson(),
      'sessionId': sessionId,
      'platform': env.platform.toJson(),
      'cwd': ?effectiveCwd,
      'proxyUrl': ?effectiveProxyUrl,
      if (effectiveWorkspaceFolders.isNotEmpty)
        'workspaceFolders': effectiveWorkspaceFolders,
    };

    final Map<String, Object?> map;
    try {
      final raw = await _host.callRpc(
        'kernels.createSession',
        params,
        cancelToken: cancelToken,
      );
      map = _asMap(raw);
    } on Object {
      binding.disposing = true;
      _sessions.remove(sessionId);
      await _killSessionProcesses(sessionId);
      rethrow;
    }

    final returnedSessionId = '${map['sessionId'] ?? sessionId}';
    if (returnedSessionId.isEmpty) {
      binding.disposing = true;
      _sessions.remove(sessionId);
      await _killSessionProcesses(sessionId);
      throw const PluginHostException(
        code: 'INVALID_SESSION',
        message: 'kernels.createSession did not return a sessionId.',
      );
    }
    final pluginId = '${map['pluginId'] ?? knownPluginId}';
    if (binding.pluginId.isEmpty && pluginId.isNotEmpty) {
      binding.pluginId = pluginId;
    }
    if (returnedSessionId != sessionId) {
      _sessions.remove(sessionId);
      _sessions[returnedSessionId] = binding;
    }
    final metadata = _asMap(map['metadata']);
    final rawExternalId =
        map['externalSessionId'] ??
        metadata['externalSessionId'] ??
        metadata['sessionId'];
    final externalSessionId =
        rawExternalId is String && rawExternalId.isNotEmpty
        ? rawExternalId
        : null;

    return PluginKernelSessionHandle(
      this,
      sessionId: returnedSessionId,
      kernelId: options.kernelId,
      pluginId: pluginId,
      metadata: metadata,
      externalSessionId: externalSessionId,
    );
  }

  /// Sends [turn] to an active plugin kernel session and streams its
  /// [PluginKernelEvent] output.
  Stream<PluginKernelEvent> sendTurn(
    String sessionId,
    PluginKernelTurn turn, {
    PluginCancellationToken? cancelToken,
  }) {
    final effectiveToken = cancelToken ?? PluginCancellationToken();
    final key = _turnKey(sessionId, turn.id);
    _activeTurnTokens[key] = effectiveToken;

    final rawStream = _host.openStream(
      'kernels.sendTurn',
      {
        'sessionId': sessionId,
        'turn': turn.toJson(),
      },
      callId: key,
      cancelToken: effectiveToken,
    );

    return Stream<PluginKernelEvent>.multi((controller) {
      var streamTerminated = false;
      final sub = rawStream.listen(
        (chunk) => controller.add(PluginKernelEvent.fromJson(_asMap(chunk))),
        onError: (Object error, StackTrace stack) {
          streamTerminated = true;
          controller.addError(error, stack);
        },
        onDone: () {
          streamTerminated = true;
          _activeTurnTokens.remove(key);
          controller.close();
        },
      );
      controller
        ..onPause = sub.pause
        ..onResume = sub.resume
        ..onCancel = () async {
          _activeTurnTokens.remove(key);
          if (!streamTerminated) {
            effectiveToken.cancel('Turn stream cancelled');
          }
          await sub.cancel();
        };
    });
  }

  /// Updates dynamic settings (e.g. model / mode / permission) on a live
  /// session.
  Future<void> updateSessionSettings(
    String sessionId,
    Map<String, Object?> settings,
  ) async {
    await _host.callRpc('kernels.updateSettings', {
      'sessionId': sessionId,
      'settings': settings,
    });
  }

  /// Cancels an active turn on [sessionId], firing its `AbortSignal` inside Bun.
  Future<void> cancelTurn(
    String sessionId,
    String turnId, {
    String? reason,
  }) async {
    final key = _turnKey(sessionId, turnId);
    final token = _activeTurnTokens.remove(key);
    if (token != null) {
      token.cancel(reason ?? 'Turn cancelled');
    } else if (_host.isRunning) {
      _host.sendCancel(key, callId: key, reason: reason ?? 'Turn cancelled');
    }
    if (_host.isRunning) {
      try {
        await _host.callRpc('kernels.cancelTurn', {
          'sessionId': sessionId,
          'turnId': turnId,
          'reason': ?reason,
        });
      } on PluginHostException {
        // Turn may already have ended concurrently with cancellation.
      }
    }
  }

  /// Disposes [sessionId] in Bun, detaches its `session.ask` callback, and
  /// reaps any lingering child processes spawned by the session.
  Future<void> disposeSession(String sessionId) async {
    final binding = _sessions[sessionId];
    if (binding != null) {
      binding.disposing = true;
    }
    final matchingTurns = [
      for (final key in _activeTurnTokens.keys)
        if (key.startsWith('$sessionId:')) key,
    ];
    for (final key in matchingTurns) {
      _activeTurnTokens.remove(key)?.cancel('Session disposed');
    }
    try {
      if (_host.isRunning) {
        await _host.callRpc('kernels.disposeSession', {'sessionId': sessionId});
      }
    } finally {
      _sessions.remove(sessionId);
      await _killSessionProcesses(sessionId);
    }
  }

  _SessionBinding _requireSession(HostCallMessage msg) {
    final sessionId = msg.params['sessionId'];
    if (sessionId is! String || sessionId.isEmpty) {
      throw PluginHostException(
        code: 'INVALID_PARAMS',
        message: '${msg.method} requires a non-empty "sessionId".',
      );
    }
    final binding = _sessions[sessionId];
    if (binding == null) {
      throw PluginHostException(
        code: 'UNKNOWN_SESSION',
        message: 'No active kernel session "$sessionId" for ${msg.method}.',
      );
    }
    if (binding.pluginId.isNotEmpty && binding.pluginId != msg.pluginId) {
      throw PluginHostException(
        code: 'FORBIDDEN_SESSION',
        message:
            'Plugin "${msg.pluginId}" cannot call ${msg.method} on session '
            'owned by "${binding.pluginId}".',
      );
    }
    return binding;
  }

  _ManagedProcess _requireProcess(HostCallMessage msg) {
    final binding = _requireSession(msg);
    final procId = msg.params['procId'];
    if (procId is! String || procId.isEmpty) {
      throw PluginHostException(
        code: 'INVALID_PARAMS',
        message: '${msg.method} requires a non-empty "procId".',
      );
    }
    final managed = _processes[procId];
    if (managed == null) {
      throw PluginHostException(
        code: 'PROCESS_NOT_FOUND',
        message: 'No active process "$procId" for ${msg.method}.',
      );
    }
    if (managed.sessionId != binding.sessionId ||
        managed.pluginId != msg.pluginId) {
      throw PluginHostException(
        code: 'FORBIDDEN_PROCESS',
        message:
            'Plugin "${msg.pluginId}" cannot access process "$procId" owned '
            'by "${managed.pluginId}".',
      );
    }
    return managed;
  }

  Future<Object?> _handleSessionAsk(HostCallMessage msg) async {
    final req = PluginAskRequest.fromJson(msg.params);
    final binding = _sessions[req.sessionId];
    if (binding == null) {
      throw PluginHostException(
        code: 'UNKNOWN_SESSION',
        message: 'No active kernel session "${req.sessionId}" for session.ask.',
      );
    }
    if (binding.pluginId.isNotEmpty && binding.pluginId != msg.pluginId) {
      throw PluginHostException(
        code: 'FORBIDDEN_SESSION',
        message:
            'Plugin "${msg.pluginId}" cannot call session.ask on session owned by "${binding.pluginId}".',
      );
    }
    if (binding.disposing) {
      return const PluginAskResponse.approval(
        decision: 'deny',
        message: 'Session is disposing.',
      ).toJson();
    }
    final handler = binding.onAsk;
    if (handler == null) {
      return const PluginAskResponse.approval(
        decision: 'deny',
        message: 'No approval handler configured on host.',
      ).toJson();
    }
    final answer = await handler(req);
    return answer.toJson();
  }

  // --- Host execution environment handlers (env.*) ---------------------------

  Future<Object?> _handleEnvWhich(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final executable = msg.params['executable'];
    if (executable is! String || executable.trim().isEmpty) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'env.which requires a non-empty string "executable".',
      );
    }
    return binding.env.which(executable);
  }

  bool _isSessionLive(_SessionBinding binding) =>
      !binding.disposing &&
      identical(_sessions[binding.sessionId], binding) &&
      _host.isRunning;

  Future<Object?> _handleEnvSpawn(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    if (!_isSessionLive(binding)) {
      throw const PluginCancelledException('Session is disposing.');
    }
    final procIdRaw = msg.params['procId'];
    final procId = procIdRaw is String && procIdRaw.isNotEmpty
        ? procIdRaw
        : _host.nextId('proc');
    if (_processes.containsKey(procId)) {
      throw PluginHostException(
        code: 'DUPLICATE_PROCESS_ID',
        message: 'Process id "$procId" is already active.',
      );
    }
    final executable = msg.params['executable'];
    if (executable is! String || executable.trim().isEmpty) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'env.spawn requires a non-empty string "executable".',
      );
    }
    final rawArgs = msg.params['args'];
    final args = rawArgs is List ? [for (final a in rawArgs) '$a'] : <String>[];
    final cwd = msg.params['cwd'] is String
        ? binding.env.normalizePath(msg.params['cwd'] as String)
        : null;
    final rawEnv = msg.params['env'];
    final envMap = rawEnv is Map
        ? <String, String>{
            for (final entry in rawEnv.entries)
              '${entry.key}': '${entry.value ?? ''}',
          }
        : const <String, String>{};
    final rawTempFiles = msg.params['tempFiles'];
    final tempFilesMap = rawTempFiles is Map
        ? <String, String>{
            for (final entry in rawTempFiles.entries)
              '${entry.key}': '${entry.value ?? ''}',
          }
        : const <String, String>{};

    final proc = await binding.env.spawn(
      executable,
      args,
      options: PluginSpawnOptions(
        cwd: cwd,
        env: envMap,
        tempFiles: tempFilesMap,
      ),
    );

    if (!_isSessionLive(binding)) {
      await _terminateProcess(proc);
      throw const PluginCancelledException('Session disposed during spawn.');
    }

    final outSub = proc.stdout.listen(
      (chunk) {
        if (chunk.isNotEmpty) {
          _host.sendProcessEvent(
            ProcessEventMessage(
              procId: procId,
              event: 'stdout',
              data: chunk,
            ),
          );
        }
      },
      onError: (Object _) {},
    );
    final errSub = proc.stderr.listen(
      (chunk) {
        if (chunk.isNotEmpty) {
          _host.sendProcessEvent(
            ProcessEventMessage(
              procId: procId,
              event: 'stderr',
              data: chunk,
            ),
          );
        }
      },
      onError: (Object _) {},
    );

    final managed = _ManagedProcess(
      procId: procId,
      sessionId: binding.sessionId,
      pluginId: msg.pluginId,
      process: proc,
      stdoutSub: outSub,
      stderrSub: errSub,
    );
    _processes[procId] = managed;

    final outDone = outSub.asFuture<void>().catchError((Object _) {});
    final errDone = errSub.asFuture<void>().catchError((Object _) {});
    unawaited(() async {
      var exitCode = -1;
      try {
        exitCode = await proc.exitCode;
      } on Object {
        exitCode = -1;
      }
      await Future.wait([outDone, errDone]).timeout(
        const Duration(seconds: 2),
        onTimeout: () => const [],
      );
      unawaited(outSub.cancel());
      unawaited(errSub.cancel());
      managed.exited = true;
      _processes.remove(procId);
      _host.sendProcessEvent(
        ProcessEventMessage(
          procId: procId,
          event: 'exit',
          exitCode: exitCode,
        ),
      );
    }());

    return {
      'procId': procId,
      if (proc.pid != null) 'pid': proc.pid,
      'tempFilePaths': proc.tempFilePaths,
    };
  }

  Future<Object?> _handleEnvProcessWrite(HostCallMessage msg) async {
    final managed = _requireProcess(msg);
    final data = msg.params['data'];
    if (data is! String) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'env.process.write requires string "data".',
      );
    }
    await managed.process.write(data);
    return null;
  }

  Future<Object?> _handleEnvProcessCloseStdin(HostCallMessage msg) async {
    final managed = _requireProcess(msg);
    await managed.process.closeStdin();
    return null;
  }

  Future<Object?> _handleEnvProcessKill(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final procId = msg.params['procId'];
    if (procId is! String || procId.isEmpty) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'env.process.kill requires a non-empty "procId".',
      );
    }
    final managed = _processes[procId];
    // Idempotent if process already exited concurrently.
    if (managed == null) return null;
    if (managed.sessionId != binding.sessionId ||
        managed.pluginId != msg.pluginId) {
      throw PluginHostException(
        code: 'FORBIDDEN_PROCESS',
        message:
            'Plugin "${msg.pluginId}" cannot kill process "$procId" owned by '
            '"${managed.pluginId}".',
      );
    }
    final signal = msg.params['signal'] is String &&
            (msg.params['signal'] as String).isNotEmpty
        ? msg.params['signal'] as String
        : 'SIGTERM';
    await managed.process.kill(signal);
    return null;
  }

  Future<Object?> _handleEnvFsReadText(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    return binding.env.readText(binding.env.normalizePath(path));
  }

  Future<Object?> _handleEnvFsWriteText(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    final content = msg.params['content'];
    if (content is! String) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'env.fs.writeText requires string "content".',
      );
    }
    await binding.env.writeText(binding.env.normalizePath(path), content);
    return null;
  }

  Future<Object?> _handleEnvFsExists(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    return binding.env.exists(binding.env.normalizePath(path));
  }

  Future<Object?> _handleEnvFsListDir(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    final entries = await binding.env.listDir(binding.env.normalizePath(path));
    return [for (final e in entries) e.toJson()];
  }

  Future<Object?> _handleEnvFsStat(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    final st = await binding.env.stat(binding.env.normalizePath(path));
    return st.toJson();
  }

  Future<Object?> _handleEnvFsMkdir(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    final recursive = msg.params['recursive'] == true;
    await binding.env.mkdir(
      binding.env.normalizePath(path),
      recursive: recursive,
    );
    return null;
  }

  Future<Object?> _handleEnvFsRemove(HostCallMessage msg) async {
    final binding = _requireSession(msg);
    final path = _requirePath(msg);
    final recursive = msg.params['recursive'] == true;
    await binding.env.remove(
      binding.env.normalizePath(path),
      recursive: recursive,
    );
    return null;
  }

  static String _requirePath(HostCallMessage msg) {
    final path = msg.params['path'];
    if (path is! String || path.isEmpty) {
      throw PluginHostException(
        code: 'INVALID_PARAMS',
        message: '${msg.method} requires a non-empty string "path".',
      );
    }
    return path;
  }

  Future<void> _killSessionProcesses(String sessionId) async {
    final matching = [
      for (final entry in _processes.entries)
        if (entry.value.sessionId == sessionId) entry.key,
    ];
    if (matching.isEmpty) return;
    await Future.wait([
      for (final procId in matching)
        if (_processes.remove(procId) case final managed?)
          _terminateManagedProcess(managed),
    ]);
  }

  Future<void> _terminateProcess(PluginHostProcess process) async {
    try {
      await process.closeStdin().catchError((Object _) {});
      await process.kill('SIGTERM').catchError((Object _) {});
      final exited = await process.exitCode
          .then((_) => true, onError: (Object _) => true)
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      if (!exited) {
        await process.kill('SIGKILL').catchError((Object _) {});
        await process.exitCode
            .then((_) {}, onError: (Object _) {})
            .timeout(const Duration(seconds: 1), onTimeout: () {});
      }
    } on Object {
      // Best-effort process reaping.
    }
  }

  Future<void> _terminateManagedProcess(_ManagedProcess managed) async {
    if (managed.exited) return;
    try {
      await _terminateProcess(managed.process);
    } finally {
      unawaited(managed.stdoutSub.cancel());
      unawaited(managed.stderrSub.cancel());
    }
  }

  static String _turnKey(String sessionId, String turnId) =>
      '$sessionId:$turnId';
}

class _SessionBinding {
  _SessionBinding({
    required this.sessionId,
    required this.kernelId,
    required this.pluginId,
    required this.env,
    required this.onAsk,
  });

  final String sessionId;
  final String kernelId;
  String pluginId;
  final PluginExecutionEnvironment env;
  final PluginKernelAskHandler? onAsk;
  bool disposing = false;
}

class _ManagedProcess {
  _ManagedProcess({
    required this.procId,
    required this.sessionId,
    required this.pluginId,
    required this.process,
    required this.stdoutSub,
    required this.stderrSub,
  });

  final String procId;
  final String sessionId;
  final String pluginId;
  final PluginHostProcess process;
  final StreamSubscription<String> stdoutSub;
  final StreamSubscription<String> stderrSub;
  bool exited = false;
}

Map<String, Object?> _asMap(Object? raw) {
  if (raw is! Map) return const {};
  return {for (final entry in raw.entries) '${entry.key}': entry.value};
}
