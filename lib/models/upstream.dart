import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../update/version.dart';
import 'codex/codex_api.dart';
import 'model_provider.dart';

/// What an upstream lists of its models (`GET /v1/models`).
class RemoteModel {
  const RemoteModel(
    this.id, {
    this.label,
    this.contextWindow,
    this.efforts,
    this.images,
    this.kind,
    this.fast = false,
  });

  final String id;
  final String? label;
  final int? contextWindow;

  /// The efforts it takes, where the upstream says (Codex's).
  final List<String>? efforts;

  /// Whether it takes images, where the upstream says.
  final bool? images;

  /// What it is for, where the upstream says (OpenRouter's output
  /// modalities, SiliconFlow's type); else it goes by its name.
  final ModelKind? kind;

  /// Whether the upstream advertises the `priority` service tier (Fast).
  final bool fast;
}

/// How [ModelProvider.baseUrl] is read, as each protocol's SDK has it:
/// Anthropic's without the version (`https://api.anthropic.com`, Claude
/// Code adds `/v1/messages`), OpenAI's with it
/// (`https://api.openai.com/v1`, `/chat/completions` added). An OpenAI
/// URL without a version in its path gets `/v1`: a bare host, or a
/// gateway's prefix (`https://x.example/provider`).
abstract final class UpstreamUrls {
  /// [baseUrl] without trailing slashes; null when it is not an http(s)
  /// URL.
  static Uri? parse(String baseUrl) {
    final trimmed = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    if (uri.host.isEmpty) return null;
    return uri;
  }

  /// The base Claude Code is pointed at (`ANTHROPIC_BASE_URL`): without a
  /// trailing `/v1`, which it adds.
  static String? anthropicBase(String baseUrl) {
    final uri = parse(baseUrl);
    if (uri == null) return null;
    final text = uri.toString();
    return text.endsWith('/v1') ? text.substring(0, text.length - 3) : text;
  }

  /// The base OpenAI's paths go under: with its version (`v1`, `v4`,
  /// `v1beta`, anywhere in the path), `/v1` added if it has none.
  static String? openaiBase(String baseUrl) {
    final uri = parse(baseUrl);
    if (uri == null) return null;
    final versioned = uri.pathSegments.any(_version.hasMatch);
    return versioned ? '$uri' : '$uri/v1';
  }

