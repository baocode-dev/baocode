import 'dart:convert';

import 'acp_connection.dart';
import 'agy_quota.dart';

/// Google's Antigravity CLI (`agy`) as BaoCode runs it: installed from
/// Google's own release feed, its conversations kept in a folder of
/// BaoCode's (`--gemini-dir`), apart from the user's terminal; signed in
/// as agy is.
///
/// Only the Agent Client Protocol is spoken to it ([AcpConnection]).
abstract interface class AgyRuntime {
  /// The version installed; null when none is.
  Future<String?> version();

  /// The version Google's feed offers for this machine. Throws
  /// [AgyUnavailable] when it could not be asked.
  Future<String> latestVersion();

  /// Downloads Google's build for this machine and installs it, telling
  /// [onProgress] how far it got (0 to 1). The one before stays until the
  /// new one starts; sessions under way keep theirs.
  Future<void> install({void Function(double progress)? onProgress});

  /// Starts `agy acp` for one conversation in [cwd]: one booted ahead
  /// ([warm]) when there is one, its backend up. Throws [AgyUnavailable].
  Future<AcpTransport> start(String cwd);

  /// Boots an agy ahead, for the next [start] to be at once: its backend
  /// asks Google for the account and its models first, seconds that
  /// sending a message would otherwise wait out.
  void warm();

  /// The models the account has, as `agy models` lists them. Returns cached
  /// models when available unless [refresh] is `true`. Throws
  /// [AgyUnavailable] (with [AgyUnavailable.signIn] when not signed in).
  Future<List<AgyModel>> models({bool refresh = false});

  /// The last successfully listed models cached in memory or on disk, or
  /// `null` when none have been cached (or after sign-out).
  List<AgyModel>? get cachedModels;

  /// The signed-in account identifier (email) as last observed by [models],
  /// or `null` when unknown or signed out.
  String? get signedInAccount;

  /// The last successfully fetched model quota snapshot cached in memory or on
  /// disk, or `null` when none has been fetched (or after sign-out).
  AgyQuota? get cachedQuota;

  /// Fetches model quotas via `agy --print /usage --output-format json`.
  /// Returns the cached snapshot when fresh unless [refresh] is `true`.
  /// Throws [AgyUnavailable] on failure (with [AgyUnavailable.signIn] when not
  /// signed in).
  Future<AgyQuota> quota({bool refresh = false});

  /// Signs in with a Google account in the browser (ACP `authenticate`);
  /// completes once signed in. Given up once [cancel] completes.
  Future<void> signIn({Future<void>? cancel});

  /// Signs out (ACP `logout`): the terminal's agy too, whose sign-in it is.
  Future<void> signOut();

  /// Deletes what agy keeps of conversation [sessionId], for good. Its
  /// process is to be ended first.
  Future<void> deleteSession(String sessionId);

  /// Ends every agy started (as the process quits).
  Future<void> stopAll();
}

/// Outcome of [AgyCredentialSync.syncCredentials].
class AgyCredentialSyncResult {
  const AgyCredentialSyncResult({
    required this.changed,
    this.switched = false,
    this.account,
    this.fingerprint,
  });

  static const unchanged = AgyCredentialSyncResult(changed: false);

  /// Whether the isolated `--gemini-dir` credentials were newly seeded or
  /// changed relative to the running process (so any live `agy acp` process
  /// should be restarted).
  final bool changed;

  /// Whether this represents an account switch from a previously synced/active
  /// account (rather than seeding an empty `--gemini-dir` for the first time).
  final bool switched;

  /// The active account's email (`id_token_email`), if available in the token.
  final String? account;

  /// Stable opaque fingerprint of the current credential (e.g. SHA-256 of
  /// account + refresh token, or keychain modification stamp). When non-null,
  /// [AgyTransportCore] compares it against the last fingerprint observed by
  /// that conversation so every open conversation notices a switch even when
  /// sharing a singleton [AgyRuntime].
  final String? fingerprint;
}

