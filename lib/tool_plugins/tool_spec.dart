import 'package:bao_remote/protocol.dart' show RemotePlatform;
import 'package:flutter/foundation.dart';

/// What a `tool` entry of the plugins catalog says of its tool
/// ([CatalogEntry.tool]): a command line the app keeps from its upstream's
/// releases, and what it adds to each Claude Code session started here, and
/// to those of the other agents it has hooks for. The
/// catalog is downloaded, so what it may name is narrow: a release on GitHub,
/// and hooks that run the tool itself.
///
/// ```json
/// "tool": {
///   "binary": "tool",
///   "release": {
///     "base": "https://github.com/owner/tool/releases/latest/download",
///     "checksums": "checksums.txt",
///     "assets": {"darwin-arm64": "tool-aarch64-apple-darwin.tar.gz"}
///   },
///   "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
///     {"type": "command", "command": "tool hook"}]}]},
///   "agents": {"codex": {"PreToolUse": [{"matcher": "Bash", "hooks": [
///     {"type": "command", "command": "tool hook codex"}]}]}},
///   "instructions": "What the agent is told."
/// }
/// ```
@immutable
class ToolSpec {
  const ToolSpec({
    required this.binary,
    required this.base,
    required this.assets,
    this.checksums = 'checksums.txt',
    this.hooks = const {},
    this.agents = const {},
    this.instructions,
  });

  /// The executable's name in a release's archive, without `.exe`.
  final String binary;

  /// Where a release's files are downloaded from: `<base>/<file>`.
  final String base;

  /// Repository identity stays stable across versioned release URLs.
  String get repository =>
      Uri.parse(base).pathSegments.take(2).join('/').toLowerCase();

  /// The file of [base] that lists each asset's SHA-256, as `sha256sum`
  /// prints them.
  final String checksums;

  /// The release's archive for each platform, by `<os>-<arch>` (`darwin`,
  /// `linux`, `win`; `arm64`, `x64`), or `<os>-<arch>-<libc>` where the libc
  /// tells builds apart (`linux-arm64-musl`).
  final Map<String, String> assets;

  /// Hooks as Claude Code's settings have them, each command the tool's own.
  final Map<String, List<Map<String, Object?>>> hooks;

  /// The same for other agents, by their plugin's id, in each one's words
  /// for its tools.
  final Map<String, Map<String, List<Map<String, Object?>>>> agents;

  /// What the agent is told while the tool is kept.
  final String? instructions;

  static final _name = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

  /// The archive for [platform]; null where upstream has none.
  String? assetFor(RemotePlatform platform) {
    final key = '${platform.os}-${platform.arch}';
    return switch (platform.libc) {
          final libc? => assets['$key-$libc'],
          null => null,
        } ??
        assets[key];
  }

  /// [raw] as the catalog has it; null for one that is not as above, which
  /// is then not offered: nothing of it is guessed or left out.
  static ToolSpec? parse(Object? raw) {
    if (raw is! Map) return null;
    final binary = raw['binary'];
    final release = raw['release'];
    if (binary is! String || !_name.hasMatch(binary) || release is! Map) {
      return null;
    }
    final base = _onGitHub(release['base']);
    final checksums = release['checksums'] ?? 'checksums.txt';
    final rawAssets = release['assets'];
    if (base == null ||
        checksums is! String ||
        !_name.hasMatch(checksums) ||
        rawAssets is! Map ||
        rawAssets.isEmpty) {
      return null;
    }
    final assets = <String, String>{};
    for (final MapEntry(:key, :value) in rawAssets.entries) {
      if (key is! String || value is! String || !_name.hasMatch(value)) {
        return null;
      }
      assets[key] = value;
    }
    final hooks = _hooks(raw['hooks'], binary);
    final instructions = raw['instructions'];
    if (hooks == null || (instructions != null && instructions is! String)) {
      return null;
    }
    final rawAgents = raw['agents'] ?? const <String, Object?>{};
    if (rawAgents is! Map) return null;
    final agents = <String, Map<String, List<Map<String, Object?>>>>{};
    for (final MapEntry(:key, :value) in rawAgents.entries) {
      final hooks = _hooks(value, binary);
      if (key is! String || hooks == null || hooks.isEmpty) return null;
      agents[key] = hooks;
    }
    return ToolSpec(
      binary: binary,
      base: base,
      checksums: checksums,
      assets: assets,
      hooks: hooks,
      agents: agents,
      instructions: switch (instructions) {
        final String text when text.trim().isNotEmpty => text.trim(),
        _ => null,
      },
    );
  }

  /// [url] as it is asked for (its `..` resolved), without a `/` at its
  /// end, if that is a repository's releases on GitHub, over HTTPS; null if
  /// not. What is checked is what is downloaded from.
  static String? _onGitHub(Object? url) {
    final uri = url is String ? Uri.tryParse(url)?.normalizePath() : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'github.com' ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    // pathSegments decodes escapes. Only join plain names, so decoding
    // cannot introduce a separator, a query, or a second traversal.
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length < 3 ||
        segments[2] != 'releases' ||
        !segments.every(_name.hasMatch)) {
      return null;
    }
    return 'https://github.com/${segments.join('/')}';
  }

  /// [raw] as Claude Code's hooks, each a command that runs [binary]; null
  /// if one is anything else, a command of the catalog's own choosing.
  static Map<String, List<Map<String, Object?>>>? _hooks(
    Object? raw,
    String binary,
  ) {
    if (raw == null) return const {};
    if (raw is! Map) return null;
    final hooks = <String, List<Map<String, Object?>>>{};
    for (final MapEntry(key: event, value: matchers) in raw.entries) {
      if (event is! String || matchers is! List) return null;
      for (final matcher in matchers) {
        if (matcher is! Map) return null;
        final commands = matcher['hooks'];
        if (commands is! List || commands.isEmpty) return null;
        for (final command in commands) {
          if (command is! Map || command['type'] != 'command') return null;
          final line = command['command'];
          if (line is! String ||
              !(line == binary || line.startsWith('$binary ')) ||
              // Nothing after it but its own arguments.
              line.contains(RegExp(r'[;&|<>`$\n\r]'))) {
            return null;
          }
        }
        (hooks[event] ??= []).add(_plain(matcher));
      }
    }
    return hooks;
  }

  static Map<String, Object?> _plain(Map<Object?, Object?> map) => {
    for (final MapEntry(:key, :value) in map.entries)
      if (key is String)
        key: switch (value) {
          final Map inner => _plain(inner),
          final List items => [
            for (final item in items) item is Map ? _plain(item) : item,
          ],
          _ => value,
        },
  };
}
