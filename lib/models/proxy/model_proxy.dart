import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_websearch/bao_websearch.dart';
import 'package:flutter/foundation.dart';

import '../../network/http_timeout.dart';
import '../../network/tls.dart';
import '../../usage/usage_capture.dart';
import '../../usage/usage_ledger.dart';
import '../../usage/usage_trace.dart';
import '../antigravity/antigravity_accounts_io.dart';
import '../antigravity/antigravity_api.dart';
import '../codex/codex_accounts_io.dart';
import '../codex/codex_api.dart';
import '../codex/codex_service.dart';
import '../launch_environment.dart';
import '../model_provider.dart';
import '../upstream.dart';
import 'prompt_cache_key.dart';
import 'translate/antigravity_request.dart';
import 'translate/antigravity_response.dart';
import 'translate/antigravity_signature.dart';
import 'translate/common.dart' show sseEvent;
import 'translate/gemini_request.dart';
import 'translate/openai_chat_request.dart';
import 'translate/openai_chat_response.dart';
import 'translate/responses_request.dart';
import 'translate/responses_response.dart';
import 'translate/thinking.dart';
import 'watched_socket.dart';

/// In-memory scoped access grant allowing one kernel plugin to reach an
/// explicit allowlist of configured providers through [ModelProxy].
class PluginProxyGrant {
  PluginProxyGrant({
    required this.pluginId,
    required this.pluginLabel,
    required this.token,
    required Set<String> allowedProviders,
  }) : allowedProviders = Set.unmodifiable(allowedProviders);

  final String pluginId;
  final String pluginLabel;
  final String token;
  final Set<String> allowedProviders;

  PluginProxyGrant copyWith({
    String? pluginLabel,
    Set<String>? allowedProviders,
  }) => PluginProxyGrant(
    pluginId: pluginId,
    pluginLabel: pluginLabel ?? this.pluginLabel,
    token: token,
    allowedProviders: allowedProviders ?? this.allowedProviders,
  );
}

sealed class _ProxyCaller {
  const _ProxyCaller();
}

final class _AppCaller extends _ProxyCaller {
  const _AppCaller();
}

final class _PluginCaller extends _ProxyCaller {
  const _PluginCaller(this.grant);

  final PluginProxyGrant grant;
}

/// Anthropic's Messages API on this machine, in front of the upstreams
/// that speak OpenAI's: Claude Code is pointed at it
/// (`ANTHROPIC_BASE_URL`), and each request is translated for the
/// upstream, and its answer back, as it streams (see translate/).
///
/// A request goes to the provider its path names, unless its model is
/// another's ([modelRef], `@<id>/<model>`: a role on another upstream
/// than the session's), as that one's model; at the endpoint that model
/// is spoken to at ([ModelProvider.protocolOf]). One of Anthropic's API is
/// passed its request as it came, only the key and its headers set here:
/// a session on it comes here when a role of it runs elsewhere, or one of
/// its models is spoken to through here.
///
/// Listens on 127.0.0.1 only, on a port of the system's choosing, and
/// answers only a request with its [token] (Claude Code's
/// `ANTHROPIC_AUTH_TOKEN`), made anew each run. The providers' keys stay
/// here: read as each request goes out, so a key changed applies at once.
///
/// A ChatGPT (Codex) provider's request goes as one of its accounts
/// ([CodexAccounts]), an Antigravity one's as one of its Google accounts
/// ([AntigravityAccounts]): to another when that one is out of quota.
///
/// `/p/<provider>/v1/messages` and `/p/<provider>/v1/messages/count_tokens`
/// (an estimate: the upstreams have none).
///
/// A request Claude Code gives up on (it closes the connection: it timed
/// out, or was interrupted) is given up on upstream too, at once, and kept
/// as cancelled ([UsageCall.cancelled]).
///
/// A web search tool's own request (Claude Code's `WebSearch`: Anthropic's
/// `web_search` tool alone) to a model that does not run that tool itself
/// is answered here, by a search of the web's engines ([WebSearch]): see
/// [_runsWebSearch].
class ModelProxy {
  ModelProxy({
    required this._provider,
    required this._key,
    this._onError,
    this._findProxy,
    this._codex,
    this._antigravity,
    this._signatures,
    this._usage,
    WebSearch? webSearch,
    NativeSearchSupport? searchSupport,
    this.connectionTimeout = const Duration(seconds: 30),
    this.requestTimeout = const Duration(seconds: 300),
    this.firstTokenTimeout,
    this.streamIdleTimeout = const Duration(seconds: 180),
    this.errorBodyTimeout = const Duration(seconds: 15),
    @visibleForTesting String? token,
  }) : token = token ?? _newToken(),
       _searchSupport = searchSupport ?? NativeSearchSupport() {
    _webSearch =
        webSearch ??
        WebSearch(
          client: () async =>
              HttpClient(context: await upstreamSecurityContext())
                ..findProxy = _findProxy ?? (_) => 'DIRECT',
        );
  }

  /// TCP connect timeout to upstream (or HTTP proxy).
  final Duration connectionTimeout;

  /// Max wait for upstream connection + response headers (TTFB).
  final Duration requestTimeout;

  /// Max wait between receiving 200 SSE headers and the first meaningful
  /// content/reasoning/tool event (covers long-context prefill and hidden
  /// reasoning). Defaults to [streamIdleTimeout] when omitted.
  final Duration? firstTokenTimeout;

  /// Max quiet interval between meaningful upstream stream events (also bounds
  /// non-stream response reads).
  final Duration streamIdleTimeout;

  /// Max wait for reading upstream error bodies (>= 400) or client request body.
  final Duration errorBodyTimeout;

  final ModelProvider? Function(String id) _provider;

  /// The ChatGPT (Codex) providers' accounts.
  final CodexAccounts? _codex;

  /// The Antigravity providers' accounts.
  final AntigravityAccounts? _antigravity;

  /// Where Gemini's thought signatures are kept, which its calls' ids
  /// refer to; in the ids themselves without it.
  final SignatureStore? _signatures;
  final Future<String?> Function(String id) _key;
  final void Function(String id, String? error)? _onError;

  /// Where each request to an upstream is kept (see [UsageLedger]); none
  /// kept without it.
  final UsageLedger Function()? _usage;

  /// The HTTP proxy to reach the upstreams through, a connection each
  /// (the app's `NetworkProxy`); straight to them without one.
  final String Function(Uri url)? _findProxy;

  /// What a request must carry, as a bearer token or `x-api-key`.
  final String token;

  /// The search a web search tool's request is answered by, for a model
  /// that does not run that tool itself.
  late final WebSearch _webSearch;

  /// Which models run the web search tool themselves, as last seen.
  final NativeSearchSupport _searchSupport;

  static String _newToken() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 32; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  Future<HttpServer>? _server;
  WatchedServerSocket? _sockets;
  HttpClient? _client;

  /// Active scoped grants keyed by plugin id (memory only; never persisted).
  final Map<String, PluginProxyGrant> _pluginGrants = {};

  /// In-flight request slots grouped by plugin id so revoking a token aborts
  /// active upstream requests immediately.
  final Map<String, Set<_Slot>> _pluginSlots = {};

  /// Ensures the loopback server is bound and returns its port.
  Future<int> ensureServer() async {
    final server = await (_server ??= _bind());
    return server.port;
  }

  /// Issues (or updates) an in-memory scoped token for [pluginId]. Passing an
  /// empty [allowedProviders] revokes any existing grant and returns `null`.
  Future<({String baseUrl, String token})?> issuePluginToken(
    String pluginId, {
    required String pluginLabel,
    required Set<String> allowedProviders,
  }) async {
    if (allowedProviders.isEmpty) {
      revokePluginToken(pluginId);
      return null;
    }
    final port = await ensureServer();
    final existing = _pluginGrants[pluginId];
    final grant = existing != null
        ? existing.copyWith(
            pluginLabel: pluginLabel,
            allowedProviders: allowedProviders,
          )
        : PluginProxyGrant(
            pluginId: pluginId,
            pluginLabel: pluginLabel,
            token: 'bcplg_${_newToken()}',
            allowedProviders: allowedProviders,
          );
    _pluginGrants[pluginId] = grant;
    return (baseUrl: 'http://127.0.0.1:$port', token: grant.token);
  }

  /// Replaces [pluginId]'s allowlist in place; an empty set revokes the token.
  /// Any in-flight plugin request targeting a provider removed from
  /// [allowedProviders] is aborted immediately.
  void updatePluginProviders(String pluginId, Set<String> allowedProviders) {
    if (allowedProviders.isEmpty) {
      revokePluginToken(pluginId);
      return;
    }
    final existing = _pluginGrants[pluginId];
    if (existing == null) return;
    _pluginGrants[pluginId] = existing.copyWith(
      allowedProviders: allowedProviders,
    );
    final active = _pluginSlots[pluginId];
    if (active == null) return;
    for (final slot in active.toList()) {
      if (slot.usesDisallowedProvider(allowedProviders)) {
        active.remove(slot);
        slot.revoke();
      }
    }
    if (active.isEmpty) _pluginSlots.remove(pluginId);
  }

  /// Immediately revokes [pluginId]'s scoped token and aborts all in-flight
  /// upstream requests made with that token.
  void revokePluginToken(String pluginId) {
    _pluginGrants.remove(pluginId);
    final active = _pluginSlots.remove(pluginId);
    if (active == null) return;
    for (final slot in active) {
      slot.revoke();
    }
  }

  /// Active scoped grant for [pluginId], if any (for tests).
  @visibleForTesting
  PluginProxyGrant? pluginGrantOf(String pluginId) => _pluginGrants[pluginId];

  /// Where [providerId]'s requests go, the proxy started if not yet.
  Future<ProxyEndpoint> endpoint(String providerId) async {
    final server = await (_server ??= _bind());
    return (
      baseUrl: modelProxyUrl(server.port, providerId).toString(),
      token: token,
    );
  }

  Future<HttpServer> _bind() async {
    final sockets = _sockets = await WatchedServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final server = HttpServer.listenOn(sockets);
    server.listen((request) => unawaited(_handle(request)));
    return server;
  }

