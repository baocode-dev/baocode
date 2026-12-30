import 'package:path/path.dart' as p;

import 'plugin_manifest.dart';
import 'plugin_source.dart';

export 'community_plugins_catalog_stub.dart'
    if (dart.library.io) 'community_plugins_catalog_io.dart';

/// Result returned by community catalog cache reads and network fetches.
typedef CommunityCatalogResult = ({
  List<CatalogEntry> entries,
  String? iconDir,
  bool fromCache,
});

/// Validation and feed constants for the BaoCode community plugin catalog.
abstract final class CommunityPluginsCatalog {
  /// Primary feed hosted on BaoCode's website (Cloudflare Pages).
  static final Uri primaryFeed = Uri.parse(
    'https://baocode.dev/community-plugins/index.json',
  );

  /// Fallback feed served directly from GitHub Raw.
  static final Uri fallbackFeed = Uri.parse(
    'https://raw.githubusercontent.com/baocode-dev/baocode/main/site/community-plugins/index.json',
  );

  /// Lowercase 40-character hexadecimal Git commit SHA.
  static final RegExp commitPattern = RegExp(r'^[0-9a-f]{40}$');

  static final RegExp _windowsDrive = RegExp(r'^[A-Za-z]:');

  static const Set<String> allowedIconExtensions = {'.svg', '.png'};
  static const Set<String> allowedDocExtensions = {'.md'};

  /// Validates and parses [decoded] as a list of community [CatalogEntry]
  /// records, silently skipping any entry that violates security invariants.
  static List<CatalogEntry> parseList(
    Object? decoded, {
    Set<String> officialIds = const {},
  }) {
    final list = switch (decoded) {
      final List items => items,
      {'plugins': final List items} => items,
      {'kernels': final List items} => items,
      _ => const <Object?>[],
    };
    final forbidden = {
      ...KernelPluginManifest.reservedIds,
      for (final id in officialIds) id.trim().toLowerCase(),
    };
    final seen = <String>{};
    final out = <CatalogEntry>[];
    for (final item in list) {
      if (item is! Map) continue;
      final entry = _validateEntry(item, forbidden);
      if (entry == null) continue;
      if (!seen.add(entry.id)) continue;
      out.add(entry);
    }
    return List.unmodifiable(out);
  }

  static CatalogEntry? _validateEntry(
    Map<Object?, Object?> item,
    Set<String> forbiddenIds,
  ) {
    final CatalogEntry raw;
    try {
      raw = CatalogEntry.fromJson(item);
    } on FormatException {
      return null;
    }

    // Strict id check and reserved / official collision guard.
    if (!KernelPluginManifest.idPattern.hasMatch(raw.id)) return null;
    if (forbiddenIds.contains(raw.id)) return null;
    if (raw.bundled) return null;

    // Pinned 40-char commit SHA is mandatory.
    final commit = raw.commit;
    if (commit == null || !commitPattern.hasMatch(commit)) return null;

    // Source MUST be a non-official GitHub source pinned to the exact commit.
    final PluginSource parsedSource;
    try {
      parsedSource = PluginSource.parse(raw.source);
    } on FormatException {
      return null;
    }
    if (parsedSource is! GitHubPluginSource ||
        parsedSource.isOfficial ||
        parsedSource.ref != commit) {
      return null;
    }

    // If remoteSource is present, it must satisfy the same invariants.
    if (raw.remoteSource case final remote?) {
      final PluginSource parsedRemote;
      try {
        parsedRemote = PluginSource.parse(remote);
      } on FormatException {
        return null;
      }
      if (parsedRemote is! GitHubPluginSource ||
          parsedRemote.isOfficial ||
          parsedRemote.ref != commit) {
        return null;
      }
    }

    // repository must use https://github.com/<owner>/<repo> matching source.
    if (raw.repository case final repo?) {
      if (!_repositoryMatchesSource(repo, parsedSource)) return null;
    }
    if (raw.authorUrl case final authorUrl? when !_isHttpsUrl(authorUrl)) {
      return null;
    }

    // Validate icon relative paths (must stay inside icons/ as .svg/.png).
    if (raw.icon case FilePluginIcon(:final path, :final darkRelativePath)) {
      if (!isSafeIconPath(path)) return null;
      if (darkRelativePath != null && !isSafeIconPath(darkRelativePath)) {
        return null;
      }
    }

    // Validate readme relative paths (must stay inside docs/ as .md).
    if (raw.readme case final readme?) {
      if (readme.isEmpty) return null;
      for (final rel in readme.values.values) {
        if (!isSafeDocPath(rel)) return null;
      }
    }

    // Reject malformed feedbackIssue objects rather than silently keeping junk.
    if (item.containsKey('feedbackIssue') &&
        item['feedbackIssue'] != null &&
        raw.feedbackIssue == null) {
      return null;
    }

    return raw.copyWith(isCommunity: true);
  }

  /// Returns whether [raw] is a safe relative icon path under `icons/` with a
  /// `.svg` or `.png` extension and no traversal sequences.
  static bool isSafeIconPath(String raw) => _isSafeRelativeAssetPath(
    raw,
    prefix: 'icons/',
    allowedExtensions: allowedIconExtensions,
  );

  /// Returns whether [raw] is a safe relative markdown path under `docs/` with
  /// a `.md` extension and no traversal sequences.
  static bool isSafeDocPath(String raw) => _isSafeRelativeAssetPath(
    raw,
    prefix: 'docs/',
    allowedExtensions: allowedDocExtensions,
  );

  /// Strips the leading `icons/` prefix from a validated community icon path
  /// so it can be resolved directly inside `<cacheDir>/icons/`.
  /// Returns null when [raw] fails [isSafeIconPath].
  static String? iconRelativeToIconsDir(String raw) {
    if (!isSafeIconPath(raw)) return null;
    final trimmed = raw.trim();
    return trimmed.substring('icons/'.length);
  }

  static bool _isSafeRelativeAssetPath(
    String raw, {
    required String prefix,
    required Set<String> allowedExtensions,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('\x00') ||
        trimmed.contains('\\') ||
        trimmed.contains('%') ||
        trimmed.contains('?') ||
        trimmed.contains('#') ||
        trimmed.startsWith('/') ||
        trimmed.startsWith('~') ||
        _windowsDrive.hasMatch(trimmed)) {
      return false;
    }
    if (!trimmed.startsWith(prefix)) return false;
    final parts = trimmed.split('/');
    for (final part in parts) {
      if (part.isEmpty || part == '.' || part == '..') return false;
    }
    final normalized = p.posix.normalize(trimmed);
    if (normalized != trimmed || !normalized.startsWith(prefix)) return false;
    final ext = p.posix.extension(normalized).toLowerCase();
    return allowedExtensions.contains(ext);
  }

  static bool _repositoryMatchesSource(String raw, GitHubPluginSource source) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        !uri.isScheme('https') ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return false;
    }
    final segments = [
      for (final segment in uri.pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (segments.length != 2) return false;
    final owner = segments[0];
    var repo = segments[1];
    if (repo.endsWith('.git') && repo.length > 4) {
      repo = repo.substring(0, repo.length - 4);
    }
    return owner.toLowerCase() == source.owner.toLowerCase() &&
        repo.toLowerCase() == source.repo.toLowerCase();
  }

  static bool _isHttpsUrl(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        uri.isScheme('https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }
}
