import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart' show AppPaths;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../../platform/data_dir.dart'
    show
        DataDirectory,
        expandDataDirectory,
        removeLegacyManagedSkill,
        writeFileAtomically;
import '../claude_code/claude_environment.dart';
import 'plugin_icon.dart' show maxPluginIconBytes;
import 'plugin_locales.dart';
import 'plugin_manifest.dart';
import 'plugin_skill.dart';

const _recommendedMaxIconBytes = 64 * 1024;

final _foreignObjectPattern = RegExp(r'<foreignObject\b', caseSensitive: false);
final _dataImagePattern = RegExp(r'data:image/', caseSensitive: false);
final _secretKeyPattern = RegExp(
  r'(?:api|auth|access|refresh|bearer|session|oauth|personal|github|pat)[_-]?token'
  r'|^token$'
  r'|(?:api|access|auth|private|secret)[_-]?key'
  r'|secret|password|passwd',
  caseSensitive: false,
);

bool _started = false;

/// Registers plugin tools once on desktop outside `FLUTTER_TEST` and installs
/// or refreshes the built-in `baocode-plugins` skill asynchronously.
void startPluginTools(void Function() register) {
  if (_started || Platform.environment.containsKey('FLUTTER_TEST')) return;
  _started = true;
  unawaited(installPluginSkill());
  register();
}

/// Writes `SKILL.md` for [PluginSkill] into BaoCode's managed skills
/// directory (`<DataDirectory>/bundled-skills/.claude/skills/baocode-plugins/`),
/// or `<configDir>/skills/baocode-plugins/` when [configDir] is supplied.
Future<void> installPluginSkill({String? configDir}) async {
  try {
    final file = File(
      configDir != null
          ? p.join(configDir, 'skills', PluginSkill.name, 'SKILL.md')
          : p.join(
              DataDirectory.current.bundledSkillsDir,
              '.claude',
              'skills',
              PluginSkill.name,
              'SKILL.md',
            ),
    );
    final existing = await file.exists() ? await file.readAsString() : null;
    final text = PluginSkill.text();
    if (PluginSkill.stale(existing, text)) {
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, text);
    }
    if (configDir == null) {
      await removeLegacyManagedSkill(
        legacyConfigDir: await ClaudeEnvironment.configDir(),
        name: PluginSkill.name,
        marker: PluginSkill.marker,
      );
    }
  } on Object catch (error) {
    debugPrint('The plugin skill was not written: $error');
  }
}