  Future<HttpClient> _upstream() async {
    if (_client case final client?) return client;
    return _client = HttpClient(context: await upstreamSecurityContext())
      ..connectionTimeout = connectionTimeout
      ..idleTimeout = const Duration(seconds: 30)
      ..findProxy = _findProxy ?? (_) => 'DIRECT';
  }

  /// Drops idle pooled connections so subsequent requests open fresh sockets
  /// (e.g. after switching network or system proxy). In-flight streams finish
  /// undisturbed.
  void resetConnections() {
    final old = _client;
    _client = null;
    old?.close();
  }

  Future<void> close() async {
    final server = await _server;
    _server = null;
    for (final pluginId in _pluginGrants.keys.toList()) {
      revokePluginToken(pluginId);
    }
    await server?.close(force: true);
    await _sockets?.close();
    _sockets = null;
    _client?.close(force: true);
    _client = null;
  }

  // --- A request -----------------------------------------------------------

  _ProxyCaller? _authenticate(HttpRequest request) {
    final bearer = request.headers.value(HttpHeaders.authorizationHeader);
    final given = switch (bearer) {
      final value? when value.startsWith('Bearer ') => value.substring(7),
      _ => request.headers.value('x-api-key'),
    };
    if (given == null) return null;
    final trimmed = given.trim();
    if (_same(trimmed, token)) return const _AppCaller();
    _PluginCaller? matched;
    for (final grant in _pluginGrants.values) {
      if (_same(trimmed, grant.token)) {
        matched = _PluginCaller(grant);
      }
    }
    return matched;
  }

  /// In time that does not say how much of it matched.
  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  /// The request being answered: its trace, where it is followed whole
  /// (what [_json] answers goes in it too), and whether Claude Code is
  /// still there.
  static const _slotKey = #proxyRequest;

  static _Slot? get _slot => Zone.current[_slotKey] as _Slot?;

  static UsageTrace? get _trace => _slot?.trace;

  Future<void> _handle(HttpRequest request) => runZoned(
    () => _answer(request),
    zoneValues: {_slotKey: _Slot(_sockets?.endOf(request))},
  );

  /// [upstream] given up on when Claude Code is (its connection to
  /// [response] closed) before it is answered: after, see [_watchUpstream].
  static void _dropWithClient(
    HttpResponse response,
    HttpClientRequest upstream,
  ) {
    void drop([Object? _]) => upstream.abort(const _ClientGone());
    unawaited(response.done.then<void>((_) {}, onError: drop));
    unawaited(_slot?.gone?.then(drop));
  }

