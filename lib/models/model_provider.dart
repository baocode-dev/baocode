/// An upstream models are served from, as Settings → Models keeps it in
/// settings.json (`models.providers`): where it is, how it is spoken to,
/// its models, and which of them Claude Code uses for what. Its key is in
/// the system's keychain ([SecretStore]), under [ModelProvider.keyRef].
library;

import '../icons/project_icon.dart';
import '../network/proxy_settings.dart';
import 'magpie.dart';

/// How an upstream is spoken to.
enum ProviderProtocol {
  /// Anthropic's Messages API: Claude Code talks to it itself.
  anthropic('anthropic'),

  /// OpenAI's Chat Completions: through the local proxy, translated.
  openaiChat('openai-chat'),

  /// OpenAI's Responses API: through the local proxy, translated.
  openaiResponses('openai-responses'),

  /// Google's Gemini API (`generateContent`), or a compatible upstream:
  /// through the local proxy, translated.
  gemini('gemini'),

  /// ChatGPT's Codex backend, signed in with ChatGPT accounts (OAuth), not
  /// a key: through the local proxy, as Responses.
  codex('codex'),

  /// Google's Antigravity, signed in with Google accounts (OAuth), not a
  /// key: through the local proxy, as Gemini's Code Assist; on BaoCode's
  /// own core only.
  antigravity('antigravity');

  const ProviderProtocol(this.id);

  /// As settings.json has it.
  final String id;

  /// Legacy persisted protocol ids for the retired Antigravity CLI provider
  /// (now migrated to the bundled `antigravity` agent plugin).
  static const legacyAgyIds = {'antigravity-cli', 'agy'};

  /// Spoken to through the proxy ([ModelProxy]).
  bool get proxied => this != anthropic;

  /// Signed in to with accounts ([ModelProvider.accounts]), not a key and
  /// a base URL.
  bool get usesAccounts => this == codex || this == antigravity;

  /// Whether an upstream may be switched to it: Antigravity no longer, as
  /// Google's terms forbid it outside its own tools; those that speak it
  /// already keep it.
  bool get selectable => this != antigravity;

  /// Those a model may be spoken to at instead of its upstream's
  /// ([ProviderModel.protocol]): at the same base URL and key, so not
  /// Codex's, signed in to.
  static const forModels = [anthropic, openaiChat, openaiResponses, gemini];

  static ProviderProtocol parse(Object? id) =>
      values.where((value) => value.id == id).firstOrNull ?? anthropic;
}

/// How the key goes to an Anthropic-compatible upstream.
enum ProviderAuth {
  /// `x-api-key` for Anthropic's own API, else a bearer token: what
  /// compatible upstreams document.
  auto('auto'),

  /// `Authorization: Bearer` (Claude Code's `ANTHROPIC_AUTH_TOKEN`).
  bearer('bearer'),

  /// `x-api-key` (Claude Code's `ANTHROPIC_API_KEY`).
  apiKey('x-api-key');

  const ProviderAuth(this.id);

  final String id;

  static ProviderAuth parse(Object? id) =>
      values.where((value) => value.id == id).firstOrNull ?? auto;
}

/// What a model of an upstream is for.
enum ModelKind {
  /// A conversation: offered in the picker.
  chat('chat'),

  /// Pictures, asked of the Images API (`/images/generations`): the
  /// agents' `generate_image`.
  image('image'),

  /// Pictures, asked in a conversation (Chat Completions with
  /// `modalities`, as OpenRouter's Gemini image models): the agents'
  /// `generate_image`, not the picker.
  imageChat('image-chat');

  const ModelKind(this.id);

  /// As settings.json has it.
  final String id;

  /// Whether it makes pictures, not conversations.
  bool get generatesImages => this != chat;

  static ModelKind? parse(Object? id) =>
      values.where((value) => value.id == id).firstOrNull;
}

/// What a model of [id] is for, as its name tells: an image model's of
/// the known families; else a conversation's.
ModelKind guessModelKind(String id) =>
    // Asked for every model listed, as often as the list is: the few ids
    // there are, each told once.
    _guessedKinds[id] ??= _guessModelKind(id);

final _guessedKinds = <String, ModelKind>{};

ModelKind _guessModelKind(String id) {
  final name = id.toLowerCase().split('/').last;
  final words = name.split(RegExp(r'[-_.:\s]+'));
  // Not a video model's (`grok-imagine-video`): those are not made here.
  if (words.contains('video')) return ModelKind.chat;
  final image = words.any(_imageWords.contains);
  // Gemini's image models (Nano Banana, however a relay spells it) answer
  // in a conversation.
  if (name.contains('banana') || (name.startsWith('gemini') && image)) {
    return ModelKind.imageChat;
  }
  if (image || _imageModel.hasMatch(name)) return ModelKind.image;
  return ModelKind.chat;
}

/// The words of a name that say it makes pictures (`gpt-image-2`,
/// `grok-imagine-image`, `qwen-image-edit`).
const _imageWords = {'image', 'images', 'imagine', 'img'};

/// The image models of OpenAI (GPT Image, DALL·E), Google (Imagen),
/// ByteDance (Seedream), Zhipu (CogView), Alibaba (Wanx, Qwen-Image),
/// Black Forest Labs (FLUX), Stability, Kwai (Kolors), Tencent (Hunyuan),
/// Ideogram, Recraft and Midjourney's relays.
final _imageModel = RegExp(
  r'^(?:gpt-image|chatgpt-image|dall-e|imagen-|seedream|doubao-seedream|'
  r'cogview|wanx|wan2\.\d+-t2i|wan\d*-?t2i|qwen-image|flux|stable-diffusion|'
  r'sdxl|sd3|kolors|hunyuan-image|hunyuanimage|ideogram|recraft|midjourney|mj_)',
);

/// How models are listed: alphabetically, case aside.
int compareModelNames(String a, String b) {
  final byName = a.toLowerCase().compareTo(b.toLowerCase());
  return byName != 0 ? byName : a.compareTo(b);
}

