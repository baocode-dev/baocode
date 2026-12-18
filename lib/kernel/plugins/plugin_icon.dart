import 'package:flutter/widgets.dart';

import '../../icons/brand_logos.dart';
import 'plugin_icon_stub.dart'
    if (dart.library.io) 'plugin_icon_io.dart'
    as platform;
import 'plugin_manifest.dart';

/// Maximum file size (256 KB) permitted for plugin-bundled icon files.
const maxPluginIconBytes = 256 * 1024;

/// Builds a [KernelOption.iconBuilder]-compatible widget builder for [spec].
///
/// File-backed SVGs preserve their original colors unless they declare only
/// `currentColor`, set `monochrome: true`, or [forceMonochrome] is true (when
/// `monochrome` is null). When `darkRelativePath` is provided, it is chosen
/// automatically whenever the caller's foreground `color` is light
/// (`computeLuminance() > 0.5`).
///
/// Returns null when [spec] is null, unknown, escapes [packageDir], does not
/// exist, or exceeds [maxPluginIconBytes].
Widget Function(double size, Color color)? buildPluginIcon(
  PluginIconSpec? spec, {
  String? packageDir,
  bool forceMonochrome = false,
}) => switch (spec) {
  null => null,
  BrandPluginIcon(:final brand) when BrandLogos.names.containsKey(brand) => (
    size,
    color,
  ) => BrandLogo(brand, size: size, color: color),
  BrandPluginIcon() => null,
  FilePluginIcon(
    :final path,
    :final isSvg,
    :final darkRelativePath,
    :final monochrome,
  )
      when packageDir != null =>
    platform.buildFilePluginIcon(
      packageDir,
      path,
      isSvg: isSvg,
      darkRelativePath: darkRelativePath,
      monochrome: monochrome,
      forceMonochrome: forceMonochrome,
    ),
  FilePluginIcon() => null,
};

/// Drops cached file-backed icon resolution for [packageDir], or all cached
/// plugin icons when [packageDir] is null.
void invalidatePluginIconCache([String? packageDir]) =>
    platform.invalidatePluginIconCache(packageDir);