  /// Resolves [future] or throws [_ClientGone] immediately if the client
  /// disconnects while waiting (e.g. during OAuth token/project lookup).
  static Future<T> _awaitWhileClient<T>(Future<T> future) {
    final slot = _slot;
    final gone = slot?.gone;
    if (slot == null || gone == null) return future;
    if (slot.left) return Future.error(const _ClientGone());
    final completer = Completer<T>();
    future.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    unawaited(
      gone.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(const _ClientGone());
        }
      }),
    );
    return completer.future;
  }

  /// Waits [delay], aborting immediately if the client disconnects.
  static Future<void> _delayWhileClient(Duration delay) =>
      _awaitWhileClient(Future<void>.delayed(delay));

  /// Sends a POST request upstream with [requestTimeout] covering opening the
  /// request and waiting for response headers, aborted immediately if the
  /// client disconnects or the timeout expires.
  Future<HttpClientResponse> _sendUpstream(
    HttpClient client,
    Uri url,
    HttpResponse response, {
    required void Function(HttpClientRequest request) prepare,
    required List<int> body,
  }) => sendHttpRequest(
    client,
    'POST',
    url,
    timeout: requestTimeout,
    prepare: prepare,
    body: body,
    cancel: _slot?.gone,
    cancelError: () => const _ClientGone(),
    onRequest: (request) => _dropWithClient(response, request),
  );

  /// Watches an upstream [answer] stream with per-chunk [streamIdleTimeout]
  /// (and optional [totalTimeout]) plus immediate cancellation when the client
  /// disconnects.
  Stream<List<int>> _watchUpstream(
    Stream<List<int>> answer, {
    required String upstreamName,
    Duration? idleTimeout,
    Duration? totalTimeout,
  }) => watchHttpResponseStream(
    answer,
    idleTimeout: idleTimeout ?? streamIdleTimeout,
    totalTimeout: totalTimeout,
    cancel: _slot?.gone,
    cancelError: () => const _ClientGone(),
    label: upstreamName,
  );

  /// Watches decoded upstream SSE lines with a progress-based idle timeout
  /// that ignores keep-alive comments, pings, and empty deltas.
  Stream<String> _watchUpstreamLines(
    Stream<List<int>> answer, {
    required String upstreamName,
    required bool Function(String line) isProgress,
    Duration? idleTimeout,
    Duration? initialTimeout,
    Duration? totalTimeout,
  }) => watchProgressStream<String>(
    answer
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter()),
    idleTimeout: idleTimeout ?? streamIdleTimeout,
    initialTimeout: initialTimeout ?? firstTokenTimeout ?? streamIdleTimeout,
    isProgress: isProgress,
    totalTimeout: totalTimeout,
    cancel: _slot?.gone,
    cancelError: () => const _ClientGone(),
    label: upstreamName,
  );

  /// Whether an OpenAI Responses SSE line carries meaningful model progress
  /// (ignoring SSE comments, pings, `response.created`/`in_progress`/`queued`,
  /// and empty keep-alive text deltas).
  static bool _isResponsesProgressLine(String line) {
    if (!line.startsWith('data:')) return false;
    final data = line.substring(5).trim();
    if (data.isEmpty) return false;
    Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      return false;
    }
    if (decoded is! Map) return false;
    final type = decoded['type'];
    if (type is! String || type.isEmpty) return false;
    if (type == 'ping' ||
        type == 'keepalive' ||
        type == 'keep_alive' ||
        type == 'response.created' ||
        type == 'response.in_progress' ||
        type == 'response.queued') {
      return false;
    }
    if (type == 'response.output_text.delta') {
      final delta = decoded['delta'];
      return delta is String && delta.isNotEmpty;
    }
    if (type == 'response.reasoning_summary_text.delta') {
      final delta = decoded['delta'];
      return delta is String && delta.isNotEmpty;
    }
    return true;
  }

  /// Whether an OpenAI Chat Completions SSE line carries meaningful progress
  /// (ignoring SSE comments, pings, and empty delta keep-alives).
  static bool _isOpenAIChatProgressLine(String line) {
    if (!line.startsWith('data:')) return false;
    final data = line.substring(5).trim();
    if (data.isEmpty) return false;
    if (data == '[DONE]') return true;
    Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      return false;
    }
    if (decoded is! Map) return false;
    if (decoded['error'] != null) return true;
    if (decoded['usage'] != null) return true;
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return false;
    final first = choices.first;
    if (first is! Map) return false;
    final finish = first['finish_reason'];
    if (finish is String && finish.isNotEmpty) return true;
    final delta = first['delta'];
    if (delta is! Map) return false;
    for (final key in const [
      'content',
      'reasoning_content',
      'reasoning',
      'reasoning_details',
      'tool_calls',
      'function_call',
    ]) {
      final value = delta[key];
      if (value is String && value.isNotEmpty) return true;
      if (value is List && value.isNotEmpty) return true;
      if (value is Map && value.isNotEmpty) return true;
    }
    return false;
  }

  /// Whether a Gemini / Antigravity SSE line carries meaningful payload data.
  static bool _isGeminiProgressLine(String line) {
    if (!line.startsWith('data:')) return false;
    final data = line.substring(5).trim();
    if (data.isEmpty) return false;
    if (data == '[DONE]') return true;
    Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      return false;
    }
    if (decoded is Map && decoded['type'] == 'ping') return false;
    return decoded is Map || decoded is List;
  }

  /// Reads an upstream error response body (>= 400) within [errorBodyTimeout],
  /// aborting if the client disconnects. On read timeout, returns empty string
  /// so the upstream HTTP status is still returned promptly instead of hanging.
  Future<String> _readErrorBody(
    HttpClientResponse answer, {
    required String upstreamName,
  }) async {
    try {
      return await readHttpResponseText(
        answer,
        timeout: errorBodyTimeout,
        cancel: _slot?.gone,
        cancelError: () => const _ClientGone(),
        label: '$upstreamName error body',
      );
    } on _ClientGone {
      rethrow;
    } on TimeoutException {
      return '';
    }
  }

  Future<void> _answer(HttpRequest request) async {
    final slot = _slot!;
    final response = request.response;
    UsageMeter? meter;
    UsageLedger? ledger;
    String? trackedPluginId;
    try {
      final caller = _authenticate(request);
      if (caller == null) {
        return await _fail(response, 401, 'Not this proxy\'s token');
      }
      final pluginGrant = caller is _PluginCaller ? caller.grant : null;
      if (pluginGrant != null) {
        slot.enableRevocation();
        trackedPluginId = pluginGrant.pluginId;
        (_pluginSlots[trackedPluginId] ??= {}).add(slot);
      }
      final segments = request.uri.pathSegments;
      if (request.method != 'POST' ||
          segments.length < 4 ||
          segments[0] != 'p' ||
          segments[2] != 'v1' ||
          segments[3] != 'messages') {
        return await _fail(
          response,
          404,
          'No such endpoint: ${request.uri.path}',
        );
      }
      final providerId = segments[1];
      if (pluginGrant != null) slot.pathProviderId = providerId;
      final countTokens = segments.length == 5 && segments[4] == 'count_tokens';
      if (segments.length != 4 && !countTokens) {
        return await _fail(
          response,
          404,
          'No such endpoint: ${request.uri.path}',
        );
      }
      final (text, body) = await _readJson(request, timeout: errorBodyTimeout);
      if (body is! Map<String, Object?>) {
        return await _fail(response, 400, 'The request is not a JSON object');
      }
      // A model of another upstream (a subagent's, `@<id>/<model>`): to
      // that one, by its own name.
      final ref = parseModelRef('${body['model'] ?? ''}');
      final wanted = ref?.provider ?? providerId;
      if (pluginGrant != null) {
        slot.targetProviderId = wanted;
        final activeGrant = _pluginGrants[pluginGrant.pluginId];
        if (activeGrant == null) {
          return await _fail(response, 401, 'Not this proxy\'s token');
        }
        // Uniform 403 before _provider() lookup prevents enumerating providers.
        final pathAllowed = activeGrant.allowedProviders.contains(providerId);
        final targetAllowed = activeGrant.allowedProviders.contains(wanted);
        if (!pathAllowed || !targetAllowed || wanted == builtinProviderId) {
          return await _fail(
            response,
            403,
            'Provider is not allowed for this plugin',
          );
        }
      }
      final found = wanted == builtinProviderId ? null : _provider(wanted);
      if (found == null) {
        if (pluginGrant != null) {
          return await _fail(
            response,
            403,
            'Provider is not allowed for this plugin',
          );
        }
        return await _fail(response, 404, 'No such provider: $wanted');
      }
      if (pluginGrant != null && !found.enabled) {
        return await _fail(
          response,
          403,
          'Provider is not allowed for this plugin',
        );
      }
      // A model of an endpoint of its own (a relay's Claude at its Messages
      // API): spoken to there, its effort after its name as ever.
      final requested = parseSuffix(ref?.model ?? '${body['model'] ?? ''}');
      final provider = found.speakingFor(requested.modelName.trim());
      final modelName = requested.modelName.trim();
      // What the model asks for as its most output tokens: asked over it,
      // the request comes down to it, for whatever protocol is spoken.
      // Runs before effort resolution so plugin thinking budgets reflect
      // the capped/disabled value. A count of tokens is left as it came
      // (its `max_tokens` has no part in what it answers).
      if (!countTokens) capMaxTokens(body, found.model(modelName));
      final allowBodyThinking = pluginGrant != null;
      if (provider.protocol.proxied && !requested.hasSuffix) {
        final efforts =
            found.model(modelName)?.effortLevels ??
            ProviderModel.defaultEfforts;
        final resolved = resolveBodyEffort(
          body,
          efforts,
          acceptThinkingBudget: allowBodyThinking,
        );
        final baseModel = ref?.model ?? modelName;
        body['model'] = resolved.isEmpty ? baseModel : '$baseModel($resolved)';
      } else if (ref != null) {
        body['model'] = ref.model;
      }
      // A web search tool's own request: plugins are denied before probing.
      final search = countTokens ? null : onlyWebSearchTool(body);
      if (pluginGrant != null && search != null) {
        return await _fail(
          response,
          403,
          'Web search proxy is not allowed for plugins',
        );
      }
      final native = search == null
          ? null
          : _runsWebSearch(provider, modelName);
      if (search != null && native == false) {
        return await _searchHere(body, search, response);
      }
      // Not known: found out from its answer.
      final probe = search != null && native == null
          ? (search: search, model: modelName)
          : null;
      if (!countTokens) {
        ledger = _usage?.call();
        if (ledger != null && ledger.enabled) {
          final followed = meter = _meter(
            provider,
            body,
            request,
            text.length,
            ledger.detailed,
            pluginGrant: pluginGrant,
          );
          ledger.begin(followed, () => followed.progress);
          if (ledger.trace) {
            final trace = UsageTrace(UsageTrace.newId(DateTime.now()))
              ..asked(
                method: request.method,
                url: request.uri.toString(),
                headers: UsageTraceMessage.headersOf(request.headers.forEach),
                body: text,
              );
            meter.trace = trace;
            slot.trace = trace;
          }
        }
      }
      if (provider.protocol == ProviderProtocol.anthropic) {
        return await _passThrough(
          provider,
          body,
          request,
          response,
          countTokens: countTokens,
          meter: meter,
          search: search,
          probe: probe,
          pluginGrant: pluginGrant,
        );
      }
      if (countTokens) {
        return await _json(response, 200, {
          'input_tokens': await _estimate(body),
        });
      }
      await _forward(
        provider,
        body,
        response,
        sessionHeader: pluginGrant == null
            ? request.headers.value(sessionHeaderName)
            : null,
        sessionOverride: pluginGrant == null
            ? null
            : 'plugin:${pluginGrant.pluginId}',
        meter: meter,
        search: search,
        probe: probe,
        allowBodyThinking: allowBodyThinking,
      );
    } on FormatException catch (error) {
      meter?.fail('The request is not JSON: ${error.message}');
      await _fail(response, 400, 'The request is not JSON: ${error.message}');
    } on Object catch (error) {
      if (slot.left || error is _ClientGone) {
        // Given up on by Claude Code, its upstream request with it; closed
        // for the server to let its connection go.
        meter?.cancel();
        await response.close().catchError((_) {});
      } else {
        debugPrint('Model proxy: $error');
        meter?.fail('$error');
        if (slot.eventsStarted) {
          await _failStream(response, error);
        } else if (slot.headersSent) {
          await _abortResponse(response);
        } else {
          final status = error is TimeoutException ? 504 : 502;
          await _fail(response, status, '$error');
        }
      }
    } finally {
      if (trackedPluginId != null) {
        final set = _pluginSlots[trackedPluginId];
        set?.remove(slot);
        if (set != null && set.isEmpty) _pluginSlots.remove(trackedPluginId);
      }
      final trace = meter?.trace;
      trace?.finish(
        response.statusCode,
        UsageTraceMessage.headersOf(response.headers.forEach),
      );
      if (meter?.finish(response.statusCode) case final call?) {
        ledger?.record(call, trace: trace);
      }
      if (meter != null) ledger?.end(meter);
    }
  }

  /// Follows [body]'s request to [provider] for the [UsageLedger].
  UsageMeter _meter(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpRequest request,
    int length,
    bool detailed, {
    PluginProxyGrant? pluginGrant,
  }) {
    final requested = parseSuffix('${body['model'] ?? ''}');
    final suffix = requested.hasSuffix ? requested.rawSuffix.trim() : '';
    final fast = suffix.endsWith(fastModelSuffix);
    final effort =
        (fast
                ? suffix.substring(0, suffix.length - fastModelSuffix.length)
                : suffix)
            .trim();
    if (pluginGrant != null) {
      return UsageMeter(
        provider: provider.id,
        providerName: provider.name,
        protocol: provider.protocol.name,
        model: requested.modelName.trim(),
        effort: effort.isEmpty ? null : effort,
        fast: fast,
        stream: body['stream'] == true,
        session: 'plugin:${pluginGrant.pluginId}',
        sessionTitle: pluginGrant.pluginLabel,
        parentSessionId: null,
        workerId: null,
        workerName: null,
        requestBytes: length,
        info: analyzeRequest(body, (_) => null, detailed: detailed),
      );
    }
    final session =
        request.headers.value(UsageHeaders.session) ??
        sessionId(body, header: request.headers.value(sessionHeaderName));
    final scope = UsageScope.parseHeaderValue(
      request.headers.value(UsageHeaders.usageScope),
    );
    final parentSessionId =
        scope?.parentSessionId ??
        request.headers.value(UsageHeaders.parentSession);
    return UsageMeter(
      provider: provider.id,
      providerName: provider.name,
      protocol: provider.protocol.name,
      model: requested.modelName.trim(),
      effort: effort.isEmpty ? null : effort,
      fast: fast,
      stream: body['stream'] == true,
      session: session,
      parentSessionId: parentSessionId,
      workerId:
          scope?.workerId ??
          ((parentSessionId != null &&
                  session != null &&
                  session != parentSessionId)
              ? session
              : null),
      workerName: scope?.workerName,
      requestBytes: length,
      info: analyzeRequest(body, request.headers.value, detailed: detailed),
    );
  }

  /// Resolves an explicit thinking effort from a suffix-less request body,
  /// constrained to [allowedEfforts]. When [acceptThinkingBudget] is false
  /// (the main proxy token, keeping Claude Code's default `thinking` budget
  /// from turning into `reasoning_effort` on non-reasoning models), only an
  /// explicit `output_config.effort` is honored.
  @visibleForTesting
  static String resolveBodyEffort(
    Map<String, Object?> body,
    List<String> allowedEfforts, {
    required bool acceptThinkingBudget,
  }) {
    if (allowedEfforts.isEmpty) return '';
    final thinking = body['thinking'];
    final thinkingType = thinking is Map ? thinking['type'] : null;
    if (thinkingType == 'disabled') return '';

    final outputConfig = body['output_config'];
    final explicitEffort = outputConfig is Map ? outputConfig['effort'] : null;
    if (explicitEffort is String &&
        explicitEffort != ThinkingLevel.none &&
        allowedEfforts.contains(explicitEffort)) {
      return explicitEffort;
    }

    if (!acceptThinkingBudget) return '';
    final String? candidate;
    if (thinkingType == 'enabled' && thinking is Map) {
      final rawBudget = thinking['budget_tokens'];
      final budget = rawBudget is int
          ? rawBudget
          : (rawBudget is num ? rawBudget.toInt() : null);
      candidate = budget == null ? null : convertBudgetToLevel(budget);
    } else if (thinkingType == 'adaptive' || thinkingType == 'auto') {
      candidate = ThinkingLevel.xhigh;
    } else {
      candidate = null;
    }
    if (candidate == null ||
        candidate.isEmpty ||
        candidate == ThinkingLevel.none) {
      return '';
    }
    if (allowedEfforts.contains(candidate)) return candidate;
    const ladder = [
      ThinkingLevel.minimal,
      ThinkingLevel.low,
      ThinkingLevel.medium,
      ThinkingLevel.high,
      ThinkingLevel.xhigh,
    ];
    final target = ladder.indexOf(candidate);
    if (target < 0) return '';
    String? best;
    var bestDist = 1 << 30;
    for (final level in allowedEfforts) {
      if (level == ThinkingLevel.none) continue;
      final idx = ladder.indexOf(level);
      if (idx < 0) continue;
      final dist = (idx - target).abs();
      if (dist < bestDist ||
          (dist == bestDist && idx < ladder.indexOf(best!))) {
        best = level;
        bestDist = dist;
      }
    }
    return best ?? '';
  }

  Future<void> _forward(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpResponse response, {
    String? sessionHeader,
    String? sessionOverride,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
    bool allowBodyThinking = false,
  }) async {
    // Claude Code's session id, for the custom headers' variables
    // ({{CLAUDE_SESSION_ID}}): fixed to `plugin:<id>` for plugin callers.
    final session = sessionOverride ?? sessionId(body, header: sessionHeader);
    final requested = parseSuffix('${body['model'] ?? ''}');
    final modelId = requested.modelName.trim();
    final suffix = requested.hasSuffix ? requested.rawSuffix.trim() : '';
    final fast = suffix.endsWith(fastModelSuffix);
    // The effort picked goes with the model's name: none, or `none`, and
    // reasoning is not asked for.
    final rawEffort =
        (fast
                ? suffix.substring(0, suffix.length - fastModelSuffix.length)
                : suffix)
            .trim();
    final effort = requested.hasSuffix
        ? rawEffort
        : resolveBodyEffort(
            body,
            provider.model(modelId)?.effortLevels ??
                ProviderModel.defaultEfforts,
            acceptThinkingBudget: allowBodyThinking,
          );
    final thinking = effort.isNotEmpty && effort != ThinkingLevel.none;
    final stream = body['stream'] == true;
    if (provider.protocol == ProviderProtocol.antigravity) {
      return _forwardAntigravity(
        provider,
        body,
        response,
        modelId: modelId,
        effort: effort,
        stream: stream,
        sessionHeader: sessionHeader,
        sessionOverride: sessionOverride,
        meter: meter,
      );
    }
    if (provider.protocol == ProviderProtocol.gemini) {
      return _forwardGemini(
        provider,
        body,
        response,
        modelId: modelId,
        effort: effort,
        stream: stream,
        session: session,
        meter: meter,
        search: search,
        probe: probe,
      );
    }
    final Map<String, Object?> outgoing;
    if (provider.protocol == ProviderProtocol.openaiChat) {
      outgoing = convertClaudeRequestToOpenAI(
        modelId,
        body,
        stream,
        preserveThinking: provider.preserveThinking,
      );
      if (thinking) {
        outgoing['reasoning_effort'] = effort;
      } else {
        outgoing.remove('reasoning_effort');
      }
      if (stream) outgoing['stream_options'] = {'include_usage': true};
    } else {
      outgoing = convertClaudeRequestToResponses(
        modelId,
        body,
        reasoning: thinking,
      );
      if (thinking) {
        outgoing['reasoning'] = {'effort': effort, 'summary': reasoningSummary};
      }
      if (fast &&
          (provider.protocol == ProviderProtocol.openaiResponses ||
              provider.protocol == ProviderProtocol.codex) &&
          !body.containsKey('service_tier') &&
          !body.containsKey('speed')) {
        outgoing['service_tier'] = 'priority';
      }
    }
    if (provider.promptCacheKey) {
      final cacheKey = sessionOverride != null
          ? promptCacheKeyOf(sessionOverride)
          : promptCacheKey(body, header: sessionHeader);
      if (cacheKey != null) {
        outgoing['prompt_cache_key'] = cacheKey;
      }
    }

    final HttpClientResponse? upstream;
    final Stream<String> lines;
    if (provider.protocol == ProviderProtocol.codex) {
      upstream = null;
      final opened = await _openCodex(
        provider,
        body,
        outgoing,
        response,
        modelId,
        session,
        sessionHeader,
        meter,
        sessionOverride: sessionOverride,
      );
      if (opened == null) return;
      lines = opened;
    } else {
      final url = UpstreamUrls.conversation(provider);
      if (url == null) {
        return _fail(response, 400, '${provider.name} has no valid base URL');
      }
      final client = await _upstream();
      final key = await _awaitWhileClient(_key(provider.id));
      final (payload, encoded) = await _encodeJson(outgoing);
      final answer = upstream = await _sendUpstream(
        client,
        url,
        response,
        body: encoded,
        prepare: (upstreamRequest) {
          upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
          // The user's own headers after them: a name that may not be set is
          // left out, so none of the above is overwritten.
          customUpstreamHeaders(
            provider,
            session: session,
            model: modelId,
          ).forEach(upstreamRequest.headers.set);
          upstreamRequest.headers
            ..contentType = ContentType.json
            ..set(
              HttpHeaders.acceptHeader,
              stream || provider.protocol == ProviderProtocol.openaiResponses
                  ? 'text/event-stream'
                  : 'application/json',
            );
          meter?.trace?.sending(
            method: 'POST',
            url: url,
            headers: UsageTraceMessage.headersOf(
              upstreamRequest.headers.forEach,
            ),
            body: payload,
          );
        },
      );
      meter?.answered();
      meter?.trace?.answered(
        answer.statusCode,
        UsageTraceMessage.headersOf(answer.headers.forEach),
      );
      if (answer.statusCode >= 400) {
        final text = await _readErrorBody(answer, upstreamName: provider.name);
        meter?.trace?.upstreamText(text);
        if (search != null) {
          return _searchRefused(provider, probe, answer.statusCode, text, () {
            return _searchHere(body, search, response, meter: meter);
          });
        }
        final message = upstreamErrorMessage(answer.statusCode, text);
        meter?.fail(message);
        _onError?.call(provider.id, message);
        return _json(
          response,
          answer.statusCode,
          anthropicError(answer.statusCode, message),
        );
      }
      _onError?.call(provider.id, null);
      lines = _watchUpstreamLines(
        answer,
        upstreamName: provider.name,
        isProgress: provider.protocol == ProviderProtocol.openaiChat
            ? _isOpenAIChatProgressLine
            : _isResponsesProgressLine,
      );
    }
    // The upstream's own lines, as they came, while debugging.
    final trace = meter?.trace;
    final upstreamLines = trace == null
        ? lines
        : lines.map((line) {
            trace.upstreamText('$line\n');
            return line;
          });

    if (provider.protocol == ProviderProtocol.openaiChat) {
      if (!stream) {
        final text = await utf8.decodeStream(
          _watchUpstream(upstream!, upstreamName: provider.name),
        );
        trace?.upstreamText(text);
        meter?.upstreamLine(text);
        final message = convertOpenAIResponseToClaudeNonStream(body, text);
        meter?.message(message);
        return _json(response, 200, message);
      }
      _startEvents(response);
      final translator = OpenAIChatResponseTranslator(body);
      var done = false;
      await for (final line in upstreamLines) {
        if (line.trim() == 'data: [DONE]') done = true;
        meter?.upstreamLine(line);
        for (final frame in translator.convert(line)) {
          response.write(frame);
          meter?.events(frame);
        }
        await response.flush();
      }
      if (!done && !translator.messageStarted) {
        throw HttpException('${provider.name} ended without a reply');
      }
      if (!done &&
          translator.finishReason.isEmpty &&
          !translator.messageStopSent) {
        throw HttpException(
          '${provider.name} stream ended before finish_reason or [DONE]',
        );
      }
      if (!done) {
        for (final frame in translator.convert('data: [DONE]')) {
          response.write(frame);
          meter?.events(frame);
        }
      }
      return response.close();
    }

    // Responses: the upstream streams either way.
    if (!stream) {
      await for (final line in upstreamLines) {
        if (!line.startsWith('data:')) continue;
        meter?.upstreamLine(line);
        final data = line.substring(5).trim();
        if (_responsesFailure(data) case (final status, final message)) {
          meter?.fail(message);
          return _fail(response, status, message);
        }
        final message = convertResponsesResponseToClaudeNonStream(body, data);
        if (message != null) {
          meter?.message(message);
          if (probe != null &&
              !_searched(provider, probe, jsonEncode(message))) {
            return _searchHere(body, probe.search, response);
          }
          return _json(response, 200, message);
        }
      }
      meter?.fail('${provider.name} ended without a reply');
      return _fail(response, 502, '${provider.name} ended without a reply');
    }
    final translator = ResponsesResponseTranslator(body);
    if (probe != null) {
      // Whether it searched is seen once it has answered: held till then.
      final held = StringBuffer();
      await for (final line in upstreamLines) {
        meter?.upstreamLine(line);
        final events = translator.convert(line);
        if (events.isEmpty) continue;
        held.write(events);
        meter?.events(events);
      }
      if (!translator.completed && !translator.errored) {
        throw HttpException(
          '${provider.name} stream ended before response.completed',
        );
      }
      if (!_searched(provider, probe, '$held')) {
        return _searchHere(body, probe.search, response);
      }
      _startEvents(response);
      response.write(held);
      return response.close();
    }
    _startEvents(response);
    await for (final line in upstreamLines) {
      meter?.upstreamLine(line);
      final events = translator.convert(line);
      if (events.isEmpty) continue;
      response.write(events);
      meter?.events(events);
      await response.flush();
    }
    if (!translator.completed && !translator.errored) {
      throw HttpException(
        '${provider.name} stream ended before response.completed',
      );
    }
    return response.close();
  }

  // --- Web search ----------------------------------------------------------

  /// Whether [provider]'s [model] runs Anthropic's `web_search` tool
  /// itself: null when not known. Known by its protocol (OpenAI's chat has
  /// no such tool; on Antigravity, Gemini searches Google), else as its
  /// answers showed in the last 5 hours ([NativeSearchSupport]).
  bool? _runsWebSearch(ModelProvider provider, String model) =>
      switch (provider.protocol) {
        ProviderProtocol.openaiChat => false,
        ProviderProtocol.antigravity => antigravitySupportsWebSearch(model),
        ProviderProtocol.gemini =>
          antigravitySupportsWebSearch(model)
              ? _searchSupport.lookup(
                  provider.id,
                  provider.protocol.name,
                  model,
                )
              : false,
        _ => _searchSupport.lookup(provider.id, provider.protocol.name, model),
      };

  /// Whether [answer], to a web search tool's request whose model was
  /// [probe]d, searched: what it says of the model kept.
  bool _searched(ModelProvider provider, _Probe probe, String answer) {
    final outcome = nativeSearchOutcome(answer);
    if (outcome != NativeSearch.failed) {
      _searchSupport.record(
        provider.id,
        provider.protocol.name,
        probe.model,
        outcome == NativeSearch.searched,
      );
    }
    return outcome == NativeSearch.searched;
  }

  /// A web search tool's request refused ([status], [text]): searched here
  /// ([searchHere]), and, when it is the tool that was refused, the model
  /// known not to run it.
  Future<void> _searchRefused(
    ModelProvider provider,
    _Probe? probe,
    int status,
    String text,
    Future<void> Function() searchHere,
  ) {
    if (probe != null && refusesWebSearchTool(status, text)) {
      _searchSupport.record(
        provider.id,
        provider.protocol.name,
        probe.model,
        false,
      );
    }
    return searchHere();
  }

  /// [body], a web search tool's request ([tool] its tool), answered by a
  /// search made here, as the API's own search would answer it.
  Future<void> _searchHere(
    Map<String, Object?> body,
    Map<String, Object?> tool,
    HttpResponse response, {
    UsageMeter? meter,
  }) async {
    final query = webSearchQueryOf(body);
    final model = '${body['model'] ?? ''}';
    Map<String, Object?> message;
    try {
      final hits = await _webSearch.search(
        query,
        allowedDomains: toolDomains(tool, 'allowed_domains'),
        blockedDomains: toolDomains(tool, 'blocked_domains'),
      );
      message = localSearchMessage(model: model, query: query, hits: hits);
    } on SearchException catch (error) {
      message = localSearchMessage(
        model: model,
        query: query,
        error: 'Web search found nothing: ${error.message}',
      );
    }
    if (body['stream'] != true) return _json(response, 200, message);
    final frames = sseFrames(messageEvents(message));
    _startEvents(response);
    response.write(frames);
    meter?.trace?.answerText(frames);
    return response.close();
  }

  /// What is not passed on between Claude Code and an upstream of
  /// Anthropic's API: what goes from one connection only, what is set here
  /// (the key), and the encoding, which the client here undoes.
  static const _notPassed = {
    'host',
    'authorization',
    'x-api-key',
    'proxy-authorization',
    'proxy-connection',
    'connection',
    'keep-alive',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'content-length',
    'accept-encoding',
    'content-encoding',
  };

  /// Allowlist of client headers forwarded to Anthropic upstreams for plugin
  /// callers.
  static const _pluginAllowedHeaders = {
    'content-type',
    'accept',
    'anthropic-version',
    'anthropic-beta',
  };

  /// [body] to [provider], one of Anthropic's API, as Claude Code asked it
  /// (its headers too: its version, its betas), with the key and the
  /// provider's own headers set here; its answer back as it comes.
  ///
  /// A count of tokens the upstream refuses (many have none) is estimated.
  Future<void> _passThrough(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpRequest request,
    HttpResponse response, {
    required bool countTokens,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
    PluginProxyGrant? pluginGrant,
  }) async {
    final messages = UpstreamUrls.messages(provider);
    if (messages == null) {
      return _fail(response, 400, '${provider.name} has no valid base URL');
    }
    final path = countTokens
        ? messages.replace(path: '${messages.path}/count_tokens')
        : messages;
    // Plugin callers may only forward the `beta` query parameter.
    final clientQuery = pluginGrant == null
        ? request.uri.query
        : Uri(queryParameters: {'beta': ?request.uri.queryParameters['beta']})
              .query;
    // Claude Code's query (`beta=true`) after the endpoint's own.
    final query = [
      path.query,
      clientQuery,
    ].where((query) => query.isNotEmpty).join('&');
    final url = query.isEmpty ? path : path.replace(query: query);
    final client = await _upstream();
    final key = await _awaitWhileClient(_key(provider.id));
    final opencode = isOpenCode(provider);
    final requested = parseSuffix('${body['model'] ?? ''}');
    final modelId = requested.modelName.trim();
    final fast =
        requested.hasSuffix && requested.rawSuffix.trim() == fastModelSuffix;
    final info = fast ? provider.model(modelId) : null;
    final tools = body['tools'];
    final stripTools = opencode && tools is List && tools.isEmpty;
    final injectFast =
        !countTokens &&
        fast &&
        provider.followsMagpie &&
        info?.fast == true &&
        !body.containsKey('speed');
    final outgoing = !stripTools && !fast
        ? body
        : ({
            ...body,
            if (fast) 'model': modelId,
            if (injectFast) 'speed': 'fast',
          }..removeWhere((key, _) => stripTools && key == 'tools'));
    final (payload, encoded) = await _encodeJson(outgoing);
    final answer = await _sendUpstream(
      client,
      url,
      response,
      body: encoded,
      prepare: (upstreamRequest) {
        upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
        // OpenCode, told a session, sends it to a backend that refuses the
        // cache's marks (`cache_control`); the one it is sent to untold refuses
        // an empty list of tools (Claude Code's side requests).
        request.headers.forEach((name, values) {
          final lower = name.toLowerCase();
          if (pluginGrant != null) {
            if (_pluginAllowedHeaders.contains(lower)) {
              upstreamRequest.headers.set(name, values);
            }
            return;
          }
          if (!_notPassed.contains(name) &&
              !UsageHeaders.hintsOnly.contains(name) &&
              !(opencode && openCodeUntold.contains(name))) {
            upstreamRequest.headers.set(name, values);
          }
        });
        customUpstreamHeaders(
          provider,
          session: pluginGrant != null
              ? 'plugin:${pluginGrant.pluginId}'
              : sessionId(
                  body,
                  header: request.headers.value(sessionHeaderName),
                ),
          model: fast ? modelId : '${body['model'] ?? ''}',
        ).forEach(upstreamRequest.headers.set);
        upstreamRequest.headers.contentType = ContentType.json;
        meter?.trace?.sending(
          method: 'POST',
          url: url,
          headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
          body: payload,
        );
      },
    );
    meter?.answered();
    meter?.trace?.answered(
      answer.statusCode,
      UsageTraceMessage.headersOf(answer.headers.forEach),
    );
    if (answer.statusCode >= 400) {
      final text = await _readErrorBody(answer, upstreamName: provider.name);
      meter?.trace
        ?..upstreamText(text)
        ..passedOn = true;
      if (countTokens) {
        return _json(response, 200, {'input_tokens': await _estimate(body)});
      }
      if (search != null) {
        return _searchRefused(provider, probe, answer.statusCode, text, () {
          return _searchHere(body, search, response, meter: meter);
        });
      }
      final message = upstreamErrorMessage(answer.statusCode, text);
      meter?.fail(message);
      _onError?.call(provider.id, message);
      _answerAs(response, answer);
      response.write(text);
      return response.close();
    }
    if (!countTokens) _onError?.call(provider.id, null);
    if (probe != null) {
      // Whether it searched is seen once it has answered: held till then.
      final held = BytesBuilder(copy: false);
      await for (final chunk in _watchUpstream(
        answer,
        upstreamName: provider.name,
      )) {
        held.add(chunk);
        meter?.bytes(chunk);
      }
      final bytes = held.takeBytes();
      if (!_searched(
        provider,
        probe,
        utf8.decode(bytes, allowMalformed: true),
      )) {
        return _searchHere(body, probe.search, response);
      }
      _answerAs(response, answer);
      response.add(bytes);
      return response.close();
    }
    _answerAs(response, answer);
    final isSse =
        answer.headers.contentType?.mimeType.toLowerCase() ==
        'text/event-stream';
    _slot
      ?..headersSent = true
      ..eventsStarted = isSse;
    response.bufferOutput = false;
    if (isSse) {
      final tracker = _AnthropicSseTracker();
      final watched = watchProgressStream<List<int>>(
        answer,
        idleTimeout: streamIdleTimeout,
        initialTimeout: firstTokenTimeout ?? streamIdleTimeout,
        isProgress: tracker.feed,
        cancel: _slot?.gone,
        cancelError: () => const _ClientGone(),
        label: provider.name,
      );
      await for (final chunk in watched) {
        response.add(chunk);
        meter?.bytes(chunk);
        await response.flush();
      }
      tracker.flush();
      if (!tracker.sawMessageStop && !tracker.sawError) {
        throw HttpException(
          '${provider.name} stream ended before message_stop',
        );
      }
      return response.close();
    }
    await for (final chunk in _watchUpstream(
      answer,
      upstreamName: provider.name,
    )) {
      response.add(chunk);
      meter?.bytes(chunk);
      await response.flush();
    }
    return response.close();
  }

  /// [response] with [upstream]'s status and headers, but those
  /// [_notPassed].
  static void _answerAs(HttpResponse response, HttpClientResponse upstream) {
    response.statusCode = upstream.statusCode;
    upstream.headers.forEach((name, values) {
      if (_notPassed.contains(name)) return;
      for (final value in values) {
        response.headers.add(name, value);
      }
    });
  }

  /// Sends a Codex provider's request ([outgoing], as Responses) as one of
  /// its accounts, and gives the lines of its stream; null when it was
  /// answered here (it failed). An account out of quota, or signed out,
  /// gives way to the next; the reasoning replayed is dropped when the
  /// account taking it cannot read it (another's).
  Future<Stream<String>?> _openCodex(
    ModelProvider provider,
    Map<String, Object?> body,
    Map<String, Object?> outgoing,
    HttpResponse response,
    String modelId,
    String? session,
    String? sessionHeader,
    UsageMeter? meter, {
    String? sessionOverride,
  }) async {
    final codex = _codex;
    if (codex == null) {
      await _fail(response, 501, 'ChatGPT accounts are not available here');
      return null;
    }
    prepareCodexRequest(
      outgoing,
      supportedEfforts: provider.model(modelId)?.efforts,
    );
    final cacheKey = sessionOverride != null
        ? promptCacheKeyOf(sessionOverride)
        : promptCacheKey(body, header: sessionHeader);
    // The user's own headers on the Codex backend too, with the same
    // session and model variables.
    final custom = customUpstreamHeaders(
      provider,
      session: session,
      model: modelId,
    );
    final client = await _upstream();
    final tried = <String>{};
    var stripped = false;
    String? lastError;
    var lastStatus = 429;
    var askedQuota = false;
    while (true) {
      final account = codex.pick(provider, session: cacheKey, exclude: tried);
      // Out of quota as last learned: asked again first (not more often
      // than its age allows), as it may have started over early. Nothing
      // else asks while the desktop's window is not shown, as when the
      // user is on the phone.
      if (account == null && !askedQuota && codex.backAt(provider) != null) {
        askedQuota = true;
        await _awaitWhileClient(
          codex.refreshUsage(provider, force: false).catchError((_) {}),
        );
        continue;
      }
      if (account == null) {
        final back = codex.backAt(provider);
        final message = back != null
            ? [
                'Every ChatGPT account of ${provider.name} is out of quota '
                    'until ${back.toLocal().toString().substring(0, 16)}',
                ?lastError,
              ].join(': ')
            : lastError ??
                  (provider.accounts.isEmpty
                      ? '${provider.name} is not signed in to a ChatGPT account'
                      : 'No ChatGPT account of ${provider.name} can be used '
                            'now');
        // Not asked again and again by Claude Code till then, hours on.
        if (back != null) response.headers.set('x-should-retry', 'false');
        meter?.fail(message);
        _onError?.call(provider.id, message);
        await _json(response, lastStatus, anthropicError(lastStatus, message));
        return null;
      }
      String? rejected;
      for (var attempt = 0; attempt < 3; attempt++) {
        final String token;
        try {
          token = await _awaitWhileClient(
            codex.accessToken(provider, account, rejected: rejected),
          );
        } on CodexException catch (error) {
          lastError = '${account.displayName}: ${error.message}';
          lastStatus = 401;
          tried.add(account.id);
          break;
        }
        final (payload, encoded) = await _encodeJson(outgoing);
        final upstream = await _sendUpstream(
          client,
          codex.endpoints.responses,
          response,
          body: encoded,
          prepare: (request) {
            codexHeaders(
              token,
              accountId: account.accountId,
              session: '${outgoing['prompt_cache_key'] ?? cacheKey ?? ''}',
              events: true,
            ).forEach(request.headers.set);
            custom.forEach(request.headers.set);
            request.headers.contentType = ContentType.json;
            meter?.trace?.sending(
              method: 'POST',
              url: codex.endpoints.responses,
              headers: UsageTraceMessage.headersOf(request.headers.forEach),
              body: payload,
            );
          },
        );
        codex.record(provider, account, upstream.headers.value);
        final status = upstream.statusCode;
        meter?.trace?.answered(
          status,
          UsageTraceMessage.headersOf(upstream.headers.forEach),
        );
        if (status >= 400) {
          final text = await _readErrorBody(
            upstream,
            upstreamName: provider.name,
          );
          meter?.trace?.upstreamText(text);
          if (status == 401 && rejected == null) {
            rejected = token;
            continue;
          }
          if (status == 400 &&
              !stripped &&
              isInvalidEncryptedContent(text) &&
              stripReasoningItems(outgoing)) {
            stripped = true;
            continue;
          }
          final message = upstreamErrorMessage(status, text);
          if (codexLimitReset(status, text, DateTime.now()) case final until?) {
            codex.markLimited(provider, account, until);
          }
          if (status == 401 || status == 429) {
            codex.markError(provider, account, message);
            lastError = '${account.displayName}: $message';
            lastStatus = status;
            tried.add(account.id);
            break;
          }
          meter?.fail(message);
          _onError?.call(provider.id, message);
          await _json(response, status, anthropicError(status, message));
          return null;
        }
        // A limit reached may come as the stream's first event.
        final iterator = StreamIterator(
          _watchUpstreamLines(
            upstream,
            upstreamName: provider.name,
            isProgress: _isResponsesProgressLine,
          ),
        );
        final head = <String>[];
        DateTime? limited;
        String? limitMessage;
        try {
          while (await iterator.moveNext()) {
            final line = iterator.current;
            head.add(line);
            if (!line.startsWith('data:')) continue;
            Object? event;
            try {
              event = jsonDecode(line.substring(5).trim());
            } on FormatException {
              event = null;
            }
            limited = codexLimitResetOf(event, DateTime.now());
            if (limited != null) {
              limitMessage = upstreamErrorMessage(
                429,
                line.substring(5).trim(),
              );
            }
            break;
          }
        } on Object {
          await iterator.cancel();
          rethrow;
        }
        if (limited != null) {
          await iterator.cancel();
          codex.markLimited(provider, account, limited);
          lastError = '${account.displayName}: $limitMessage';
          lastStatus = 429;
          tried.add(account.id);
          break;
        }
        codex.markError(provider, account, null);
        _onError?.call(provider.id, null);
        meter
          ?..answered()
          ..account = account.displayName;
        return _rest(head, iterator);
      }
      tried.add(account.id);
    }
  }

  /// [body] to an Antigravity provider, as Code Assist's request, as one of
  /// its Google accounts; its stream back as Anthropic's. The conversation
  /// keeps one session ([antigravitySessionId]) and, while it can, one
  /// account: its prompt is cached there. An account out of quota on the
  /// model, or signed out, gives way to the next.
  Future<void> _forwardAntigravity(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpResponse response, {
    required String modelId,
    required String effort,
    required bool stream,
    String? sessionHeader,
    String? sessionOverride,
    UsageMeter? meter,
  }) async {
    final accounts = _antigravity;
    if (accounts == null) {
      return _fail(
        response,
        501,
        'Antigravity accounts are not available here',
      );
    }
    final session = sessionOverride ?? sessionId(body, header: sessionHeader);
    final cacheKey = sessionOverride != null
        ? promptCacheKeyOf(sessionOverride)
        : promptCacheKey(body, header: sessionHeader);
    final conversation = antigravitySessionId(
      '${session ?? ''}\n${antigravityFirstUserText(body)}',
    );
    final custom = customUpstreamHeaders(
      provider,
      session: session,
      model: modelId,
    );
    await _awaitWhileClient(accounts.loadVersion());
    final client = await _upstream();
    final tried = <String>{};
    String? lastError;
    var lastStatus = 429;
    var askedQuota = false;
    while (true) {
      final account = accounts.pick(
        provider,
        session: cacheKey,
        model: modelId,
        exclude: tried,
      );
      // Out of quota as last learned: asked again first, as it may have
      // started over.
      if (account == null &&
          !askedQuota &&
          accounts.backAtFor(provider, model: modelId) != null) {
        askedQuota = true;
        await _awaitWhileClient(
          accounts.refreshUsage(provider, force: false).catchError((_) {}),
        );
        continue;
      }
      if (account == null) {
        final back = accounts.backAtFor(provider, model: modelId);
        final message = back != null
            ? [
                'Every Google account of ${provider.name} is out of quota on '
                    '$modelId until ${back.toLocal().toString().substring(0, 16)}',
                ?lastError,
              ].join(': ')
            : lastError ??
                  (provider.accounts.isEmpty
                      ? '${provider.name} is not signed in to a Google account'
                      : 'No Google account of ${provider.name} can be used now');
        if (back != null) response.headers.set('x-should-retry', 'false');
        meter?.fail(message);
        _onError?.call(provider.id, message);
        return _json(response, lastStatus, anthropicError(lastStatus, message));
      }
      final String project;
      final List<String> ids;
      try {
        project = await _awaitWhileClient(accounts.project(provider, account));
        ids = await _awaitWhileClient(accounts.modelIds(provider, account));
      } on CodexException catch (error) {
        lastError = '${account.displayName}: ${error.message}';
        lastStatus = 401;
        tried.add(account.id);
        continue;
      }
      final sent = antigravityModelId(
        ids,
        modelId,
        effort.isEmpty ? null : effort,
      );
      final request = convertClaudeRequestToAntigravity(
        body,
        model: sent,
        effort: effort.isEmpty ? null : effort,
        store: _signatures,
      )..['sessionId'] = conversation;
      final (payload, encoded, gzipped) = await _encodeJsonGzipped({
        'model': sent,
        'project': project,
        'userAgent': 'antigravity',
        'requestType': 'agent',
        'requestId': 'agent-${_uuid()}',
        'request': request,
      });
      String? rejected;
      var waited = false;
      for (var attempt = 0; attempt < 3; attempt++) {
        final String token;
        try {
          token = await _awaitWhileClient(
            accounts.accessToken(provider, account, rejected: rejected),
          );
        } on CodexException catch (error) {
          lastError = '${account.displayName}: ${error.message}';
          lastStatus = 401;
          break;
        }
        final upstream = await _sendUpstream(
          client,
          accounts.endpoints.stream,
          response,
          body: encoded,
          prepare: (upstreamRequest) {
            accounts.headers(token).forEach(upstreamRequest.headers.set);
            custom.forEach(upstreamRequest.headers.set);
            upstreamRequest.headers
              ..contentType = ContentType.json
              ..set(HttpHeaders.acceptHeader, 'text/event-stream');
            if (gzipped) {
              upstreamRequest.headers.set(
                HttpHeaders.contentEncodingHeader,
                'gzip',
              );
            }
            upstreamRequest.contentLength = encoded.length;
            meter?.trace?.sending(
              method: 'POST',
              url: accounts.endpoints.stream,
              headers: UsageTraceMessage.headersOf(
                upstreamRequest.headers.forEach,
              ),
              body: payload,
            );
          },
        );
        final status = upstream.statusCode;
        meter?.trace?.answered(
          status,
          UsageTraceMessage.headersOf(upstream.headers.forEach),
        );
        if (status >= 400) {
          final text = await _readErrorBody(
            upstream,
            upstreamName: provider.name,
          );
          meter?.trace?.upstreamText(text);
          if (status == 401 && rejected == null) {
            rejected = token;
            continue;
          }
          final message = upstreamErrorMessage(status, text);
          if (status == 429) {
            final now = DateTime.now();
            if (antigravityLimitReset(status, text, now) case final until?) {
              accounts.markLimited(provider, account, modelId, until);
            } else if (antigravityRetryAfter(text) case final delay?
                when !waited) {
              // A moment's rate limit: the same account, once more.
              waited = true;
              await _delayWhileClient(delay);
              continue;
            }
          }
          if (status == 401 || status == 403 || status == 429) {
            accounts.markError(provider, account, message);
            lastError = '${account.displayName}: $message';
            lastStatus = status;
            break;
          }
          meter?.fail(message);
          _onError?.call(provider.id, message);
          return _json(response, status, anthropicError(status, message));
        }
        accounts.markError(provider, account, null);
        _onError?.call(provider.id, null);
        meter
          ?..answered()
          ..account = account.displayName;
        final trace = meter?.trace;
        final lines = _watchUpstreamLines(
          upstream,
          upstreamName: provider.name,
          isProgress: _isGeminiProgressLine,
        );
        final translator = AntigravityResponseTranslator(
          model: '${body['model'] ?? modelId}',
          store: _signatures,
        );
        if (!stream) {
          await for (final line in lines) {
            trace?.upstreamText('$line\n');
            meter?.upstreamLine(line);
            translator.convert(line);
          }
          translator.finish();
          final message = antigravityMessage(translator.events);
          if (message == null) {
            meter?.fail('${provider.name} ended without a reply');
            return _fail(
              response,
              502,
              '${provider.name} ended without a reply',
            );
          }
          meter?.message(message);
          return _json(response, 200, message);
        }
        _startEvents(response);
        await for (final line in lines) {
          trace?.upstreamText('$line\n');
          meter?.upstreamLine(line);
          final frames = translator.convert(line);
          if (frames.isEmpty) continue;
          response.write(frames);
          meter?.events(frames);
          await response.flush();
        }
        final end = translator.finish();
        if (end.isNotEmpty) {
          response.write(end);
          meter?.events(end);
        }
        return response.close();
      }
      tried.add(account.id);
    }
  }

  /// [body] to a Gemini-compatible provider (`generateContent` /
  /// `streamGenerateContent?alt=sse`), using its API key (`x-goog-api-key`),
  /// translated back into Anthropic Messages SSE or JSON.
  Future<void> _forwardGemini(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpResponse response, {
    required String modelId,
    required String effort,
    required bool stream,
    String? session,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
  }) async {
    final url = UpstreamUrls.geminiEndpoint(
      provider,
      model: modelId,
      stream: true,
    );
    if (url == null) {
      return _fail(response, 400, '${provider.name} has no valid base URL');
    }
    final outgoing = convertClaudeRequestToGemini(
      body,
      model: modelId,
      effort: effort.isEmpty ? null : effort,
      store: _signatures,
    );
    final client = await _upstream();
    final key = await _awaitWhileClient(_key(provider.id));
    final expectsSse =
        url.path.endsWith(':streamGenerateContent') &&
        url.queryParameters['alt'] == 'sse';
    final (payload, encoded) = await _encodeJson(outgoing);
    final answer = await _sendUpstream(
      client,
      url,
      response,
      body: encoded,
      prepare: (upstreamRequest) {
        upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
        customUpstreamHeaders(
          provider,
          session: session,
          model: modelId,
        ).forEach(upstreamRequest.headers.set);
        upstreamRequest.headers
          ..contentType = ContentType.json
          ..set(
            HttpHeaders.acceptHeader,
            expectsSse ? 'text/event-stream' : 'application/json',
          );
        meter?.trace?.sending(
          method: 'POST',
          url: url,
          headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
          body: payload,
        );
      },
    );
    meter?.answered();
    meter?.trace?.answered(
      answer.statusCode,
      UsageTraceMessage.headersOf(answer.headers.forEach),
    );
    if (answer.statusCode >= 400) {
      final text = await _readErrorBody(answer, upstreamName: provider.name);
      meter?.trace?.upstreamText(text);
      if (search != null) {
        return _searchRefused(provider, probe, answer.statusCode, text, () {
          return _searchHere(body, search, response, meter: meter);
        });
      }
      final message = upstreamErrorMessage(answer.statusCode, text);
      meter?.fail(message);
      _onError?.call(provider.id, message);
      return _json(
        response,
        answer.statusCode,
        anthropicError(answer.statusCode, message),
      );
    }
    _onError?.call(provider.id, null);

    final trace = meter?.trace;
    final translator = AntigravityResponseTranslator(
      model: '${body['model'] ?? modelId}',
      store: _signatures,
      errorFallback: '${provider.name} failed',
    );
    final contentType = answer.headers.contentType?.mimeType.toLowerCase();
    final isJsonBody =
        contentType == 'application/json' ||
        (!expectsSse && contentType != 'text/event-stream');

    if (isJsonBody) {
      final text = await utf8.decodeStream(
        _watchUpstream(answer, upstreamName: provider.name),
      );
      trace?.upstreamText(text);
      meter?.upstreamLine(text);
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        decoded = null;
      }
      if (decoded == null) {
        final message = '${provider.name} returned invalid JSON';
        meter?.fail(message);
        return _fail(response, 502, message);
      }
      final frames = '${translator.convertJson(decoded)}${translator.finish()}';
      if (!stream) {
        final message = antigravityMessage(translator.events);
        if (message == null) {
          meter?.fail('${provider.name} ended without a reply');
          return _fail(response, 502, '${provider.name} ended without a reply');
        }
        meter?.message(message);
        if (probe != null && !_searched(provider, probe, jsonEncode(message))) {
          return _searchHere(body, probe.search, response, meter: meter);
        }
        return _json(response, 200, message);
      }
      if (probe != null && !_searched(provider, probe, frames)) {
        return _searchHere(body, probe.search, response, meter: meter);
      }
      _startEvents(response);
      if (frames.isNotEmpty) {
        response.write(frames);
        meter?.events(frames);
      }
      return response.close();
    }

    final lines = _watchUpstreamLines(
      answer,
      upstreamName: provider.name,
      isProgress: _isGeminiProgressLine,
    );
    var sawData = false;
    final rawFallback = StringBuffer();
    const fallbackCap = 4 << 20;

    void recordLine(String line) {
      if (line.startsWith('data:')) {
        if (!sawData) {
          sawData = true;
          rawFallback.clear();
        }
      } else if (!sawData && rawFallback.length < fallbackCap) {
        rawFallback.writeln(line);
      }
    }

    String finishOrFallback() {
      if (!sawData) {
        final raw = rawFallback.toString().trim();
        if (raw.startsWith('{') || raw.startsWith('[')) {
          try {
            final decoded = jsonDecode(raw);
            return '${translator.convertJson(decoded)}${translator.finish()}';
          } on FormatException {
            // Fall through to translator.finish().
          }
        }
      }
      return translator.finish();
    }

    if (!stream) {
      await for (final line in lines) {
        trace?.upstreamText('$line\n');
        meter?.upstreamLine(line);
        recordLine(line);
        translator.convert(line);
      }
      finishOrFallback();
      final message = antigravityMessage(translator.events);
      if (message == null) {
        meter?.fail('${provider.name} ended without a reply');
        return _fail(response, 502, '${provider.name} ended without a reply');
      }
      meter?.message(message);
      if (probe != null && !_searched(provider, probe, jsonEncode(message))) {
        return _searchHere(body, probe.search, response, meter: meter);
      }
      return _json(response, 200, message);
    }
    if (probe != null) {
      final held = StringBuffer();
      await for (final line in lines) {
        trace?.upstreamText('$line\n');
        meter?.upstreamLine(line);
        recordLine(line);
        final frames = translator.convert(line);
        if (frames.isEmpty) continue;
        held.write(frames);
        meter?.events(frames);
      }
      final end = finishOrFallback();
      if (end.isNotEmpty) {
        held.write(end);
        meter?.events(end);
      }
      if (!_searched(provider, probe, '$held')) {
        return _searchHere(body, probe.search, response, meter: meter);
      }
      _startEvents(response);
      response.write(held);
      return response.close();
    }
    _startEvents(response);
    await for (final line in lines) {
      trace?.upstreamText('$line\n');
      meter?.upstreamLine(line);
      recordLine(line);
      final frames = translator.convert(line);
      if (frames.isEmpty) continue;
      response.write(frames);
      meter?.events(frames);
      await response.flush();
    }
    final end = finishOrFallback();
    if (end.isNotEmpty) {
      response.write(end);
      meter?.events(end);
    }
    return response.close();
  }

  /// A version 4 UUID.
  static String _uuid() {
    final random = Random.secure();
    final bytes = [for (var i = 0; i < 16; i++) random.nextInt(256)];
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')];
    return [
      hex.sublist(0, 4),
      hex.sublist(4, 6),
      hex.sublist(6, 8),
      hex.sublist(8, 10),
      hex.sublist(10),
    ].map((part) => part.join()).join('-');
  }

  static Stream<String> _rest(
    List<String> head,
    StreamIterator<String> rest,
  ) async* {
    try {
      yield* Stream.fromIterable(head);
      while (await rest.moveNext()) {
        yield rest.current;
      }
    } finally {
      await rest.cancel();
    }
  }

  static void _startEvents(HttpResponse response) {
    _slot
      ?..headersSent = true
      ..eventsStarted = true;
    response
      ..statusCode = 200
      ..bufferOutput = false
      ..headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      )
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
  }

  /// From this size, a request's JSON is decoded and encoded off the UI
  /// isolate, which the proxy answers on: a long session's requests are
  /// megabytes, ~70ms of it each, at every call the agent makes.
  static const _offThread = 256 * 1024;

  /// [request]'s body, as text and decoded.
  static Future<(String, Object?)> _readJson(
    HttpRequest request, {
    required Duration timeout,
  }) async {
    final bytes = BytesBuilder(copy: false);
    final watched = watchHttpResponseStream(
      request,
      idleTimeout: timeout,
      cancel: _slot?.gone,
      cancelError: () => const _ClientGone(),
      label: 'Client request body',
    );
    await watched.forEach(bytes.add);
    final read = bytes.takeBytes();
    (String, Object?) decode() {
      final text = utf8.decode(read);
      return (text, jsonDecode(text));
    }

    if (read.length < _offThread) return decode();
    _slot?.large = true;
    return Isolate.run(decode);
  }

  /// [json] encoded, as text (for the trace) and bytes (to send): off the
  /// UI isolate for a large request's.
  static Future<(String, List<int>)> _encodeJson(Object? json) async {
    (String, List<int>) encode() {
      final text = jsonEncode(json);
      return (text, utf8.encode(text));
    }

    return _slot?.large ?? false ? Isolate.run(encode) : encode();
  }

  /// [json] as [_encodeJson] gives it, its bytes gzipped (and true) when
  /// large enough to be worth it: for an upstream that takes a gzipped
  /// request (Antigravity), whose long conversations, their screenshots
  /// sent again each turn, run to megabytes.
  static Future<(String, List<int>, bool)> _encodeJsonGzipped(
    Object? json,
  ) async {
    (String, List<int>, bool) encode() {
      final text = jsonEncode(json);
      final bytes = utf8.encode(text);
      if (bytes.length < 16 * 1024) return (text, bytes, false);
      return (text, GZipCodec(level: 1).encode(bytes), true);
    }

    return _slot?.large ?? false ? Isolate.run(encode) : encode();
  }

  /// [estimateInputTokens], off the UI isolate for a large request.
  static Future<int> _estimate(Map<String, Object?> body) async =>
      _slot?.large ?? false
      ? Isolate.run(() => estimateInputTokens(body))
      : estimateInputTokens(body);

  static Future<void> _json(
    HttpResponse response,
    int status,
    Object? body,
  ) async {
    final text = jsonEncode(body);
    _trace?.answerText(text);
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(text);
    await response.close();
  }

  /// The status and message to answer a Responses `response.failed` event
  /// [data] with; null for another event.
  static (int, String)? _responsesFailure(String data) {
    if (!data.contains('"response.failed"')) return null;
    final Object? event;
    try {
      event = jsonDecode(data);
    } on FormatException {
      return null;
    }
    if (event case {'type': 'response.failed'}) {
      final error = switch (event) {
        {'response': {'error': final Map error}} => error,
        _ => const {},
      };
      final message = switch (error) {
        {'message': final String message} when message.trim().isNotEmpty =>
          message.trim(),
        {'code': final String code} when code.trim().isNotEmpty => code.trim(),
        _ => 'The upstream failed to answer',
      };
      final status =
          error['type'] == 'invalid_request_error' ||
              error['code'] == 'context_length_exceeded'
          ? 400
          : 502;
      return (status, message);
    }
    return null;
  }

  static Future<void> _fail(
    HttpResponse response,
    int status,
    String message,
  ) async {
    try {
      await _json(response, status, anthropicError(status, message));
    } on Object {
      // Already answered, or the client gone.
      await response.close().catchError((_) {});
    }
  }

  /// Emits a retryable Anthropic SSE `error` event when an upstream stalls or
  /// drops after a 200 `text/event-stream` response has already begun.
  static Future<void> _failStream(HttpResponse response, Object error) async {
    try {
      final type = error is TimeoutException ? 'timeout_error' : 'api_error';
      final frame = sseEvent('error', {
        'type': 'error',
        'error': {'type': type, 'message': '$error'},
      });
      _trace?.answerText(frame);
      response.write(frame);
      await response.flush().timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      await response.close().timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    } on Object {
      await _abortResponse(response);
    }
  }

  /// Tears down a response whose headers were already sent without an SSE
  /// framing layer so the client sees a truncated connection instead of a
  /// silent clean EOF.
  static Future<void> _abortResponse(HttpResponse response) async {
    try {
      final socket = await response.detachSocket(writeHeaders: false);
      socket.destroy();
    } on Object {
      await response.close().catchError((_) {});
    }
  }
}