/// Masks an email address for UI notices (e.g. `alice.smith@gmail.com` ->
/// `al***th@gmail.com`, `bob@gmail.com` -> `b***@gmail.com`).
String maskEmail(String email) {
  final trimmed = email.trim();
  final at = trimmed.indexOf('@');
  if (at <= 0 || at >= trimmed.length - 1) return trimmed;
  final local = trimmed.substring(0, at);
  final domain = trimmed.substring(at);
  final masked = switch (local.length) {
    <= 3 => '${local[0]}***',
    4 => '${local[0]}***${local[3]}',
    _ => '${local.substring(0, 2)}***${local.substring(local.length - 2)}',
  };
  return '$masked$domain';
}

/// Extracts the `email` claim from a JWT `id_token` payload (used by third-party
/// account switchers such as Cockpit Tools that store `id_token` instead of
/// `id_token_email`). Does not verify signatures or retain the token.
String? extractJwtEmail(Object? token) {
  if (token is! String) return null;
  final parts = token.trim().split('.');
  if (parts.length < 2 || parts[1].isEmpty) return null;
  try {
    final normalized = base64Url.normalize(parts[1]);
    final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
    if (decoded is Map && decoded['email'] is String) {
      final email = (decoded['email'] as String).trim();
      return email.isEmpty ? null : email;
    }
  } on Object {
    // Ignore malformed JWT payloads.
  }
  return null;
}

/// Optional capability on an [AgyRuntime] to synchronize external file-based
/// OAuth credentials (e.g. `~/.gemini/antigravity-cli/antigravity-oauth-token`
/// on SSH hosts) into BaoCode's isolated `--gemini-dir`.
abstract interface class AgyCredentialSync {
  Future<AgyCredentialSyncResult> syncCredentials();
}

/// A model of the account's, as the picker offers it: thinking levels
/// listed apart (`gemini-3.8-flash` with low, medium and high), as ACP
/// picks them (`thought_level`).
class AgyModel {
  const AgyModel(this.id, this.label, {this.efforts = const []});

  factory AgyModel.fromJson(Map<String, Object?> json) => AgyModel(
    '${json['id'] ?? ''}',
    '${json['label'] ?? ''}',
    efforts: [for (final e in json['efforts'] as List? ?? const []) '$e'],
  );

  final String id;
  final String label;

  /// Its thinking levels, least first; none when it has no choice of them.
  final List<String> efforts;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    if (efforts.isNotEmpty) 'efforts': efforts,
  };

  @override
  bool operator ==(Object other) =>
      other is AgyModel &&
      other.id == id &&
      other.label == label &&
      _listEquals(other.efforts, efforts);

  @override
  int get hashCode => Object.hash(id, label, Object.hashAll(efforts));

  @override
  String toString() => 'AgyModel($id, $label, $efforts)';
}

/// Cached result of a successful `agy models` lookup: the listed [models] and
/// the signed-in [account] email (if observed in the CLI's log).
class AgyModelsCache {
  const AgyModelsCache({required this.models, this.account});

  factory AgyModelsCache.fromJson(Map<String, Object?> json) => AgyModelsCache(
    models: [
      for (final item in json['models'] as List? ?? const [])
        if (item is Map) AgyModel.fromJson(item.cast<String, Object?>()),
    ],
    account: switch (json['account']) {
      final String s when s.trim().isNotEmpty => s.trim(),
      _ => null,
    },
  );

  final List<AgyModel> models;
  final String? account;

