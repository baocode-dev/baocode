import 'dart:async';
import 'dart:convert';

import 'plugin_host.dart';
import 'protocol.dart';

/// Metadata for a model provider registered by a plugin via `ctx.models.provide`.
class PluginModelProviderInfo {
  const PluginModelProviderInfo({
    required this.id,
    required this.pluginId,
    required this.label,
    this.icon,
    this.supportsAuth = false,
    this.authKind,
    this.supportsQuota = false,
    this.supportsListModels = true,
    this.defaultBaseUrl,
    this.metadata = const {},
  });

  final String id;
  final String pluginId;
  final String label;
  final String? icon;
  final bool supportsAuth;
  final String? authKind;
  final bool supportsQuota;
  final bool supportsListModels;
  final String? defaultBaseUrl;
  final Map<String, Object?> metadata;

  factory PluginModelProviderInfo.fromSpec({
    required String id,
    required String pluginId,
    required Map<String, Object?> spec,
  }) => PluginModelProviderInfo(
    id: id,
    pluginId: pluginId,
    label: spec['label'] is String && (spec['label'] as String).isNotEmpty
        ? spec['label'] as String
        : id,
    icon: spec['icon'] is String ? spec['icon'] as String : null,
    supportsAuth: spec['supportsAuth'] == true,
    authKind: spec['authKind'] is String ? spec['authKind'] as String : null,
    supportsQuota: spec['supportsQuota'] == true,
    supportsListModels: spec['supportsListModels'] != false,
    defaultBaseUrl: spec['defaultBaseUrl'] is String
        ? spec['defaultBaseUrl'] as String
        : null,
    metadata: _asStringMap(spec['metadata']),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'pluginId': pluginId,
    'label': label,
    if (icon != null) 'icon': icon,
    'supportsAuth': supportsAuth,
    if (authKind != null) 'authKind': authKind,
    'supportsQuota': supportsQuota,
    'supportsListModels': supportsListModels,
    if (defaultBaseUrl != null) 'defaultBaseUrl': defaultBaseUrl,
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

/// Metadata for a model interceptor registered via `ctx.models.intercept`.
class PluginModelInterceptorInfo {
  const PluginModelInterceptorInfo({
    required this.id,
    required this.pluginId,
    required this.pattern,
    this.priority = 0,
  });

  final String id;
  final String pluginId;
  final String pattern;
  final int priority;

  factory PluginModelInterceptorInfo.fromSpec({
    required String id,
    required String pluginId,
    required Map<String, Object?> spec,
  }) => PluginModelInterceptorInfo(
    id: id,
    pluginId: pluginId,
    pattern: spec['pattern'] is String && (spec['pattern'] as String).isNotEmpty
        ? spec['pattern'] as String
        : '*',
    priority: spec['priority'] is num ? (spec['priority'] as num).toInt() : 0,
  );

  /// Matches [pattern] against [providerId] and [model].
  ///
  /// - `'*'` / `'**'` matches everything.
  /// - Patterns containing `'/'` match against `'$providerId/$model'`.
  /// - Patterns without `'/'` match against either [model] or [providerId].
  bool matches(String providerId, String model) {
    final pat = pattern.trim();
    if (pat.isEmpty || pat == '*' || pat == '**') return true;
    if (pat.contains('/')) {
      return matchModelGlob(pat, '$providerId/$model');
    }
    return matchModelGlob(pat, model) || matchModelGlob(pat, providerId);
  }
}

/// Model descriptor returned by a plugin provider's `listModels()`.
class PluginModelInfo {
  const PluginModelInfo({
    required this.id,
    this.label,
    this.contextWindow,
    this.efforts,
    this.contexts,
    this.supportsImages = true,
    this.kind = 'chat',
    this.metadata = const {},
  });

  final String id;
  final String? label;
  final int? contextWindow;
  final List<String>? efforts;
  final List<int>? contexts;
  final bool supportsImages;
  final String kind;
  final Map<String, Object?> metadata;

  factory PluginModelInfo.fromJson(Map<String, Object?> json) => PluginModelInfo(
    id: '${json['id'] ?? ''}',
    label: json['label'] is String ? json['label'] as String : null,
    contextWindow: json['contextWindow'] is num
        ? (json['contextWindow'] as num).toInt()
        : null,
    efforts: json['efforts'] is List
        ? [
            for (final item in json['efforts'] as List)
              if (item is String && item.isNotEmpty) item,
          ]
        : null,
    contexts: json['contexts'] is List
        ? [
            for (final item in json['contexts'] as List)
              if (item is num && item > 0) item.toInt(),
          ]
        : null,
    supportsImages: json['supportsImages'] != false && json['images'] != false,
    kind: json['kind'] is String ? json['kind'] as String : 'chat',
    metadata: _asStringMap(json['metadata']),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    if (label != null) 'label': label,
    if (contextWindow != null) 'contextWindow': contextWindow,
    if (efforts != null) 'efforts': efforts,
    if (contexts != null) 'contexts': contexts,
    'supportsImages': supportsImages,
    'kind': kind,
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

/// Credential & account result returned by `authLogin` or `authRefresh`.
class PluginAuthResult {
  const PluginAuthResult({
    required this.accountId,
    this.email,
    this.plan,
    this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.metadata = const {},
  });

  final String accountId;
  final String? email;
  final String? plan;
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final Map<String, Object?> metadata;

  factory PluginAuthResult.fromJson(Map<String, Object?> json) =>
      PluginAuthResult(
        accountId: '${json['accountId'] ?? json['id'] ?? ''}',
        email: json['email'] is String ? json['email'] as String : null,
        plan: json['plan'] is String ? json['plan'] as String : null,
        accessToken: json['accessToken'] is String
            ? json['accessToken'] as String
            : null,
        refreshToken: json['refreshToken'] is String
            ? json['refreshToken'] as String
            : null,
        expiresAt: _parseDateTime(json['expiresAt']),
        metadata: _asStringMap(json['metadata']),
      );

  Map<String, Object?> toJson() => {
    'accountId': accountId,
    if (email != null) 'email': email,
    if (plan != null) 'plan': plan,
    if (accessToken != null) 'accessToken': accessToken,
    if (refreshToken != null) 'refreshToken': refreshToken,
    if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

/// One quota / rate-limit window reported by a plugin provider.
class PluginQuotaWindow {
  const PluginQuotaWindow({
    required this.usedPercent,
    this.windowMinutes,
    this.resetsAt,
    this.label,
    this.models,
  });

  final double usedPercent;
  final int? windowMinutes;
  final DateTime? resetsAt;
  final String? label;
  final List<String>? models;

  double get remainingPercent => (100 - usedPercent).clamp(0, 100).toDouble();

  factory PluginQuotaWindow.fromJson(Map<String, Object?> json) =>
      PluginQuotaWindow(
        usedPercent: json['usedPercent'] is num
            ? (json['usedPercent'] as num).toDouble()
            : 0,
        windowMinutes: json['windowMinutes'] is num
            ? (json['windowMinutes'] as num).toInt()
            : null,
        resetsAt: _parseDateTime(json['resetsAt']),
        label: json['label'] is String ? json['label'] as String : null,
        models: json['models'] is List
            ? [
                for (final item in json['models'] as List)
                  if (item is String && item.isNotEmpty) item,
              ]
            : null,
      );

  Map<String, Object?> toJson() => {
    'usedPercent': usedPercent,
    if (windowMinutes != null) 'windowMinutes': windowMinutes,
    if (resetsAt != null) 'resetsAt': resetsAt!.toIso8601String(),
    if (label != null) 'label': label,
    if (models != null) 'models': models,
  };
}

/// Quota snapshot returned by [ModelPluginBridge.getQuota].
class PluginQuotaInfo {
  const PluginQuotaInfo({
    required this.fetchedAt,
    this.plan,
    this.limitReached = false,
    this.credits,
    this.windows = const [],
    this.metadata = const {},
  });

  final DateTime fetchedAt;
  final String? plan;
  final bool limitReached;
  final String? credits;
  final List<PluginQuotaWindow> windows;
  final Map<String, Object?> metadata;

  factory PluginQuotaInfo.fromJson(Map<String, Object?> json) {
    final rawWindows = json['windows'];
    return PluginQuotaInfo(
      fetchedAt: _parseDateTime(json['fetchedAt']) ?? DateTime.now(),
      plan: json['plan'] is String ? json['plan'] as String : null,
      limitReached: json['limitReached'] == true,
      credits: json['credits'] is String ? json['credits'] as String : null,
      windows: rawWindows is List
          ? [
              for (final item in rawWindows)
                if (item is Map) PluginQuotaWindow.fromJson(_asStringMap(item)),
            ]
          : const [],
      metadata: _asStringMap(json['metadata']),
    );
  }

  Map<String, Object?> toJson() => {
    'fetchedAt': fetchedAt.toIso8601String(),
    if (plan != null) 'plan': plan,
    'limitReached': limitReached,
    if (credits != null) 'credits': credits,
    'windows': [for (final w in windows) w.toJson()],
    if (metadata.isNotEmpty) 'metadata': metadata,
  };
}

/// Anthropic Messages API request routed through a plugin provider and/or
/// `models.intercept` onion chain.
class PluginModelRequest {
  const PluginModelRequest({
    required this.providerId,
    required this.model,
    required this.body,
    this.headers = const {},
    this.stream = true,
    this.effort,
    this.fast = false,
    this.sessionId,
    this.accountId,
    this.apiKey,
    this.baseUrl,
  });

  final String providerId;
  final String model;
  final Map<String, Object?> body;
  final Map<String, String> headers;
  final bool stream;
  final String? effort;
  final bool fast;
  final String? sessionId;
  final String? accountId;
  final String? apiKey;
  final String? baseUrl;

  PluginModelRequest copyWith({
    String? providerId,
    String? model,
    Map<String, Object?>? body,
    Map<String, String>? headers,
    bool? stream,
    String? effort,
    bool? fast,
    String? sessionId,
    String? accountId,
    String? apiKey,
    String? baseUrl,
  }) => PluginModelRequest(
    providerId: providerId ?? this.providerId,
    model: model ?? this.model,
    body: body ?? this.body,
    headers: headers ?? this.headers,
    stream: stream ?? this.stream,
    effort: effort ?? this.effort,
    fast: fast ?? this.fast,
    sessionId: sessionId ?? this.sessionId,
    accountId: accountId ?? this.accountId,
    apiKey: apiKey ?? this.apiKey,
    baseUrl: baseUrl ?? this.baseUrl,
  );

  Map<String, Object?> toJson() => {
    'providerId': providerId,
    'model': model,
    'body': body,
    if (headers.isNotEmpty) 'headers': headers,
    'stream': stream,
    if (effort != null) 'effort': effort,
    if (fast) 'fast': fast,
    if (sessionId != null) 'sessionId': sessionId,
    if (accountId != null) 'accountId': accountId,
    if (apiKey != null) 'apiKey': apiKey,
    if (baseUrl != null) 'baseUrl': baseUrl,
  };

  factory PluginModelRequest.fromJson(Map<String, Object?> json) {
    final rawHeaders = json['headers'];
    final headers = <String, String>{
      if (rawHeaders is Map)
        for (final entry in rawHeaders.entries)
          '${entry.key}': '${entry.value ?? ''}',
    };
    return PluginModelRequest(
      providerId: '${json['providerId'] ?? ''}',
      model: '${json['model'] ?? ''}',
      body: _asStringMap(json['body']),
      headers: headers,
      stream: json['stream'] != false,
      effort: json['effort'] is String ? json['effort'] as String : null,
      fast: json['fast'] == true,
      sessionId: json['sessionId'] is String
          ? json['sessionId'] as String
          : null,
      accountId: json['accountId'] is String
          ? json['accountId'] as String
          : null,
      apiKey: json['apiKey'] is String ? json['apiKey'] as String : null,
      baseUrl: json['baseUrl'] is String ? json['baseUrl'] as String : null,
    );
  }
}

/// One Anthropic Messages Server-Sent Event frame emitted by a model plugin.
class AnthropicSseEvent {
  const AnthropicSseEvent({required this.event, required this.data});

  final String event;
  final Map<String, Object?> data;

  /// Formats as standard SSE wire text (`event: ...\ndata: ...\n\n`).
  String toSseFrame() => 'event: $event\ndata: ${jsonEncode(data)}\n\n';

  /// Formats as UTF-8 bytes ready to write into an `HttpResponse`.
  List<int> toSseBytes() => utf8.encode(toSseFrame());

  Map<String, Object?> toJson() => {'event': event, 'data': data};

  factory AnthropicSseEvent.fromJson(Map<String, Object?> json) {
    final rawData = json['data'];
    final data = _asStringMap(rawData);
    final rawEvent = json['event'];
    final event = rawEvent is String && rawEvent.isNotEmpty
        ? rawEvent
        : (data['type'] is String ? data['type'] as String : 'message');
    return AnthropicSseEvent(event: event, data: data);
  }
}

/// Folds a stream of [AnthropicSseEvent] frames into a single Anthropic
/// Messages JSON response (for `stream: false` callers).
class AnthropicSseAssembler {
  Map<String, Object?> _message = {
    'id': 'msg_plugin',
    'type': 'message',
    'role': 'assistant',
    'content': <Object?>[],
    'model': '',
    'stop_reason': null,
    'stop_sequence': null,
    'usage': {'input_tokens': 0, 'output_tokens': 0},
  };

  final Map<int, Map<String, Object?>> _blocks = {};
  final Map<int, StringBuffer> _toolJsonBuffers = {};

  void add(AnthropicSseEvent sse) {
    final data = sse.data;
    final type = sse.event.isNotEmpty ? sse.event : '${data['type'] ?? ''}';

    switch (type) {
      case 'message_start':
        final msg = _asStringMap(data['message']);
        if (msg.isNotEmpty) {
          _message = {
            ..._message,
            ...msg,
            'content': <Object?>[],
            'usage': {
              ..._asStringMap(_message['usage']),
              ..._asStringMap(msg['usage']),
            },
          };
        }
      case 'content_block_start':
        final index = data['index'] is num ? (data['index'] as num).toInt() : 0;
        final block = _asStringMap(data['content_block']);
        _blocks[index] = Map<String, Object?>.of(block);
        if (block['type'] == 'tool_use') {
          _toolJsonBuffers[index] = StringBuffer();
        }
      case 'content_block_delta':
        final index = data['index'] is num ? (data['index'] as num).toInt() : 0;
        final delta = _asStringMap(data['delta']);
        final block = _blocks.putIfAbsent(index, () => {'type': 'text', 'text': ''});
        switch (delta['type']) {
          case 'text_delta':
            block['text'] = '${block['text'] ?? ''}${delta['text'] ?? ''}';
          case 'thinking_delta':
            block['thinking'] =
                '${block['thinking'] ?? ''}${delta['thinking'] ?? ''}';
          case 'signature_delta':
            block['signature'] =
                '${block['signature'] ?? ''}${delta['signature'] ?? ''}';
          case 'input_json_delta':
            (_toolJsonBuffers[index] ??= StringBuffer()).write(
              '${delta['partial_json'] ?? ''}',
            );
        }
      case 'content_block_stop':
        final index = data['index'] is num ? (data['index'] as num).toInt() : 0;
        final buf = _toolJsonBuffers.remove(index);
        final block = _blocks[index];
        if (buf != null && block != null && block['type'] == 'tool_use') {
          final raw = buf.toString().trim();
          if (raw.isNotEmpty) {
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map) {
                block['input'] = _asStringMap(decoded);
              }
            } on FormatException {
              // Keep existing input map if partial JSON wasn't valid.
            }
          }
        }
      case 'message_delta':
        final delta = _asStringMap(data['delta']);
        if (delta.containsKey('stop_reason')) {
          _message['stop_reason'] = delta['stop_reason'];
        }
        if (delta.containsKey('stop_sequence')) {
          _message['stop_sequence'] = delta['stop_sequence'];
        }
        final usage = _asStringMap(data['usage']);
        if (usage.isNotEmpty) {
          _message['usage'] = {
            ..._asStringMap(_message['usage']),
            ...usage,
          };
        }
      case 'error':
        final err = _asStringMap(data['error']);
        throw PluginHostException(
          code: '${err['type'] ?? 'STREAM_ERROR'}',
          message: '${err['message'] ?? 'Anthropic stream error'}',
        );
    }
  }

  Map<String, Object?> buildMessage() {
    final indices = _blocks.keys.toList()..sort();
    return {
      ..._message,
      'content': [for (final i in indices) _blocks[i]!],
    };
  }

  static Future<Map<String, Object?>> collect(
    Stream<AnthropicSseEvent> events,
  ) async {
    final assembler = AnthropicSseAssembler();
    await for (final event in events) {
      assembler.add(event);
    }
    return assembler.buildMessage();
  }
}

/// Terminal handler used with [ModelPluginBridge.interceptMessages] so plugin
/// interceptors can wrap built-in (non-plugin) model providers as well.
typedef ModelForwardHandler =
    Stream<AnthropicSseEvent> Function(
      PluginModelRequest request,
      PluginCancellationToken cancelToken,
    );

/// Strongly typed bridge exposed to BaoCode's `lib/models/`.
class ModelPluginBridge {
  ModelPluginBridge(this._host);

  final PluginHost _host;

  /// Synchronous snapshot of currently registered plugin model providers.
  List<PluginModelProviderInfo> get providers => _host.registeredModelProviders;

  /// Synchronous snapshot of currently registered model interceptors.
  List<PluginModelInterceptorInfo> get interceptors =>
      _host.registeredModelInterceptors;

  /// Ensures the plugin host is started (if enabled plugins exist) and returns
  /// all registered plugin model providers.
  Future<List<PluginModelProviderInfo>> listProviders() async {
    await _host.ensureStarted();
    return providers;
  }

  /// Looks up a registered plugin provider by [providerId].
  PluginModelProviderInfo? findProvider(String providerId) {
    for (final provider in providers) {
      if (provider.id == providerId) return provider;
    }
    return null;
  }

  /// Whether any currently registered interceptor matches [providerId]/[model].
  bool hasInterceptorsFor(String providerId, String model) =>
      _matchingInterceptors(providerId, model).isNotEmpty;

  /// Invokes `auth.login` on plugin model provider [providerId].
  Future<PluginAuthResult> authLogin(
    String providerId, {
    Map<String, Object?> params = const {},
    PluginCancellationToken? cancelToken,
  }) async {
    final raw = await _host.callRpc(
      'models.authLogin',
      {'providerId': providerId, 'params': params},
      cancelToken: cancelToken,
    );
    return PluginAuthResult.fromJson(_asStringMap(raw));
  }

  /// Invokes `auth.refresh` on plugin model provider [providerId].
  Future<PluginAuthResult> authRefresh(
    String providerId, {
    required String accountId,
    String? refreshToken,
    Map<String, Object?> params = const {},
    PluginCancellationToken? cancelToken,
  }) async {
    final raw = await _host.callRpc(
      'models.authRefresh',
      {
        'providerId': providerId,
        'accountId': accountId,
        'refreshToken': ?refreshToken,
        'params': params,
      },
      cancelToken: cancelToken,
    );
    return PluginAuthResult.fromJson(_asStringMap(raw));
  }

  /// Lists models provided by plugin model provider [providerId].
  Future<List<PluginModelInfo>> listModels(
    String providerId, {
    String? accountId,
    String? apiKey,
    String? baseUrl,
    PluginCancellationToken? cancelToken,
  }) async {
    final raw = await _host.callRpc(
      'models.listModels',
      {
        'providerId': providerId,
        'accountId': ?accountId,
        'apiKey': ?apiKey,
        'baseUrl': ?baseUrl,
      },
      cancelToken: cancelToken,
    );
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) PluginModelInfo.fromJson(_asStringMap(item)),
    ];
  }

  /// Fetches quota / rate-limit info from plugin model provider [providerId].
  Future<PluginQuotaInfo?> getQuota(
    String providerId, {
    String? accountId,
    String? apiKey,
    PluginCancellationToken? cancelToken,
  }) async {
    final raw = await _host.callRpc(
      'models.getQuota',
      {
        'providerId': providerId,
        'accountId': ?accountId,
        'apiKey': ?apiKey,
      },
      cancelToken: cancelToken,
    );
    if (raw == null) return null;
    return PluginQuotaInfo.fromJson(_asStringMap(raw));
  }

  /// Executes an Anthropic Messages request against a plugin provider,
  /// automatically flowing through every matching `models.intercept` onion
  /// layer with backpressure and `AbortSignal` cancellation propagation.
  Stream<AnthropicSseEvent> messages(
    PluginModelRequest request, {
    PluginCancellationToken? cancelToken,
  }) {
    final effectiveToken = cancelToken ?? PluginCancellationToken();
    final callId = _host.nextId('call');

    return Stream<AnthropicSseEvent>.multi((controller) {
      var paused = false;
      var cancelled = false;
      StreamSubscription<AnthropicSseEvent>? sub;

      controller
        ..onPause = () {
          paused = true;
          sub?.pause();
        }
        ..onResume = () {
          paused = false;
          sub?.resume();
        }
        ..onCancel = () async {
          cancelled = true;
          effectiveToken.cancel('Consumer cancelled messages stream');
          final active = sub;
          sub = null;
          if (active != null) {
            await active.cancel();
          }
        };

      unawaited(() async {
        try {
          if (cancelled || controller.isClosed) return;
          effectiveToken.throwIfCancelled();
          await _host.ensureStarted();
          if (cancelled || controller.isClosed) return;
          effectiveToken.throwIfCancelled();

          final stream = _runInterceptChain(
            request: request,
            callId: callId,
            cancelToken: effectiveToken,
            forward: (req, ct) => _invokeProviderMessages(
              req,
              callId: callId,
              cancelToken: ct,
            ),
          );

          if (cancelled || controller.isClosed) return;
          final inner = stream.listen(
            controller.add,
            onError: controller.addError,
            onDone: controller.close,
          );
          if (cancelled || controller.isClosed) {
            await inner.cancel();
            return;
          }
          sub = inner;
          if (paused) {
            inner.pause();
          }
        } on Object catch (error, stack) {
          if (!cancelled && !controller.isClosed) {
            controller
              ..addError(error, stack)
              ..close();
          }
        }
      }());
    });
  }

  /// Convenience stream returning UTF-8 Anthropic SSE frames
  /// (`event: ...\ndata: ...\n\n`) ready to pipe into `HttpResponse`.
  Stream<List<int>> messagesSseBytes(
    PluginModelRequest request, {
    PluginCancellationToken? cancelToken,
  }) => messages(request, cancelToken: cancelToken).map((e) => e.toSseBytes());

  /// Executes [messages] and assembles all SSE events into a complete
  /// non-streaming Anthropic Messages JSON object.
  Future<Map<String, Object?>> messagesJson(
    PluginModelRequest request, {
    PluginCancellationToken? cancelToken,
  }) => AnthropicSseAssembler.collect(
    messages(request, cancelToken: cancelToken),
  );

  /// Runs all matching `models.intercept` onion layers around an arbitrary
  /// terminal [forward] handler (e.g. a built-in BaoCode model provider).
  ///
  /// When zero enabled plugins exist or no interceptors match, invokes
  /// [forward] directly with zero Bun startup overhead.
  Stream<AnthropicSseEvent> interceptMessages(
    PluginModelRequest request, {
    required ModelForwardHandler forward,
    PluginCancellationToken? cancelToken,
  }) {
    final effectiveToken = cancelToken ?? PluginCancellationToken();
    if (!_host.isRunning && !_host.hasEnabledPlugins) {
      return forward(request, effectiveToken);
    }
    final callId = _host.nextId('call');
    return _runInterceptChain(
      request: request,
      callId: callId,
      cancelToken: effectiveToken,
      forward: forward,
    );
  }

  Stream<AnthropicSseEvent> _runInterceptChain({
    required PluginModelRequest request,
    required String callId,
    required PluginCancellationToken cancelToken,
    required ModelForwardHandler forward,
  }) {
    final matched = _matchingInterceptors(request.providerId, request.model);
    if (matched.isEmpty) {
      return forward(request, cancelToken);
    }

    Stream<AnthropicSseEvent> runLayer(
      int index,
      PluginModelRequest current,
      PluginCancellationToken token,
    ) {
      if (index >= matched.length) {
        return forward(current, token);
      }
      final interceptor = matched[index];
      final rawStream = _host.openInterceptStream(
        callId: callId,
        interceptorId: interceptor.id,
        request: current.toJson(),
        cancelToken: token,
        onForward: (nextReqJson, layerCancelToken) async {
          final linked = PluginCancellationToken();
          final detachOuter = token.addListener(linked.cancel);
          final detachLayer = layerCancelToken.addListener(linked.cancel);
          final nextReq = PluginModelRequest.fromJson(nextReqJson);
          final nextEvents = runLayer(index + 1, nextReq, linked);
          return Stream<Map<String, Object?>>.multi((controller) {
            final sub = nextEvents.listen(
              (event) => controller.add(event.toJson()),
              onError: controller.addError,
              onDone: () {
                detachOuter();
                detachLayer();
                controller.close();
              },
            );
            controller
              ..onPause = sub.pause
              ..onResume = sub.resume
              ..onCancel = () async {
                detachOuter();
                detachLayer();
                linked.cancel('Forward consumer cancelled');
                await sub.cancel();
              };
          });
        },
      );
      return rawStream.map(
        (chunk) => AnthropicSseEvent.fromJson(_asStringMap(chunk)),
      );
    }

    return runLayer(0, request, cancelToken);
  }

  Stream<AnthropicSseEvent> _invokeProviderMessages(
    PluginModelRequest request, {
    required String callId,
    required PluginCancellationToken cancelToken,
  }) {
    final rawStream = _host.openStream(
      'models.messages',
      {'request': request.toJson()},
      callId: callId,
      cancelToken: cancelToken,
    );
    return rawStream.map((chunk) => AnthropicSseEvent.fromJson(_asStringMap(chunk)));
  }

  List<PluginModelInterceptorInfo> _matchingInterceptors(
    String providerId,
    String model,
  ) {
    final indexed = <(int, PluginModelInterceptorInfo)>[];
    final all = interceptors;
    for (var i = 0; i < all.length; i++) {
      final candidate = all[i];
      if (candidate.matches(providerId, model)) {
        indexed.add((i, candidate));
      }
    }
    // Higher priority executes outermost; ties preserve registration order.
    indexed.sort((a, b) {
      final byPriority = b.$2.priority.compareTo(a.$2.priority);
      return byPriority != 0 ? byPriority : a.$1.compareTo(b.$1);
    });
    return [for (final item in indexed) item.$2];
  }
}

/// Glob matcher supporting `*`, `**`, and `?`.
bool matchModelGlob(String pattern, String value) {
  final buffer = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final ch = pattern[i];
    if (ch == '*') {
      if (i + 1 < pattern.length && pattern[i + 1] == '*') {
        buffer.write('.*');
        i++;
      } else {
        buffer.write(pattern.contains('/') ? '[^/]*' : '.*');
      }
    } else if (ch == '?') {
      buffer.write(pattern.contains('/') ? '[^/]' : '.');
    } else {
      buffer.write(RegExp.escape(ch));
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString()).hasMatch(value);
}

Map<String, Object?> _asStringMap(Object? raw) {
  if (raw is! Map) return const {};
  return {for (final entry in raw.entries) '${entry.key}': entry.value};
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is String && raw.isNotEmpty) {
    return DateTime.tryParse(raw);
  }
  if (raw is num && raw > 0) {
    final ms = raw > 100000000000 ? raw.toInt() : (raw * 1000).toInt();
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }
  return null;
}