/// Performs pure read-only static validation of a local plugin directory.
Future<Map<String, Object?>> validatePluginDirectory(
  String rawPath, {
  String? cwd,
  String? homeDir,
}) async {
  final errors = <String>[];
  final warnings = <String>[];

  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) {
    return {
      'valid': false,
      'errors': ['path must be a non-empty string.'],
      'warnings': warnings,
    };
  }
  if (trimmed.contains('\x00')) {
    return {
      'valid': false,
      'errors': ['path contains a null byte.'],
      'warnings': warnings,
    };
  }

  final home = homeDir ?? AppPaths.home(Platform.environment);
  final expanded = home.isEmpty ? trimmed : expandDataDirectory(trimmed, home);
  final resolvedInput = (cwd != null && cwd.trim().isNotEmpty)
      ? p.join(cwd, expanded)
      : expanded;
  final normalizedDir = p.normalize(p.absolute(resolvedInput));
  final dir = Directory(normalizedDir);

  if (!dir.existsSync()) {
    return {
      'valid': false,
      'errors': ['Directory does not exist: "$normalizedDir".'],
      'warnings': warnings,
    };
  }

  final String realRoot;
  try {
    realRoot = dir.resolveSymbolicLinksSync();
  } on FileSystemException catch (error) {
    return {
      'valid': false,
      'errors': ['Could not resolve directory "$normalizedDir": $error'],
      'warnings': warnings,
    };
  }

  final manifestFile = File(p.join(normalizedDir, 'package.json'));
  if (!manifestFile.existsSync()) {
    return {
      'valid': false,
      'errors': ['No package.json found in "$normalizedDir".'],
      'warnings': warnings,
    };
  }
  try {
    final realManifest = manifestFile.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realManifest)) {
      return {
        'valid': false,
        'errors': ['package.json resolves outside the plugin directory.'],
        'warnings': warnings,
      };
    }
  } on FileSystemException catch (error) {
    return {
      'valid': false,
      'errors': ['Could not inspect package.json: $error'],
      'warnings': warnings,
    };
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(await manifestFile.readAsString());
  } on Object catch (error) {
    return {
      'valid': false,
      'errors': ['Invalid package.json: $error'],
      'warnings': warnings,
    };
  }
  if (decoded is! Map) {
    return {
      'valid': false,
      'errors': ['package.json must be a JSON object.'],
      'warnings': warnings,
    };
  }

  for (final section in const ['dependencies', 'optionalDependencies']) {
    final deps = decoded[section];
    if (deps is! Map) continue;
    for (final MapEntry(:key, :value) in deps.entries) {
      if (key is String &&
          value is String &&
          value.trim().startsWith('workspace:')) {
        errors.add(
          '$section.$key uses "${value.trim()}". Replace workspace: ranges '
          'with a published version, or move @baocode/kernel-sdk / '
          '@baocode/kernel-acp to peerDependencies.',
        );
      }
    }
  }

  final (:locales, :hasLocalesDir) = _validateLocales(
    normalizedDir: normalizedDir,
    realRoot: realRoot,
    errors: errors,
    warnings: warnings,
  );

  KernelPluginManifest? manifest;
  try {
    manifest = KernelPluginManifest.parse(
      decoded,
      packageDir: normalizedDir,
      fileExists: (path) => File(path).existsSync(),
      locales: locales,
    );
  } on FormatException catch (error) {
    errors.add(error.message);
  }

  if (manifest != null) {
    _validateEntry(
      normalizedDir: normalizedDir,
      realRoot: realRoot,
      entry: manifest.entry,
      errors: errors,
    );
    _validateSecretHints(manifest, warnings);
    _validateActions(manifest, decoded['baocode'], warnings);
  }

  final rawBaocode = decoded['baocode'];
  if (rawBaocode is Map && manifest != null) {
    _validateLocalizedPlaceholders(rawBaocode, locales, warnings);
    final validatedIcons = <String>[];
    _validateIcons(
      rawIcon: rawBaocode['icon'],
      normalizedDir: normalizedDir,
      realRoot: realRoot,
      errors: errors,
      warnings: warnings,
      validatedIcons: validatedIcons,
    );
    final rawFiles = decoded['files'];
    if (manifest.skillsDir case final skillsDir?) {
      _validateSkillsDir(
        normalizedDir: normalizedDir,
        realRoot: realRoot,
        skillsDir: skillsDir,
        errors: errors,
        warnings: warnings,
      );
      if (rawFiles is List && !_filesCovers(rawFiles, '$skillsDir/SKILL.md')) {
        warnings.add(
          'package.json "files" omits "$skillsDir"; add it so bundled skills '
          'are included when publishing.',
        );
      }
    }
    if (hasLocalesDir &&
        rawFiles is List &&
        !_filesCovers(rawFiles, 'locales/en.json')) {
      warnings.add(
        'package.json "files" omits "locales"; add it so translation files '
        'are included when publishing.',
      );
    }
    if (rawFiles is List && validatedIcons.isNotEmpty) {
      for (final iconRel in validatedIcons) {
        if (!_filesCovers(rawFiles, iconRel)) {
          warnings.add(
            'package.json "files" omits "$iconRel"; add it so the icon is '
            'included when publishing.',
          );
        }
      }
    }
  }

  return {
    'valid': errors.isEmpty,
    'errors': errors,
    'warnings': warnings,
    if (manifest != null)
      'manifest': {
        'apiVersion': manifest.apiVersion,
        'minAppVersion': ?manifest.minAppVersion,
        'id': manifest.id,
        'label': manifest.label,
        'version': manifest.version,
        'entry': manifest.entry,
        'protocolMode': manifest.protocolMode,
        'supportsRemote': manifest.supportsRemote,
        if (manifest.legacyKernelIds.isNotEmpty)
          'legacyKernelIds': manifest.legacyKernelIds,
        'skillsDir': ?manifest.skillsDir,
        'capabilities': [for (final cap in manifest.capabilities) cap.name],
        'hasRuntimeDependencies': manifest.hasRuntimeDependencies,
      },
  };
}