/// One model of an upstream.
class ProviderModel {
  const ProviderModel({
    required this.id,
    this.label,
    this.contextWindow,
    this.efforts,
    this.contexts,
    this.images = true,
    this.fast = false,
    this.enabled = true,
    this.custom = false,
    this.missing = false,
    this._kind,
    this.protocol,
    this.endpointUrl,
  });

  /// The efforts offered unless the model has its own: `none` turns its
  /// reasoning off.
  static const defaultEfforts = [
    'none',
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
  ];

  /// The effort a session starts with, when the model offers it.
  static const defaultEffort = 'medium';

  /// The contexts offered unless the model has its own.
  static const defaultContexts = [
    200000,
    256000,
    300000,
    400000,
    500000,
    800000,
    1000000,
  ];

  /// The context a session fills before compacting, unless the model
  /// says ([contextWindow]).
  static const defaultContext = 200000;

  /// As the upstream names it.
  final String id;

  /// As the picker shows it; [id] when unset.
  final String? label;

  /// The context a session fills before compacting, unless another is
  /// picked; [defaultContext] when null.
  final int? contextWindow;

  /// The efforts offered in the picker; [defaultEfforts] when null.
  final List<String>? efforts;

  /// The contexts offered in the picker; [defaultContexts] when null.
  final List<int>? contexts;

  /// Whether it takes images.
  final bool images;

  /// Whether the upstream advertises the `priority` service tier (Fast).
  final bool fast;

  /// Offered in the picker.
  final bool enabled;

  /// Added by hand, not listed by the upstream.
  final bool custom;

  /// Listed once, but no longer by the upstream: kept, and marked.
  final bool missing;

  /// What it is for, as set (by the user, or as the upstream listed it);
  /// null to go by its name ([guessModelKind]).
  final ModelKind? _kind;

  /// What it is for: as set, else as its name tells.
  ModelKind get kind => _kind ?? guessModelKind(id);

  /// What it is for, as set; null when it goes by its name.
  ModelKind? get kindSet => _kind;

  /// The endpoint it is spoken to at, one of [ProviderProtocol.forModels]
  /// (a relay's Claude at its Messages API, its GPT at Responses); null
  /// for its upstream's ([ModelProvider.protocolOf]).
  final ProviderProtocol? protocol;

  /// Where it is spoken to, in full, whatever its [protocol]: that says
  /// how a request is made, this only where it goes. Null for its
  /// upstream's ([ModelProvider.endpointOf]).
  final String? endpointUrl;

  String get displayName => switch (label?.trim()) {
    final label? when label.isNotEmpty => label,
    _ => id,
  };

  /// The efforts offered in the picker.
  List<String> get effortLevels => efforts ?? defaultEfforts;

  /// The effort picked unless another is: [defaultEffort] if offered,
  /// else the first; null with none offered.
  String? get initialEffort {
    final levels = effortLevels;
    return levels.contains(defaultEffort) ? defaultEffort : levels.firstOrNull;
  }

  /// The context picked unless another is: [contextWindow], else
  /// [defaultContext] if offered, else the first offered.
  int get initialContext {
    if (contextWindow case final tokens?) return tokens;
    final offered = contexts ?? defaultContexts;
    return offered.contains(defaultContext)
        ? defaultContext
        : offered.firstOrNull ?? defaultContext;
  }

  /// The contexts offered in the picker, smallest first: [initialContext]
  /// among them, in place of one shown as the same (a 1,048,576 window
  /// and the 1M offered would both be `1M`).
  List<int> get contextOptions {
    final initial = initialContext;
    final shown = formatTokens(initial);
    final offered = {
      for (final tokens in contexts ?? defaultContexts)
        if (formatTokens(tokens) != shown) tokens,
      initial,
    }.toList()..sort();
    return offered;
  }

  ProviderModel copyWith({
    String? id,
    String? Function()? label,
    int? Function()? contextWindow,
    List<String>? Function()? efforts,
    List<int>? Function()? contexts,
    bool? images,
    bool? fast,
    bool? enabled,
    bool? custom,
    bool? missing,
    ModelKind? Function()? kind,
    ProviderProtocol? Function()? protocol,
    String? Function()? endpointUrl,
  }) => ProviderModel(
    id: id ?? this.id,
    label: label == null ? this.label : label(),
    contextWindow: contextWindow == null ? this.contextWindow : contextWindow(),
    efforts: efforts == null ? this.efforts : efforts(),
    contexts: contexts == null ? this.contexts : contexts(),
    images: images ?? this.images,
    fast: fast ?? this.fast,
    enabled: enabled ?? this.enabled,
    custom: custom ?? this.custom,
    missing: missing ?? this.missing,
    kind: kind == null ? _kind : kind(),
    protocol: protocol == null ? this.protocol : protocol(),
    endpointUrl: endpointUrl == null
        ? this.endpointUrl
        : ModelProvider._url(endpointUrl()),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    if (label case final label? when label.trim().isNotEmpty) 'label': label,
    'contextWindow': ?contextWindow,
    'efforts': ?efforts,
    'contexts': ?contexts,
    if (!images) 'images': false,
    if (fast) 'fast': true,
    if (!enabled) 'enabled': false,
    if (custom) 'custom': true,
    if (missing) 'missing': true,
    'kind': ?_kind?.id,
    'protocol': ?protocol?.id,
    'endpointUrl': ?endpointUrl,
  };