/// Tracks Anthropic SSE passthrough chunks to distinguish real protocol
/// progress from keep-alive comments / `ping` frames and detect streams that
/// close cleanly without `message_stop` or `error`.
class _AnthropicSseTracker {
  final _utf8 = const Utf8Decoder(allowMalformed: true);
  final StringBuffer _pending = StringBuffer();
  late final ByteConversionSink _sink = _utf8.startChunkedConversion(
    _LineSink(_pending.write),
  );

  bool sawMessageStop = false;
  bool sawError = false;

  bool feed(List<int> chunk) {
    if (chunk.isEmpty) return false;
    _sink.add(chunk);
    return _drain(finalFlush: false);
  }

  void flush() {
    _sink.close();
    _drain(finalFlush: true);
  }

  bool _drain({required bool finalFlush}) {
    final buffered = _pending.toString();
    if (buffered.isEmpty) return false;
    final String toScan;
    if (finalFlush) {
      toScan = buffered;
      _pending.clear();
    } else {
      final cut = buffered.lastIndexOf('\n');
      if (cut < 0) return false;
      toScan = buffered.substring(0, cut);
      _pending
        ..clear()
        ..write(buffered.substring(cut + 1));
    }
    var progress = false;
    for (final line in const LineSplitter().convert(toScan)) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(data);
      } on FormatException {
        continue;
      }
      if (decoded is! Map) continue;
      final type = decoded['type'];
      if (type == 'message_stop') {
        sawMessageStop = true;
        progress = true;
      } else if (type == 'error') {
        sawError = true;
        progress = true;
      } else if (type == 'ping' || type == 'message_start') {
        // Keep-alive or pre-content envelope: wait for actual content/stop.
      } else if (type == 'content_block_delta') {
        final delta = decoded['delta'];
        if (delta is Map) {
          final text =
              delta['text'] ??
              delta['thinking'] ??
              delta['partial_json'] ??
              delta['signature'];
          if (text is String && text.isNotEmpty) progress = true;
        }
      } else if (type is String && type.isNotEmpty) {
        progress = true;
      }
    }
    return progress;
  }
}

