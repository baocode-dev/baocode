// Plain Dart, no Flutter: tool/bundle_kernel_host.dart and
// tool/publish_plugins.dart import it too.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../../update/update_manifest.dart' show UpdateUrlPolicy;
import '../../update/update_signature.dart'
    show UpdateSignature, updatePublicKey;
import '../../update/version.dart' show AppVersion;

/// Monotonic compatibility generation of the plugin host runtime contract
/// (`runner.js` + JSON-RPC host protocol).
///
/// Routine additive changes (optional fields, capability flags, or edits inside
/// `kernels/plugins/*`) leave this unchanged. Bump by 1 only for breaking
/// host-contract changes so older apps stay on their own `api-<N>` bucket and
/// upgraded apps immediately reset installed bundled plugins to their shipped
/// `bundled.tar.gz` baseline.
const int pluginHostApi = 1;

/// Build-time Unix epoch (seconds) stamped by CI release/test workflows so an
/// app build never downgrades its own newer bundled plugins to an older
/// `api-<N>/index.json` entry. Zero in local un-stamped builds.
const int pluginBaselineGeneration = int.fromEnvironment(
  'BAOCODE_PLUGIN_BASELINE',
  defaultValue: 0,
);

/// Environment variable overriding the official plugin registry `index.json`
/// URL (for staging servers or end-to-end tests).
const String pluginRegistryUrlVariable = 'BAOCODE_PLUGIN_REGISTRY_URL';

/// Default CDN base URL for signed per-`hostApi` official plugin archives.
const String defaultPluginRegistryBaseUrl = 'https://dl.baocode.dev/plugins';

/// URL of the signed plugin registry index for [hostApi].
Uri defaultPluginRegistryIndexUrl({int hostApi = pluginHostApi}) =>
    Uri.parse('$defaultPluginRegistryBaseUrl/api-$hostApi/index.json');

/// Thrown when a plugin registry manifest cannot be parsed or fails validation.
class PluginRegistryException implements Exception {
  const PluginRegistryException(this.message);

  final String message;

  @override
  String toString() => 'Invalid plugin registry: $message';
}

/// Canonical Ed25519 signing payloads for official plugin registry artifacts.
///
/// Uses domain prefixes distinct from `baocode-update-v1` so an app-update
/// signature can never be replayed as a plugin signature or vice versa.
abstract final class PluginRegistrySignature {
  static Uint8List entryPayload({
    required int hostApi,
    required String id,
    required String rev,
    required int generation,
    required String? minAppVersion,
    required int size,
    required String sha256,
  }) => Uint8List.fromList(
    utf8.encode(
      'baocode-plugin-v1\n'
      '$hostApi\n'
      '$id\n'
      '$rev\n'
      '$generation\n'
      '${minAppVersion ?? ''}\n'
      '$size\n'
      '${sha256.toLowerCase()}\n',
    ),
  );

  static Uint8List indexPayload({
    required int hostApi,
    required int generation,
    required Iterable<PluginRegistryEntry> entries,
  }) {
    final sorted = entries.toList()..sort((a, b) => a.id.compareTo(b.id));
    final buf = StringBuffer()
      ..writeln('baocode-plugin-index-v1')
      ..writeln(hostApi)
      ..writeln(generation);
    for (final entry in sorted) {
      buf.writeln(
        '${entry.id}:${entry.rev}:${entry.generation}:'
        '${entry.sha256.toLowerCase()}',
      );
    }
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }
}

/// One signed official plugin archive listed in a `api-<hostApi>/index.json`.
class PluginRegistryEntry {
  const PluginRegistryEntry({
    required this.hostApi,
    required this.id,
    required this.version,
    required this.rev,
    required this.generation,
    required this.url,
    required this.size,
    required this.sha256,
    required this.signature,
    this.minAppVersion,
  });

  factory PluginRegistryEntry.fromJson(
    Map<Object?, Object?> json, {
    required int hostApi,
    required UpdateUrlPolicy urlPolicy,
    String? expectedId,
  }) {
    final id = _requireString(json, 'id');
    if (!_idPattern.hasMatch(id)) {
      throw PluginRegistryException('Invalid plugin id "$id".');
    }
    if (expectedId != null && id != expectedId) {
      throw PluginRegistryException(
        'Plugin key "$expectedId" does not match entry id "$id".',
      );
    }
    final version = _requireString(json, 'version');
    final rev = _requireString(json, 'rev');
    if (!_revPattern.hasMatch(rev)) {
      throw PluginRegistryException('Invalid rev "$rev" for "$id".');
    }
    final generation = _requireNonNegInt(json, 'generation');
    final rawUrl = _requireString(json, 'url');
    final url = Uri.tryParse(rawUrl);
    if (url == null || !urlPolicy.allows(url)) {
      throw PluginRegistryException('Disallowed download URL for "$id".');
    }
    final size = _requirePositiveInt(json, 'size');
    final sha256 = _requireString(json, 'sha256').toLowerCase();
    if (!_sha256Pattern.hasMatch(sha256)) {
      throw PluginRegistryException('Invalid sha256 for "$id".');
    }
    final signature = _requireString(json, 'signature');
    final rawMin = json['minAppVersion'];
    String? minAppVersion;
    if (rawMin != null) {
      if (rawMin is! String || rawMin.trim().isEmpty) {
        throw PluginRegistryException('Invalid minAppVersion for "$id".');
      }
      minAppVersion = rawMin.trim();
      if (AppVersion.tryParse(minAppVersion) == null) {
        throw PluginRegistryException(
          'Malformed minAppVersion "$minAppVersion" for "$id".',
        );
      }
    }
    return PluginRegistryEntry(
      hostApi: hostApi,
      id: id,
      version: version,
      rev: rev,
      generation: generation,
      minAppVersion: minAppVersion,
      url: url,
      size: size,
      sha256: sha256,
      signature: signature,
    );
  }

