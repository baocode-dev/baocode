import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:bao_websearch/bao_websearch.dart';
import 'package:flutter/foundation.dart';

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
import 'translate/gemini_request.dart';
import 'translate/openai_chat_request.dart';
import 'translate/openai_chat_response.dart';
import 'translate/responses_request.dart';
import 'translate/responses_response.dart';
import 'translate/thinking.dart';
import 'watched_socket.dart';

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
    this.pluginBridge,
    WebSearch? webSearch,
    NativeSearchSupport? searchSupport,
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

  /// Active plugin bridge for [ProviderProtocol.plugin] providers and
  /// `models.intercept` layers; null when no plugins are wired (zero overhead).
  ModelPluginBridge? pluginBridge;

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
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30)
      ..findProxy = _findProxy ?? (_) => 'DIRECT';
  }

  Future<void> close() async {
    final server = await _server;
    _server = null;
    await server?.close(force: true);
    await _sockets?.close();
    _sockets = null;
    _client?.close(force: true);
    _client = null;
  }

  // --- A request -----------------------------------------------------------

  bool _authorized(HttpRequest request) {
    final bearer = request.headers.value(HttpHeaders.authorizationHeader);
    final given = switch (bearer) {
      final value? when value.startsWith('Bearer ') => value.substring(7),
      _ => request.headers.value('x-api-key'),
    };
    return given != null && _same(given.trim(), token);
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
  /// [response] closed) before it is answered: after, see [_whileClient].
  static void _dropWithClient(
    _ProxyOutput response,
    HttpClientRequest upstream,
  ) {
    void drop([Object? _]) => upstream.abort(const _ClientGone());
    unawaited(response.done.then<void>((_) {}, onError: drop));
    unawaited(_slot?.gone?.then(drop));
  }

  /// An upstream's [answer], ended in error when Claude Code gives up on
  /// the request: let go of then, its connection closed (an answer under
  /// way is not ended by aborting its request).
  static Stream<List<int>> _whileClient(Stream<List<int>> answer) {
    final gone = _slot?.gone;
    if (gone == null) return answer;
    StreamSubscription<List<int>>? reading;
    late final StreamController<List<int>> out;
    out = StreamController(
      onListen: () {
        reading = answer.listen(
          out.add,
          onError: out.addError,
          onDone: out.close,
        );
        unawaited(
          gone.then((_) {
            if (out.isClosed) return;
            unawaited(reading?.cancel());
            out
              ..addError(const _ClientGone())
              ..close();
          }),
        );
      },
      onPause: () => reading?.pause(),
      onResume: () => reading?.resume(),
      onCancel: () => reading?.cancel(),
    );
    return out.stream;
  }

  Future<void> _answer(HttpRequest request) async {
    final slot = _slot!;
    final response = request.response;
    UsageMeter? meter;
    UsageLedger? ledger;
    try {
      if (!_authorized(request)) {
        return await _fail(response, 401, 'Not this proxy\'s token');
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
      final (text, body) = await _readJson(request);
      if (body is! Map<String, Object?>) {
        return await _fail(response, 400, 'The request is not a JSON object');
      }
      final countTokens = segments.length == 5 && segments[4] == 'count_tokens';
      if (segments.length != 4 && !countTokens) {
        return await _fail(
          response,
          404,
          'No such endpoint: ${request.uri.path}',
        );
      }
      // A model of another upstream (a subagent's, `@<id>/<model>`): to
      // that one, by its own name.
      final ref = parseModelRef('${body['model'] ?? ''}');
      final wanted = ref?.provider ?? providerId;
      final found = wanted == builtinProviderId ? null : _provider(wanted);
      if (found == null) {
        return await _fail(response, 404, 'No such provider: $wanted');
      }
      // A model of an endpoint of its own (a relay's Claude at its Messages
      // API): spoken to there, its effort after its name as ever.
      final requested = parseSuffix(ref?.model ?? '${body['model'] ?? ''}');
      final provider = found.speakingFor(requested.modelName.trim());
      if (ref != null) {
        // Agent definitions send effort separately; the picker uses a suffix.
        // Only one the model offers, as the picker would.
        final efforts =
            found.model(requested.modelName.trim())?.effortLevels ??
            ProviderModel.defaultEfforts;
        body['model'] = switch ((body['thinking'], body['output_config'])) {
          ({'type': 'disabled'}, _) => ref.model,
          (_, {'effort': final String effort})
              when provider.protocol.proxied &&
                  !requested.hasSuffix &&
                  efforts.contains(effort) =>
            '${ref.model}($effort)',
          _ => ref.model,
        };
      }
      final modelName = requested.modelName.trim();
      // A web search tool's own request: answered here when the model
      // does not run the tool itself, not as a call to it.
      final search = countTokens ? null : onlyWebSearchTool(body);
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
      if (countTokens) {
        if (provider.protocol == ProviderProtocol.anthropic) {
          return await _passThrough(
            provider,
            body,
            request,
            _HttpProxyOutput(response),
            countTokens: true,
            meter: meter,
          );
        }
        return await _json(response, 200, {
          'input_tokens': await _estimate(body),
        });
      }
      if (provider.protocol == ProviderProtocol.plugin) {
        return await _forwardPlugin(
          provider,
          body,
          request,
          response,
          meter: meter,
        );
      }
      final bridge = pluginBridge;
      if (bridge != null && bridge.hasInterceptorsFor(provider.id, modelName)) {
        return await _forwardIntercepted(
          bridge,
          provider,
          body,
          request,
          response,
          modelName: modelName,
          meter: meter,
          search: search,
          probe: probe,
        );
      }
      if (provider.protocol == ProviderProtocol.anthropic) {
        return await _passThrough(
          provider,
          body,
          request,
          _HttpProxyOutput(response),
          countTokens: false,
          meter: meter,
          search: search,
          probe: probe,
        );
      }
      await _forward(
        provider,
        body,
        _HttpProxyOutput(response),
        sessionHeader: request.headers.value(sessionHeaderName),
        meter: meter,
        search: search,
        probe: probe,
      );
    } on FormatException catch (error) {
      meter?.fail('The request is not JSON: ${error.message}');
      await _fail(response, 400, 'The request is not JSON: ${error.message}');
    } on Object catch (error) {
      if (slot.left) {
        // Given up on by Claude Code, its upstream request with it; closed
        // for the server to let its connection go.
        meter?.cancel();
        await response.close().catchError((_) {});
      } else {
        debugPrint('Model proxy: $error');
        meter?.fail('$error');
        await _fail(response, 502, '$error');
      }
    } finally {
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
    bool detailed,
  ) {
    final requested = parseSuffix('${body['model'] ?? ''}');
    final suffix = requested.hasSuffix ? requested.rawSuffix.trim() : '';
    final fast = suffix.endsWith(fastModelSuffix);
    final effort =
        (fast
                ? suffix.substring(0, suffix.length - fastModelSuffix.length)
                : suffix)
            .trim();
    return UsageMeter(
      provider: provider.id,
      providerName: provider.name,
      protocol: provider.protocol == ProviderProtocol.plugin
          ? (provider.pluginProtocol?.trim().isNotEmpty == true
                ? provider.pluginProtocol!.trim()
                : provider.protocol.id)
          : provider.protocol.name,
      model: requested.modelName.trim(),
      effort: effort.isEmpty ? null : effort,
      fast: fast,
      stream: body['stream'] == true,
      session:
          request.headers.value(UsageHeaders.session) ??
          sessionId(body, header: request.headers.value(sessionHeaderName)),
      requestBytes: length,
      info: analyzeRequest(body, request.headers.value, detailed: detailed),
    );
  }

  Future<void> _forward(
    ModelProvider provider,
    Map<String, Object?> body,
    _ProxyOutput response, {
    String? sessionHeader,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
    Map<String, String>? extraHeaders,
  }) async {
    // Claude Code's session id, for the custom headers' variables
    // ({{CLAUDE_SESSION_ID}}): the same its `metadata.user_id` carries.
    final session = sessionId(body, header: sessionHeader);
    final requested = parseSuffix('${body['model'] ?? ''}');
    final modelId = requested.modelName.trim();
    final suffix = requested.hasSuffix ? requested.rawSuffix.trim() : '';
    final fast = suffix.endsWith(fastModelSuffix);
    // The effort picked goes with the model's name: none, or `none`, and
    // reasoning is not asked for.
    final effort =
        (fast
                ? suffix.substring(0, suffix.length - fastModelSuffix.length)
                : suffix)
            .trim();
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
        meter: meter,
        extraHeaders: extraHeaders,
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
        extraHeaders: extraHeaders,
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
      if (promptCacheKey(body, header: sessionHeader) case final key?) {
        outgoing['prompt_cache_key'] = key;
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
        extraHeaders: extraHeaders,
      );
      if (opened == null) return;
      lines = opened;
    } else {
      final url = UpstreamUrls.conversation(provider);
      if (url == null) {
        return _failOut(response, 400, '${provider.name} has no valid base URL');
      }
      final client = await _upstream();
      final upstreamRequest = await client.postUrl(url);
      final key = await _key(provider.id);
      upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
      // The user's own headers after them: a name that may not be set is
      // left out, so none of the above is overwritten.
      customUpstreamHeaders(
        provider,
        session: session,
        model: modelId,
      ).forEach(upstreamRequest.headers.set);
      _applyExtraHeaders(upstreamRequest.headers, extraHeaders);
      upstreamRequest.headers
        ..contentType = ContentType.json
        ..set(
          HttpHeaders.acceptHeader,
          stream || provider.protocol == ProviderProtocol.openaiResponses
              ? 'text/event-stream'
              : 'application/json',
        );
      final (payload, encoded) = await _encodeJson(outgoing);
      meter?.trace?.sending(
        method: 'POST',
        url: url,
        headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
        body: payload,
      );
      upstreamRequest.add(encoded);
      _dropWithClient(response, upstreamRequest);
      final answer = upstream = await upstreamRequest.close();
      meter?.answered();
      meter?.trace?.answered(
        answer.statusCode,
        UsageTraceMessage.headersOf(answer.headers.forEach),
      );
      if (answer.statusCode >= 400) {
        final text = await utf8.decodeStream(answer);
        meter?.trace?.upstreamText(text);
        if (search != null) {
          return _searchRefused(provider, probe, answer.statusCode, text, () {
            return _searchHereOut(body, search, response, meter: meter);
          });
        }
        final message = upstreamErrorMessage(answer.statusCode, text);
        meter?.fail(message);
        _onError?.call(provider.id, message);
        return _jsonOut(
          response,
          answer.statusCode,
          anthropicError(answer.statusCode, message),
        );
      }
      _onError?.call(provider.id, null);
      lines = _whileClient(answer)
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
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
        final text = await utf8.decodeStream(_whileClient(upstream!));
        trace?.upstreamText(text);
        meter?.upstreamLine(text);
        final message = convertOpenAIResponseToClaudeNonStream(body, text);
        meter?.message(message);
        return _jsonOut(response, 200, message);
      }
      _startEventsOut(response);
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
          return _failOut(response, status, message);
        }
        final message = convertResponsesResponseToClaudeNonStream(body, data);
        if (message != null) {
          meter?.message(message);
          if (probe != null &&
              !_searched(provider, probe, jsonEncode(message))) {
            return _searchHereOut(body, probe.search, response);
          }
          return _jsonOut(response, 200, message);
        }
      }
      meter?.fail('${provider.name} ended without a reply');
      return _failOut(response, 502, '${provider.name} ended without a reply');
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
      if (!_searched(provider, probe, '$held')) {
        return _searchHereOut(body, probe.search, response);
      }
      _startEventsOut(response);
      response.write(held);
      return response.close();
    }
    _startEventsOut(response);
    await for (final line in upstreamLines) {
      meter?.upstreamLine(line);
      final events = translator.convert(line);
      if (events.isEmpty) continue;
      response.write(events);
      meter?.events(events);
      await response.flush();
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
        ProviderProtocol.plugin => true,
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
  }) => _searchHereOut(body, tool, _HttpProxyOutput(response), meter: meter);

  Future<void> _searchHereOut(
    Map<String, Object?> body,
    Map<String, Object?> tool,
    _ProxyOutput response, {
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
    if (body['stream'] != true) return _jsonOut(response, 200, message);
    final frames = sseFrames(messageEvents(message));
    _startEventsOut(response);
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

  /// [body] to [provider], one of Anthropic's API, as Claude Code asked it
  /// (its headers too: its version, its betas), with the key and the
  /// provider's own headers set here; its answer back as it comes.
  ///
  /// A count of tokens the upstream refuses (many have none) is estimated.
  Future<void> _passThrough(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpRequest request,
    _ProxyOutput response, {
    required bool countTokens,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
    Map<String, String>? extraHeaders,
  }) async {
    final messages = UpstreamUrls.messages(provider);
    if (messages == null) {
      return _failOut(response, 400, '${provider.name} has no valid base URL');
    }
    final path = countTokens
        ? messages.replace(path: '${messages.path}/count_tokens')
        : messages;
    // Claude Code's query (`beta=true`) after the endpoint's own.
    final query = [
      path.query,
      request.uri.query,
    ].where((query) => query.isNotEmpty).join('&');
    final url = query.isEmpty ? path : path.replace(query: query);
    final client = await _upstream();
    final upstreamRequest = await client.postUrl(url);
    final key = await _key(provider.id);
    upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
    // OpenCode, told a session, sends it to a backend that refuses the
    // cache's marks (`cache_control`); the one it is sent to untold refuses
    // an empty list of tools (Claude Code's side requests).
    final opencode = isOpenCode(provider);
    request.headers.forEach((name, values) {
      if (!_notPassed.contains(name) &&
          !UsageHeaders.hintsOnly.contains(name) &&
          !(opencode && openCodeUntold.contains(name))) {
        upstreamRequest.headers.set(name, values);
      }
    });
    final tools = body['tools'];
    final outgoing = opencode && tools is List && tools.isEmpty
        ? ({...body}..remove('tools'))
        : body;
    customUpstreamHeaders(
      provider,
      session: sessionId(
        body,
        header: request.headers.value(sessionHeaderName),
      ),
      model: '${body['model'] ?? ''}',
    ).forEach(upstreamRequest.headers.set);
    _applyExtraHeaders(upstreamRequest.headers, extraHeaders);
    upstreamRequest.headers.contentType = ContentType.json;
    final (payload, encoded) = await _encodeJson(outgoing);
    meter?.trace?.sending(
      method: 'POST',
      url: url,
      headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
      body: payload,
    );
    upstreamRequest.add(encoded);
    _dropWithClient(response, upstreamRequest);
    final answer = await upstreamRequest.close();
    meter?.answered();
    meter?.trace?.answered(
      answer.statusCode,
      UsageTraceMessage.headersOf(answer.headers.forEach),
    );
    if (answer.statusCode >= 400) {
      final text = await utf8.decodeStream(answer);
      meter?.trace
        ?..upstreamText(text)
        ..passedOn = true;
      if (countTokens) {
        return _jsonOut(response, 200, {
          'input_tokens': await _estimate(body),
        });
      }
      if (search != null) {
        return _searchRefused(provider, probe, answer.statusCode, text, () {
          return _searchHereOut(body, search, response, meter: meter);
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
      await for (final chunk in _whileClient(answer)) {
        held.add(chunk);
        meter?.bytes(chunk);
      }
      final bytes = held.takeBytes();
      if (!_searched(
        provider,
        probe,
        utf8.decode(bytes, allowMalformed: true),
      )) {
        return _searchHereOut(body, probe.search, response);
      }
      _answerAs(response, answer);
      response.add(bytes);
      return response.close();
    }
    _answerAs(response, answer);
    response.bufferOutput = false;
    await for (final chunk in _whileClient(answer)) {
      response.add(chunk);
      meter?.bytes(chunk);
      await response.flush();
    }
    return response.close();
  }

  /// [response] with [upstream]'s status and headers, but those
  /// [_notPassed].
  static void _answerAs(_ProxyOutput response, HttpClientResponse upstream) {
    response.statusCode = upstream.statusCode;
    upstream.headers.forEach((name, values) {
      if (_notPassed.contains(name)) return;
      for (final value in values) {
        response.addHeader(name, value);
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
    _ProxyOutput response,
    String modelId,
    String? session,
    String? sessionHeader,
    UsageMeter? meter, {
    Map<String, String>? extraHeaders,
  }) async {
    final codex = _codex;
    if (codex == null) {
      await _failOut(response, 501, 'ChatGPT accounts are not available here');
      return null;
    }
    prepareCodexRequest(outgoing);
    final cacheKey = promptCacheKey(body, header: sessionHeader);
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
        await codex.refreshUsage(provider, force: false).catchError((_) {});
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
        if (back != null) response.setHeader('x-should-retry', 'false');
        meter?.fail(message);
        _onError?.call(provider.id, message);
        await _jsonOut(
          response,
          lastStatus,
          anthropicError(lastStatus, message),
        );
        return null;
      }
      String? rejected;
      for (var attempt = 0; attempt < 3; attempt++) {
        final String token;
        try {
          token = await codex.accessToken(
            provider,
            account,
            rejected: rejected,
          );
        } on CodexException catch (error) {
          lastError = '${account.displayName}: ${error.message}';
          lastStatus = 401;
          tried.add(account.id);
          break;
        }
        final request = await client.postUrl(codex.endpoints.responses);
        codexHeaders(
          token,
          accountId: account.accountId,
          session: '${outgoing['prompt_cache_key'] ?? cacheKey ?? ''}',
          events: true,
        ).forEach(request.headers.set);
        custom.forEach(request.headers.set);
        _applyExtraHeaders(request.headers, extraHeaders);
        request.headers.contentType = ContentType.json;
        final (payload, encoded) = await _encodeJson(outgoing);
        meter?.trace?.sending(
          method: 'POST',
          url: codex.endpoints.responses,
          headers: UsageTraceMessage.headersOf(request.headers.forEach),
          body: payload,
        );
        request.add(encoded);
        _dropWithClient(response, request);
        final upstream = await request.close();
        codex.record(provider, account, upstream.headers.value);
        final status = upstream.statusCode;
        meter?.trace?.answered(
          status,
          UsageTraceMessage.headersOf(upstream.headers.forEach),
        );
        if (status >= 400) {
          final text = await utf8.decodeStream(upstream);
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
          await _jsonOut(response, status, anthropicError(status, message));
          return null;
        }
        // A limit reached may come as the stream's first event.
        final iterator = StreamIterator(
          _whileClient(upstream)
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter()),
        );
        final head = <String>[];
        DateTime? limited;
        String? limitMessage;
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
            limitMessage = upstreamErrorMessage(429, line.substring(5).trim());
          }
          break;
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
    _ProxyOutput response, {
    required String modelId,
    required String effort,
    required bool stream,
    String? sessionHeader,
    UsageMeter? meter,
    Map<String, String>? extraHeaders,
  }) async {
    final accounts = _antigravity;
    if (accounts == null) {
      return _failOut(
        response,
        501,
        'Antigravity accounts are not available here',
      );
    }
    final session = sessionId(body, header: sessionHeader);
    final cacheKey = promptCacheKey(body, header: sessionHeader);
    final conversation = antigravitySessionId(
      '${session ?? ''}\n${antigravityFirstUserText(body)}',
    );
    final custom = customUpstreamHeaders(
      provider,
      session: session,
      model: modelId,
    );
    await accounts.loadVersion();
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
        await accounts.refreshUsage(provider, force: false).catchError((_) {});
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
        if (back != null) response.setHeader('x-should-retry', 'false');
        meter?.fail(message);
        _onError?.call(provider.id, message);
        return _jsonOut(
          response,
          lastStatus,
          anthropicError(lastStatus, message),
        );
      }
      final String project;
      final List<String> ids;
      try {
        project = await accounts.project(provider, account);
        ids = await accounts.modelIds(provider, account);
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
          token = await accounts.accessToken(
            provider,
            account,
            rejected: rejected,
          );
        } on CodexException catch (error) {
          lastError = '${account.displayName}: ${error.message}';
          lastStatus = 401;
          break;
        }
        final upstreamRequest = await client.postUrl(accounts.endpoints.stream);
        accounts.headers(token).forEach(upstreamRequest.headers.set);
        custom.forEach(upstreamRequest.headers.set);
        _applyExtraHeaders(upstreamRequest.headers, extraHeaders);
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
          headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
          body: payload,
        );
        upstreamRequest.add(encoded);
        _dropWithClient(response, upstreamRequest);
        final upstream = await upstreamRequest.close();
        final status = upstream.statusCode;
        meter?.trace?.answered(
          status,
          UsageTraceMessage.headersOf(upstream.headers.forEach),
        );
        if (status >= 400) {
          final text = await utf8.decodeStream(upstream);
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
              await Future<void>.delayed(delay);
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
          return _jsonOut(response, status, anthropicError(status, message));
        }
        accounts.markError(provider, account, null);
        _onError?.call(provider.id, null);
        meter
          ?..answered()
          ..account = account.displayName;
        final trace = meter?.trace;
        final lines = _whileClient(upstream)
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter());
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
            return _failOut(
              response,
              502,
              '${provider.name} ended without a reply',
            );
          }
          meter?.message(message);
          return _jsonOut(response, 200, message);
        }
        _startEventsOut(response);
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
    _ProxyOutput response, {
    required String modelId,
    required String effort,
    required bool stream,
    String? session,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
    Map<String, String>? extraHeaders,
  }) async {
    final url = UpstreamUrls.geminiEndpoint(
      provider,
      model: modelId,
      stream: true,
    );
    if (url == null) {
      return _failOut(response, 400, '${provider.name} has no valid base URL');
    }
    final outgoing = convertClaudeRequestToGemini(
      body,
      model: modelId,
      effort: effort.isEmpty ? null : effort,
      store: _signatures,
    );
    final client = await _upstream();
    final upstreamRequest = await client.postUrl(url);
    final key = await _key(provider.id);
    upstreamHeaders(provider, key).forEach(upstreamRequest.headers.set);
    customUpstreamHeaders(
      provider,
      session: session,
      model: modelId,
    ).forEach(upstreamRequest.headers.set);
    _applyExtraHeaders(upstreamRequest.headers, extraHeaders);
    final expectsSse =
        url.path.endsWith(':streamGenerateContent') &&
        url.queryParameters['alt'] == 'sse';
    upstreamRequest.headers
      ..contentType = ContentType.json
      ..set(
        HttpHeaders.acceptHeader,
        expectsSse ? 'text/event-stream' : 'application/json',
      );
    final (payload, encoded) = await _encodeJson(outgoing);
    meter?.trace?.sending(
      method: 'POST',
      url: url,
      headers: UsageTraceMessage.headersOf(upstreamRequest.headers.forEach),
      body: payload,
    );
    upstreamRequest.add(encoded);
    _dropWithClient(response, upstreamRequest);
    final answer = await upstreamRequest.close();
    meter?.answered();
    meter?.trace?.answered(
      answer.statusCode,
      UsageTraceMessage.headersOf(answer.headers.forEach),
    );
    if (answer.statusCode >= 400) {
      final text = await utf8.decodeStream(answer);
      meter?.trace?.upstreamText(text);
      if (search != null) {
        return _searchRefused(provider, probe, answer.statusCode, text, () {
          return _searchHereOut(body, search, response, meter: meter);
        });
      }
      final message = upstreamErrorMessage(answer.statusCode, text);
      meter?.fail(message);
      _onError?.call(provider.id, message);
      return _jsonOut(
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
      final text = await utf8.decodeStream(_whileClient(answer));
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
        return _failOut(response, 502, message);
      }
      final frames = '${translator.convertJson(decoded)}${translator.finish()}';
      if (!stream) {
        final message = antigravityMessage(translator.events);
        if (message == null) {
          meter?.fail('${provider.name} ended without a reply');
          return _failOut(
            response,
            502,
            '${provider.name} ended without a reply',
          );
        }
        meter?.message(message);
        if (probe != null && !_searched(provider, probe, jsonEncode(message))) {
          return _searchHereOut(body, probe.search, response, meter: meter);
        }
        return _jsonOut(response, 200, message);
      }
      if (probe != null && !_searched(provider, probe, frames)) {
        return _searchHereOut(body, probe.search, response, meter: meter);
      }
      _startEventsOut(response);
      if (frames.isNotEmpty) {
        response.write(frames);
        meter?.events(frames);
      }
      return response.close();
    }

    final lines = _whileClient(answer)
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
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
        return _failOut(response, 502, '${provider.name} ended without a reply');
      }
      meter?.message(message);
      if (probe != null && !_searched(provider, probe, jsonEncode(message))) {
        return _searchHereOut(body, probe.search, response, meter: meter);
      }
      return _jsonOut(response, 200, message);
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
        return _searchHereOut(body, probe.search, response, meter: meter);
      }
      _startEventsOut(response);
      response.write(held);
      return response.close();
    }
    _startEventsOut(response);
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

  // --- Plugin model providers & interceptors -------------------------------

  static const _extraHeaderSkip = {
    ..._notPassed,
    'content-type',
    'accept',
    'x-goog-api-key',
  };

  static void _applyExtraHeaders(
    HttpHeaders target,
    Map<String, String>? extraHeaders,
  ) {
    if (extraHeaders == null || extraHeaders.isEmpty) return;
    extraHeaders.forEach((name, value) {
      final lower = name.toLowerCase();
      if (_extraHeaderSkip.contains(lower) ||
          UsageHeaders.hintsOnly.contains(lower)) {
        return;
      }
      target.set(name, value);
    });
  }

  static Map<String, String> _collectRequestHeaders(
    ModelProvider provider,
    HttpRequest request, {
    String? session,
    String? model,
  }) {
    final opencode = isOpenCode(provider);
    final headers = <String, String>{};
    request.headers.forEach((name, values) {
      final lower = name.toLowerCase();
      if (_extraHeaderSkip.contains(lower) ||
          UsageHeaders.hintsOnly.contains(lower) ||
          (opencode && openCodeUntold.contains(lower))) {
        return;
      }
      headers[name] = values.join(', ');
    });
    customUpstreamHeaders(
      provider,
      session: session,
      model: model,
    ).forEach((name, value) => headers[name] = value);
    return headers;
  }

  static ({String modelId, String? effort, bool fast}) _parseModelOptions(
    Map<String, Object?> body,
  ) {
    final requested = parseSuffix('${body['model'] ?? ''}');
    final modelId = requested.modelName.trim();
    final suffix = requested.hasSuffix ? requested.rawSuffix.trim() : '';
    final fast = suffix.endsWith(fastModelSuffix);
    final effort =
        (fast
                ? suffix.substring(0, suffix.length - fastModelSuffix.length)
                : suffix)
            .trim();
    return (
      modelId: modelId,
      effort: effort.isEmpty ? null : effort,
      fast: fast,
    );
  }

  static String _withModelSuffix(
    String model, {
    String? effort,
    bool fast = false,
    required bool proxied,
  }) {
    if (!proxied || ((effort == null || effort.isEmpty) && !fast)) {
      return model;
    }
    return '$model(${effort ?? ''}${fast ? fastModelSuffix : ''})';
  }

  static PluginCancellationToken _cancelTokenFor(HttpResponse response) {
    final token = PluginCancellationToken();
    void cancel([Object? _]) => token.cancel('client_disconnected');
    if (_slot?.left ?? false) {
      cancel();
    } else {
      unawaited(_slot?.gone?.then(cancel));
      unawaited(response.done.then<void>((_) {}, onError: cancel));
    }
    return token;
  }

  /// Forwards a [ProviderProtocol.plugin] request to [pluginBridge]:
  /// streaming calls `messages(...)` and flushes each Anthropic SSE frame,
  /// non-streaming calls `messagesJson(...)`.
  Future<void> _forwardPlugin(
    ModelProvider provider,
    Map<String, Object?> body,
    HttpRequest request,
    HttpResponse response, {
    UsageMeter? meter,
  }) async {
    final slot = _slot!;
    final bridge = pluginBridge;
    if (bridge == null) {
      const message = 'Plugin host is not running';
      meter?.fail(message);
      _onError?.call(provider.id, message);
      return _fail(response, 503, message);
    }
    final pluginProtocol = provider.pluginProtocol?.trim() ?? '';
    if (pluginProtocol.isEmpty) {
      final message = '${provider.name} has no plugin protocol configured';
      meter?.fail(message);
      _onError?.call(provider.id, message);
      return _fail(response, 400, message);
    }

    final sessionHeader = request.headers.value(sessionHeaderName);
    final session = sessionId(body, header: sessionHeader);
    final options = _parseModelOptions(body);
    final stream = body['stream'] == true;
    final apiKey = await _key(provider.id);
    final headers = _collectRequestHeaders(
      provider,
      request,
      session: session,
      model: options.modelId,
    );
    final pluginBody = Map<String, Object?>.of(body)..['model'] = options.modelId;
    final pluginRequest = PluginModelRequest(
      providerId: pluginProtocol,
      model: options.modelId,
      body: pluginBody,
      headers: headers,
      stream: stream,
      effort: options.effort,
      fast: options.fast,
      sessionId: session,
      apiKey: apiKey,
      baseUrl: provider.baseUrl.trim().isEmpty ? null : provider.baseUrl.trim(),
    );
    final cancelToken = _cancelTokenFor(response);
    if (slot.left) {
      meter?.cancel();
      await response.close().catchError((_) {});
      return;
    }

    if (!stream) {
      try {
        final message = await bridge.messagesJson(
          pluginRequest,
          cancelToken: cancelToken,
        );
        if (slot.left) {
          meter?.cancel();
          await response.close().catchError((_) {});
          return;
        }
        meter?.answered();
        _onError?.call(provider.id, null);
        meter?.message(message);
        return await _json(response, 200, message);
      } on PluginHostException catch (error) {
        return _handlePluginError(
          provider,
          error,
          response,
          slot: slot,
          started: false,
          meter: meter,
        );
      } finally {
        if (slot.left) cancelToken.cancel('client_disconnected');
      }
    }

    final events = bridge.messages(pluginRequest, cancelToken: cancelToken);
    await _writePluginStream(
      provider: provider,
      events: events,
      stream: true,
      response: response,
      slot: slot,
      cancelToken: cancelToken,
      meter: meter,
    );
  }

  /// Runs matching `models.intercept` onion layers around a built-in provider's
  /// `_passThrough` or `_forward` call.
  Future<void> _forwardIntercepted(
    ModelPluginBridge bridge,
    ModelProvider provider,
    Map<String, Object?> body,
    HttpRequest request,
    HttpResponse response, {
    required String modelName,
    UsageMeter? meter,
    Map<String, Object?>? search,
    _Probe? probe,
  }) async {
    final slot = _slot!;
    final sessionHeader = request.headers.value(sessionHeaderName);
    final session = sessionId(body, header: sessionHeader);
    final options = _parseModelOptions(body);
    final stream = body['stream'] == true;
    final headers = _collectRequestHeaders(
      provider,
      request,
      session: session,
      model: modelName,
    );
    final initialReq = PluginModelRequest(
      providerId: provider.id,
      model: modelName,
      body: Map<String, Object?>.of(body),
      headers: headers,
      stream: stream,
      effort: options.effort,
      fast: options.fast,
      sessionId: session,
      baseUrl: provider.baseUrl.trim().isEmpty ? null : provider.baseUrl.trim(),
    );
    final cancelToken = _cancelTokenFor(response);
    if (slot.left) {
      meter?.cancel();
      await response.close().catchError((_) {});
      return;
    }

    final events = bridge.interceptMessages(
      initialReq,
      cancelToken: cancelToken,
      forward: (rewrittenReq, forwardCancel) =>
          Stream<AnthropicSseEvent>.multi((controller) {
            final output = _SseCaptureOutput(controller);
            controller.onCancel = () {
              forwardCancel.cancel('Interceptor cancelled forward stream');
            };
            unawaited(
              runZoned(
                () async {
                  try {
                    if (forwardCancel.isCancelled) {
                      output.failWith(
                        PluginCancelledException(forwardCancel.reason),
                        cancelled: true,
                      );
                      return;
                    }
                    final forwardedBody = Map<String, Object?>.of(
                      rewrittenReq.body,
                    );
                    final modelChanged =
                        rewrittenReq.model != initialReq.model ||
                        rewrittenReq.effort != initialReq.effort ||
                        rewrittenReq.fast != initialReq.fast;
                    if (modelChanged && rewrittenReq.model.isNotEmpty) {
                      forwardedBody['model'] = _withModelSuffix(
                        rewrittenReq.model,
                        effort: rewrittenReq.effort,
                        fast: rewrittenReq.fast,
                        proxied: provider.protocol.proxied,
                      );
                    }
                    forwardedBody['stream'] = rewrittenReq.stream;
                    if (provider.protocol == ProviderProtocol.anthropic) {
                      await _passThrough(
                        provider,
                        forwardedBody,
                        request,
                        output,
                        countTokens: false,
                        search: search,
                        probe: probe,
                        extraHeaders: rewrittenReq.headers,
                      );
                    } else {
                      await _forward(
                        provider,
                        forwardedBody,
                        output,
                        sessionHeader: sessionHeader,
                        search: search,
                        probe: probe,
                        extraHeaders: rewrittenReq.headers,
                      );
                    }
                    await output.close();
                  } on Object catch (error) {
                    output.failWith(error, cancelled: forwardCancel.isCancelled);
                  }
                },
                zoneValues: {_slotKey: _Slot(forwardCancel.onCancel)},
              ),
            );
          }),
    );

    await _writePluginStream(
      provider: provider,
      events: events,
      stream: stream,
      response: response,
      slot: slot,
      cancelToken: cancelToken,
      meter: meter,
    );
  }

  Future<void> _writePluginStream({
    required ModelProvider provider,
    required Stream<AnthropicSseEvent> events,
    required bool stream,
    required HttpResponse response,
    required _Slot slot,
    required PluginCancellationToken cancelToken,
    UsageMeter? meter,
  }) async {
    var started = false;
    try {
      if (!stream) {
        final assembler = AnthropicSseAssembler();
        var sawAny = false;
        await for (final event in events) {
          if (slot.left) {
            meter?.cancel();
            await response.close().catchError((_) {});
            return;
          }
          if (!sawAny) {
            sawAny = true;
            meter?.answered();
          }
          assembler.add(event);
        }
        if (slot.left) {
          meter?.cancel();
          await response.close().catchError((_) {});
          return;
        }
        if (!sawAny) meter?.answered();
        _onError?.call(provider.id, null);
        final message = assembler.buildMessage();
        meter?.message(message);
        return await _json(response, 200, message);
      }

      await for (final event in events) {
        if (slot.left) {
          meter?.cancel();
          await response.close().catchError((_) {});
          return;
        }
        if (!started) {
          started = true;
          meter?.answered();
          _onError?.call(provider.id, null);
          _startEvents(response);
        }
        final frame = event.toSseFrame();
        try {
          response.write(frame);
          meter?.events(frame);
          await response.flush();
        } on Object {
          cancelToken.cancel('response_write_failed');
          rethrow;
        }
      }
      if (slot.left) {
        meter?.cancel();
        await response.close().catchError((_) {});
        return;
      }
      if (!started) {
        meter?.answered();
        _onError?.call(provider.id, null);
        _startEvents(response);
      }
      await response.close();
    } on PluginHostException catch (error) {
      await _handlePluginError(
        provider,
        error,
        response,
        slot: slot,
        started: started,
        meter: meter,
      );
    } finally {
      if (slot.left) cancelToken.cancel('client_disconnected');
    }
  }

  Future<void> _handlePluginError(
    ModelProvider provider,
    PluginHostException error,
    HttpResponse response, {
    required _Slot slot,
    required bool started,
    UsageMeter? meter,
  }) async {
    if (slot.left || error is PluginCancelledException) {
      meter?.cancel();
      await response.close().catchError((_) {});
      return;
    }
    final status =
        error.statusCode != null &&
            error.statusCode! >= 400 &&
            error.statusCode! < 600
        ? error.statusCode!
        : 502;
    meter?.fail(error.message);
    _onError?.call(provider.id, error.message);
    if (!started) {
      await _json(response, status, anthropicError(status, error.message));
      return;
    }
    final errFrame = AnthropicSseEvent(
      event: 'error',
      data: anthropicError(status, error.message),
    ).toSseFrame();
    response.write(errFrame);
    meter?.events(errFrame);
    await response.flush().catchError((_) {});
    await response.close().catchError((_) {});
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
    yield* Stream.fromIterable(head);
    while (await rest.moveNext()) {
      yield rest.current;
    }
  }

  static void _startEvents(HttpResponse response) =>
      _startEventsOut(_HttpProxyOutput(response));

  static void _startEventsOut(_ProxyOutput response) {
    response
      ..statusCode = 200
      ..bufferOutput = false
      ..setContentType(ContentType('text', 'event-stream', charset: 'utf-8'))
      ..setHeader(HttpHeaders.cacheControlHeader, 'no-cache');
  }

  /// From this size, a request's JSON is decoded and encoded off the UI
  /// isolate, which the proxy answers on: a long session's requests are
  /// megabytes, ~70ms of it each, at every call the agent makes.
  static const _offThread = 256 * 1024;

  /// [request]'s body, as text and decoded.
  static Future<(String, Object?)> _readJson(HttpRequest request) async {
    final bytes = BytesBuilder(copy: false);
    await request.forEach(bytes.add);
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
  ) => _jsonOut(_HttpProxyOutput(response), status, body);

  static Future<void> _jsonOut(
    _ProxyOutput response,
    int status,
    Object? body,
  ) async {
    final text = jsonEncode(body);
    _trace?.answerText(text);
    response
      ..statusCode = status
      ..setContentType(ContentType.json)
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
      return (error['type'] == 'invalid_request_error' ? 400 : 502, message);
    }
    return null;
  }

  static Future<void> _fail(
    HttpResponse response,
    int status,
    String message,
  ) => _failOut(_HttpProxyOutput(response), status, message);

  static Future<void> _failOut(
    _ProxyOutput response,
    int status,
    String message,
  ) async {
    try {
      await _jsonOut(response, status, anthropicError(status, message));
    } on Object {
      // Already answered, or the client gone.
      await response.close().catchError((_) {});
    }
  }
}