class _LineSink implements Sink<String> {
  _LineSink(this._write);

  final void Function(String text) _write;

  @override
  void add(String data) => _write(data);

  @override
  void close() {}
}

/// A web search tool's request whose model is not known to run the tool
/// itself or not: its tool, and the model.
typedef _Probe = ({Map<String, Object?> search, String model});

/// Caps [body]'s `max_tokens` at what [model] asks for as its most output
/// tokens (a positive [maxOutputTokens]), as the model the session is on
/// says: null (or no such model) leaves the request as it came. A request
/// that asked for none is left to the model's own default; a smaller ask
/// stays; a bigger one comes down to the cap. The thinking budget of one
/// already sent comes under the new cap, for the API to refuse otherwise.
void capMaxTokens(
  Map<String, Object?> body,
  ProviderModel? model, {
  int? maxOutputTokens,
}) {
  final cap = maxOutputTokens ?? model?.maxOutputTokens;
  if (cap == null || cap <= 0) return;
  if (body['max_tokens'] case final num asked when asked > cap) {
    body['max_tokens'] = cap;
    if (body['thinking'] case final Map<String, Object?> thinking
        when thinking['type'] == 'enabled' &&
            thinking['budget_tokens'] is num &&
            (thinking['budget_tokens']! as num) >= cap) {
      // Under the new cap, as the API wants it (a budget of at least
      // 1024, and below the cap): a model that will not think within
      // what it may answer is refused none. Copy the map so extra keys
      // survive and the caller's map is not mutated.
      body['thinking'] = cap > 1024
          ? {...thinking, 'budget_tokens': cap - 1}
          : {'type': 'disabled'};
    }
  }
}