  /// The base Gemini's API paths go under (`/models/…`): a bare host gets
  /// `/v1beta`, an explicit path (such as `/v1beta`, `/v1`, `/gemini`) is
  /// kept, and a pasted `/models` or `/models/{model}:…` endpoint (or
  /// Google's `/v1beta/openai` bridge) is trimmed back to its base.
  static String? geminiBase(String baseUrl) {
    final uri = parse(baseUrl);
    if (uri == null) return null;
    final hadModels = RegExp(r'/models(?:/.*)?$').hasMatch(uri.path);
    var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    path = path.replaceFirst(RegExp(r'/models(?:/.*)?$'), '');
    if (RegExp(
      r'/v\d+[a-z0-9.]*/openai$',
      caseSensitive: false,
    ).hasMatch(path)) {
      path = path.substring(0, path.length - '/openai'.length);
    }
    if (path.isEmpty) path = '/v1beta';
    final clean = Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path,
      query: uri.hasQuery && !hadModels ? uri.query : null,
    );
    return '$clean';
  }

  /// [model] encoded as a Gemini resource path under `/models/`: a leading
  /// `models/` is stripped, and slash-separated namespaces (`vendor/model`)
  /// keep their slashes unless any segment is empty or dot-traversal.
  static String geminiModelPath(String model) {
    var trimmed = model.trim();
    if (trimmed.startsWith('models/')) {
      trimmed = trimmed.substring('models/'.length);
    }
    if (trimmed.isEmpty) return '';
    final segments = trimmed.split('/');
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return Uri.encodeComponent(trimmed);
    }
    return segments.map(Uri.encodeComponent).join('/');
  }

  static final _version = RegExp(r'^v\d+[a-z0-9.]*$', caseSensitive: false);
  static final _geminiMethod = RegExp(r':(?:stream)?generateContent$');

  /// Where [provider] may list its models, to be tried in order: its own
  /// list's address ([ModelProvider.modelsUrl]) alone, when it has one,
  /// else as its base URL says ([modelsByBase]).
  static List<Uri> models(ModelProvider provider) => switch (provider) {
    ModelProvider(protocol: ProviderProtocol.codex) => modelsByBase(provider),
    ModelProvider(:final modelsUrl?) => [?parse(modelsUrl)],
    _ => modelsByBase(provider),
  };

  /// Where [provider] may list its models as its base URL says, to be
  /// tried in order; empty when its base URL is not an http(s) URL. An
  /// Anthropic-compatible endpoint under a prefix of another API
  /// (`https://api.deepseek.com/anthropic`) often lists none of its own:
  /// the API's `/v1/models` above it follows, each prefix shorter. Those
  /// whose list is elsewhere ([_modelLists]) are asked there first, the
  /// rest still after: should they move it, or list at the endpoint.
  static List<Uri> modelsByBase(ModelProvider provider) =>
      switch (provider.protocol) {
        ProviderProtocol.codex => [const CodexEndpoints().models],
        // Listed by its accounts (AntigravityAccounts.listModels).
        ProviderProtocol.antigravity => const [],
        ProviderProtocol.anthropic => switch (anthropicBase(provider.baseUrl)) {
          final base? => _anthropicModels(Uri.parse(base)),
          null => const [],
        },
        ProviderProtocol.gemini => switch (geminiBase(provider.baseUrl)) {
          final base? => _geminiModels(Uri.parse(base)),
          null => const [],
        },
        _ => switch (openaiBase(provider.baseUrl)) {
          final base? => [Uri.parse('$base/models')],
          null => const [],
        },
      };

  /// Gemini's own `/models` under [base] first, then OpenAI-style `/v1/models`
  /// above it: multi-protocol relays often serve Gemini's `generateContent`
  /// under `/v1beta/models/…` while listing every model only at `/v1/models`.
  static List<Uri> _geminiModels(Uri base) {
    final segments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    return {
      _appendPath(base, '/models'),
      for (var length = segments.length; length >= 0; length--)
        if (length == 0 || !_version.hasMatch(segments[length - 1]))
          Uri.parse(
            length == 0
                ? '${base.origin}/v1/models'
                : '${base.origin}/${segments.take(length).map(Uri.encodeComponent).join('/')}/v1/models',
          ),
    }.toList();
  }

  static Uri _appendPath(
    Uri base,
    String suffix, {
    Map<String, String>? query,
  }) {
    final path = '${base.path.replaceFirst(RegExp(r'/+$'), '')}$suffix';
    final merged = <String, String>{...base.queryParameters, ...?query};
    return Uri(
      scheme: base.scheme,
      userInfo: base.userInfo,
      host: base.host,
      port: base.hasPort ? base.port : null,
      path: path,
      queryParameters: merged.isEmpty ? null : merged,
    );
  }

  static List<Uri> _anthropicModels(Uri base) => {
    for (final list in _modelLists)
      if (list.hosts.contains(base.host) && base.path == list.endpoint)
        base.replace(path: list.models),
    for (final prefix in _prefixes(base)) Uri.parse('$prefix/v1/models'),
  }.toList();

  /// Where an Anthropic-compatible `endpoint`'s API lists its models,
  /// when not at `/v1/models` above it: Zhipu's (GLM) and Alibaba's
  /// (Bailian, Qwen), in China and abroad.
  static const _modelLists = [
    (
      hosts: {'open.bigmodel.cn', 'api.z.ai'},
      endpoint: '/api/anthropic',
      models: '/api/paas/v4/models',
    ),
    (
      hosts: {'dashscope.aliyuncs.com', 'dashscope-intl.aliyuncs.com'},
      endpoint: '/apps/anthropic',
      models: '/compatible-mode/v1/models',
    ),
  ];

  /// [uri], then it with each last path segment cut off, down to its
  /// origin; without trailing slashes.
  static Iterable<String> _prefixes(Uri uri) sync* {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    for (var length = segments.length; length >= 0; length--) {
      final path = segments.take(length).map(Uri.encodeComponent).join('/');
      yield path.isEmpty ? uri.origin : '${uri.origin}/$path';
    }
  }

  /// Where [provider] takes a conversation: Chat Completions or
  /// Responses (Anthropic's is Claude Code's to call, or [messages]); its
  /// own endpoint ([ModelProvider.endpointUrl]), when it has one.
  static Uri? conversation(ModelProvider provider) =>
      switch (provider.endpointUrl) {
        final url? when provider.protocol != ProviderProtocol.codex => parse(
          url,
        ),
        _ => conversationByBase(provider),
      };

  /// Where [provider] takes a conversation as its base URL says, its own
  /// endpoint aside.
  static Uri? conversationByBase(ModelProvider provider) =>
      provider.protocol == ProviderProtocol.codex
      ? const CodexEndpoints().responses
      : switch (openaiBase(provider.baseUrl)) {
          final base? => switch (provider.protocol) {
            ProviderProtocol.openaiChat => Uri.parse('$base/chat/completions'),
            ProviderProtocol.openaiResponses => Uri.parse('$base/responses'),
            ProviderProtocol.anthropic ||
            ProviderProtocol.gemini ||
            ProviderProtocol.codex ||
            ProviderProtocol.antigravity => null,
          },
          null => null,
        };

  /// Where [provider], one of Gemini's API, takes a request for [model]:
  /// its own endpoint ([ModelProvider.endpointUrl], whether a full method
  /// URL, a `{model}` template or a Gemini base URL), else under its base
  /// URL ([geminiEndpointByBase]).
  static Uri? geminiEndpoint(
    ModelProvider provider, {
    required String model,
    bool stream = true,
  }) {
    final target = geminiModelPath(model);
    if (target.isEmpty) return null;
    if (provider.endpointUrl case final raw?) {
      if (raw.contains('{model}')) {
        return parse(raw.replaceAll('{model}', target));
      }
      final uri = parse(raw);
      if (uri == null) return null;
      if (_geminiMethod.hasMatch(uri.path)) return uri;
      return _geminiMethodUri(geminiBase(raw), target, stream: stream);
    }
    return geminiEndpointByBase(provider, model: model, stream: stream);
  }

  /// Where [provider], one of Gemini's API, takes a request for [model] as
  /// its base URL says.
  static Uri? geminiEndpointByBase(
    ModelProvider provider, {
    required String model,
    bool stream = true,
  }) {
    final target = geminiModelPath(model);
    if (target.isEmpty) return null;
    return _geminiMethodUri(
      geminiBase(provider.baseUrl),
      target,
      stream: stream,
    );
  }

  static Uri? _geminiMethodUri(
    String? base,
    String target, {
    required bool stream,
  }) {
    if (base == null) return null;
    final uri = Uri.parse(base);
    final method = stream ? 'streamGenerateContent' : 'generateContent';
    final path =
        '${uri.path.replaceFirst(RegExp(r'/+$'), '')}/models/$target:$method';
    final query = <String, String>{
      ...uri.queryParameters,
      if (stream) 'alt': 'sse',
    };
    final queryPart = query.isEmpty
        ? ''
        : '?${Uri(queryParameters: query).query}';
    // Built as text so already-encoded segments in [target] are not encoded
    // a second time.
    return Uri.tryParse('${uri.origin}$path$queryPart');
  }

  /// Where [provider], one of Anthropic's API, takes a conversation (its
  /// tokens counted at `/count_tokens` under it): its own endpoint
  /// ([ModelProvider.endpointUrl]), else `/v1/messages` under its base.
  static Uri? messages(ModelProvider provider) =>
      switch (provider.endpointUrl) {
        final url? => parse(url),
        _ => messagesByBase(provider),
      };

  /// Where [provider], one of Anthropic's API, takes a conversation as its
  /// base URL says.
  static Uri? messagesByBase(ModelProvider provider) =>
      switch (anthropicBase(provider.baseUrl)) {
        final base? => Uri.parse('$base/v1/messages'),
        null => null,
      };

  /// Where a conversation goes to [provider], its protocol Anthropic's,
  /// OpenAI's or Gemini's.
  static Uri? endpoint(ModelProvider provider, {String? model}) =>
      switch (provider.protocol) {
        ProviderProtocol.anthropic => messages(provider),
        ProviderProtocol.gemini =>
          model != null && model.trim().isNotEmpty
              ? geminiEndpoint(provider, model: model)
              : null,
        _ => conversation(provider),
      };

  /// Where a conversation goes as [provider]'s base URL says, its protocol
  /// Anthropic's, OpenAI's or Gemini's: what its own endpoint stands in for.
  static Uri? endpointByBase(ModelProvider provider, {String? model}) =>
      switch (provider.protocol) {
        ProviderProtocol.anthropic => messagesByBase(provider),
        ProviderProtocol.gemini =>
          model != null && model.trim().isNotEmpty
              ? geminiEndpointByBase(provider, model: model)
              : null,
        _ => conversationByBase(provider),
      };

  /// The grey placeholder an Endpoint URL field shows for [provider], using
  /// [model] when known (else `{model}` for Gemini's per-model path).
  static String endpointPlaceholder(
    ModelProvider provider, {
    String? model,
    bool byBase = false,
  }) {
    if (provider.protocol != ProviderProtocol.gemini) {
      return '${(byBase ? endpointByBase(provider) : endpoint(provider)) ?? ''}';
    }
    final target = model == null ? '' : geminiModelPath(model);
    if (target.isNotEmpty) {
      final uri = byBase
          ? geminiEndpointByBase(provider, model: model!)
          : geminiEndpoint(provider, model: model!);
      return '${uri ?? ''}';
    }
    if (!byBase && provider.endpointUrl != null) {
      final raw = provider.endpointUrl!.trim();
      if (raw.contains('{model}')) return raw;
      final parsed = parse(raw);
      if (parsed != null && _geminiMethod.hasMatch(parsed.path)) {
        return '$parsed';
      }
      final base = geminiBase(raw);
      return base == null ? '' : _geminiPlaceholder(base);
    }
    final base = geminiBase(provider.baseUrl);
    return base == null ? '' : _geminiPlaceholder(base);
  }

  static String _geminiPlaceholder(String base) {
    final uri = Uri.parse(base);
    final path =
        '${uri.path.replaceFirst(RegExp(r'/+$'), '')}/models/{model}:streamGenerateContent';
    final query = <String, String>{...uri.queryParameters, 'alt': 'sse'};
    return '${uri.origin}$path?${Uri(queryParameters: query).query}';
  }
}