void _validateEntry({
  required String normalizedDir,
  required String realRoot,
  required String entry,
  required List<String> errors,
}) {
  final String full;
  try {
    full = KernelPluginManifest.resolveContainedPath(
      normalizedDir,
      entry,
      label: 'entry',
    );
  } on FormatException catch (error) {
    errors.add(error.message);
    return;
  }
  final type = FileSystemEntity.typeSync(full, followLinks: true);
  if (type != FileSystemEntityType.file) {
    errors.add('Plugin entry file "$entry" does not exist.');
    return;
  }
  try {
    final realEntry = File(full).resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realEntry)) {
      errors.add(
        'Plugin entry file "$entry" resolves outside the package directory.',
      );
    }
  } on FileSystemException {
    errors.add('Plugin entry file "$entry" could not be resolved.');
  }
}

void _validateIcons({
  required Object? rawIcon,
  required String normalizedDir,
  required String realRoot,
  required List<String> errors,
  required List<String> warnings,
  required List<String> validatedIcons,
}) {
  if (rawIcon == null) {
    warnings.add(
      'No baocode.icon declared. Add a colorful SVG icon (<= 64 KB) so the '
      'plugin is recognizable in the sidebar and model picker.',
    );
    return;
  }
  if (rawIcon is! Map) {
    errors.add('baocode.icon must be an object.');
    return;
  }

  final brand = _nonEmptyString(rawIcon['brand']);
  final svg = _nonEmptyString(rawIcon['svg']);
  final image = _nonEmptyString(rawIcon['image']);

  if (brand == null && svg == null && image == null) {
    warnings.add('baocode.icon should declare "svg", "image", or "brand".');
    return;
  }

  void checkFile(String rawRel, {required String label, required bool isSvg}) {
    final String normalizedRel;
    final String full;
    try {
      normalizedRel = KernelPluginManifest.normalizeContainedRelativePath(
        rawRel,
        label: label,
      );
      full = KernelPluginManifest.resolveContainedPath(
        normalizedDir,
        normalizedRel,
        label: label,
      );
    } on FormatException catch (error) {
      errors.add(error.message);
      return;
    }

    final file = File(full);
    final FileStat stat;
    try {
      stat = file.statSync();
    } on FileSystemException {
      errors.add('Plugin $label file "$rawRel" could not be read.');
      return;
    }
    if (stat.type != FileSystemEntityType.file) {
      errors.add('Plugin $label file "$rawRel" does not exist.');
      return;
    }
    try {
      final realFile = file.resolveSymbolicLinksSync();
      if (!p.isWithin(realRoot, realFile)) {
        errors.add(
          'Plugin $label file "$rawRel" resolves outside the package directory.',
        );
        return;
      }
    } on FileSystemException {
      errors.add('Plugin $label file "$rawRel" could not be resolved.');
      return;
    }

    validatedIcons.add(normalizedRel);

    if (stat.size <= 0) {
      errors.add('Plugin $label file "$rawRel" is empty.');
      return;
    }
    if (stat.size > maxPluginIconBytes) {
      errors.add(
        'Plugin $label file "$rawRel" exceeds the 256 KB limit '
        '(${stat.size} bytes).',
      );
      return;
    }
    if (stat.size > _recommendedMaxIconBytes) {
      warnings.add(
        'Plugin $label file "$rawRel" is larger than the recommended 64 KB '
        '(${stat.size} bytes).',
      );
    }

    if (isSvg) {
      try {
        final content = const Utf8Decoder(allowMalformed: true)
            .convert(file.readAsBytesSync());
        if (_foreignObjectPattern.hasMatch(content)) {
          warnings.add(
            'Plugin $label "$rawRel" contains <foreignObject>, which is not '
            'supported by the SVG renderer.',
          );
        }
        if (_dataImagePattern.hasMatch(content)) {
          warnings.add(
            'Plugin $label "$rawRel" contains embedded data:image/ data; '
            'prefer pure vector SVG paths.',
          );
        }
      } on FileSystemException {
        errors.add('Plugin $label file "$rawRel" could not be read.');
      }
    }
  }

  if (svg != null) {
    checkFile(svg, label: 'icon', isSvg: true);
  } else if (image != null) {
    checkFile(image, label: 'icon', isSvg: false);
  }

  if (rawIcon.containsKey('svgDark') && rawIcon['svgDark'] != null) {
    final svgDark = _nonEmptyString(rawIcon['svgDark']);
    if (svgDark == null) {
      errors.add('baocode.icon.svgDark must be a non-empty string.');
    } else {
      checkFile(svgDark, label: 'icon.svgDark', isSvg: true);
    }
  }

  if (rawIcon.containsKey('imageDark') && rawIcon['imageDark'] != null) {
    final imageDark = _nonEmptyString(rawIcon['imageDark']);
    if (imageDark == null) {
      errors.add('baocode.icon.imageDark must be a non-empty string.');
    } else {
      checkFile(imageDark, label: 'icon.imageDark', isSvg: false);
    }
  }
}