/// Sink abstraction allowing built-in protocol handlers to stream either
/// directly to an [HttpResponse] or into a [StreamController<AnthropicSseEvent>]
/// when wrapped by a `models.intercept` plugin layer.
abstract interface class _ProxyOutput {
  int get statusCode;
  set statusCode(int code);
  set bufferOutput(bool value);
  void setContentType(ContentType type);
  void setHeader(String name, Object value);
  void addHeader(String name, Object value);
  void write(Object? object);
  void add(List<int> data);
  Future<void> flush();
  Future<void> close();
  Future<void> get done;
}

class _HttpProxyOutput implements _ProxyOutput {
  _HttpProxyOutput(this._response);

  final HttpResponse _response;

  @override
  int get statusCode => _response.statusCode;

  @override
  set statusCode(int code) => _response.statusCode = code;

  @override
  set bufferOutput(bool value) => _response.bufferOutput = value;

  @override
  void setContentType(ContentType type) => _response.headers.contentType = type;

  @override
  void setHeader(String name, Object value) =>
      _response.headers.set(name, value);

  @override
  void addHeader(String name, Object value) =>
      _response.headers.add(name, value);

  @override
  void write(Object? object) => _response.write(object);

  @override
  void add(List<int> data) => _response.add(data);

  @override
  Future<void> flush() => _response.flush();