/// Whether [provider]'s key goes as `x-api-key`: asked for, or left to
/// [ProviderAuth.auto] on Anthropic's own API. Only ever to its Messages
/// API: OpenAI's take a bearer token (a model of a relay spoken to there,
/// its upstream's auth set for its Claude).
bool sendsApiKeyHeader(ModelProvider provider) =>
    provider.protocol == ProviderProtocol.anthropic &&
    switch (provider.auth) {
      ProviderAuth.apiKey => true,
      ProviderAuth.bearer => false,
      ProviderAuth.auto => provider.host.endsWith('anthropic.com'),
    };

/// Claude Code's user agent. Some relays serve only clients that look
/// like it, to every protocol: without this (any [HttpClient] default
/// included) agentrouter.org answers 401 "unauthorized client detected".
/// The gate wants a `claude-cli/` version followed by `external`; which
/// version it is, it leaves to us.
const claudeCodeUserAgent = 'claude-cli/2.0.1 (external, cli)';

/// BaoCode's own user agent, for magpie: there Claude Code's is answered
/// as Claude Code's model discovery, by ids made to pass its filter
/// (`anthropic/magpie-<number>`, [Magpie.alias]); its key names the app.
const baoCodeUserAgent = 'BaoCode/$appVersionString';

/// The headers [provider] is asked with, [key] in them.
Map<String, String> upstreamHeaders(ModelProvider provider, String? key) => {
  'user-agent': provider.followsMagpie ? baoCodeUserAgent : claudeCodeUserAgent,
  if (provider.protocol == ProviderProtocol.anthropic)
    'anthropic-version': '2023-06-01',
  if (key != null && key.isNotEmpty)
    if (provider.protocol == ProviderProtocol.gemini)
      'x-goog-api-key': key
    else if (sendsApiKeyHeader(provider))
      'x-api-key': key
    else
      'authorization': 'Bearer $key',
};