void _validateSecretHints(
  KernelPluginManifest manifest,
  List<String> warnings,
) {
  for (final field in manifest.configSchema) {
    if (field.secret || field.type != PluginConfigFieldType.string) continue;
    if (_secretKeyPattern.hasMatch(field.key)) {
      warnings.add(
        'configSchema.${field.key} looks like a credential; consider setting '
        '"secret": true so it is stored securely.',
      );
    }
  }
}

({Map<String, Map<String, String>> locales, bool hasLocalesDir})
_validateLocales({
  required String normalizedDir,
  required String realRoot,
  required List<String> errors,
  required List<String> warnings,
}) {
  final localesPath = p.join(normalizedDir, 'locales');
  if (FileSystemEntity.isLinkSync(localesPath)) {
    warnings.add('locales/ is a symlink and will be ignored.');
    return (locales: const {}, hasLocalesDir: false);
  }
  final localesDir = Directory(localesPath);
  if (!localesDir.existsSync()) {
    return (locales: const {}, hasLocalesDir: false);
  }
  final String realLocales;
  try {
    realLocales = localesDir.resolveSymbolicLinksSync();
  } on FileSystemException {
    errors.add('locales/ directory could not be resolved.');
    return (locales: const {}, hasLocalesDir: true);
  }
  if (!p.isWithin(realRoot, realLocales)) {
    errors.add('locales/ resolves outside the package directory.');
    return (locales: const {}, hasLocalesDir: true);
  }

  final tables = <String, Map<String, String>>{};
  for (final entity in localesDir.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (FileSystemEntity.isLinkSync(entity.path)) {
      warnings.add('locales/$name is a symlink and will be ignored.');
      continue;
    }
    if (entity is! File) continue;
    if (!pluginLocaleFileNamePattern.hasMatch(name)) {
      warnings.add(
        'locales/$name does not match ^[A-Za-z0-9_-]+\\.json\$ and will be ignored.',
      );
      continue;
    }
    final FileStat stat;
    try {
      stat = entity.statSync();
    } on FileSystemException {
      errors.add('locales/$name could not be read.');
      continue;
    }
    if (stat.size > maxPluginLocaleFileBytes) {
      errors.add(
        'locales/$name exceeds the 256 KB limit (${stat.size} bytes).',
      );
      continue;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(entity.readAsStringSync());
    } on Object catch (error) {
      errors.add('locales/$name is not valid JSON: $error');
      continue;
    }
    if (decoded is! Map) {
      errors.add(
        'locales/$name must be a JSON object mapping keys to strings.',
      );
      continue;
    }
    final table = <String, String>{};
    for (final MapEntry(:key, :value) in decoded.entries) {
      if (key is String && value is String) {
        table[key] = value;
      } else {
        warnings.add(
          'locales/$name entry "$key" is not a string and was skipped.',
        );
      }
    }
    final tag = LocalizedText.normalizeLocale(
      name.substring(0, name.length - '.json'.length),
    );
    if (tag.isNotEmpty) tables[tag] = table;
  }
  return (locales: tables, hasLocalesDir: true);
}

void _validateLocalizedPlaceholders(
  Map<Object?, Object?> baocode,
  Map<String, Map<String, String>> locales,
  List<String> warnings,
) {
  void check(String field, Object? raw) {
    final key = LocalizedText.placeholderKeyOf(raw);
    if (key == null) return;
    final found = locales.values.any((table) {
      final value = table[key];
      return value != null && value.trim().isNotEmpty;
    });
    if (!found) {
      warnings.add(
        '$field references "%$key%" which was not found in locales/*.json.',
      );
    }
  }

  check('baocode.label', baocode['label']);
  check('baocode.description', baocode['description']);
  if (baocode['cli'] case final Map cli) {
    check('baocode.cli.loginHint', cli['loginHint']);
  }
  if (baocode['configSchema'] case final Map schema) {
    for (final MapEntry(:key, :value) in schema.entries) {
      if (key is! String || value is! Map) continue;
      check('configSchema.$key.title', value['title']);
      check('configSchema.$key.description', value['description']);
      check('configSchema.$key.placeholder', value['placeholder']);
      check('configSchema.$key.group', value['group']);
      if (value['enumLabels'] case final Map labels) {
        for (final MapEntry(key: ek, value: ev) in labels.entries) {
          check('configSchema.$key.enumLabels.$ek', ev);
        }
      }
    }
  }
  if (baocode['actions'] case final List actions) {
    for (var i = 0; i < actions.length; i++) {
      final action = actions[i];
      if (action is! Map) continue;
      check('baocode.actions[$i].label', action['label']);
      check('baocode.actions[$i].confirm', action['confirm']);
      check('baocode.actions[$i].busyLabel', action['busyLabel']);
    }
  }
}

