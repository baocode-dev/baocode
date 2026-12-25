import 'package:flutter/foundation.dart';

import 'bun_runtime_stub.dart'
    if (dart.library.io) 'bun_runtime_io.dart'
    as platform;

/// Where a detected Bun executable came from.
enum BunSource { configured, managed, system }

/// A usable Bun executable on this machine.
class BunInstall {
  const BunInstall({
    required this.executable,
    required this.version,
    required this.source,
  });

  final String executable;
  final String version;
  final BunSource source;

  @override
  bool operator ==(Object other) =>
      other is BunInstall &&
      other.executable == executable &&
      other.version == version &&
      other.source == source;

  @override
  int get hashCode => Object.hash(executable, version, source);

  @override
  String toString() => 'BunInstall($executable, $version, ${source.name})';
}

/// Discovers an existing Bun runtime or downloads a SHA-256-verified release
/// managed under `<data>/tools/bun/`.
abstract class BunRuntime extends ChangeNotifier {
  static final BunRuntime instance = createBunRuntime();

  static const pinnedVersion = '1.4.2';
  static const envOverrideKey = 'BAOCODE_BUN_PATH';
  static const defaultReleaseBaseUrl =
      'https://github.com/oven-sh/bun/releases/download';

  BunInstall? get current;
  bool get downloading;
  double get progress;
  String? get error;

  String? get configuredPath;
  set configuredPath(String? path);

  /// Probes the configured path, managed install, and system PATH.
  Future<BunInstall?> detect();

  /// Returns an existing install if found, otherwise downloads one.
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  });

  /// Downloads and verifies the pinned Bun release into the managed folder.
  Future<BunInstall> download({void Function(double progress)? onProgress});

  /// Returns the Bun release zip asset name for [os] (`darwin`, `linux`,
  /// `win`/`windows`) and [arch] (`arm64`/`aarch64`, `x64`), or null when
  /// unsupported.
  static String? assetNameFor({
    required String os,
    required String arch,
    String? libc,
    bool hasAvx2 = true,
  }) {
    final normalizedArch = switch (arch.toLowerCase()) {
      'arm64' || 'aarch64' => 'aarch64',
      'x64' || 'x86_64' || 'amd64' => 'x64',
      _ => null,
    };
    if (normalizedArch == null) return null;
    final target = switch (os.toLowerCase()) {
      'darwin' || 'macos' => 'darwin-$normalizedArch',
      'win' || 'windows' => 'windows-$normalizedArch',
      'linux' => () {
        final buffer = StringBuffer('linux-$normalizedArch');
        if (libc == 'musl') buffer.write('-musl');
        if (normalizedArch == 'x64' && !hasAvx2) buffer.write('-baseline');
        return buffer.toString();
      }(),
      _ => null,
    };
    return target == null ? null : 'bun-$target.zip';
  }

  /// Parses an `oven-sh/bun` `SHASUMS256.txt` file into a map of
  /// `filename -> lowercase sha256 hex`.
  static Map<String, String> parseShaSums(String contents) {
    final result = <String, String>{};
    for (final rawLine in contents.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final match = RegExp(r'^([A-Fa-f0-9]{64})\s+\*?(.+)$').firstMatch(line);
      if (match == null) continue;
      result[match.group(2)!.trim()] = match.group(1)!.toLowerCase();
    }
    return result;
  }
}

/// Creates a platform-appropriate [BunRuntime].
BunRuntime createBunRuntime() => platform.createBunRuntime();