/// The custom headers [provider] is asked with ([ModelProvider.headers]),
/// their `{{…}}` variables standing for [request]'s values, [session]
/// (Claude Code's session id) and [model] (the upstream model): a name
/// that may not be set left out ([sanitizeHeaders]), so a key never goes
/// from here and no auth header is overwritten, and only whitelisted
/// variables are replaced ([substituteVariables]).
///
/// OpenCode Go is told the conversation too ([openCodeSession]), unless
/// the user's own headers already name it.
Map<String, String> customUpstreamHeaders(
  ModelProvider provider, {
  String? session,
  String? model,
  Map<String, String> request = const {},
}) {
  final custom = {
    for (final MapEntry(:key, :value) in sanitizeHeaders(
      provider.headers,
      provider.protocol,
    ).entries)
      key: substituteVariables(value, request, session: session, model: model),
  };
  if (isOpenCodeGo(provider) &&
      !custom.keys.any((name) => name.toLowerCase() == openCodeSessionHeader)) {
    custom[openCodeSessionHeader] = openCodeSession(session);
  }
  return custom;
}

/// OpenCode's session header: one stable id a conversation. Go refuses a
/// request without it; the rest of its gateway, told a session (this or
/// another: [openCodeUntold]), sends the request to a backend that refuses
/// the cache's marks (`cache_control`), and caches the prompt well enough
/// without.
const openCodeSessionHeader = 'x-opencode-session';