  @override
  Future<void> close() => _response.close();

  @override
  Future<void> get done => _response.done;
}

/// Captures Anthropic SSE frames (streamed live) or a non-stream JSON message
/// from a built-in handler into [AnthropicSseEvent]s for `models.intercept`.
class _SseCaptureOutput implements _ProxyOutput {
  _SseCaptureOutput(this._controller);

  final StreamController<AnthropicSseEvent> _controller;
  final Completer<void> _done = Completer<void>();

  @override
  int statusCode = 200;

  @override
  set bufferOutput(bool value) {}

  String? _mimeType;
  bool? _streamingSse;
  bool _closed = false;

  final StringBuffer _buffered = StringBuffer();
  final StringBuffer _linePending = StringBuffer();
  String? _eventName;
  final List<String> _dataLines = [];
  ByteConversionSink? _utf8Sink;

  @override
  void setContentType(ContentType type) {
    _mimeType = type.mimeType.toLowerCase();
  }

  @override
  void setHeader(String name, Object value) => _recordHeader(name, value);

  @override
  void addHeader(String name, Object value) => _recordHeader(name, value);

  void _recordHeader(String name, Object value) {
    if (name.toLowerCase() == HttpHeaders.contentTypeHeader) {
      _mimeType = '$value'.split(';').first.trim().toLowerCase();
    }
  }