  final int hostApi;
  final String id;
  final String version;
  final String rev;
  final int generation;
  final String? minAppVersion;
  final Uri url;
  final int size;
  final String sha256;
  final String signature;

  bool isCompatibleWithApp(AppVersion appVersion) {
    final min = minAppVersion;
    if (min == null) return true;
    final parsed = AppVersion.tryParse(min);
    return parsed != null && appVersion >= parsed;
  }

  bool verifySignature({String publicKey = updatePublicKey}) =>
      UpdateSignature.verify(
        payload: PluginRegistrySignature.entryPayload(
          hostApi: hostApi,
          id: id,
          rev: rev,
          generation: generation,
          minAppVersion: minAppVersion,
          size: size,
          sha256: sha256,
        ),
        signature: signature,
        publicKey: publicKey,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'version': version,
    'rev': rev,
    'generation': generation,
    'minAppVersion': ?minAppVersion,
    'url': '$url',
    'size': size,
    'sha256': sha256,
    'signature': signature,
  };
}

/// Signed index of official bundled plugins for one [hostApi] generation.
class PluginRegistryIndex {
  const PluginRegistryIndex({
    required this.hostApi,
    required this.generation,
    required this.plugins,
    required this.signature,
    this.generatedAt,
  });

  factory PluginRegistryIndex.fromJson(
    Object? decoded, {
    required Uri manifestUrl,
    bool verifyUrls = true,
  }) {
    if (decoded is! Map) {
      throw const PluginRegistryException('Index must be a JSON object.');
    }
    final hostApi = _requirePositiveInt(decoded, 'hostApi');
    final generation = _requireNonNegInt(decoded, 'generation');
    final rawGeneratedAt = decoded['generatedAt'];
    final generatedAt = rawGeneratedAt is String && rawGeneratedAt.isNotEmpty
        ? rawGeneratedAt
        : null;
    final signature = _requireString(decoded, 'signature');
    final rawPlugins = decoded['plugins'];
    if (rawPlugins is! Map) {
      throw const PluginRegistryException('Index must contain a plugins map.');
    }
    final isDefault =
        manifestUrl == defaultPluginRegistryIndexUrl(hostApi: hostApi);
    final policy = !verifyUrls
        ? UpdateUrlPolicy.forManifest(manifestUrl)
        : isDefault
        ? const UpdateUrlPolicy()
        : UpdateUrlPolicy.forManifest(manifestUrl);
    final plugins = <String, PluginRegistryEntry>{};
    for (final MapEntry(:key, :value) in rawPlugins.entries) {
      if (key is! String || value is! Map) {
        throw const PluginRegistryException('Malformed plugin entry.');
      }
      final entry = PluginRegistryEntry.fromJson(
        value,
        hostApi: hostApi,
        urlPolicy: policy,
        expectedId: key,
      );
      plugins[key] = entry;
    }
    return PluginRegistryIndex(
      hostApi: hostApi,
      generation: generation,
      generatedAt: generatedAt,
      plugins: Map.unmodifiable(plugins),
      signature: signature,
    );
  }

  final int hostApi;
  final int generation;
  final String? generatedAt;
  final Map<String, PluginRegistryEntry> plugins;
  final String signature;

  bool verifySignature({String publicKey = updatePublicKey}) {
    if (!UpdateSignature.verify(
      payload: PluginRegistrySignature.indexPayload(
        hostApi: hostApi,
        generation: generation,
        entries: plugins.values,
      ),
      signature: signature,
      publicKey: publicKey,
    )) {
      return false;
    }
    for (final entry in plugins.values) {
      if (!entry.verifySignature(publicKey: publicKey)) return false;
    }
    return true;
  }

  Map<String, Object?> toJson() => {
    'hostApi': hostApi,
    'generation': generation,
    'generatedAt': ?generatedAt,
    'plugins': {
      for (final key in plugins.keys.toList()..sort())
        key: plugins[key]!.toJson(),
    },
    'signature': signature,
  };
}