/// The headers that name a session, Claude Code's among them: not passed
/// on to OpenCode (Go is told its own by [customUpstreamHeaders]).
const openCodeUntold = {
  'x-claude-code-session-id',
  'x-session-id',
  'x-session-affinity',
  openCodeSessionHeader,
};

/// Whether [provider] is OpenCode Go (`opencode.ai/zen/go`).
bool isOpenCodeGo(ModelProvider provider) =>
    isOpenCode(provider) &&
    (Uri.tryParse(provider.baseUrl)?.pathSegments.contains('go') ?? false);

/// Whether [provider] is OpenCode's gateway (`opencode.ai/zen`,
/// `opencode.ai/inference`, with Go's under them).
bool isOpenCode(ModelProvider provider) {
  final host = provider.host.toLowerCase();
  return host == 'opencode.ai' || host.endsWith('.opencode.ai');
}

/// The [openCodeSessionHeader] of Claude Code's [session]: `ses_` and a
/// hash of it, the same for every request of the conversation (the
/// upstream is not told the id itself). A request of none (a model list,
/// an image) gets one of its own.
String openCodeSession(String? session) {
  if (session == null || session.isEmpty) {
    final random = Random.secure();
    final bytes = [for (var i = 0; i < 16; i++) random.nextInt(256)];
    return 'ses_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }
  final digest = sha256.convert(utf8.encode('baocode:opencode:$session'));
  return 'ses_${'$digest'.substring(0, 32)}';
}

/// The models in a `/v1/models` answer: OpenAI's `data` (or a bare list),
/// Anthropic's `data` with `display_name`; a context window where the
/// upstream says (OpenRouter's `context_length`, and others'). magpie's
/// gateway says more: a name with its provider's (`magpie_label`), the
/// efforts (`reasoning_levels`), whether it reads images and what it
/// makes (`modalities`, `kind`).
List<RemoteModel> parseModelList(Object? json) {
  final list = switch (json) {
    {'data': final List data} => data,
    {'models': final List models} => models,
    final List list => list,
    _ => const [],
  };
  final models = <RemoteModel>[];
  final seen = <String>{};
  for (final item in list) {
    if (item is! Map) continue;
    // Gemini's `/models` lists embedding and other non-chat models beside
    // `generateContent` ones: keep only those that answer it when the list
    // declares methods.
    if (item['supportedGenerationMethods'] case final List methods
        when methods.isNotEmpty && !methods.contains('generateContent')) {
      continue;
    }
    final rawId = item['id'];
    final id = switch (rawId ?? item['name']) {
      final String id when id.trim().isNotEmpty =>
        rawId == null && id.trim().startsWith('models/')
            ? id.trim().substring('models/'.length)
            : id.trim(),
      _ => null,
    };
    if (id == null || id.isEmpty || !seen.add(id)) continue;
    final label = switch (item['magpie_label'] ??
        item['display_name'] ??
        item['displayName']) {
      final String label when label.trim().isNotEmpty && label != id =>
        label.trim(),
      _ => null,
    };
    int? window;
    for (final key in const [
      'context_window',
      'context_length',
      'max_input_tokens',
      'max_context_length',
      'max_model_len',
      'inputTokenLimit',
    ]) {
      if (item[key] case final num tokens when tokens > 0) {
        window = tokens.toInt();
        break;
      }
    }
    if (window == null) {
      if (item['top_provider'] case {'context_length': final num tokens}
          when tokens > 0) {
        window = tokens.toInt();
      }
    }
    models.add(
      RemoteModel(
        id,
        label: label,
        contextWindow: window,
        efforts: switch (item['reasoning_levels']) {
          final List levels when levels.isNotEmpty => [
            for (final level in levels)
              if (level is String && level.trim().isNotEmpty) level.trim(),
          ],
          _ => null,
        },
        images: switch (item['modalities']) {
          {'input': final List inputs} => inputs.any(
            (input) => input is String && input.startsWith('image'),
          ),
          _ => null,
        },
        kind: _kindOf(item),
        fast: _hasPriorityTier(item['service_tiers']),
      ),
    );
  }
  return models;
}

/// Whether `service_tiers` advertises the `priority` tier (Magpie's Fast).
bool _hasPriorityTier(Object? raw) {
  if (raw is! List) return false;
  for (final entry in raw) {
    final id = switch (entry) {
      final String value => value,
      {'id': final String value} => value,
      _ => null,
    };
    if (id?.trim().toLowerCase() == 'priority') return true;
  }
  return false;
}

/// What a listed model is for, where its entry says: magpie's `kind`, what
/// it answers with (OpenRouter's `architecture.output_modalities`, others'
/// `output_modalities`, magpie's `modalities.output`), or its type
/// (SiliconFlow's `image`, `text-to-image`). Null when it does not say.
ModelKind? _kindOf(Map item) {
  if (item['kind'] == 'image') return ModelKind.image;
  final outputs = switch (item['architecture']) {
    {'output_modalities': final List outputs} => outputs,
    _ => switch ((item['output_modalities'], item['modalities'])) {
      (final List outputs, _) => outputs,
      (_, {'output': final List outputs}) => outputs,
      _ => null,
    },
  };
  if (outputs != null) {
    if (!outputs.contains('image')) return ModelKind.chat;
    return outputs.contains('text') ? ModelKind.imageChat : ModelKind.image;
  }
  for (final key in const ['type', 'sub_type', 'model_type', 'task']) {
    if (item[key] case final String type) {
      final lower = type.toLowerCase();
      if (lower == 'image' ||
          lower.contains('text-to-image') ||
          lower.contains('image-generation') ||
          lower.contains('text2image')) {
        return ModelKind.image;
      }
    }
  }
  return null;
}

/// [provider]'s models with [listed] merged in: new ones added, off
/// unless in [enable]; known ones kept as the user set them (on if in
/// [enable]); those no longer listed marked [ProviderModel.missing] (kept;
/// added by hand, left alone).
///
/// With [follow] (an upstream that follows an app, magpie), known ones take
/// what the list says of them, its names, window, efforts and kind over
/// what was there: whether they are on stays the user's.
List<ProviderModel> mergeModelList(
  List<ProviderModel> models,
  List<RemoteModel> listed, {
  Set<String> enable = const {},
  bool follow = false,
}) {
  final byId = {for (final model in listed) model.id: model};
  final merged = <ProviderModel>[
    for (final model in models)
      if (byId[model.id] case final remote? when follow)
        model.copyWith(
          missing: false,
          label: () => remote.label,
          contextWindow: () => remote.contextWindow,
          efforts: () => remote.efforts,
          images: remote.images ?? true,
          fast: remote.fast,
          kind: () => _listedKind(remote),
          enabled: enable.contains(model.id) ? true : null,
        )
      else if (byId[model.id] case final remote?)
        model.copyWith(
          missing: false,
          contextWindow: model.contextWindow == null
              ? () => remote.contextWindow
              : null,
          label: (model.label ?? '').isEmpty ? () => remote.label : null,
          efforts: model.efforts == null && remote.efforts != null
              ? () => remote.efforts
              : null,
          kind: model.kindSet == null && _listedKind(remote) != null
              ? () => _listedKind(remote)
              : null,
          enabled: enable.contains(model.id) ? true : null,
        )
      else if (model.custom)
        model
      else
        model.copyWith(missing: true),
  ];
  final known = {for (final model in models) model.id};
  for (final remote in listed) {
    if (known.contains(remote.id)) continue;
    merged.add(
      ProviderModel(
        id: remote.id,
        label: remote.label,
        contextWindow: remote.contextWindow,
        efforts: remote.efforts,
        images: remote.images ?? true,
        fast: remote.fast,
        enabled: enable.contains(remote.id),
        kind: _listedKind(remote),
      ),
    );
  }
  return merged;
}

/// What [remote] is for as its upstream lists it, where that is not what
/// its name tells (kept then; else it goes by its name).
ModelKind? _listedKind(RemoteModel remote) => switch (remote.kind) {
  final kind? when kind != guessModelKind(remote.id) => kind,
  _ => null,
};

/// An Anthropic error, for what Claude Code shows of a failed request.
Map<String, Object?> anthropicError(int status, String message) => {
  'type': 'error',
  'error': {
    'type': switch (status) {
      400 || 413 || 422 => 'invalid_request_error',
      401 => 'authentication_error',
      403 => 'permission_error',
      404 => 'not_found_error',
      429 => 'rate_limit_error',
      529 || 503 => 'overloaded_error',
      _ => 'api_error',
    },
    'message': message,
  },
};

/// The message in an upstream's error body: OpenAI's and Anthropic's
/// `error.message`, else the body itself, cut short.
String upstreamErrorMessage(int status, String body) {
  final trimmed = body.trim();
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    decoded = null;
  }
  final message = switch (decoded) {
    [{'error': {'message': final String message}}, ...] => message,
    [{'error': final String message}, ...] => message,
    {'error': {'message': final String message}} => message,
    {'error': final String message} => message,
    {'message': final String message} => message,
    _ => null,
  };
  final text = message ?? trimmed;
  final short = text.length > 500 ? '${text.substring(0, 500)}…' : text;
  return short.isEmpty ? 'HTTP $status' : 'HTTP $status: $short';
}
