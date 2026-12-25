import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;

import 'plugin_icon.dart';
import 'plugin_manifest.dart';

const _maxMonochromeCacheEntries = 256;
const _maxIconBuilderCacheEntries = 256;
final LinkedHashMap<String, bool> _monochromeCache =
    LinkedHashMap<String, bool>();

typedef _IconBuilderKey = (
  String packageDir,
  String relativePath,
  bool isSvg,
  String? darkRelativePath,
  bool? monochrome,
  bool forceMonochrome,
);

final LinkedHashMap<_IconBuilderKey, Widget Function(double size, Color color)>
_iconBuilderCache =
    LinkedHashMap<_IconBuilderKey, Widget Function(double size, Color color)>();

/// Clears cached icon builders and SVG monochrome detection for [packageDir],
/// or all entries when [packageDir] is null.
void invalidatePluginIconCache([String? packageDir]) {
  if (packageDir == null) {
    _iconBuilderCache.clear();
    _monochromeCache.clear();
    return;
  }
  _iconBuilderCache.removeWhere((key, _) => key.$1 == packageDir);
  _monochromeCache.clear();
}

final _xmlCommentPattern = RegExp(r'<!--[\s\S]*?-->');
final _paintAttrPattern = RegExp(
  r'''(?<![\w-])(fill|stroke|stop-color)\s*=\s*(?:"([^"]*)"|'([^']*)')''',
  caseSensitive: false,
);
final _inlineStyleAttrPattern = RegExp(
  r'''(?<![\w-])style\s*=\s*(?:"([^"]*)"|'([^']*)')''',
  caseSensitive: false,
);
final _styleBlockPattern = RegExp(
  r'<style\b[^>]*>([\s\S]*?)</style>',
  caseSensitive: false,
);
final _cssPaintDeclPattern = RegExp(
  r'''(?<![\w-])(fill|stroke|stop-color)\s*:\s*([^;}"'!]*)''',
  caseSensitive: false,
);

/// Returns whether [svg] should be tinted with the caller's foreground color.
///
/// Precedence: explicit [override] from the manifest wins, then
/// [forceMonochrome], then automatic detection. Auto-detection returns true
/// only when [svg] specifies `currentColor` and contains no explicit color
/// value other than `none`, `transparent`, `inherit`, or `currentColor`.
@visibleForTesting
bool isMonochromeSvg(
  String svg, {
  bool? override,
  bool forceMonochrome = false,
}) {
  if (override != null) return override;
  if (forceMonochrome) return true;
  final stripped = svg.replaceAll(_xmlCommentPattern, '');
  var hasCurrentColor = false;

  bool? classify(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty ||
        value == 'none' ||
        value == 'transparent' ||
        value == 'inherit') {
      return null;
    }
    if (value == 'currentcolor') {
      hasCurrentColor = true;
      return null;
    }
    return false;
  }

  for (final match in _paintAttrPattern.allMatches(stripped)) {
    final result = classify(match.group(2) ?? match.group(3) ?? '');
    if (result != null) return result;
  }
  for (final match in _inlineStyleAttrPattern.allMatches(stripped)) {
    final css = match.group(1) ?? match.group(2) ?? '';
    for (final decl in _cssPaintDeclPattern.allMatches(css)) {
      final result = classify(decl.group(2) ?? '');
      if (result != null) return result;
    }
  }
  for (final match in _styleBlockPattern.allMatches(stripped)) {
    final css = match.group(1) ?? '';
    for (final decl in _cssPaintDeclPattern.allMatches(css)) {
      final result = classify(decl.group(2) ?? '');
      if (result != null) return result;
    }
  }
  return hasCurrentColor;
}

class _ResolvedIcon {
  const _ResolvedIcon(this.file, {required this.tint});

  final File file;
  final bool tint;
}

