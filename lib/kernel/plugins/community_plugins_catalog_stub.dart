import 'community_plugins_catalog.dart';
import 'plugin_manifest.dart';

/// Stub for non-IO platforms where disk caches and `dart:io` HTTP are absent.
Future<CommunityCatalogResult> readCachedCommunityCatalog({
  String? cacheDir,
  Set<String> officialIds = const {},
}) async => (entries: const <CatalogEntry>[], iconDir: null, fromCache: true);

/// Stub for non-IO platforms.
Future<CommunityCatalogResult> fetchCommunityCatalog({
  Uri? primaryFeed,
  Uri? fallbackFeed,
  String? cacheDir,
  Set<String> officialIds = const {},
  Object? client,
}) async => (entries: const <CatalogEntry>[], iconDir: null, fromCache: true);

/// Stub for non-IO platforms.
Future<String?> fetchCommunityReadme(
  CatalogEntry entry,
  String locale, {
  Uri? primaryFeed,
  Uri? fallbackFeed,
  String? cacheDir,
  Object? client,
}) async => null;

/// Stub for non-IO platforms.
Future<String?> readInstalledPluginReadme(String installDir) async => null;