  @override
  void write(Object? object) {
    if (_closed || object == null) return;
    _consumeText('$object');
  }

  @override
  void add(List<int> data) {
    if (_closed || data.isEmpty) return;
    _utf8Sink ??= const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(_CaptureStringSink(_consumeText));
    _utf8Sink!.add(data);
  }

  void _consumeText(String text) {
    if (_closed || text.isEmpty) return;
    if (statusCode >= 400) {
      _buffered.write(text);
      return;
    }
    var mode = _streamingSse;
    if (mode == null) {
      if (_mimeType == 'text/event-stream') {
        mode = _streamingSse = true;
      } else if (_mimeType == 'application/json') {
        mode = _streamingSse = false;
      } else {
        _buffered.write(text);
        final probe = _buffered.toString().trimLeft();
        if (probe.isEmpty) return;
        if (probe.startsWith('{') || probe.startsWith('[')) {
          _streamingSse = false;
          return;
        }
        if (probe.startsWith('event:') ||
            probe.startsWith('data:') ||
            probe.startsWith(':')) {
          _streamingSse = true;
          final pending = _buffered.toString();
          _buffered.clear();
          _feedSse(pending);
          return;
        }
        return;
      }
    }
    if (mode) {
      _feedSse(text);
    } else {
      _buffered.write(text);
    }
  }

