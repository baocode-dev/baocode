import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../chat/reply_suggestions.dart';
import '../../icons/brand_logos.dart';
import '../../swarm/swarm_model.dart' show SwarmSnapshot;
import '../agent_kernel.dart';
import '../claude_code/claude_code_translator.dart' show ClaudeTranslator;
import '../kernel_event.dart';
import '../kernel_types.dart';
import 'plugin_manifest.dart';
import 'plugin_status.dart' show PluginModelListResult;

/// Wire Protocol v1/v2 JSON encoders and decoders between the Dart host and the
/// plugin runner.
///
/// Decoders never throw on unknown or malformed fields; unrecognized enum
/// values fall back safely and unrecognized event/item types return null.
abstract final class PluginEventCodec {
  static Map<String, Object?> encodeTurn(KernelTurn turn) => {
    'id': turn.id,
    'text': turn.text,
    if (turn.mentions.isNotEmpty) 'mentions': turn.mentions,
    if (turn.notes.isNotEmpty) 'notes': turn.notes,
    if (turn.now) 'now': true,
    if (turn.images.isNotEmpty)
      'images': [
        for (final image in turn.images)
          {
            'data': base64.encode(image.bytes),
            'mediaType': image.mediaType,
            'name': ?image.name,
            'number': ?image.number,
          },
      ],
  };

  static Map<String, Object?> encodeAnswer(InteractionAnswer answer) =>
      switch (answer) {
        ApprovalAnswer(:final decision, :final message) => {
          'type': 'approval',
          'decision': decision.name,
          'message': ?message,
        },
        QuestionAnswer(:final picks, :final skipped) => {
          'type': 'question',
          'picks': picks,
          'skipped': skipped,
        },
      };

  static Map<String, Object?> encodeSessionRecord(SessionRecord record) => {
    'id': record.id,
    'title': record.title,
    'updatedAt': record.updatedAt.millisecondsSinceEpoch,
    'cwd': record.cwd,
    'path': ?record.path,
    'lastUserMessage': ?record.lastUserMessage,
  };

  static Map<String, Object?> encodeWorkspace(KernelWorkspace workspace) => {
    'folders': workspace.folders,
    if (workspace.instructions.isNotEmpty)
      'instructions': workspace.instructions,
    if (workspace.ownPrompt) 'ownPrompt': true,
    'tools': ?workspace.tools,
    if (workspace.userServers) 'userServers': true,
    if (workspace.allowedTools.isNotEmpty)
      'allowedTools': workspace.allowedTools,
    if (workspace.disallowedTools.isNotEmpty)
      'disallowedTools': workspace.disallowedTools,
    if (workspace.approvesAll) 'approvesAll': true,
    if (workspace.noQuestions) 'noQuestions': true,
    if (workspace.reaches.isNotEmpty) 'reaches': workspace.reaches,
    if (workspace.queuedMessages case final mode?) 'queuedMessages': mode.name,
    if (workspace.queuedInPlace) 'queuedInPlace': true,
  };