  static ProviderModel? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || id.trim().isEmpty) return null;
    return ProviderModel(
      id: id.trim(),
      label: json['label'] is String ? json['label'] as String : null,
      contextWindow: switch (json['contextWindow']) {
        final int tokens when tokens > 0 => tokens,
        _ => null,
      },
      efforts: switch (json['efforts']) {
        final List list => [
          for (final level in list)
            if (level is String && level.trim().isNotEmpty) level.trim(),
        ],
        _ => null,
      },
      contexts: switch (json['contexts']) {
        final List list => [
          for (final tokens in list)
            if (tokens is int && tokens > 0) tokens,
        ],
        _ => null,
      },
      images: json['images'] != false,
      fast: json['fast'] == true,
      enabled: json['enabled'] != false,
      custom: json['custom'] == true,
      missing: json['missing'] == true,
      kind: ModelKind.parse(json['kind']),
      protocol: ProviderProtocol.forModels
          .where((protocol) => protocol.id == json['protocol'])
          .firstOrNull,
      endpointUrl: ModelProvider._url(json['endpointUrl']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderModel &&
      other.id == id &&
      other.label == label &&
      other.contextWindow == contextWindow &&
      _sameList(other.efforts, efforts) &&
      _sameList(other.contexts, contexts) &&
      other.images == images &&
      other.fast == fast &&
      other.enabled == enabled &&
      other.custom == custom &&
      other.missing == missing &&
      other._kind == _kind &&
      other.protocol == protocol &&
      other.endpointUrl == endpointUrl;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    contextWindow,
    efforts == null ? null : Object.hashAll(efforts!),
    contexts == null ? null : Object.hashAll(contexts!),
    images,
    fast,
    enabled,
    custom,
    missing,
    _kind,
    protocol,
    endpointUrl,
  );

  static bool _sameList<T>(List<T>? a, List<T>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// An effort as the picker shows it: `X-High`, `Disable` for `none`.
String effortLabel(String level) => switch (level) {
  'none' => 'Disable',
  'xhigh' => 'X-High',
  '' => level,
  _ => level[0].toUpperCase() + level.substring(1),
};

/// Which models Claude Code uses for what, by model id: unset, the model
/// picked stands in. Each but [main] may be another upstream's model, as
/// a [modelRef] (`@<id>/<model>`), which the proxy sends there.
class ProviderRoles {
  const ProviderRoles({
    this.main,
    this.opus,
    this.sonnet,
    this.haiku,
    this.subagent,
  });

  /// Used when the model picked of the upstream is gone (removed since):
  /// a session's, or new sessions' default. Always the upstream's own: it
  /// stands in for its model, on it.
  final String? main;

  /// `ANTHROPIC_DEFAULT_OPUS_MODEL`: what "opus" means (e.g. in Plan).
  final String? opus;

  /// `ANTHROPIC_DEFAULT_SONNET_MODEL`.
  final String? sonnet;

  /// `ANTHROPIC_DEFAULT_HAIKU_MODEL`: Claude Code's background work, and
  /// the app's (agents' titles).
  final String? haiku;

  /// `CLAUDE_CODE_SUBAGENT_MODEL`.
  final String? subagent;

  static const _keys = ['main', 'opus', 'sonnet', 'haiku', 'subagent'];

  /// Every role, as settings.json names it.
  static const keys = _keys;

  /// The roles that may pick another upstream's model.
  static const crossUpstream = ['opus', 'sonnet', 'haiku', 'subagent'];

  /// The other upstreams (not [own]) its roles pick models of.
  Set<String> upstreamsBesides(String own) => {
    for (final key in crossUpstream)
      if (parseModelRef(this[key]) case (:final provider, model: _)
          when provider != own)
        provider,
  };

  /// Without the roles that pick a model of [provider] (of its [models]
  /// only, when given) as a [modelRef]: it, or they, gone.
  ProviderRoles without(String provider, [Set<String>? models]) {
    var roles = this;
    for (final key in _keys) {
      if (parseModelRef(this[key]) case (provider: final id, :final model)
          when id == provider && (models == null || models.contains(model))) {
        roles = roles.copyWith(key, null);
      }
    }
    return roles;
  }

  String? operator [](String role) => switch (role) {
    'main' => main,
    'opus' => opus,
    'sonnet' => sonnet,
    'haiku' => haiku,
    'subagent' => subagent,
    _ => null,
  };

  /// With [role] set to [model] (null unsets it).
  ProviderRoles copyWith(String role, String? model) {
    final values = {for (final key in _keys) key: this[key]};
    values[role] = model;
    return ProviderRoles(
      main: values['main'],
      opus: values['opus'],
      sonnet: values['sonnet'],
      haiku: values['haiku'],
      subagent: values['subagent'],
    );
  }

  Map<String, Object?> toJson() => {
    for (final key in _keys)
      if (this[key] case final model? when model.isNotEmpty) key: model,
  };

  static ProviderRoles fromJson(Object? json) {
    String? read(String key) => switch (json is Map ? json[key] : null) {
      final String model when model.trim().isNotEmpty => model.trim(),
      _ => null,
    };
    return ProviderRoles(
      main: read('main'),
      opus: read('opus'),
      sonnet: read('sonnet'),
      haiku: read('haiku'),
      subagent: read('subagent'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderRoles && _keys.every((key) => other[key] == this[key]);

  @override
  int get hashCode => Object.hashAll(_keys.map((key) => this[key]));
}

/// An account an upstream is signed in to with ([ProviderProtocol.codex],
/// [ProviderProtocol.antigravity]):
/// what is shown of it, kept in settings.json; its refresh token in the
/// keychain, under [ModelProvider.accountRefFor].
class ProviderAccount {
  const ProviderAccount({
    required this.id,
    this.email,
    this.plan,
    this.accountId,
    this.enabled = true,
  });

  /// Its own, from who signed in to which workspace.
  final String id;
  final String? email;

  /// The plan it had as it signed in (`plus`, `pro`, `team`…).
  final String? plan;

  /// The ChatGPT workspace its requests are made in; Antigravity's, the
  /// Google Cloud project.
  final String? accountId;

  /// Taken in turn with the others; off, left out.
  final bool enabled;

  String get displayName => switch (email?.trim()) {
    final email? when email.isNotEmpty => email,
    _ => id,
  };

  /// [displayName] masked for user-facing attribution (e.g.
  /// `alice.smith@gmail.com` → `al***th@gmail.com`).
  String get maskedDisplayName => maskSubscriptionAccount(displayName);

  ProviderAccount copyWith({
    String? email,
    String? plan,
    String? accountId,
    bool? enabled,
  }) => ProviderAccount(
    id: id,
    email: email ?? this.email,
    plan: plan ?? this.plan,
    accountId: accountId ?? this.accountId,
    enabled: enabled ?? this.enabled,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'email': ?email,
    'plan': ?plan,
    'accountId': ?accountId,
    if (!enabled) 'enabled': false,
  };

  static ProviderAccount? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || id.trim().isEmpty) return null;
    String? read(String key) => switch (json[key]) {
      final String value when value.trim().isNotEmpty => value.trim(),
      _ => null,
    };
    return ProviderAccount(
      id: id.trim(),
      email: read('email'),
      plan: read('plan'),
      accountId: read('accountId'),
      enabled: json['enabled'] != false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderAccount &&
      other.id == id &&
      other.email == email &&
      other.plan == plan &&
      other.accountId == accountId &&
      other.enabled == enabled;

  @override
  int get hashCode => Object.hash(id, email, plan, accountId, enabled);
}

/// How an upstream's requests are routed through a network proxy.
enum ProviderProxyMode {
  /// Follow Settings → Network (`http.proxyMode` / `http.proxy`).
  global('global'),

  /// Connect directly, bypassing any global or environment proxy.
  direct('direct'),

  /// Route this upstream through a dedicated HTTP proxy URL.
  manual('manual');

  const ProviderProxyMode(this.id);

  final String id;
}

/// Which of an upstream's accounts a request goes to.
enum AccountBalance {
  /// A conversation to the next account each, kept on it after (its cache
  /// is there).
  roundRobin('round-robin'),

  /// The first account until it reaches its limit, then the next.
  fillFirst('fill-first'),

  /// A conversation to the account with the most of its quota left, kept
  /// on it after.
  mostRemaining('most-remaining');

  const AccountBalance(this.id);

  final String id;

  static AccountBalance parse(Object? id) =>
      values.where((value) => value.id == id).firstOrNull ?? roundRobin;
}

/// An upstream of models.
class ModelProvider {
  const ModelProvider({
    required this.id,
    required this.name,
    this.protocol = ProviderProtocol.anthropic,
    this.baseUrl = '',
    this.modelsUrl,
    this.endpointUrl,
    this.proxy,
    this.auth = ProviderAuth.auto,
    this.enabled = true,
    this.models = const [],
    this.modelsOrdered = false,
    this.roles = const ProviderRoles(),
    this.disableNonessentialTraffic = false,
    this.preserveThinking = false,
    this.promptCacheKey = true,
    this.env = const {},
    this.headers = const {},
    this.accounts = const [],
    this.balance = AccountBalance.roundRobin,
    this.autoResetCredits = false,
    this.resetCreditsFiveHours = false,
    this.useCreditsAfterFiveHours = false,
    this.icon,
    this.follows,
  });

  /// Its own, made once; models are picked as `@<id>/<model>`.
  final String id;
  final String name;
  final ProviderProtocol protocol;
  final String baseUrl;

  /// Where its models are listed, in full, when not where [baseUrl] says
  /// ([UpstreamUrls.models]): an upstream not laid out as its protocol's
  /// API is.
  final String? modelsUrl;

  /// Value of [proxy] that forces direct connections, bypassing any global
  /// or environment proxy.
  static const directProxy = 'direct';

  /// Where a conversation goes, in full (`…/chat/completions`,
  /// `…/responses`, `…/v1/messages`), when not where [baseUrl] says. Its
  /// own protocol's only: a model of another goes by [baseUrl], unless it
  /// has an address of its own ([endpointOf]). One of Anthropic's goes
  /// through the proxy, which alone can send Claude Code's requests there
  /// ([throughProxy]).
  final String? endpointUrl;

  /// Optional per-upstream proxy override: `null` follows Settings → Network,
  /// [directProxy] connects directly, and an HTTP proxy URL
  /// (`http://[user:pass@]host[:port]` or `host:port`) routes this upstream
  /// through that proxy instead.
  final String? proxy;

  final ProviderAuth auth;

  /// Offered in the picker.
  final bool enabled;
  final List<ProviderModel> models;

  /// Whether the user has put [models] in an order of their own (dragged
  /// in Settings → Models): listed so, not by name ([sortedModels]).
  final bool modelsOrdered;
  final ProviderRoles roles;

  /// `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`: no telemetry, update
  /// checks or usage requests, which an upstream other than Anthropic's
  /// does not answer.
  final bool disableNonessentialTraffic;

  /// Chat Completions: replays the model's reasoning (`reasoning_content`)
  /// even unsigned, as DeepSeek and others want it back.
  final bool preserveThinking;

  /// Through the proxy: a `prompt_cache_key` of the conversation's own, so
  /// that an upstream (or a relay before several) sends its requests where
  /// the earlier ones are cached. Off for one that refuses the field.
  final bool promptCacheKey;

  /// More environment for Claude Code, after what is set from the above.
  final Map<String, String> env;

  /// Request headers of the user's own, sent on every request to it
  /// (`x-session-id`: `{{CLAUDE_SESSION_ID}}`). Values may stand a
  /// whitelisted variable in `{{…}}` ([substituteVariables]); an unknown
  /// name stands as written. One of the auth headers is refused: a key
  /// does not go from here, and none of theirs is overwritten
  /// ([sanitizeHeaders]).
  final Map<String, String> headers;

  /// The accounts it is signed in to, when it [ProviderProtocol.usesAccounts].
  final List<ProviderAccount> accounts;

  /// Which of [accounts] a request goes to.
  final AccountBalance balance;

  /// Codex: an account whose quota is used up for longer than five hours
  /// (or for five, with [resetCreditsFiveHours]) uses up a reset credit
  /// of its own, if it has one, and goes on.
  final bool autoResetCredits;
  final bool resetCreditsFiveHours;

  /// Codex: when the five-hour window is full but the backend still allows
  /// requests and the account has usable extra credits, keep it eligible
  /// locally instead of excluding it until reset.
  final bool useCreditsAfterFiveHours;

  /// What the picker heads its models with, picked in the icon picker
  /// (the site's icon among its choices); its maker's logo, as its base URL
  /// says, when null ([ModelBrand.ofProvider]).
  final ProjectIcon? icon;

  /// The app it follows, whose models and address it takes as that app
  /// has them (`magpie`, its local gateway); null for one set up here.
  final String? follows;

  /// Whether it follows magpie's gateway (lib/models/magpie.dart).
  bool get followsMagpie => follows == 'magpie';

  /// Where its key is kept in the keychain.
  String get keyRef => keyRefFor(id);

  static String keyRefFor(String id) => 'provider.$id';

  /// Where account [accountId]'s refresh token is kept in the keychain.
  static String accountRefFor(String id, String accountId) =>
      'provider.$id.$accountId';

  /// The host its base URL names (else its endpoint's, or its models'),
  /// for the list; ChatGPT's for Codex, Antigravity's for it.
  String get host => protocol == ProviderProtocol.codex
      ? 'chatgpt.com'
      : protocol == ProviderProtocol.antigravity
      ? 'antigravity.google'
      : [baseUrl, ?endpointUrl, ?modelsUrl]
                .map((url) => Uri.tryParse(url.trim())?.host ?? '')
                .where((host) => host.isNotEmpty)
                .firstOrNull ??
            '';

  /// Whether it has what it is reached with: a base URL, or an account.
  bool get connected =>
      protocol.usesAccounts ? accounts.isNotEmpty : host.isNotEmpty;

  ProviderAccount? account(String id) =>
      accounts.where((account) => account.id == id).firstOrNull;

  /// [models] as they are listed: in the user's order ([modelsOrdered]),
  /// else by name ([compareModelNames]).
  List<ProviderModel> get sortedModels => _sorted[this] ??= List.unmodifiable(
    modelsOrdered
        ? models
        : ([...models]..sort((a, b) {
            final byName = compareModelNames(a.displayName, b.displayName);
            return byName != 0 ? byName : a.id.compareTo(b.id);
          })),
  );

  /// The conversation models offered in the picker.
  List<ProviderModel> get enabledModels =>
      _enabled[this] ??= List.unmodifiable([
        for (final model in sortedModels)
          if (model.enabled && !model.kind.generatesImages) model,
      ]);

  /// The image models turned on: the agents' `generate_image`'s.
  List<ProviderModel> get imageModels => [
    for (final model in sortedModels)
      if (model.enabled && model.kind.generatesImages) model,
  ];

  /// [model]'s name in a list of this upstream's: its [ProviderModel.
  /// displayName], unless another of [enabledModels] goes by the same,
  /// then with what tells their ids apart: `GPT-6.1 Terra (congee)` and
  /// `GPT-6.1 Terra (github-copilot)` for `congee/gpt-6.1-terra` and
  /// `github-copilot/gpt-6.1-terra`.
  String labelOf(ProviderModel model) =>
      (_labels[this] ??= _distinctLabels(enabledModels))[model.id] ??
      model.displayName;

  static Map<String, String> _distinctLabels(List<ProviderModel> models) {
    final byName = <String, List<ProviderModel>>{};
    for (final model in models) {
      (byName[model.displayName] ??= []).add(model);
    }
    return {
      for (final MapEntry(key: name, value: same) in byName.entries)
        if (same.length > 1)
          for (final (model, tag) in _tags(same)) model.id: '$name ($tag)',
    };
  }

  /// What tells [same]'s ids apart: each id less the `/` parts all end
  /// with (a router's `vendor/model`s), else the whole id.
  static Iterable<(ProviderModel, String)> _tags(
    List<ProviderModel> same,
  ) sync* {
    final parts = [for (final model in same) model.id.split('/')];
    var shared = 0;
    while (parts.every((p) => p.length > shared + 1) &&
        parts.every(
          (p) =>
              p[p.length - 1 - shared] ==
              parts.first[parts.first.length - 1 - shared],
        )) {
      shared++;
    }
    for (final (i, model) in same.indexed) {
      final p = parts[i];
      yield (
        model,
        shared == 0 ? model.id : p.sublist(0, p.length - shared).join('/'),
      );
    }
  }

  // Each upstream's, worked out once: it does not change (another is made
  // for a change), and the model picker's choices read them for every
  // event of a conversation streaming.
  static final _sorted = Expando<List<ProviderModel>>();
  static final _enabled = Expando<List<ProviderModel>>();
  static final _labels = Expando<Map<String, String>>();
  static final _byId = Expando<Map<String, ProviderModel>>();
  static final _byAlias = Expando<Map<String, ProviderModel>>();

  /// Its model [id]; for magpie's, also one kept by its real id that a
  /// session or setting still names by its old alias ([Magpie.alias]).
  /// Looked up for every event of a conversation, of every one replayed:
  /// the aliases, hashed one by one, are worked out once.
  ProviderModel? model(String id) =>
      (_byId[this] ??= {
        for (final model in models.reversed) model.id: model,
      })[id] ??
      (followsMagpie && Magpie.isAlias(id)
          ? (_byAlias[this] ??= {
              for (final model in models.reversed)
                Magpie.alias(model.id): model,
            })[id]
          : null);

  /// How [model] is spoken to: at its own endpoint, if it has one, else
  /// as the upstream is. A ChatGPT (Codex) upstream's all go as it does.
  ProviderProtocol protocolOf(ProviderModel model) =>
      protocol.usesAccounts ? protocol : model.protocol ?? protocol;

  /// Whether [model] supports the session-level Fast switch: Responses and
  /// Codex always do; a Magpie Messages model does when Magpie advertises the
  /// `priority` service tier for it (#1541).
  bool supportsFast(ProviderModel model) => switch (protocolOf(model)) {
    ProviderProtocol.openaiResponses || ProviderProtocol.codex => true,
    ProviderProtocol.anthropic => followsMagpie && model.fast,
    _ => false,
  };

  /// Where [model] is spoken to in full, when not where [baseUrl] says:
  /// its own address, else the upstream's [endpointUrl] if it speaks the
  /// upstream's protocol. A ChatGPT (Codex) upstream's all go as it does.
  String? endpointOf(ProviderModel model) => protocol.usesAccounts
      ? null
      : model.endpointUrl ??
            (protocolOf(model) == protocol ? endpointUrl : null);

  /// It as a request for its model [modelId] goes to it: of that model's
  /// protocol ([protocolOf]), at its address ([endpointOf]), the rest as
  /// it is. As it is for a model it does not have.
  ModelProvider speakingFor(String modelId) => switch (model(modelId)) {
    final model?
        when protocolOf(model) != protocol ||
            endpointOf(model) != endpointUrl =>
      copyWith(
        protocol: protocolOf(model),
        endpointUrl: () => endpointOf(model),
      ),
    _ => this,
  };

  /// The protocols it is spoken to in: its own (a model added follows
  /// it), and its models' ([protocolOf]).
  Set<ProviderProtocol> get protocols => {
    protocol,
    for (final model in models) protocolOf(model),
  };

  /// Whether any of it is spoken to at Anthropic's API.
  bool get speaksAnthropic => protocols.contains(ProviderProtocol.anthropic);

  /// The other upstreams its roles pick models of (`@<id>/<model>`).
  Set<String> get otherUpstreams => roles.upstreamsBesides(id);

  /// Whether this upstream bypasses the global proxy completely.
  bool get isDirectProxy => proxy == directProxy;

  /// The parsed custom HTTP proxy server, or `null` when unset, direct, or
  /// invalid.
  ProxyServer? get proxyServer => switch (proxy) {
    final value? when value != directProxy => ProxyServer.parse(value),
    _ => null,
  };

  /// Selected proxy mode for this upstream.
  ProviderProxyMode get proxyMode => switch (proxy) {
    null => ProviderProxyMode.global,
    directProxy => ProviderProxyMode.direct,
    _ => ProviderProxyMode.manual,
  };

  /// The proxy route override for this upstream, or `null` when it follows
  /// Settings → Network (including when a hand-edited value is invalid).
  ProxyRoute? get proxyRouteOverride => switch (proxy) {
    directProxy => const ProxyRoute.direct(ProxySource.off),
    final value? => switch (ProxyServer.parse(value)) {
      final server? => ProxyRoute.manual(server),
      null => null,
    },
    null => null,
  };

  /// Cache key isolating pooled HTTP clients by effective proxy override;
  /// `null` shares the global proxy client pool.
  String? get proxyCacheKey => switch (proxy) {
    directProxy => directProxy,
    final value? => ProxyServer.parse(value)?.directive,
    null => null,
  };

  /// Effective [ProxyRoute] for this upstream, falling back to [global].
  ProxyRoute resolveProxy(ProxyRoute global) => proxyRouteOverride ?? global;

  /// Effective `HttpClient.findProxy` callback for this upstream.
  String Function(Uri url) proxyFinder(String Function(Uri url) global) =>
      proxyRouteOverride?.findProxy ?? global;

  /// Whether its sessions go through the local proxy ([ModelProxy]): it,
  /// or one of its models, is spoken to there, or its roles pick another
  /// upstream's models, which the proxy alone can send a request to.
  /// An address of Anthropic's API of its own ([endpointUrl], a model's
  /// [endpointOf]) or a per-upstream proxy override too, so Claude Code's
  /// own tools and shell keep the global proxy.
  bool get throughProxy =>
      protocols.any((protocol) => protocol.proxied) ||
      otherUpstreams.isNotEmpty ||
      proxyRouteOverride != null ||
      (protocol == ProviderProtocol.anthropic && endpointUrl != null) ||
      models.any(
        (model) =>
            protocolOf(model) == ProviderProtocol.anthropic &&
            (endpointOf(model) != null || (followsMagpie && model.fast)),
      );

  ModelProvider copyWith({
    String? name,
    ProviderProtocol? protocol,
    String? baseUrl,
    String? Function()? modelsUrl,
    String? Function()? endpointUrl,
    String? Function()? proxy,
    ProviderAuth? auth,
    bool? enabled,
    List<ProviderModel>? models,
    bool? modelsOrdered,
    ProviderRoles? roles,
    bool? disableNonessentialTraffic,
    bool? preserveThinking,
    bool? promptCacheKey,
    Map<String, String>? env,
    Map<String, String>? headers,
    List<ProviderAccount>? accounts,
    AccountBalance? balance,
    bool? autoResetCredits,
    bool? resetCreditsFiveHours,
    bool? useCreditsAfterFiveHours,
    ProjectIcon? Function()? icon,
  }) => ModelProvider(
    id: id,
    name: name ?? this.name,
    protocol: protocol ?? this.protocol,
    baseUrl: baseUrl ?? this.baseUrl,
    modelsUrl: modelsUrl == null ? this.modelsUrl : _url(modelsUrl()),
    endpointUrl: endpointUrl == null ? this.endpointUrl : _url(endpointUrl()),
    proxy: proxy == null ? this.proxy : _proxy(proxy()),
    auth: auth ?? this.auth,
    enabled: enabled ?? this.enabled,
    models: models ?? this.models,
    modelsOrdered: modelsOrdered ?? this.modelsOrdered,
    roles: roles ?? this.roles,
    disableNonessentialTraffic:
        disableNonessentialTraffic ?? this.disableNonessentialTraffic,
    preserveThinking: preserveThinking ?? this.preserveThinking,
    promptCacheKey: promptCacheKey ?? this.promptCacheKey,
    env: env ?? this.env,
    headers: headers ?? this.headers,
    accounts: accounts ?? this.accounts,
    balance: balance ?? this.balance,
    autoResetCredits: autoResetCredits ?? this.autoResetCredits,
    resetCreditsFiveHours: resetCreditsFiveHours ?? this.resetCreditsFiveHours,
    useCreditsAfterFiveHours:
        useCreditsAfterFiveHours ?? this.useCreditsAfterFiveHours,
    icon: icon == null ? this.icon : icon(),
    follows: follows,
  );

  /// With [account] in place of the one of its id, or added.
  ModelProvider withAccount(ProviderAccount account) {
    final index = accounts.indexWhere((a) => a.id == account.id);
    return copyWith(
      accounts: index < 0
          ? [...accounts, account]
          : [...accounts.take(index), account, ...accounts.skip(index + 1)],
    );
  }

  /// With [model] in place of the one of its id, or added.
  ModelProvider withModel(ProviderModel model) {
    final index = models.indexWhere((m) => m.id == model.id);
    return copyWith(
      models: index < 0
          ? [...models, model]
          : [...models.take(index), model, ...models.skip(index + 1)],
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'protocol': protocol.id,
    'baseUrl': baseUrl,
    'modelsUrl': ?modelsUrl,
    'endpointUrl': ?endpointUrl,
    'proxy': ?proxy,
    if (auth != ProviderAuth.auto) 'auth': auth.id,
    if (!enabled) 'enabled': false,
    'models': [for (final model in models) model.toJson()],
    if (modelsOrdered) 'modelsOrdered': true,
    if (roles.toJson() case final roles when roles.isNotEmpty) 'roles': roles,
    if (disableNonessentialTraffic) 'disableNonessentialTraffic': true,
    if (preserveThinking) 'preserveThinking': true,
    if (!promptCacheKey) 'promptCacheKey': false,
    if (env.isNotEmpty) 'env': env,
    if (headers.isNotEmpty) 'headers': headers,
    if (accounts.isNotEmpty)
      'accounts': [for (final account in accounts) account.toJson()],
    if (balance != AccountBalance.roundRobin) 'balance': balance.id,
    if (autoResetCredits) 'autoResetCredits': true,
    if (resetCreditsFiveHours) 'resetCreditsFiveHours': true,
    if (useCreditsAfterFiveHours) 'useCreditsAfterFiveHours': true,
    'icon': ?icon?.toJson(),
    'follows': ?follows,
  };

  static ModelProvider? fromJson(Object? json) {
    if (json is! Map) return null;
    if (ProviderProtocol.legacyAgyIds.contains(json['protocol'])) return null;
    final id = json['id'];
    if (id is! String || id.isEmpty || id.contains('/')) return null;
    return ModelProvider(
      id: id,
      name: switch (json['name']) {
        final String name when name.trim().isNotEmpty => name.trim(),
        _ => id,
      },
      protocol: ProviderProtocol.parse(json['protocol']),
      baseUrl: json['baseUrl'] is String ? json['baseUrl'] as String : '',
      modelsUrl: _url(json['modelsUrl']),
      endpointUrl: _url(json['endpointUrl']),
      proxy: _proxy(json['proxy']),
      auth: ProviderAuth.parse(json['auth']),
      enabled: json['enabled'] != false,
      models: [
        for (final model in json['models'] as List? ?? const [])
          ?ProviderModel.fromJson(model),
      ],
      modelsOrdered: json['modelsOrdered'] == true,
      roles: ProviderRoles.fromJson(json['roles']),
      disableNonessentialTraffic: json['disableNonessentialTraffic'] == true,
      preserveThinking: json['preserveThinking'] == true,
      promptCacheKey: json['promptCacheKey'] != false,
      env: {
        if (json['env'] case final Map env)
          for (final MapEntry(:key, :value) in env.entries)
            if (key is String && key.isNotEmpty && value != null) key: '$value',
      },
      headers: {
        if (json['headers'] case final Map headers)
          for (final MapEntry(:key, :value) in headers.entries)
            if (isHeaderName(key) && value != null) key: '$value',
      },
      accounts: [
        for (final account in json['accounts'] as List? ?? const [])
          ?ProviderAccount.fromJson(account),
      ],
      balance: AccountBalance.parse(json['balance']),
      autoResetCredits: json['autoResetCredits'] == true,
      resetCreditsFiveHours: json['resetCreditsFiveHours'] == true,
      useCreditsAfterFiveHours: json['useCreditsAfterFiveHours'] == true,
      icon: ProjectIcon.fromJson(json['icon']),
      follows: switch (json['follows']) {
        final String app when app.isNotEmpty => app,
        _ => null,
      },
    );
  }

  /// [value] as a [modelsUrl] or [endpointUrl]: trimmed, null for none.
  static String? _url(Object? value) => switch (value) {
    final String url when url.trim().isNotEmpty => url.trim(),
    _ => null,
  };

  /// [value] as a [proxy]: trimmed (canonical lowercase for [directProxy]),
  /// null for none.
  static String? _proxy(Object? value) => switch (value) {
    final String text when text.trim().isNotEmpty =>
      text.trim().toLowerCase() == directProxy ? directProxy : text.trim(),
    _ => null,
  };

  /// What a session started on it depends on, other than its model: a
  /// session goes on the one it started with until it restarts.
  String get launchFingerprint => [
    protocol.id,
    baseUrl.trim(),
    ?endpointUrl,
    ?proxy,
    auth.id,
    roles.toJson().toString(),
    // Not their order: a model dragged elsewhere starts nothing anew.
    ([
      for (final model in models) ...[
        if (model.protocol case final protocol?) '${model.id}=${protocol.id}',
        if (model.endpointUrl case final url?) '${model.id}@$url',
        if (followsMagpie &&
            protocolOf(model) == ProviderProtocol.anthropic &&
            model.fast)
          '${model.id};fast',
      ],
    ]..sort()).join(','),
    disableNonessentialTraffic,
    preserveThinking,
    env.toString(),
    headers.toString(),
  ].join('|');
}

/// The built-in provider: Claude Code as the user set it up, nothing
/// injected.
const builtinProviderId = 'claude-code';

/// How a model of [providerId] is picked: `@<provider>/<model>`. A model
/// of the built-in provider goes by the CLI's own name for it.
String modelRef(String providerId, String modelId) => '@$providerId/$modelId';

/// The provider and model [value] picks, if it is a [modelRef].
({String provider, String model})? parseModelRef(String? value) {
  if (value == null || !value.startsWith('@')) return null;
  final slash = value.indexOf('/');
  if (slash < 2 || slash == value.length - 1) return null;
  return (
    provider: value.substring(1, slash),
    model: value.substring(slash + 1),
  );
}

/// Masks a subscription account identifier (e.g. `alice.smith@gmail.com` →
/// `al***th@gmail.com`, `8f3a9c1b2d4e` → `8f***4e`), leaving empty or
/// already-masked values unchanged.
String maskSubscriptionAccount(String account) {
  final trimmed = account.trim();
  if (trimmed.isEmpty || trimmed.contains('***')) return trimmed;
  final at = trimmed.indexOf('@');
  if (at > 0 && at < trimmed.length - 1) {
    final local = trimmed.substring(0, at);
    final domain = trimmed.substring(at);
    return '${_maskAccountToken(local)}$domain';
  }
  return _maskAccountToken(trimmed);
}

String _maskAccountToken(String value) {
  final runes = value.runes.toList(growable: false);
  return switch (runes.length) {
    0 => '',
    <= 3 => '${String.fromCharCode(runes.first)}***',
    4 || 5 =>
      '${String.fromCharCode(runes.first)}***'
          '${String.fromCharCode(runes.last)}',
    _ =>
      '${String.fromCharCodes(runes.take(2))}***'
          '${String.fromCharCodes(runes.skip(runes.length - 2))}',
  };
}

/// Whether [name] can be a request header name: an RFC 7230 token.
bool isHeaderName(String name) =>
    RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$").hasMatch(name);

/// The custom headers' names a [ModelProvider.headers] may not set: a key
/// must not go from settings, and none of the headers the app sets itself
/// (or the auth) may be overwritten. The user agent may: an upstream may
/// want a client of its own, and unset it stays Claude Code's
/// (`claudeCodeUserAgent`).
const reservedHeaderNames = {
  'authorization',
  'x-api-key',
  'x-goog-api-key',
  'proxy-authorization',
  'cookie',
  'set-cookie',
  'host',
  'content-length',
  'accept',
  'accept-encoding',
  'anthropic-version',
};

/// Beside [reservedHeaderNames], on a ChatGPT (Codex) upstream: the
/// headers the app sets for each account and conversation, as the Codex
/// CLI does, and its user agent, which goes with the CLI's version.
const codexReservedHeaderNames = {
  'chatgpt-account-id',
  'originator',
  'session-id',
  'user-agent',
};

/// Whether a [ModelProvider.headers] may set [name]: a valid name that is
/// not [reservedHeaderNames] (nor, to an upstream of [protocol] Codex,
/// [codexReservedHeaderNames]).
bool isSettableHeader(String name, [ProviderProtocol? protocol]) {
  final lower = name.toLowerCase();
  return isHeaderName(name) &&
      !reservedHeaderNames.contains(lower) &&
      !(protocol == ProviderProtocol.codex &&
          codexReservedHeaderNames.contains(lower));
}

/// [headers] with the names that may not be set (to an upstream of
/// [protocol]) left out and CR/LF stripped from values: how they go to an
/// upstream ([upstreamHeaders]).
Map<String, String> sanitizeHeaders(
  Map<String, String> headers, [
  ProviderProtocol? protocol,
]) => {
  for (final MapEntry(:key, :value) in headers.entries)
    if (isSettableHeader(key, protocol))
      key: value.replaceAll(RegExp(r'[\r\n]+'), ''),
};

/// What a `{{…}}` in a custom header's value may stand for: a whitelisted
/// name, looked up in [request], replaced only when it is such a one (an
/// unknown name, or none, is left as it was written: no expression is
/// evaluated, no code runs).
///
/// [session] is Claude Code's session id (its `metadata.user_id`'s
/// `session_id`), [model] the upstream model the request asks for;
/// [request]'s own values answer beside them (`request_id` where a
/// protocol carries one, `conversation_id` for Codex).
String substituteVariables(
  String value,
  Map<String, String> request, {
  String? session,
  String? model,
}) {
  final known = {
    ...request,
    'CLAUDE_SESSION_ID': session,
    'ANTHROPIC_MODEL': model,
  };
  return value.replaceAllMapped(RegExp(r'\{\{([^}]*)\}\}'), (match) {
    final name = match.group(1)!.trim();
    final replacement = known[name];
    return replacement == null || replacement.isEmpty
        ? match.group(0)!
        : replacement;
  });
}

/// A context window as short as the picker shows it: `128K`, `1M`.
String formatTokens(int tokens) {
  if (tokens >= 1000000) {
    final millions = (tokens / 1000000).toStringAsFixed(1);
    return '${millions.endsWith('.0') ? millions.substring(0, millions.length - 2) : millions}M';
  }
  if (tokens >= 1000) return '${(tokens / 1000).round()}K';
  return '$tokens';
}

/// [text] as a number of tokens (`200000`, `200K`, `1M`, `1.5m`); null
/// when empty, -1 when it is not one.
int? parseTokens(String text) {
  final value = text.trim().replaceAll(RegExp(r'[,_\s]'), '').toLowerCase();
  if (value.isEmpty) return null;
  final match = RegExp(r'^(\d+(?:\.\d+)?)([km]?)$').firstMatch(value);
  if (match == null) return -1;
  final number = double.parse(match.group(1)!);
  final tokens = switch (match.group(2)) {
    'k' => number * 1000,
    'm' => number * 1000000,
    _ => number,
  }.round();
  return tokens > 0 ? tokens : -1;
}
