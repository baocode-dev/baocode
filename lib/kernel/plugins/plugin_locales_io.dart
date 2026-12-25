import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'plugin_locales.dart';

Map<String, Map<String, String>> loadPluginLocales(String packageDir) {
  final localesPath = p.join(packageDir, 'locales');
  try {
    if (FileSystemEntity.isLinkSync(localesPath)) return const {};
    final localesDir = Directory(localesPath);
    if (!localesDir.existsSync()) return const {};
    final realRoot = Directory(packageDir).resolveSymbolicLinksSync();
    final realLocales = localesDir.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realLocales)) return const {};

    final result = <String, Map<String, String>>{};
    for (final entity in localesDir.listSync(followLinks: false)) {
      if (entity is! File || FileSystemEntity.isLinkSync(entity.path)) continue;
      final name = p.basename(entity.path);
      if (!pluginLocaleFileNamePattern.hasMatch(name)) continue;
      final FileStat stat;
      try {
        stat = entity.statSync();
      } on FileSystemException {
        continue;
      }
      if (stat.type != FileSystemEntityType.file ||
          stat.size < 0 ||
          stat.size > maxPluginLocaleFileBytes) {
        continue;
      }
      final String realFile;
      try {
        realFile = entity.resolveSymbolicLinksSync();
      } on FileSystemException {
        continue;
      }
      if (!p.isWithin(realLocales, realFile)) continue;

      final Object? decoded;
      try {
        decoded = jsonDecode(entity.readAsStringSync());
      } on Object {
        continue;
      }
      if (decoded is! Map) continue;
      final table = <String, String>{};
      for (final MapEntry(:key, :value) in decoded.entries) {
        if (key is String && value is String) {
          table[key] = value;
        }
      }
      if (table.isEmpty) continue;
      final tag = name
          .substring(0, name.length - '.json'.length)
          .trim()
          .toLowerCase()
          .replaceAll('_', '-');
      if (tag.isNotEmpty) {
        result[tag] = Map.unmodifiable(table);
      }
    }
    return result.isEmpty ? const {} : Map.unmodifiable(result);
  } on Object {
    return const {};
  }
}