/// Structured representation of `InstalledPluginRecord.resolvedRef` for
/// official `bundled:<id>` plugins.
///
/// Legacy records stored the bare literal `'bundled'`, for which [tryParse]
/// returns `null` so startup synchronization cleanly re-extracts them.
class BundledPluginRef {
  const BundledPluginRef({
    required this.isRegistry,
    required this.hostApi,
    required this.runtimeVersion,
    required this.generation,
    this.rev,
  });

  final bool isRegistry;
  final int hostApi;
  final String runtimeVersion;
  final int generation;
  final String? rev;

  static String bundled(int hostApi, String runtimeVersion, {String? rev}) =>
      rev == null || rev.isEmpty
      ? 'bundled:api$hostApi:$runtimeVersion'
      : 'bundled:api$hostApi:$runtimeVersion:$rev';

  static String registry(
    int hostApi,
    String runtimeVersion,
    int generation,
    String rev,
  ) => 'registry:api$hostApi:$runtimeVersion:$generation:$rev';

  static BundledPluginRef? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length < 3) return null;
    final kind = parts[0];
    final apiStr = parts[1];
    if (!apiStr.startsWith('api')) return null;
    final hostApi = int.tryParse(apiStr.substring(3));
    if (hostApi == null || hostApi <= 0) return null;
    final runtimeVersion = parts[2];
    if (runtimeVersion.isEmpty) return null;
    if (kind == 'bundled') {
      if (parts.length == 3) {
        return BundledPluginRef(
          isRegistry: false,
          hostApi: hostApi,
          runtimeVersion: runtimeVersion,
          generation: 0,
        );
      }
      if (parts.length == 4 && _revPattern.hasMatch(parts[3])) {
        return BundledPluginRef(
          isRegistry: false,
          hostApi: hostApi,
          runtimeVersion: runtimeVersion,
          generation: 0,
          rev: parts[3],
        );
      }
      return null;
    }
    if (kind == 'registry' && parts.length == 5) {
      final generation = int.tryParse(parts[3]);
      final rev = parts[4];
      if (generation == null || generation < 0 || !_revPattern.hasMatch(rev)) {
        return null;
      }
      return BundledPluginRef(
        isRegistry: true,
        hostApi: hostApi,
        runtimeVersion: runtimeVersion,
        generation: generation,
        rev: rev,
      );
    }
    return null;
  }
}

/// Returns `true` when [source] is an unpinned official monorepo GitHub URL
/// produced by older builds' `update()` flow for [pluginId].
///
/// Explicitly pinned `@ref` sources are left untouched.
bool isLegacyOfficialGitHubSource(String source, String pluginId) =>
    source.trim() == 'github:baocode-dev/baocode/kernels/plugins/$pluginId';

/// Computes a deterministic 16-hex-char content revision over the files in
/// [packageDir], ignoring `node_modules`, `test`, `dist`, `.DS_Store`, and
/// `*.test.*` files.
String computePluginContentRev(String packageDir) {
  final root = Directory(packageDir);
  final files = <({String rel, File file})>[];
  void walk(Directory dir, String prefix) {
    if (!dir.existsSync()) return;
    final children = dir.listSync(followLinks: false)
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    for (final entity in children) {
      final name = p.basename(entity.path);
      if (name == 'node_modules' ||
          name == 'test' ||
          name == 'dist' ||
          name == '.DS_Store' ||
          name == '.git' ||
          name.contains('.test.')) {
        continue;
      }
      final rel = prefix.isEmpty ? name : '$prefix/$name';
      if (entity is Directory) {
        walk(entity, rel);
      } else if (entity is File) {
        files.add((rel: rel, file: entity));
      }
    }
  }

  walk(root, '');
  files.sort((a, b) => a.rel.compareTo(b.rel));
  final builder = BytesBuilder(copy: false);
  for (final entry in files) {
    final bytes = entry.file.readAsBytesSync();
    builder
      ..add(utf8.encode(entry.rel))
      ..addByte(0)
      ..add(utf8.encode('${bytes.length}'))
      ..addByte(0)
      ..add(bytes);
  }
  return '${crypto.sha256.convert(builder.takeBytes())}'.substring(0, 16);
}

final _idPattern = RegExp(r'^[a-z0-9][a-z0-9-]{0,62}$');
final _revPattern = RegExp(r'^[0-9a-f]{8,64}$');
final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

String _requireString(Map<Object?, Object?> map, String key) {
  final value = map[key];
  if (value is! String || value.trim().isEmpty) {
    throw PluginRegistryException('Missing or invalid "$key".');
  }
  return value.trim();
}

int _requirePositiveInt(Map<Object?, Object?> map, String key) {
  final value = map[key];
  if (value is! int || value <= 0) {
    throw PluginRegistryException('"$key" must be a positive integer.');
  }
  return value;
}

int _requireNonNegInt(Map<Object?, Object?> map, String key) {
  final value = map[key];
  if (value is! int || value < 0) {
    throw PluginRegistryException('"$key" must be a non-negative integer.');
  }
  return value;
}