Widget Function(double size, Color color)? buildFilePluginIcon(
  String packageDir,
  String relativePath, {
  required bool isSvg,
  String? darkRelativePath,
  bool? monochrome,
  bool forceMonochrome = false,
}) {
  final cacheKey = (
    packageDir,
    relativePath,
    isSvg,
    darkRelativePath,
    monochrome,
    forceMonochrome,
  );
  if (_iconBuilderCache[cacheKey] case final cached?) {
    return cached;
  }

  final String realRoot;
  try {
    realRoot = Directory(packageDir).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }

  final primary = _resolveContainedIcon(
    packageDir,
    realRoot,
    relativePath,
    isSvg: isSvg,
    monochromeOverride: monochrome,
    forceMonochrome: forceMonochrome,
  );
  if (primary == null) return null;

  final dark = darkRelativePath == null
      ? null
      : _resolveContainedIcon(
          packageDir,
          realRoot,
          darkRelativePath,
          isSvg: isSvg,
          monochromeOverride: monochrome,
          forceMonochrome: forceMonochrome,
        );

  Widget builder(double size, Color color) {
    final isDarkSurface = color.computeLuminance() > 0.5;
    final target = (isDarkSurface && dark != null) ? dark : primary;
    if (isSvg) {
      return SvgPicture.file(
        target.file,
        width: size,
        height: size,
        theme: SvgTheme(currentColor: color),
        colorFilter: target.tint
            ? ColorFilter.mode(color, BlendMode.srcIn)
            : null,
        errorBuilder: (_, _, _) =>
            Icon(Icons.hub_outlined, size: size, color: color),
      );
    }
    return Image.file(
      target.file,
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      color: target.tint ? color : null,
      colorBlendMode: target.tint ? BlendMode.srcIn : null,
      errorBuilder: (_, _, _) =>
          Icon(Icons.hub_outlined, size: size, color: color),
    );
  }

  if (_iconBuilderCache.length >= _maxIconBuilderCacheEntries) {
    _iconBuilderCache.remove(_iconBuilderCache.keys.first);
  }
  _iconBuilderCache[cacheKey] = builder;
  return builder;
}

_ResolvedIcon? _resolveContainedIcon(
  String packageDir,
  String realRoot,
  String relativePath, {
  required bool isSvg,
  required bool? monochromeOverride,
  required bool forceMonochrome,
}) {
  final String resolved;
  try {
    resolved = KernelPluginManifest.resolveContainedPath(
      packageDir,
      relativePath,
      label: 'icon',
    );
  } on FormatException {
    return null;
  }

  final file = File(resolved);
  final FileStat stat;
  final String realFile;
  try {
    stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) return null;
    if (stat.size <= 0 || stat.size > maxPluginIconBytes) return null;
    // Also reject symlinks resolving outside the plugin package directory.
    realFile = file.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realFile)) return null;
  } on FileSystemException {
    return null;
  }

  if (!isSvg) {
    return _ResolvedIcon(file, tint: monochromeOverride ?? forceMonochrome);
  }

  if (monochromeOverride != null) {
    return _ResolvedIcon(file, tint: monochromeOverride);
  }
  if (forceMonochrome) {
    return _ResolvedIcon(file, tint: true);
  }

  final cacheKey =
      '$realFile|${stat.modified.microsecondsSinceEpoch}|${stat.size}';
  final cached = _monochromeCache[cacheKey];
  if (cached != null) {
    return _ResolvedIcon(file, tint: cached);
  }

  var tint = false;
  try {
    final content = file.readAsStringSync(encoding: utf8);
    tint = isMonochromeSvg(content);
  } on Object {
    // Missing, unreadable, or non-UTF-8 SVG; errorBuilder handles fallback.
    return _ResolvedIcon(file, tint: false);
  }

  if (_monochromeCache.length >= _maxMonochromeCacheEntries) {
    _monochromeCache.remove(_monochromeCache.keys.first);
  }
  _monochromeCache[cacheKey] = tint;
  return _ResolvedIcon(file, tint: tint);
}