/// A request being answered, for what answers it: its trace, and whether
/// Claude Code is still there.
class _Slot {
  _Slot(this._socketGone) : gone = _socketGone {
    unawaited(_socketGone?.then((_) => left = true));
  }

  final Future<void>? _socketGone;
  Completer<void>? _revoked;

  /// When Claude Code's connection is closed or the plugin token is revoked.
  Future<void>? gone;

  /// Provider IDs targeted by a plugin request (URL path and `@<id>/<model>`).
  String? pathProviderId;
  String? targetProviderId;

  /// Lazily enables token revocation signalling for plugin callers so app
  /// keep-alive requests avoid allocating a [Completer] and [Future.any].
  void enableRevocation() {
    if (_revoked != null) return;
    final revoked = _revoked = Completer<void>();
    final socketGone = _socketGone;
    gone = socketGone == null
        ? revoked.future
        : Future.any<void>([socketGone, revoked.future]);
  }

  bool usesDisallowedProvider(Set<String> allowedProviders) =>
      (pathProviderId != null && !allowedProviders.contains(pathProviderId)) ||
      (targetProviderId != null &&
          !allowedProviders.contains(targetProviderId));

  void revoke() {
    left = true;
    final revoked = _revoked;
    if (revoked != null && !revoked.isCompleted) revoked.complete();
  }

