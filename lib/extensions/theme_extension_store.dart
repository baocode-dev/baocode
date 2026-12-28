// The on-disk part of theme management, shared by the app and the Dart CLI.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'capabilities/capability_analysis.dart';
import 'gallery/installed_extension.dart';
import 'vsix/extension_files.dart';
import 'vsix/vsix_reader.dart';
import 'vsix/zip_reader.dart';
import 'window/json_state_store.dart' show writeAtomically;

/// Why an extension was not installed.
class ThemeExtensionException implements Exception {
  const ThemeExtensionException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ThemeExtensionStore {
  const ThemeExtensionStore(this.directory, {this.locale});

  final String directory;
  final String? locale;

  String get _listPath => p.join(directory, 'extensions.json');

  Future<List<Map<String, Object?>>> _readList() async {
    final String text;
    try {
      text = await File(_listPath).readAsString();
    } on PathNotFoundException {
      return [];
    }
    final list = jsonDecode(text);
    if (list is! List || list.any((entry) => entry is! Map<String, Object?>)) {
      throw FormatException('Invalid extension list: $_listPath');
    }
    return list.cast<Map<String, Object?>>();
  }

  static String? _idOf(Map<String, Object?> entry) =>
      switch (entry['identifier']) {
        {'id': final String id} => id,
        _ => null,
      };

  String? _folderOf(Map<String, Object?> entry) => switch (entry) {
    {'relativeLocation': final String relative} => p.join(directory, relative),
    {'location': {'path': final String path}} => path,
    _ => null,
  };

  Future<List<InstalledExtension>> getInstalled(Set<String> disabled) async {
    final List<Map<String, Object?>> list;
    try {
      list = await _readList();
    } on Object {
      // Listing is best effort; a mutation must instead preserve a broken index.
      return [];
    }
    final installed = <InstalledExtension>[];
    for (final entry in list) {
      final id = _idOf(entry);
      final folder = _folderOf(entry);
      if (id == null || folder == null) continue;
      final ExtensionPackage package;
      try {
        package = await ExtensionPackage.openFolder(folder, locale: locale);
      } on Object {
        // Its folder gone or unreadable: not installed as far as this goes.
        continue;
      }
      await package.close();
      final metadata = switch (entry['metadata']) {
        final Map<Object?, Object?> map => map,
        _ => const <Object?, Object?>{},
      };
      installed.add(
        InstalledExtension(
          manifest: package.manifest,
          location: folder,
          enabled: !disabled.contains(id.toLowerCase()),
          preRelease: metadata['preRelease'] == true,
          fromGallery: metadata['source'] == 'gallery',
          installedAt: switch (metadata['installedTimestamp']) {
            final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
            _ => null,
          },
        ),
      );
    }
    return installed;
  }

  Future<InstalledExtension> install(
    String vsixPath, {
    ExtensionInstallOptions options = const ExtensionInstallOptions(),
  }) async {
    final list = await _readList();
    final package = await ExtensionPackage.openVsix(vsixPath, locale: locale);
    final manifest = package.manifest;
    final name = manifest.installFolderName;
    final folder = Directory(p.join(directory, name));
    final Directory stage;
    try {
      if (!hasThemes(manifest)) {
        throw ThemeExtensionException(
          '${manifest.id} has no color theme or file icon theme',
        );
      }
      if (manifest.name.isEmpty ||
          manifest.publisher.isEmpty ||
          !_singleName(name)) {
        throw ThemeExtensionException('Invalid extension folder: $name');
      }
      final root = await Directory(directory).create(recursive: true);
      stage = await root.createTemp('.theme-');
      try {
        await _extract((package.files as VsixExtensionFiles).zip, stage.path);
      } catch (_) {
        await _delete(stage);
        rethrow;
      }
    } finally {
      await package.close();
    }

    final now = DateTime.now();
    final removed = _removeFrom(list, manifest.id);
    list.add({
      'identifier': {'id': manifest.id},
      'version': manifest.version,
      'location': {r'$mid': 1, 'path': folder.path, 'scheme': 'file'},
      'relativeLocation': name,
      'metadata': {
        'installedTimestamp': now.millisecondsSinceEpoch,
        'source': options.fromGallery ? 'gallery' : 'vsix',
        'isPreReleaseVersion': manifest.preRelease,
        'preRelease': options.preRelease,
        if (manifest.targetPlatform.isSpecific)
          'targetPlatform': manifest.targetPlatform.id,
      },
    });

    // Even a reinstall of the same version must survive a failed index write.
    Directory? previous;
    try {
      if (await folder.exists()) {
        previous = await folder.rename('${stage.path}.old');
      }
      await stage.rename(folder.path);
      try {
        await writeAtomically(_listPath, jsonEncode(list));
      } catch (_) {
        await _delete(folder);
        rethrow;
      }
    } catch (_) {
      await _delete(stage);
      await previous?.rename(folder.path);
      rethrow;
    }
    if (previous != null) await _delete(previous);
    await _cleanUp(removed, keep: folder.path);
    return InstalledExtension(
      manifest: manifest,
      location: folder.path,
      preRelease: options.preRelease,
      fromGallery: options.fromGallery,
      installedAt: now,
    );
  }

  /// Writes the .vsix's `extension/` entries under [target].
  static Future<void> _extract(ZipReader zip, String target) async {
    const root = VsixExtensionFiles.root;
    final base = p.normalize(p.absolute(target));
    for (final entry in zip.entries) {
      final name = entry.name.replaceAll(r'\', '/');
      if (entry.isDirectory || !name.startsWith(root)) continue;
      final path = p.normalize(p.join(base, name.substring(root.length)));
      if (!p.isWithin(base, path)) continue;
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(await zip.read(entry));
    }
  }

  Future<bool> uninstall(String id) async {
    final list = await _readList();
    final removed = _removeFrom(list, id);
    if (removed.isEmpty) return false;
    await writeAtomically(_listPath, jsonEncode(list));
    await _cleanUp(removed);
    return true;
  }

  static List<Map<String, Object?>> _removeFrom(
    List<Map<String, Object?>> list,
    String id,
  ) {
    final removed = list
        .where((e) => _idOf(e)?.toLowerCase() == id.toLowerCase())
        .toList();
    list.removeWhere(removed.contains);
    return removed;
  }

  static bool _singleName(String name) =>
      !name.contains(RegExp(r'[/\\:\x00-\x1f]'));

  /// A copied index can still point at the old machine's data folder.
  Future<void> _cleanUp(
    List<Map<String, Object?>> removed, {
    String? keep,
  }) async {
    for (final entry in removed) {
      final recorded = _folderOf(entry);
      final version = entry['version'];
      if (recorded == null || version is! String) continue;
      final platform = switch (entry['metadata']) {
        {'targetPlatform': final String target} => '-$target',
        _ => '',
      };
      final name = '${_idOf(entry)!.toLowerCase()}-$version$platform';
      if (!_singleName(name)) continue;
      final path = p.join(directory, name);
      if (p.equals(path, recorded) && (keep == null || !p.equals(path, keep))) {
        await _delete(Directory(path));
      }
    }
  }

  static Future<void> _delete(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // Already absent or in use. The index is authoritative.
    }
  }
}