  static SessionRecord? decodeSessionRecord(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final id = _optional(map, 'id');
    if (id == null || id.isEmpty) return null;
    return SessionRecord(
      id: id,
      title: _text(map, 'title'),
      updatedAt:
          _time(map['updatedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      cwd: _text(map, 'cwd'),
      path: _optional(map, 'path'),
      lastUserMessage: _optional(map, 'lastUserMessage'),
    );
  }

  static ProjectRecord? decodeProjectRecord(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final path = _optional(map, 'path');
    if (path == null || path.isEmpty) return null;
    final sessions = [
      for (final entry in _list(map['sessions'])) ?decodeSessionRecord(entry),
    ];
    return ProjectRecord(path: path, sessions: sessions);
  }

  static KernelHealth decodeHealth(Object? raw) {
    final map = _map(raw);
    if (map == null) return KernelHealth.idle;
    final status = _named(
      KernelHealthStatus.values,
      map['status'],
      KernelHealthStatus.idle,
    );
    return KernelHealth(
      status,
      message: _optional(map, 'message'),
      detail: _optional(map, 'detail'),
      missingFolder: _optional(map, 'missingFolder'),
      noModel: map['noModel'] == true,
      noModelNote: _optional(map, 'noModelNote'),
    );
  }

  static PluginHealthCheck decodeHealthCheck(Object? raw) {
    final map = _map(raw);
    if (map == null) {
      return const PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: 'Invalid health check response.',
      );
    }
    return PluginHealthCheck(
      status: _named(
        KernelHealthStatus.values,
        map['status'],
        KernelHealthStatus.failed,
      ),
      message: _optionalLocalized(map['message']),
      detail: _optionalLocalized(map['detail']),
      installCommand: _optional(map, 'installCommand'),
      loginHint: _optionalLocalized(map['loginHint']),
      version: _optional(map, 'version'),
    );
  }

  static KernelEvent? decodeEvent(Object? raw, int seq) {
    final map = _map(raw);
    if (map == null) return null;
    return switch (map['type']) {
      'turnStarted' => switch (_optional(map, 'turnId')) {
        final turnId? => TurnStarted(
          seq,
          turnId,
          unprompted: map['unprompted'] == true,
          continuesTurnId: _optional(map, 'continuesTurnId'),
        ),
        null => null,
      },
      'turnEnded' => switch (_optional(map, 'turnId')) {
        final turnId? => TurnEnded(
          seq,
          turnId,
          interrupted: map['interrupted'] == true,
          worked: _duration(map['workedMs'] ?? map['worked']),
          usage: _decodeTurnUsage(map['usage']),
          finishedAt: _time(map['finishedAt']),
        ),
        null => null,
      },
      'activity' => switch (map['kind']) {
        null => ActivityReported(seq, null),
        final String kind => switch (KernelActivityKind.values
            .asNameMap()[kind]) {
          final parsed? => ActivityReported(
            seq,
            KernelActivity(parsed, _time(map['since']) ?? DateTime.now()),
          ),
          null => ActivityReported(seq, null),
        },
        _ => ActivityReported(seq, null),
      },
      'itemUpserted' => switch ((
        _optional(map, 'id'),
        decodeChatItem(map['item']),
      )) {
        (final id?, final item?) => ItemUpserted(
          seq,
          id,
          item,
          streaming: map['streaming'] == true,
        ),
        _ => null,
      },
      'itemCompleted' => switch (_optional(map, 'id')) {
        final id? => ItemCompleted(
          seq,
          id,
          item: map.containsKey('item') ? decodeChatItem(map['item']) : null,
        ),
        null => null,
      },
      'itemRemoved' => switch (_optional(map, 'id')) {
        final id? => ItemRemoved(seq, id),
        null => null,
      },
      'textDelta' => switch ((
        _optional(map, 'id'),
        _int(map['offset']),
        _optional(map, 'text'),
      )) {
        (final id?, final offset?, final text?) => TextDelta(
          seq,
          id,
          offset,
          text,
          tokens: _int(map['tokens']),
        ),
        _ => null,
      },
      'historyPrepended' => HistoryPrepended(seq, _decodeHistoryItems(map)),
      'queueReordered' => QueueReordered(seq, _stringList(map['ids'])),
      'interactionRequested' => switch (decodeInteraction(map['request'])) {
        final request? => InteractionRequested(seq, request),
        null => null,
      },
      'interactionResolved' => switch (_optional(map, 'requestId')) {
        final requestId? => InteractionResolved(seq, requestId),
        null => null,
      },
      'fileEdited' => switch (_decodeFileChange(map['change'])) {
        final change? => FileEdited(
          seq,
          change,
          turnId: _optional(map, 'turnId'),
          original: _decodeFileOriginal(map['original']),
        ),
        null => null,
      },
      'planWritten' => switch (_optional(map, 'path')) {
        final path? => PlanWritten(seq, path),
        null => null,
      },
      'sessionRenamed' => switch (_optional(map, 'title')) {
        final title? => SessionRenamed(
          seq,
          title,
          automatic: map['automatic'] == true,
        ),
        null => null,
      },
      'changesReverted' => ChangesReverted(seq),
      'rewound' => switch ((_int(map['index']), _optional(map, 'itemId'))) {
        (null, null) => null,
        (final index, final itemId) => Rewound(
          seq,
          index: index,
          itemId: itemId,
        ),
      },
      'output' => switch (_decodeTurnOutput(map['output'])) {
        final output? => OutputReported(seq, output),
        null => null,
      },
      'usage' => switch (decodeContextUsage(map['usage'])) {
        final usage? => UsageReported(seq, usage),
        null => null,
      },
      'tasks' => TasksReported(seq, decodeTasks(map['tasks'])),
      'stats' => switch (decodeUsageStats(map['stats'])) {
        final stats? => StatsReported(seq, stats),
        null => null,
      },
      'swarmReported' => _decodeSwarmReported(seq, map['swarm']),
      _ => null,
    };
  }

  static UserMessageItem _decodeUserMessage(Map<Object?, Object?> map) {
    final rawText = _text(map, 'text');
    final explicitFrom =
        _optional(map, 'fromAgent') ?? _optional(map, 'agent');
    final explicitSession =
        _optional(map, 'fromSession') ?? _optional(map, 'agentSession');
    final parsed = explicitFrom == null
        ? ClaudeTranslator.agentMessage(rawText)
        : null;
    return UserMessageItem(
      text: parsed?.text ?? rawText,
      queued: map['queued'] == true,
      images: _decodeImages(map['images']),
      worked: _duration(map['workedMs'] ?? map['worked']),
      usage: _decodeTurnUsage(map['usage']),
      stopped: map['stopped'] == true,
      sentAt: _time(map['sentAt'] ?? map['at']),
      finishedAt: _time(map['finishedAt']),
      fromAgent: explicitFrom ?? parsed?.from,
      fromSession: explicitSession ?? parsed?.session,
    );
  }

  static ChatItem? decodeChatItem(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return switch (map['t'] ?? map['type']) {
      'user' => _decodeUserMessage(map),
      'text' => AssistantTextItem(
        switch (_stringList(map['suggest'])) {
          final suggestions when suggestions.isNotEmpty =>
            ReplySuggestions.write(_text(map, 'text'), suggestions),
          _ => _text(map, 'text'),
        },
        at: _time(map['at']),
        finalReply: map['finalReply'] == true || map['final'] == true,
        worked: _duration(map['workedMs'] ?? map['worked']),
        usage: _decodeTurnUsage(map['usage']),
      ),
      'thinking' => ThinkingItem(
        text: _text(map, 'text'),
        tokens: _int(map['tokens']) ?? 0,
        seconds: _int(map['seconds']),
        startedAt: _time(map['startedAt']),
      ),
      'tool' => ToolCallItem(
        kind: _named(ToolKind.values, map['kind'], ToolKind.other),
        target: _text(map, 'target'),
        detail: _optional(map, 'detail'),
        path: _optional(map, 'path'),
        results: _stringList(map['results']),
        label: _optional(map, 'label'),
        status: _named(ToolStatus.values, map['status'], ToolStatus.succeeded),
        output: _optional(map, 'output'),
        tool: _optional(map, 'tool'),
        callId: _optional(map, 'callId'),
        input: _stringKeyedMap(map['input']),
        images: _decodeImages(map['images']),
        imageFiles: _stringList(map['imageFiles']),
      ),
      'agent' => AgentItem(
        description: _text(map, 'description'),
        id: _optional(map, 'id'),
        agentType: _optional(map, 'agentType'),
        prompt: _optional(map, 'prompt'),
        status: _named(
          CommandStatus.values,
          map['status'],
          CommandStatus.running,
        ),
        tokens: _int(map['tokens']),
        toolUses: _int(map['toolUses']),
        lastTool: _optional(map, 'lastTool'),
        activity: _optional(map, 'activity'),
        startedAt: _time(map['startedAt']),
        duration: _duration(map['durationMs'] ?? map['duration']),
        ranBefore: _duration(map['ranBeforeMs'] ?? map['ranBefore']),
        model: _optional(map, 'model'),
        children: [
          for (final child in _list(map['children'])) ?decodeChatItem(child),
        ],
        result: _optional(map, 'result'),
        background: map['background'] == true,
      ),
      'notice' => NoticeItem(
        _named(NoticeKind.values, map['kind'], NoticeKind.info),
        _text(map, 'text'),
        compaction: _decodeCompaction(map['compaction']),
      ),
      'plan' => PlanItem(
        path: _text(map, 'path'),
        round: _int(map['round']) ?? 1,
        title: _optional(map, 'title'),
        text: _optional(map, 'text'),
        status: _named(PlanStatus.values, map['status'], PlanStatus.drafting),
        writes: _int(map['writes']) ?? 0,
        feedback: _optional(map, 'feedback'),
      ),
      'scheduler' => SchedulerItem(
        path: _text(map, 'path'),
        round: _int(map['round']) ?? 1,
        writes: _int(map['writes']) ?? 0,
        text: _optional(map, 'text'),
      ),
      'terminal' => TerminalItem(
        command: _text(map, 'command'),
        output: _text(map, 'output'),
        description: _optional(map, 'description'),
        status: _named(
          CommandStatus.values,
          map['status'],
          CommandStatus.succeeded,
        ),
        background: map['background'] == true,
        startedAt: _time(map['startedAt']),
      ),
      'diff' => CodeDiffItem(
        fileName: _text(map, 'fileName'),
        directory: _text(map, 'directory'),
        lines: _decodeDiffLines(map['lines']),
        added: _int(map['added']),
        removed: _int(map['removed']),
      ),
      'live' => LiveStatusItem(
        _text(map, 'label'),
        whimsical: map['whimsical'] == true,
        visible: map['visible'] != false,
        startedAt: _time(map['startedAt']),
        output:
            _decodeTurnOutput(map['output']) ??
            switch (_int(map['tokens'])) {
              final tokens? => TurnOutput(
                tokens: tokens,
                tokensPerSecond: _double(map['speed']),
                estimatedTokensPerSecond: _double(map['estimatedSpeed']),
              ),
              null => null,
            },
      ),
      _ => null,
    };
  }

  static InteractionRequest? decodeInteraction(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final id = _optional(map, 'id');
    if (id == null || id.isEmpty) return null;
    final title = _text(map, 'title');
    return switch (map['type'] ?? map['t']) {
      'approval' => ApprovalRequest(
        id: id,
        title: title,
        toolName: _optional(map, 'toolName') ?? _text(map, 'tool'),
        reason: _optional(map, 'reason'),
        alwaysAllowLabel:
            _optional(map, 'alwaysAllowLabel') ?? _optional(map, 'always'),
        preview: _decodeApprovalPreview(map['preview']),
      ),
      'question' => QuestionRequest(
        id: id,
        title: title,
        questions: [
          for (final entry in _list(map['questions'])) ?_decodeQuestion(entry),
        ],
      ),
      _ => null,
    };
  }

  static KernelOption? decodeOption(
    Object? raw, {
    IconData defaultIcon = Icons.auto_awesome_outlined,
  }) {
    final map = _map(raw);
    if (map == null) return null;
    final id = _optional(map, 'id');
    if (id == null || id.isEmpty) return null;
    final brand = _optional(map, 'brand');
    return KernelOption(
      id,
      _optionalLocalized(map['label']) ?? id,
      _iconFor(_optional(map, 'icon'), defaultIcon),
      _optionalLocalized(map['description']) ?? '',
      caution: map['caution'] == true,
      iconBuilder: _brandIconBuilder(brand),
      group: _decodeOptionGroup(map['group']),
    );
  }

  /// Decodes a `plugin/models` or `plugin/modelsUpdated` payload.
  static PluginModelListResult? decodeModelListResult(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final models = [
      for (final entry in _list(map['models']))
        ?decodeOption(entry, defaultIcon: Icons.hub_outlined),
    ];
    final effortsByModel = <String, List<KernelOption>>{};
    if (_map(map['effortsByModel']) case final rawEfforts?) {
      for (final MapEntry(:key, :value) in rawEfforts.entries) {
        if (key is! String) continue;
        final opts = [
          for (final entry in _list(value))
            ?decodeOption(entry, defaultIcon: Icons.speed_rounded),
        ];
        if (opts.isNotEmpty) {
          effortsByModel[key] = List.unmodifiable(opts);
        }
      }
    }
    final defaultEfforts = [
      for (final entry in _list(map['defaultEfforts']))
        ?decodeOption(entry, defaultIcon: Icons.speed_rounded),
    ];
    final contextsByModel = <String, List<KernelOption>>{};
    if (_map(map['contextsByModel']) case final rawContexts?) {
      for (final MapEntry(:key, :value) in rawContexts.entries) {
        if (key is! String) continue;
        final opts = [
          for (final entry in _list(value))
            ?decodeOption(entry, defaultIcon: Icons.notes_rounded),
        ];
        if (opts.isNotEmpty) {
          contextsByModel[key] = List.unmodifiable(opts);
        }
      }
    }
    final defaultContexts = [
      for (final entry in _list(map['defaultContexts']))
        ?decodeOption(entry, defaultIcon: Icons.notes_rounded),
    ];
    final fastByModel = <String, List<KernelOption>>{};
    if (_map(map['fastByModel']) case final rawFast?) {
      for (final MapEntry(:key, :value) in rawFast.entries) {
        if (key is! String || value is! List) continue;
        final opts = [
          for (final entry in value)
            ?decodeOption(entry, defaultIcon: Icons.bolt_rounded),
        ];
        fastByModel[key] = List.unmodifiable(opts);
      }
    }
    final defaultFast = [
      for (final entry in _list(map['defaultFast']))
        ?decodeOption(entry, defaultIcon: Icons.bolt_rounded),
    ];
    return PluginModelListResult(
      models: List.unmodifiable(models),
      effortsByModel: Map.unmodifiable(effortsByModel),
      defaultEfforts: List.unmodifiable(defaultEfforts),
      contextsByModel: Map.unmodifiable(contextsByModel),
      defaultContexts: List.unmodifiable(defaultContexts),
      fastByModel: Map.unmodifiable(fastByModel),
      defaultFast: List.unmodifiable(defaultFast),
      account: _optional(map, 'account'),
    );
  }

  static KernelCommand? decodeCommand(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final name = _optional(map, 'name');
    if (name == null || name.isEmpty) return null;
    return KernelCommand(
      name,
      _text(map, 'description'),
      _iconFor(_optional(map, 'icon'), Icons.terminal_rounded),
      argumentHint: _text(map, 'argumentHint'),
    );
  }

  static ContextUsage? decodeContextUsage(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final window = _int(map['window'] ?? map['size'] ?? map['contextWindow']);
    final used = _int(map['used']);
    if (window == null && used == null) return null;
    return ContextUsage(
      window: window ?? 0,
      used: used ?? 0,
      segments: [
        for (final entry in _list(map['segments']))
          if (_map(entry) case final seg?)
            ContextSegment(
              _text(seg, 'label'),
              _int(seg['tokens']) ?? 0,
              kind: _named(ContextKind.values, seg['kind'], ContextKind.used),
            ),
      ],
    );
  }

  static UsageStats? decodeUsageStats(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return UsageStats(
      costUsd: _decodeCostUsd(map['costUsd'] ?? map['cost_usd'] ?? map['cost']),
      limits: decodeRateLimits(map['limits']),
      limitsState: _named(
        LimitsState.values,
        map['limitsState'],
        LimitsState.idle,
      ),
      limitsOffBy: _optional(map, 'limitsOffBy'),
      cache: _decodePromptCache(map['cache']),
      account: _optional(map, 'account'),
    );
  }

  static List<KernelTask> decodeTasks(Object? raw) => [
    for (final entry in _list(raw))
      if (_map(entry) case final map?)
        if (_optional(map, 'id') case final id? when id.isNotEmpty)
          KernelTask(
            id: id,
            description: _text(map, 'description'),
            kind: _named(
              KernelTaskKind.values,
              map['kind'],
              KernelTaskKind.other,
            ),
            status: _named(
              CommandStatus.values,
              map['status'],
              CommandStatus.running,
            ),
            startedAt: _time(map['startedAt']) ?? DateTime.now(),
            toolUseId: _optional(map, 'toolUseId'),
            background: map['background'] != false,
            stoppable: map['stoppable'] != false,
            summary: _optional(map, 'summary'),
            outputFile: _optional(map, 'outputFile'),
          ),
  ];

  static List<McpServer> decodeMcpServers(Object? raw) => [
    for (final entry in _list(raw))
      if (_map(entry) case final map?)
        if (_optional(map, 'name') case final name? when name.isNotEmpty)
          McpServer(
            name: name,
            status: _named(
              McpServerStatus.values,
              map['status'],
              McpServerStatus.disabled,
            ),
            error: _optional(map, 'error'),
            scope: _optional(map, 'scope'),
            version: _optional(map, 'version'),
            tools: _stringList(map['tools']),
          ),
  ];

  static List<RateLimitWindow> decodeRateLimits(Object? raw) => [
    for (final entry in _list(raw))
      if (_map(entry) case final map?)
        if (_optional(map, 'label') case final label? when label.isNotEmpty)
          RateLimitWindow(
            label,
            (_double(map['utilization']) ?? 0).clamp(0.0, 1.0),
            resetsAt: _time(map['resetsAt']),
          ),
  ];

  static PluginStatePatch decodeStatePatch(Object? raw) {
    final map = _map(raw);
    if (map == null) return const PluginStatePatch();
    return PluginStatePatch(
      health: map['health'] != null ? decodeHealth(map['health']) : null,
      hasSessionId: map.containsKey('sessionId'),
      sessionId: _optional(map, 'sessionId'),
      capabilities: map.containsKey('capabilities')
          ? KernelPluginManifest.parseCapabilities(map['capabilities'])
          : null,
      model: _decodeChoicePatch(map['model'], Icons.bolt_rounded),
      mode: _decodeChoicePatch(map['mode'], Icons.tune_rounded),
      permission: _decodeChoicePatch(map['permission'], Icons.shield_outlined),
      effort: _decodeModelSettingPatch(map['effort'], Icons.psychology_alt),
      contextSize: _decodeModelSettingPatch(
        map['contextSize'] ?? map['context'],
        Icons.memory_rounded,
      ),
      fast: _decodeModelSettingPatch(map['fast'], Icons.flash_on_rounded),
      commands: map.containsKey('commands')
          ? [for (final item in _list(map['commands'])) ?decodeCommand(item)]
          : null,
      contextWindow: _int(map['contextWindow']),
      mcpServers: map.containsKey('mcpServers')
          ? (map['mcpServers'] == null
                ? null
                : decodeMcpServers(map['mcpServers']))
          : null,
      hasMcpServers: map.containsKey('mcpServers'),
      accountLimits: map.containsKey('accountLimits')
          ? decodeRateLimits(map['accountLimits'])
          : null,
      hasUsageAccount: map.containsKey('usageAccount'),
      usageAccount: _optional(map, 'usageAccount'),
      hasUsageLimitResetsAt: map.containsKey('usageLimitResetsAt'),
      usageLimitResetsAt: _time(map['usageLimitResetsAt']),
      usageLimitApplies: map['usageLimitApplies'] is bool
          ? map['usageLimitApplies'] as bool
          : null,
      canFork: map['canFork'] is bool ? map['canFork'] as bool : null,
      loadingHistory: map['loadingHistory'] is bool
          ? map['loadingHistory'] as bool
          : null,
      hasEarlierHistory: map['hasEarlierHistory'] is bool
          ? map['hasEarlierHistory'] as bool
          : null,
      loadingEarlier: map['loadingEarlier'] is bool
          ? map['loadingEarlier'] as bool
          : null,
      hasFallbackModel: map.containsKey('fallbackModel'),
      fallbackModel: _optional(map, 'fallbackModel'),
      restartModels: map.containsKey('restartModels')
          ? _stringList(map['restartModels']).toSet()
          : null,
      switchRestartsAll: map['switchRestarts'] is bool
          ? map['switchRestarts'] as bool
          : null,
    );
  }

  // --- Helpers ---------------------------------------------------------------

  static PluginChoicePatch? _decodeChoicePatch(
    Object? raw,
    IconData defaultIcon,
  ) {
    final map = _map(raw);
    if (map == null) return null;
    return PluginChoicePatch(
      options: map.containsKey('options')
          ? [
              for (final entry in _list(map['options']))
                ?decodeOption(entry, defaultIcon: defaultIcon),
            ]
          : null,
      hasSelected: map.containsKey('selected'),
      selected: _optional(map, 'selected'),
    );
  }

  static PluginModelSettingPatch? _decodeModelSettingPatch(
    Object? raw,
    IconData defaultIcon,
  ) {
    final map = _map(raw);
    if (map == null) return null;
    Map<String, List<KernelOption>>? byModel;
    if (_map(map['optionsByModel']) case final rawByModel?) {
      byModel = {
        for (final MapEntry(:key, :value) in rawByModel.entries)
          if (key is String)
            key: [
              for (final entry in _list(value))
                ?decodeOption(entry, defaultIcon: defaultIcon),
            ],
      };
    }
    Map<String, String?>? selectedByModel;
    if (_map(map['selectedByModel']) case final rawSelectedByModel?) {
      selectedByModel = {
        for (final MapEntry(:key, :value) in rawSelectedByModel.entries)
          if (key is String) key: value is String ? value : null,
      };
    }
    return PluginModelSettingPatch(
      options: map.containsKey('options')
          ? [
              for (final entry in _list(map['options']))
                ?decodeOption(entry, defaultIcon: defaultIcon),
            ]
          : null,
      optionsByModel: byModel,
      hasSelected: map.containsKey('selected'),
      selected: _optional(map, 'selected'),
      selectedByModel: selectedByModel,
      toggle: map['toggle'] is bool ? map['toggle'] as bool : null,
    );
  }

  static KernelOptionGroup? _decodeOptionGroup(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final id = _optional(map, 'id');
    if (id == null || id.isEmpty) return null;
    return KernelOptionGroup(
      id,
      _optional(map, 'label') ?? id,
      warning: _optional(map, 'warning'),
      iconBuilder: _brandIconBuilder(_optional(map, 'brand')),
    );
  }

  static Widget Function(double size, Color color)? _brandIconBuilder(
    String? brand,
  ) {
    if (brand == null || !BrandLogos.names.containsKey(brand)) return null;
    return (size, color) => BrandLogo(brand, size: size, color: color);
  }

  static List<(String, ChatItem)> _decodeHistoryItems(
    Map<Object?, Object?> map,
  ) {
    final items = <(String, ChatItem)>[];
    for (final entry in _list(map['items'])) {
      if (entry is List && entry.length >= 2 && entry[0] is String) {
        final decoded = decodeChatItem(entry[1]);
        if (decoded != null) items.add((entry[0] as String, decoded));
      } else if (_map(entry) case final obj?) {
        final id = _optional(obj, 'id');
        final decoded = decodeChatItem(obj['item']);
        if (id != null && decoded != null) items.add((id, decoded));
      }
    }
    return items;
  }

  static ApprovalPreview? _decodeApprovalPreview(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return switch (map['type'] ?? map['t']) {
      'command' => CommandPreview(
        _text(map, 'command'),
        description: _optional(map, 'description'),
      ),
      'diff' => DiffPreview(_text(map, 'path'), _decodeDiffLines(map['lines'])),
      'text' => TextPreview(_text(map, 'text')),
      _ => null,
    };
  }

  static Question? _decodeQuestion(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final other = map['other'];
    return Question(
      prompt: _text(map, 'prompt'),
      header: _text(map, 'header'),
      options: [
        for (final entry in _list(map['options']))
          if (_map(entry) case final opt?)
            QuestionOption(
              _text(opt, 'label'),
              description: _text(opt, 'description'),
              preview: _optional(opt, 'preview'),
            ),
      ],
      allowMultiple: map['allowMultiple'] == true || map['multiple'] == true,
      allowOther: switch (map['allowOther']) {
        final bool flag => flag,
        _ => other != null && other != false,
      },
      otherLabel:
          _optional(map, 'otherLabel') ?? (other is String ? other : null),
    );
  }

  static List<DiffLine> _decodeDiffLines(Object? raw) {
    final lines = <DiffLine>[];
    for (final entry in _list(raw)) {
      if (entry is List && entry.length >= 3) {
        final type = _diffLineType(entry[0]);
        final lineNumber = _int(entry[1]) ?? 0;
        final text = entry[2] is String ? entry[2] as String : '';
        if (type != null) lines.add(DiffLine(type, lineNumber, text));
      } else if (_map(entry) case final obj?) {
        final type = _diffLineType(obj['type'] ?? obj['kind']);
        final lineNumber = _int(obj['lineNumber'] ?? obj['line']) ?? 0;
        final text = _text(obj, 'text');
        if (type != null) lines.add(DiffLine(type, lineNumber, text));
      }
    }
    return lines;
  }

  static DiffLineType? _diffLineType(Object? raw) => switch (raw) {
    final int index when index >= 0 && index < DiffLineType.values.length =>
      DiffLineType.values[index],
    final String name => DiffLineType.values.asNameMap()[name],
    _ => null,
  };

  static FileChange? _decodeFileChange(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final path = _optional(map, 'path');
    if (path == null || path.isEmpty) return null;
    return FileChange(
      path: path,
      added: _int(map['added']) ?? 0,
      removed: _int(map['removed']) ?? 0,
      kind: _named(FileChangeKind.values, map['kind'], FileChangeKind.modified),
      binary: map['binary'] == true,
      tracked: map['tracked'] != false,
      conflict: map['conflict'] == true,
    );
  }

  static FileOriginal? _decodeFileOriginal(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return switch (map['type'] ?? map['t']) {
      'text' => OriginalText(_optional(map, 'text')),
      'patch' => switch (_optional(map, 'diff')) {
        final diff? => OriginalByPatch(diff),
        null => null,
      },
      'edits' => OriginalByEdits([
        for (final entry in _list(map['edits']))
          if (_map(entry) case {
            'before': final String before,
            'after': final String after,
          })
            (before: before, after: after),
      ]),
      _ => null,
    };
  }

  static CompactionNote? _decodeCompaction(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return CompactionNote(
      auto: map['auto'] == true,
      tooLong: map['tooLong'] == true,
      before: _int(map['before']),
      after: _int(map['after']),
      window: _int(map['window']),
    );
  }

  static List<ImageAttachment> _decodeImages(Object? raw) {
    final images = <ImageAttachment>[];
    for (final entry in _list(raw)) {
      final map = _map(entry);
      if (map == null) continue;
      final data = _optional(map, 'data');
      final mediaType =
          _optional(map, 'mediaType') ?? _optional(map, 'type') ?? 'image/png';
      if (data == null || data.isEmpty) continue;
      final Uint8List bytes;
      try {
        bytes = base64.decode(data);
      } on FormatException {
        continue;
      }
      images.add(
        ImageAttachment(
          bytes: bytes,
          mediaType: mediaType,
          name: _optional(map, 'name'),
          number: _int(map['number'] ?? map['n']),
        ),
      );
    }
    return images;
  }

  static TurnUsage? _decodeTurnUsage(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    int? count(Object? value) => switch (_int(value)) {
      final n? when n >= 0 => n,
      _ => null,
    };
    final speed = switch (_double(
      map['tokensPerSecond'] ?? map['tokens_per_second'] ?? map['speed'],
    )) {
      final n? when n.isFinite && n >= 0 => n,
      _ => null,
    };
    final model = switch (_optional(map, 'model')?.trim()) {
      final String m when m.isNotEmpty => m,
      _ => null,
    };
    return TurnUsage(
      inputTokens: count(
        map['inputTokens'] ?? map['input_tokens'] ?? map['in'],
      ),
      outputTokens: count(
        map['outputTokens'] ?? map['output_tokens'] ?? map['out'],
      ),
      cacheReadTokens: count(
        map['cacheReadTokens'] ??
            map['cache_read_tokens'] ??
            map['cachedReadTokens'] ??
            map['cache_read_input_tokens'] ??
            map['cacheRead'],
      ),
      cacheCreationTokens: count(
        map['cacheCreationTokens'] ??
            map['cache_creation_tokens'] ??
            map['cachedWriteTokens'] ??
            map['cacheWriteTokens'] ??
            map['cache_creation_input_tokens'] ??
            map['cacheWrite'],
      ),
      reasoningTokens: count(
        map['reasoningTokens'] ??
            map['reasoning_tokens'] ??
            map['thoughtTokens'] ??
            map['thought_tokens'] ??
            map['thinkingTokens'] ??
            map['thinking_tokens'] ??
            map['reasoningOutputTokens'],
      ),
      totalTokens: count(map['totalTokens'] ?? map['total_tokens']),
      tokensPerSecond: speed,
      costUsd: _decodeCostUsd(
        map['costUsd'] ?? map['cost_usd'] ?? map['totalCostUsd'] ?? map['cost'],
      ),
      model: model,
    );
  }

  static double? _decodeCostUsd(Object? raw) {
    if (raw is num) {
      final value = raw.toDouble();
      return value.isFinite && value >= 0 ? value : null;
    }
    final map = _map(raw);
    if (map == null) return null;
    final amount = _double(map['amount'] ?? map['total']);
    if (amount == null || !amount.isFinite || amount < 0) return null;
    final currency = _optional(map, 'currency')?.trim().toUpperCase();
    if (currency != null && currency.isNotEmpty && currency != 'USD') {
      return null;
    }
    return amount;
  }

  static TurnOutput? _decodeTurnOutput(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final tokens = _int(map['tokens']);
    if (tokens == null) return null;
    return TurnOutput(
      tokens: tokens,
      tokensPerSecond: _double(map['tokensPerSecond'] ?? map['speed']),
      estimatedTokensPerSecond: _double(
        map['estimatedTokensPerSecond'] ?? map['estimatedSpeed'],
      ),
    );
  }

  static PromptCache? _decodePromptCache(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    final last = _decodeCacheTokens(map['last']);
    final conversation = _decodeCacheTokens(map['conversation']);
    if (last == null || conversation == null) return null;
    return PromptCache(last: last, conversation: conversation);
  }

  static CacheTokens? _decodeCacheTokens(Object? raw) {
    final map = _map(raw);
    if (map == null) return null;
    return CacheTokens(
      read: _int(map['read']) ?? 0,
      written: _int(map['written']) ?? 0,
      uncached: _int(map['uncached']) ?? 0,
    );
  }

  static IconData _iconFor(String? name, IconData fallback) => switch (name) {
    'bolt' || 'model' => Icons.bolt_rounded,
    'sparkle' || 'auto' => Icons.auto_awesome_rounded,
    'agent' => Icons.all_inclusive_rounded,
    'code' => Icons.code_rounded,
    'chat' || 'ask' => Icons.chat_bubble_outline_rounded,
    'plan' => Icons.assignment_outlined,
    'shield' || 'permission' => Icons.shield_outlined,
    'warning' || 'caution' => Icons.warning_amber_rounded,
    'terminal' || 'command' => Icons.terminal_rounded,
    'search' => Icons.search_rounded,
    'review' => Icons.rate_review_outlined,
    'edit' => Icons.edit_outlined,
    'tune' || 'mode' => Icons.tune_rounded,
    'memory' || 'context' => Icons.memory_rounded,
    'fast' || 'flash' => Icons.flash_on_rounded,
    'thinking' || 'effort' => Icons.psychology_alt,
    'help' => Icons.help_outline_rounded,
    'refresh' || 'compact' => Icons.refresh_rounded,
    _ => fallback,
  };

  static Map<Object?, Object?>? _map(Object? raw) => raw is Map ? raw : null;

  static Map<String, Object?> _stringKeyedMap(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String) key: value,
    };
  }

  static List<Object?> _list(Object? raw) => raw is List ? raw : const [];

  static List<String> _stringList(Object? raw) => [
    for (final item in _list(raw))
      if (item is String) item,
  ];

  static String _text(Map<Object?, Object?> map, String key) =>
      map[key] is String ? map[key] as String : '';

  static String? _optional(Map<Object?, Object?> map, String key) =>
      map[key] is String ? map[key] as String : null;

  static String? _optionalLocalized(Object? raw) {
    if (raw is String) return raw;
    if (raw is Map) return LocalizedText.parseOptional(raw)?.fallback;
    return null;
  }

  static SwarmReported? _decodeSwarmReported(int seq, Object? raw) {
    if (raw == null) return SwarmReported(seq, null);
    final map = _map(raw);
    if (map == null) return null;
    try {
      return SwarmReported(
        seq,
        SwarmSnapshot.fromJson(map.cast<String, Object?>()),
      );
    } on Object {
      return null;
    }
  }

  static int? _int(Object? raw) => raw is num ? raw.toInt() : null;

  static double? _double(Object? raw) => raw is num ? raw.toDouble() : null;

  static Duration? _duration(Object? raw) => switch (_int(raw)) {
    final ms? => Duration(milliseconds: ms),
    null => null,
  };

  static DateTime? _time(Object? raw) => switch (raw) {
    final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
    final String iso => DateTime.tryParse(iso),
    _ => null,
  };

  static T _named<T extends Enum>(List<T> values, Object? raw, T fallback) =>
      raw is String ? (values.asNameMap()[raw] ?? fallback) : fallback;
}

