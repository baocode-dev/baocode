import 'package:flutter/widgets.dart';

Widget Function(double size, Color color)? buildFilePluginIcon(
  String packageDir,
  String relativePath, {
  required bool isSvg,
  String? darkRelativePath,
  bool? monochrome,
  bool forceMonochrome = false,
}) => null;

void invalidatePluginIconCache([String? packageDir]) {}
