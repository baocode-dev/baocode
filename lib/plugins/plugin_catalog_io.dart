import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'plugin_catalog.dart';
import 'plugin_models.dart';

Future<LocalFolderInstallKind> classifyLocalPluginFolder(
  String folderPath,
) async {
  final dir = Directory(p.normalize(p.absolute(folderPath)));
  if (!dir.existsSync()) return LocalFolderInstallKind.invalid;
  if (File(p.join(dir.path, 'plugin.json')).existsSync()) {
    return LocalFolderInstallKind.runtimePlugin;
  }
  if (File(p.join(dir.path, 'SKILL.md')).existsSync()) {
    return LocalFolderInstallKind.skillPlugin;
  }
  return LocalFolderInstallKind.invalid;
}

Future<List<OfficialCatalogEntry>> fetchOfficialCatalog(
  String registrySource,
) async {
  final trimmed = registrySource.trim();
  if (trimmed.isEmpty) return const [];
  final rawText = await _readResourceText(trimmed, defaultFile: 'registry.json');
  final decoded = jsonDecode(rawText);
  final rawList = switch (decoded) {
    {'plugins': final List<Object?> list} => list,
    final List<Object?> list => list,
    _ => throw const FormatException(
      'Invalid registry.json: expected {"plugins": [...]}',
    ),
  };
  return [
    for (final item in rawList)
      if (item is Map)
        ?OfficialCatalogEntry.tryParse({
          for (final kv in item.entries) '${kv.key}': kv.value,
        }),
  ];
}

Future<String?> installCatalogEntry({
  required String registrySource,
  required OfficialCatalogEntry entry,
  required PluginController controller,
}) async {
  final base = _resolveRegistryBase(registrySource.trim());
  if (entry.kind == CatalogPluginKind.skill) {
    final rel =
        entry.markdownPath ??
        (entry.basePath != null
            ? '${entry.basePath}/SKILL.md'
            : 'skills/${entry.id}/SKILL.md');
    return _readRelativeText(base, rel);
  }

  // Runtime plugin: if local directory source, install directly from disk.
  if (!base.isRemote) {
    final pluginDir = p.normalize(
      p.join(base.localDir!, entry.basePath ?? 'plugins/${entry.id}'),
    );
    if (!p.isWithin(base.localDir!, pluginDir) &&
        !p.equals(base.localDir!, pluginDir)) {
      throw const FormatException('Plugin path escapes local registry root.');
    }
    await controller.installFromDirectory(pluginDir);
    return null;
  }

  // Remote HTTP(S) source: stage declared files into a temporary directory,
  // validate & install into `<data>/plugins/<id>`, then clean up temp dir.
  final relRoot = entry.basePath ?? 'plugins/${entry.id}';
  final filesToFetch = entry.files.isNotEmpty
      ? entry.files
      : const ['plugin.json', 'index.ts'];
  final tempDir = await Directory.systemTemp.createTemp(
    'baocode-catalog-${entry.id}-',
  );
  try {
    for (final relFile in filesToFetch) {
      if (p.isAbsolute(relFile) || relFile.split('/').contains('..')) {
        throw FormatException('Unsafe file path in registry entry: $relFile');
      }
      final content = await _readRelativeText(base, '$relRoot/$relFile');
      final target = File(p.normalize(p.join(tempDir.path, relFile)));
      if (!p.isWithin(tempDir.path, target.path)) {
        throw FormatException('Unsafe file path in registry entry: $relFile');
      }
      await target.parent.create(recursive: true);
      await target.writeAsString(content);
    }
    await controller.installFromDirectory(tempDir.path);
    return null;
  } finally {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  }
}

class _RegistryBase {
  const _RegistryBase.remote(this.baseUri) : localDir = null;
  const _RegistryBase.local(this.localDir) : baseUri = null;

  final Uri? baseUri;
  final String? localDir;
  bool get isRemote => baseUri != null;
}

_RegistryBase _resolveRegistryBase(String source) {
  final uri = Uri.tryParse(source);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final path = uri.path.endsWith('.json')
        ? uri.path.substring(0, uri.path.lastIndexOf('/') + 1)
        : (uri.path.endsWith('/') ? uri.path : '${uri.path}/');
    return _RegistryBase.remote(uri.replace(path: path));
  }
  final localPath = uri != null && uri.scheme == 'file'
      ? uri.toFilePath()
      : source;
  final normalized = p.normalize(p.absolute(localPath));
  if (File(normalized).existsSync()) {
    return _RegistryBase.local(p.dirname(normalized));
  }
  return _RegistryBase.local(normalized);
}

Future<String> _readResourceText(
  String source, {
  required String defaultFile,
}) async {
  final uri = Uri.tryParse(source);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final target = uri.path.endsWith('.json')
        ? uri
        : uri.replace(
            path: uri.path.endsWith('/')
                ? '${uri.path}$defaultFile'
                : '${uri.path}/$defaultFile',
          );
    return _httpGetText(target);
  }
  final localPath = uri != null && uri.scheme == 'file'
      ? uri.toFilePath()
      : source;
  final normalized = p.normalize(p.absolute(localPath));
  final file = Directory(normalized).existsSync()
      ? File(p.join(normalized, defaultFile))
      : File(normalized);
  if (!file.existsSync()) {
    throw FileSystemException('Registry index not found', file.path);
  }
  return file.readAsStringSync();
}

Future<String> _readRelativeText(_RegistryBase base, String relative) async {
  final trimmed = relative.trim();
  final directUri = Uri.tryParse(trimmed);
  if (directUri != null &&
      (directUri.scheme == 'http' || directUri.scheme == 'https')) {
    return _httpGetText(directUri);
  }
  if (base.isRemote) {
    final cleaned = trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
    return _httpGetText(base.baseUri!.resolve(cleaned));
  }
  final root = base.localDir!;
  final filePath = p.normalize(p.join(root, trimmed));
  if (!p.isWithin(root, filePath)) {
    throw FormatException('Registry file escapes root directory: $relative');
  }
  final file = File(filePath);
  if (!file.existsSync()) {
    throw FileSystemException('Registry asset not found', file.path);
  }
  return file.readAsStringSync();
}

Future<String> _httpGetText(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.getUrl(uri);
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'HTTP ${response.statusCode} fetching $uri',
        uri: uri,
      );
    }
    return await utf8.decodeStream(response);
  } finally {
    client.close(force: true);
  }
}