/// Partial update to a [KernelChoiceSource] reported via `session/state`.
class PluginChoicePatch {
  const PluginChoicePatch({
    this.options,
    this.hasSelected = false,
    this.selected,
  });

  final List<KernelOption>? options;
  final bool hasSelected;
  final String? selected;
}

/// Partial update to a [ModelSetting] reported via `session/state`.
class PluginModelSettingPatch {
  const PluginModelSettingPatch({
    this.options,
    this.optionsByModel,
    this.hasSelected = false,
    this.selected,
    this.selectedByModel,
    this.toggle,
  });

  final List<KernelOption>? options;
  final Map<String, List<KernelOption>>? optionsByModel;
  final bool hasSelected;
  final String? selected;
  final Map<String, String?>? selectedByModel;
  final bool? toggle;
}

/// Partial snapshot update delivered by a `session/state` notification.
class PluginStatePatch {
  const PluginStatePatch({
    this.health,
    this.hasSessionId = false,
    this.sessionId,
    this.capabilities,
    this.model,
    this.mode,
    this.permission,
    this.effort,
    this.contextSize,
    this.fast,
    this.commands,
    this.contextWindow,
    this.hasMcpServers = false,
    this.mcpServers,
    this.accountLimits,
    this.hasUsageAccount = false,
    this.usageAccount,
    this.hasUsageLimitResetsAt = false,
    this.usageLimitResetsAt,
    this.usageLimitApplies,
    this.canFork,
    this.loadingHistory,
    this.hasEarlierHistory,
    this.loadingEarlier,
    this.hasFallbackModel = false,
    this.fallbackModel,
    this.restartModels,
    this.switchRestartsAll,
  });

  final KernelHealth? health;
  final bool hasSessionId;
  final String? sessionId;
  final Set<KernelCapability>? capabilities;
  final PluginChoicePatch? model;
  final PluginChoicePatch? mode;
  final PluginChoicePatch? permission;
  final PluginModelSettingPatch? effort;
  final PluginModelSettingPatch? contextSize;
  final PluginModelSettingPatch? fast;
  final List<KernelCommand>? commands;
  final int? contextWindow;
  final bool hasMcpServers;
  final List<McpServer>? mcpServers;
  final List<RateLimitWindow>? accountLimits;
  final bool hasUsageAccount;
  final String? usageAccount;
  final bool hasUsageLimitResetsAt;
  final DateTime? usageLimitResetsAt;
  final bool? usageLimitApplies;
  final bool? canFork;
  final bool? loadingHistory;
  final bool? hasEarlierHistory;
  final bool? loadingEarlier;
  final bool hasFallbackModel;
  final String? fallbackModel;
  final Set<String>? restartModels;
  final bool? switchRestartsAll;
}
