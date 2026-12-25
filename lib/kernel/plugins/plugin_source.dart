/// A validated source from which a kernel plugin can be installed.
sealed class PluginSource {
  const PluginSource();

  static final _idPattern = RegExp(r'^[a-z0-9][a-z0-9-]{0,62}$');
  static final _githubSegment = RegExp(r'^[A-Za-z0-9_.-]+$');
  static final _windowsDrive = RegExp(r'^[A-Za-z]:[\\/]');
  static final _whitespace = RegExp(r'\s');
  static final _unsafeRef = RegExp(r'[\x00-\x1f\x7f~^:?*\[\\\s]');
  static final _npmSpec = RegExp(
    r'^(?:@[a-z0-9-~][a-z0-9-._~]*/)?[a-z0-9-~][a-z0-9-._~]*(?:@[A-Za-z0-9._^~>=<*+\-]+)?$',
  );

  /// Parses [raw] into a [PluginSource], throwing a [FormatException] when the
  /// input is malformed or contains unsafe path/argument syntax.
  static PluginSource parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Plugin source must not be empty.');
    }
    if (trimmed.contains('\x00')) {
      throw const FormatException('Plugin source contains a null byte.');
    }

    if (trimmed.startsWith('bundled:')) {
      final id = trimmed.substring('bundled:'.length);
      if (!_idPattern.hasMatch(id)) {
        throw FormatException('Invalid bundled plugin id: "$id".');
      }
      return BundledPluginSource(id);
    }

    if (trimmed.startsWith('file:')) {
      final path = _parseFileUri(trimmed);
      if (path.isEmpty) {
        throw const FormatException('Local plugin path must not be empty.');
      }
      return LocalPluginSource(path);
    }

    if (_looksLikeLocalPath(trimmed)) {
      return LocalPluginSource(trimmed);
    }

    if (trimmed.startsWith('npm:')) {
      final spec = trimmed.substring('npm:'.length);
      return _parseNpm(spec);
    }

    if (trimmed.startsWith('@')) {
      return _parseNpm(trimmed);
    }

    if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) {
      return _parseGitHubUrl(trimmed);
    }

    if (trimmed.startsWith('github:')) {
      return _parseGitHubShorthand(trimmed.substring('github:'.length));
    }

    if (trimmed.contains('/')) {
      return _parseGitHubShorthand(trimmed);
    }

    throw FormatException('Unsupported plugin source: "$trimmed".');
  }

  /// Whether this source comes from the official BaoCode distribution.
  bool get isOfficial => switch (this) {
    BundledPluginSource() => true,
    GitHubPluginSource(:final owner, :final repo) =>
      owner.toLowerCase() == 'baocode-dev' && repo.toLowerCase() == 'baocode',
    NpmPluginSource() || LocalPluginSource() => false,
  };

  /// Canonical string stored in `installed.json` and passed back to [parse].
  String get canonical;

  /// Short human-readable label for display.
  String get displayLabel;

  static bool _looksLikeLocalPath(String value) =>
      value.startsWith('/') ||
      value.startsWith('~/') ||
      value.startsWith(r'~\') ||
      value.startsWith('./') ||
      value.startsWith('../') ||
      value.startsWith(r'\\') ||
      _windowsDrive.hasMatch(value);

  static String _parseFileUri(String raw) {
    if (raw.startsWith('file://')) {
      final uri = Uri.tryParse(raw);
      if (uri == null) {
        throw FormatException('Invalid file URL: "$raw".');
      }
      try {
        return uri.toFilePath();
      } on UnsupportedError catch (error) {
        throw FormatException('Invalid file URL "$raw": $error');
      }
    }
    return raw.substring('file:'.length);
  }

  static NpmPluginSource _parseNpm(String spec) {
    if (spec.isEmpty) {
      throw const FormatException('npm package spec must not be empty.');
    }
    if (spec.startsWith('-') || _whitespace.hasMatch(spec)) {
      throw FormatException('Invalid npm package spec: "$spec".');
    }
    if (spec.contains('..') || spec.contains('\\')) {
      throw FormatException('Invalid npm package spec: "$spec".');
    }
    if (!_npmSpec.hasMatch(spec)) {
      throw FormatException('Invalid npm package spec: "$spec".');
    }
    return NpmPluginSource(spec);
  }

  static GitHubPluginSource _parseGitHubUrl(String raw) {
    if (_whitespace.hasMatch(raw)) {
      throw FormatException('GitHub URL must not contain whitespace: "$raw".');
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw FormatException('Unsupported GitHub URL: "$raw".');
    }
    final segments = [
      for (final segment in uri.pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (segments.length < 2) {
      throw FormatException(
        'GitHub URL must include owner and repository: "$raw".',
      );
    }
    final owner = _validateGitHubSegment(segments[0], 'owner');
    var repoRaw = segments[1];
    if (repoRaw.endsWith('.git') && repoRaw.length > 4) {
      repoRaw = repoRaw.substring(0, repoRaw.length - 4);
    }
    final repo = _validateGitHubSegment(repoRaw, 'repository');

    if (segments.length == 2) {
      return GitHubPluginSource(owner, repo);
    }
    if (segments[2] != 'tree' || segments.length < 4) {
      throw FormatException(
        'GitHub URL path must be /owner/repo or /owner/repo/tree/<ref>[/<subdir>]: "$raw".',
      );
    }
    final ref = _validateRef(segments[3]);
    final subdir = segments.length > 4
        ? _validateSubdir(segments.sublist(4).join('/'))
        : null;
    return GitHubPluginSource(owner, repo, ref: ref, subdir: subdir);
  }

  static GitHubPluginSource _parseGitHubShorthand(String raw) {
    if (raw.isEmpty || _whitespace.hasMatch(raw) || raw.contains('\\')) {
      throw FormatException('Invalid GitHub plugin reference: "$raw".');
    }
    String location = raw;
    String? ref;
    final hash = raw.indexOf('#');
    if (hash >= 0) {
      location = raw.substring(0, hash);
      ref = _validateRef(raw.substring(hash + 1));
    }
    while (location.endsWith('/')) {
      location = location.substring(0, location.length - 1);
    }
    final parts = location.split('/');
    if (parts.length < 2 || parts.any((part) => part.isEmpty)) {
      throw FormatException('Invalid GitHub plugin reference: "$raw".');
    }
    final owner = _validateGitHubSegment(parts[0], 'owner');
    final repo = _validateGitHubSegment(parts[1], 'repository');
    final subdir = parts.length > 2
        ? _validateSubdir(parts.sublist(2).join('/'))
        : null;
    return GitHubPluginSource(owner, repo, ref: ref, subdir: subdir);
  }

  static String _validateGitHubSegment(String value, String label) {
    if (value.isEmpty ||
        value == '.' ||
        value == '..' ||
        value.startsWith('-') ||
        !_githubSegment.hasMatch(value)) {
      throw FormatException('Invalid GitHub $label: "$value".');
    }
    return value;
  }

  static String _validateRef(String value) {
    if (value.isEmpty ||
        value.startsWith('-') ||
        value.startsWith('/') ||
        value.endsWith('/') ||
        value.endsWith('.') ||
        value.contains('..') ||
        value.contains('@{') ||
        _unsafeRef.hasMatch(value)) {
      throw FormatException('Invalid Git ref: "$value".');
    }
    return value;
  }

  static String _validateSubdir(String value) {
    var trimmed = value;
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.isEmpty ||
        trimmed.startsWith('/') ||
        trimmed.startsWith('-') ||
        trimmed.contains('\\') ||
        _whitespace.hasMatch(trimmed)) {
      throw FormatException('Invalid subdirectory path: "$value".');
    }
    for (final part in trimmed.split('/')) {
      if (part.isEmpty || part == '.' || part == '..') {
        throw FormatException('Invalid subdirectory path: "$value".');
      }
    }
    return trimmed;
  }
}

final class GitHubPluginSource extends PluginSource {
  const GitHubPluginSource(this.owner, this.repo, {this.ref, this.subdir});

  final String owner;
  final String repo;
  final String? ref;
  final String? subdir;

  @override
  String get canonical {
    final buffer = StringBuffer('github:$owner/$repo');
    if (subdir case final dir?) buffer.write('/$dir');
    if (ref case final r?) buffer.write('#$r');
    return buffer.toString();
  }

  @override
  String get displayLabel =>
      subdir == null ? '$owner/$repo' : '$owner/$repo/$subdir';

  @override
  bool operator ==(Object other) =>
      other is GitHubPluginSource &&
      other.owner == owner &&
      other.repo == repo &&
      other.ref == ref &&
      other.subdir == subdir;

  @override
  int get hashCode => Object.hash(owner, repo, ref, subdir);

  @override
  String toString() => 'GitHubPluginSource($canonical)';
}

final class NpmPluginSource extends PluginSource {
  const NpmPluginSource(this.spec);

  final String spec;

  @override
  String get canonical => 'npm:$spec';

  @override
  String get displayLabel => spec;

  @override
  bool operator ==(Object other) =>
      other is NpmPluginSource && other.spec == spec;

  @override
  int get hashCode => spec.hashCode;

  @override
  String toString() => 'NpmPluginSource($canonical)';
}

final class BundledPluginSource extends PluginSource {
  const BundledPluginSource(this.id);

  final String id;

  @override
  String get canonical => 'bundled:$id';

  @override
  String get displayLabel => 'Bundled';

  @override
  bool operator ==(Object other) =>
      other is BundledPluginSource && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'BundledPluginSource($canonical)';
}

final class LocalPluginSource extends PluginSource {
  const LocalPluginSource(this.path, {this.link = true});

  final String path;
  final bool link;

  LocalPluginSource copyWith({String? path, bool? link}) =>
      LocalPluginSource(path ?? this.path, link: link ?? this.link);

  @override
  String get canonical => 'file:$path';

  @override
  String get displayLabel => path;

  @override
  bool operator ==(Object other) =>
      other is LocalPluginSource && other.path == path && other.link == link;

  @override
  int get hashCode => Object.hash(path, link);

  @override
  String toString() => 'LocalPluginSource($canonical, link: $link)';
}