  UsageTrace? trace;

  /// Its body is large: its JSON is handled off the UI isolate.
  bool large = false;

  /// Response headers have already been written to the client.
  bool headersSent = false;

  /// A 200 `text/event-stream` response has started streaming to the client.
  bool eventsStarted = false;

  /// Claude Code gave up on it, or its plugin token was revoked.
  bool left = false;
}

/// Why an upstream request was given up on: Claude Code gave up on it.
class _ClientGone implements Exception {
  const _ClientGone();

  @override
  String toString() => 'Claude Code closed the connection';
}

/// About how many tokens [request]'s input comes to, as no upstream counts
/// them: as the usage counts a request's context ([analyzeRequest]), an
/// image or a document as one, not its base64 as text.
int estimateInputTokens(Map<String, Object?> request) =>
    analyzeRequest(request, (_) => null).context?.total ?? 0;

/// The header Claude Code names its session in on every request: what
/// [sessionId] falls back on.
const sessionHeaderName = 'x-claude-code-session-id';

/// Claude Code's session id in [request]: the `session_id` of its
/// `metadata.user_id` (as JSON, or the older `…_session_<id>`), else its
/// [header] ([sessionHeaderName]), for a `metadata.user_id` the user set
/// themselves (`CLAUDE_CODE_EXTRA_BODY`, #307). Null without one. What a
/// custom header's `{{CLAUDE_SESSION_ID}}` stands for.
String? sessionId(Map<String, Object?> request, {String? header}) {
  final userId = switch (request['metadata']) {
    {'user_id': final String id} => id.trim(),
    _ => '',
  };
  var session = '';
  try {
    if (jsonDecode(userId) case {'session_id': final String id}) {
      session = id.trim();
    }
  } on FormatException {
    final legacy = userId.lastIndexOf('_session_');
    if (legacy >= 0) session = userId.substring(legacy + 9).trim();
  }
  if (session.isEmpty) session = header?.trim() ?? '';
  return session.isEmpty ? null : session;
}

/// The `prompt_cache_key` of [request]'s conversation: Claude Code's
/// session ([sessionId], [header] its fallback), hashed, so the upstream is
/// not told it. Null without one.
String? promptCacheKey(Map<String, Object?> request, {String? header}) {
  final session = sessionId(request, header: header);
  return session == null ? null : promptCacheKeyOf(session);
}