  Map<String, Object?> toJson() => {
    'version': 1,
    'models': [for (final model in models) model.toJson()],
    if (account != null && account!.isNotEmpty) 'account': account,
  };
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// What this app tells agy of itself as it connects (`initialize`): no
/// files or terminals of its own to offer (agy reads and runs them itself);
/// forms to put to the user (`elicitation/create`, its questions: without
/// them, agy's ask_question is never put to the user, the turn ended).
const agyHello = {
  'protocolVersion': 1,
  'clientCapabilities': {
    'fs': {'readTextFile': false, 'writeTextFile': false},
    'terminal': false,
    'elicitation': {'form': <String, Object?>{}},
  },
  'clientInfo': {'name': 'baocode', 'title': 'BaoCode', 'version': '1'},
};

/// The thinking levels agy names its models with (`-high`), least first.
const agyEfforts = ['low', 'medium', 'high'];

/// `agy models`' lines (`<id>\t<label>`) as models: those that differ only
/// by a thinking level (`gemini-3.8-flash-high`, `…-low`) as one, its
/// levels its efforts, its label without the level.
List<AgyModel> parseAgyModels(String output) {
  final rows = <(String, String)>[];
  for (final line in output.split('\n')) {
    final parts = line.split('\t');
    if (parts.length < 2) continue;
    final id = parts[0].trim();
    if (id.isEmpty || id.contains(' ')) continue;
    rows.add((id, parts.sublist(1).join('\t').trim()));
  }
  final levels = RegExp('-(${agyEfforts.join('|')})\$');
  final byBase = <String, List<(String, String, String)>>{};
  for (final (id, label) in rows) {
    final match = levels.firstMatch(id);
    if (match == null) continue;
    byBase.putIfAbsent(id.substring(0, match.start), () => []).add((
      id,
      label,
      match.group(1)!,
    ));
  }
  final models = <AgyModel>[];
  final done = <String>{};
  for (final (id, label) in rows) {
    final match = levels.firstMatch(id);
    final base = match == null ? null : id.substring(0, match.start);
    if (base != null && (byBase[base]?.length ?? 0) > 1) {
      if (!done.add(base)) continue;
      final variants = byBase[base]!;
      models.add(
        AgyModel(
          base,
          label.replaceFirst(RegExp(r'\s*\((Low|Medium|High)\)$'), ''),
          efforts: [
            for (final level in agyEfforts)
              if (variants.any((v) => v.$3 == level)) level,
          ],
        ),
      );
      continue;
    }
    if (done.add(id)) models.add(AgyModel(id, label));
  }
  return models;
}

final _applyAuthEmailPattern = RegExp(r'applyAuthResult:\s*email=([^,\s]+)');
final _oauthAuthenticatedPattern = RegExp(
  r'authenticated successfully as\s+(\S+)',
);
final _trailingEmailPunctuation = RegExp(r'[.,;:]+$');
final _emailShape = RegExp(r'^[^@\s]+@[^@\s]+$');

/// Extracts the signed-in Google account email from an Antigravity CLI log
/// written during `agy --log-file <path> models`, returning the last valid
/// email seen or `null` if none was logged.
String? parseAgyAccountFromLog(String log) {
  String? found;
  for (final pattern in [_applyAuthEmailPattern, _oauthAuthenticatedPattern]) {
    for (final match in pattern.allMatches(log)) {
      final candidate = match
          .group(1)!
          .replaceFirst(_trailingEmailPunctuation, '');
      if (_emailShape.hasMatch(candidate)) found = candidate;
    }
    if (found != null) return found;
  }
  return null;
}

/// Matches CLI / ACP error text saying Antigravity is not signed in or needs
/// re-authentication.
final agySignInHintPattern = RegExp(
  r'auth(?:entication)?\s+required|log ?in|sign ?in|logged\s+(?:in|out)|not\s+authenticated',
  caseSensitive: false,
);

/// Whether [text] says Antigravity is not signed in or requires
/// authentication.
bool isAgySignInRequired(String text) => agySignInHintPattern.hasMatch(text);

/// agy could not be run: not installed, not signed in, or failing.
class AgyUnavailable implements Exception {
  const AgyUnavailable(
    this.message, {
    this.notInstalled = false,
    this.signIn = false,
    this.detail,
  });

  final String message;
  final bool notInstalled;

  /// Whether signing in is what it takes.
  final bool signIn;
  final String? detail;

  @override
  String toString() => detail == null ? message : '$message\n$detail';
}