  void _feedSse(String text) {
    _linePending.write(text);
    final raw = _linePending.toString();
    final lastNewline = raw.lastIndexOf('\n');
    if (lastNewline < 0) return;
    _linePending
      ..clear()
      ..write(raw.substring(lastNewline + 1));
    final complete = raw.substring(0, lastNewline).split('\n');
    for (final rawLine in complete) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      _handleSseLine(line);
    }
  }

  void _handleSseLine(String line) {
    if (line.isEmpty) {
      _flushEvent();
      return;
    }
    if (line.startsWith(':')) return;
    if (line.startsWith('event:')) {
      _eventName = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      _dataLines.add(line.substring(5).trimLeft());
    }
  }

  void _flushEvent() {
    if (_dataLines.isEmpty) {
      _eventName = null;
      return;
    }
    final payload = _dataLines.join('\n').trim();
    final eventName = _eventName;
    _eventName = null;
    _dataLines.clear();
    if (payload.isEmpty || payload == '[DONE]') return;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        final data = <String, Object?>{
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        };
        final name = (eventName != null && eventName.isNotEmpty)
            ? eventName
            : (data['type'] is String ? data['type'] as String : 'message');
        if (!_controller.isClosed) {
          _controller.add(AnthropicSseEvent(event: name, data: data));
        }
      }
    } on FormatException {
      // Ignore malformed SSE payload fragments.
    }
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _utf8Sink?.close();
    _utf8Sink = null;
    if (statusCode >= 400) {
      final raw = _buffered.toString();
      final message = _extractAnthropicError(statusCode, raw);
      if (!_controller.isClosed) {
        _controller
          ..addError(
            PluginHostException(
              code: 'UPSTREAM_ERROR',
              message: message,
              statusCode: statusCode,
            ),
          )
          ..close();
      }
    } else if (_streamingSse == true) {
      final trailing = _linePending.toString();
      _linePending.clear();
      if (trailing.isNotEmpty) {
        final line = trailing.endsWith('\r')
            ? trailing.substring(0, trailing.length - 1)
            : trailing;
        _handleSseLine(line);
      }
      _flushEvent();
      if (!_controller.isClosed) await _controller.close();
    } else {
      final raw = _buffered.toString().trim();
      _buffered.clear();
      if (raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final msg = <String, Object?>{
              for (final entry in decoded.entries) '${entry.key}': entry.value,
            };
            for (final ev in _messageToSseEvents(msg)) {
              if (!_controller.isClosed) _controller.add(ev);
            }
          }
        } on FormatException {
          // If non-JSON text slipped through, attempt SSE parsing as fallback.
          _feedSse('$raw\n\n');
          _flushEvent();
        }
      }
      if (!_controller.isClosed) await _controller.close();
    }
    if (!_done.isCompleted) _done.complete();
  }

  void failWith(Object error, {required bool cancelled}) {
    if (_closed) return;
    _closed = true;
    _utf8Sink?.close();
    _utf8Sink = null;
    if (!_controller.isClosed) {
      final reported = cancelled || error is _ClientGone
          ? const PluginCancelledException('Forward cancelled')
          : error is PluginHostException
          ? error
          : PluginHostException(
              code: 'UPSTREAM_ERROR',
              message: '$error',
              statusCode: 502,
            );
      _controller
        ..addError(reported)
        ..close();
    }
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;

  static String _extractAnthropicError(int status, String raw) {
    final trimmed = raw.trim();
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded case {'error': {'message': final String msg}}
          when msg.isNotEmpty) {
        return msg;
      }
    } on FormatException {
      // Fall back to upstreamErrorMessage.
    }
    return upstreamErrorMessage(status, trimmed);
  }

  static List<AnthropicSseEvent> _messageToSseEvents(
    Map<String, Object?> message,
  ) {
    final events = <AnthropicSseEvent>[];
    final usage = message['usage'] is Map
        ? <String, Object?>{
            for (final e in (message['usage'] as Map).entries)
              '${e.key}': e.value,
          }
        : <String, Object?>{'input_tokens': 0, 'output_tokens': 0};
    final startMsg = <String, Object?>{
      ...message,
      'content': const <Object?>[],
      'stop_reason': null,
      'stop_sequence': null,
      'usage': usage,
    };
    events.add(
      AnthropicSseEvent(
        event: 'message_start',
        data: {'type': 'message_start', 'message': startMsg},
      ),
    );
    final content = message['content'];
    if (content is List) {
      for (var i = 0; i < content.length; i++) {
        final rawBlock = content[i];
        if (rawBlock is! Map) continue;
        final block = <String, Object?>{
          for (final e in rawBlock.entries) '${e.key}': e.value,
        };
        final type = '${block['type'] ?? ''}';
        if (type == 'text') {
          final text = '${block['text'] ?? ''}';
          events.add(
            AnthropicSseEvent(
              event: 'content_block_start',
              data: {
                'type': 'content_block_start',
                'index': i,
                'content_block': {'type': 'text', 'text': ''},
              },
            ),
          );
          if (text.isNotEmpty) {
            events.add(
              AnthropicSseEvent(
                event: 'content_block_delta',
                data: {
                  'type': 'content_block_delta',
                  'index': i,
                  'delta': {'type': 'text_delta', 'text': text},
                },
              ),
            );
          }
        } else if (type == 'thinking') {
          final thinking = '${block['thinking'] ?? ''}';
          final signature = block['signature'] is String
              ? block['signature'] as String
              : null;
          events.add(
            AnthropicSseEvent(
              event: 'content_block_start',
              data: {
                'type': 'content_block_start',
                'index': i,
                'content_block': {'type': 'thinking', 'thinking': ''},
              },
            ),
          );
          if (thinking.isNotEmpty) {
            events.add(
              AnthropicSseEvent(
                event: 'content_block_delta',
                data: {
                  'type': 'content_block_delta',
                  'index': i,
                  'delta': {'type': 'thinking_delta', 'thinking': thinking},
                },
              ),
            );
          }
          if (signature != null && signature.isNotEmpty) {
            events.add(
              AnthropicSseEvent(
                event: 'content_block_delta',
                data: {
                  'type': 'content_block_delta',
                  'index': i,
                  'delta': {'type': 'signature_delta', 'signature': signature},
                },
              ),
            );
          }
        } else if (type == 'tool_use') {
          final input = block['input'];
          events.add(
            AnthropicSseEvent(
              event: 'content_block_start',
              data: {
                'type': 'content_block_start',
                'index': i,
                'content_block': {
                  ...block,
                  'input': const <String, Object?>{},
                },
              },
            ),
          );
          if (input is Map && input.isNotEmpty) {
            events.add(
              AnthropicSseEvent(
                event: 'content_block_delta',
                data: {
                  'type': 'content_block_delta',
                  'index': i,
                  'delta': {
                    'type': 'input_json_delta',
                    'partial_json': jsonEncode(input),
                  },
                },
              ),
            );
          }
        } else {
          events.add(
            AnthropicSseEvent(
              event: 'content_block_start',
              data: {
                'type': 'content_block_start',
                'index': i,
                'content_block': block,
              },
            ),
          );
        }
        events.add(
          AnthropicSseEvent(
            event: 'content_block_stop',
            data: {'type': 'content_block_stop', 'index': i},
          ),
        );
      }
    }
    events.add(
      AnthropicSseEvent(
        event: 'message_delta',
        data: {
          'type': 'message_delta',
          'delta': {
            'stop_reason': message['stop_reason'],
            'stop_sequence': message['stop_sequence'],
          },
          'usage': usage,
        },
      ),
    );
    events.add(
      const AnthropicSseEvent(
        event: 'message_stop',
        data: {'type': 'message_stop'},
      ),
    );
    return events;
  }
}

class _CaptureStringSink implements Sink<String> {
  _CaptureStringSink(this._onChunk);

  final void Function(String chunk) _onChunk;

  @override
  void add(String data) => _onChunk(data);

  @override
  void close() {}
}

/// A web search tool's request whose model is not known to run the tool
/// itself or not: its tool, and the model.
typedef _Probe = ({Map<String, Object?> search, String model});

/// A request being answered, for what answers it: its trace, and whether
/// Claude Code is still there.
class _Slot {
  _Slot(this.gone) {
    unawaited(gone?.then((_) => left = true));
  }

  UsageTrace? trace;

  /// Its body is large: its JSON is handled off the UI isolate.
  bool large = false;

  /// When Claude Code's connection is closed: it gave up on the request.
  final Future<void>? gone;

  /// Claude Code gave up on it.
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