void _validateActions(
  KernelPluginManifest manifest,
  Object? rawBaocode,
  List<String> warnings,
) {
  final seen = <String>{};
  for (final action in manifest.actions) {
    if (!seen.add(action.id)) {
      warnings.add('Duplicate action id "${action.id}" in baocode.actions.');
    }
  }
  if (rawBaocode case {'actions': final List rawActions}) {
    for (final item in rawActions) {
      if (item is! Map) continue;
      final style = item['style'];
      if (style != null &&
          style != 'default' &&
          style != 'primary' &&
          style != 'danger') {
        warnings.add(
          'Unknown action style "$style" for "${item['id']}"; expected '
          '"default", "primary", or "danger".',
        );
      }
    }
  }
}

void _validateSkillsDir({
  required String normalizedDir,
  required String realRoot,
  required String skillsDir,
  required List<String> errors,
  required List<String> warnings,
}) {
  final String full;
  try {
    full = KernelPluginManifest.resolveContainedPath(
      normalizedDir,
      skillsDir,
      label: 'skillsDir',
    );
  } on FormatException catch (error) {
    errors.add(error.message);
    return;
  }
  if (FileSystemEntity.isLinkSync(full)) {
    errors.add('Plugin skills directory "$skillsDir" must not be a symlink.');
    return;
  }
  final dir = Directory(full);
  if (!dir.existsSync()) {
    errors.add('Plugin skills directory "$skillsDir" does not exist.');
    return;
  }
  try {
    final realSkills = dir.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realSkills)) {
      errors.add(
        'Plugin skills directory "$skillsDir" resolves outside the package directory.',
      );
      return;
    }
  } on FileSystemException {
    errors.add('Plugin skills directory "$skillsDir" could not be resolved.');
    return;
  }
  var count = 0;
  for (final entity in dir.listSync(followLinks: false)) {
    if (entity is! Directory) continue;
    final name = p.basename(entity.path);
    if (name.startsWith('.')) continue;
    if (File(p.join(entity.path, 'SKILL.md')).existsSync()) count++;
  }
  if (count == 0) {
    warnings.add(
      'Plugin skills directory "$skillsDir" contains no <skill>/SKILL.md files.',
    );
  }
}

bool _filesCovers(List<Object?> files, String normalizedRel) {
  for (final entry in files) {
    if (entry is! String) continue;
    var pattern = entry.trim().replaceAll('\\', '/');
    if (pattern.isEmpty || pattern.startsWith('!')) continue;
    while (pattern.startsWith('./')) {
      pattern = pattern.substring(2);
    }
    while (pattern.endsWith('/') && pattern.length > 1) {
      pattern = pattern.substring(0, pattern.length - 1);
    }
    if (pattern == '.' || pattern == '*' || pattern == '**') return true;
    if (pattern == normalizedRel || normalizedRel.startsWith('$pattern/')) {
      return true;
    }
    if (pattern.contains('*') || pattern.contains('?')) {
      final regex = _globToRegExp(pattern);
      if (regex.hasMatch(normalizedRel)) return true;
    }
  }
  return false;
}

RegExp _globToRegExp(String pattern) {
  final buffer = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final ch = pattern[i];
    if (ch == '*') {
      if (i + 1 < pattern.length && pattern[i + 1] == '*') {
        buffer.write('.*');
        i++;
      } else {
        buffer.write('[^/]*');
      }
    } else if (ch == '?') {
      buffer.write('[^/]');
    } else {
      buffer.write(RegExp.escape(ch));
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString());
}

String? _nonEmptyString(Object? raw) => switch (raw) {
  final String value when value.trim().isNotEmpty => value.trim(),
  _ => null,
};
