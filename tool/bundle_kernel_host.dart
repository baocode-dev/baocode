import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/kernel/plugins/plugin_registry.dart'
    show computePluginContentRev;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

/// Pinned Bun version that matches `BunRuntime.pinnedVersion` and
/// `.github/workflows/checks.yml`.
const expectedBunVersion = '1.4.2';

/// Builds `assets/kernel_host/` from `kernels/`:
/// - `runner.js` (`kernels/host/src/runner.ts`)
/// - `sdk.js` (`kernels/sdk/src/index.ts`, for user/third-party plugins)
/// - `acp.js` (`kernels/acp/src/index.ts`, for user/third-party plugins)
/// - `bundled.tar.gz` (deterministic gzipped tar of self-contained official
///   plugins built from `kernels/plugins/*`, each inlining
///   `@baocode/kernel-sdk` and `@baocode/kernel-acp` into `index.js`)
/// - `catalog.json` (`kernels/catalog.json`)
/// - `VERSION` (first 16 hex chars of SHA-256 over the five outputs above)
///
/// Usage:
///   dart run tool/bundle_kernel_host.dart [--check] [--bun /path/to/bun] [--allow-bun-mismatch]
Future<void> main(List<String> args) async {
  var checkOnly = false;
  var allowBunMismatch = false;
  String? bunOverride;
  String? rootOverride;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--check':
        checkOnly = true;
      case '--allow-bun-mismatch':
        allowBunMismatch = true;
      case '--bun':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --bun.');
          exitCode = 2;
          return;
        }
        bunOverride = args[++i];
      case '--root':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --root.');
          exitCode = 2;
          return;
        }
        rootOverride = args[++i];
      case '--help' || '-h':
        stdout.writeln(
          'Usage: dart run tool/bundle_kernel_host.dart '
          '[--check] [--bun /path/to/bun] [--root /path/to/repo] '
          '[--allow-bun-mismatch]',
        );
        return;
      default:
        if (arg.startsWith('--bun=')) {
          bunOverride = arg.substring('--bun='.length);
        } else if (arg.startsWith('--root=')) {
          rootOverride = arg.substring('--root='.length);
        } else {
          stderr.writeln('Unknown argument: $arg');
          exitCode = 2;
          return;
        }
    }
  }

  final root = rootOverride != null
      ? p.normalize(p.absolute(rootOverride))
      : findRepoRoot();
  final kernelsDir = p.join(root, 'kernels');
  final outDir = p.join(root, 'assets', 'kernel_host');

  if (!Directory(kernelsDir).existsSync()) {
    stderr.writeln('kernels/ directory not found at $kernelsDir');
    exitCode = 1;
    return;
  }

  final bun = findBun(bunOverride);
  if (bun == null) {
    stderr.writeln(
      'Could not find bun executable. Pass --bun /path/to/bun or install Bun.',
    );
    exitCode = 1;
    return;
  }

  final bunVersion = _readBunVersion(bun);
  if (bunVersion == null) {
    stderr.writeln('Failed to determine Bun version from $bun.');
    exitCode = 1;
    return;
  }
  if (!allowBunMismatch && bunVersion != expectedBunVersion) {
    stderr.writeln(
      'Bun version mismatch: found $bunVersion at $bun, '
      'expected $expectedBunVersion.',
    );
    stderr.writeln(
      'assets/kernel_host/ must be built with Bun $expectedBunVersion '
      'to match CI (.github/workflows/checks.yml).',
    );
    stderr.writeln(
      'Install Bun $expectedBunVersion, pass --bun /path/to/bun-$expectedBunVersion, '
      'or pass --allow-bun-mismatch to bypass.',
    );
    exitCode = 1;
    return;
  }

  final tempDir = Directory.systemTemp.createTempSync('baocode-kernel-host-');
  try {
    await _bunBuild(
      bun,
      entry: p.join(kernelsDir, 'host', 'src', 'runner.ts'),
      outfile: p.join(tempDir.path, 'runner.js'),
      externals: const ['@baocode/kernel-sdk', '@baocode/kernel-acp'],
      workingDirectory: kernelsDir,
    );
    await _bunBuild(
      bun,
      entry: p.join(kernelsDir, 'sdk', 'src', 'index.ts'),
      outfile: p.join(tempDir.path, 'sdk.js'),
      externals: const [],
      workingDirectory: kernelsDir,
    );
    await _bunBuild(
      bun,
      entry: p.join(kernelsDir, 'acp', 'src', 'index.ts'),
      outfile: p.join(tempDir.path, 'acp.js'),
      externals: const ['@baocode/kernel-sdk'],
      workingDirectory: kernelsDir,
    );

    final stagedPluginsDir = p.join(tempDir.path, 'plugins');
    await buildOfficialPlugins(
      bun,
      kernelsDir: kernelsDir,
      stagingDir: stagedPluginsDir,
    );
    final bundledBytes = buildDeterministicTarGz(Directory(stagedPluginsDir));
    File(p.join(tempDir.path, 'bundled.tar.gz')).writeAsBytesSync(bundledBytes);

    final catalogSrc = File(p.join(kernelsDir, 'catalog.json'));
    if (!catalogSrc.existsSync()) {
      stderr.writeln('Missing ${catalogSrc.path}');
      exitCode = 1;
      return;
    }
    catalogSrc.copySync(p.join(tempDir.path, 'catalog.json'));

    const payloadFiles = [
      'acp.js',
      'bundled.tar.gz',
      'catalog.json',
      'runner.js',
      'sdk.js',
    ];
    final hashInput = BytesBuilder(copy: false);
    final outputs = <String, Uint8List>{};
    for (final name in payloadFiles) {
      final bytes = File(p.join(tempDir.path, name)).readAsBytesSync();
      outputs[name] = bytes;
      hashInput
        ..add(utf8.encode(name))
        ..addByte(0)
        ..add(utf8.encode('${bytes.length}'))
        ..addByte(0)
        ..add(bytes);
    }
    final version = '${crypto.sha256.convert(hashInput.takeBytes())}'.substring(
      0,
      16,
    );
    outputs['VERSION'] = Uint8List.fromList(utf8.encode('$version\n'));

    if (checkOnly) {
      final diffs = _diffOutputs(outDir, outputs);
      if (diffs.isEmpty) {
        stdout.writeln('assets/kernel_host/ is up to date ($version).');
        return;
      }
      stderr.writeln('assets/kernel_host/ is out of date:');
      for (final diff in diffs) {
        stderr.writeln('  - $diff');
      }
      stderr.writeln('Run: dart run tool/bundle_kernel_host.dart');
      exitCode = 1;
      return;
    }

    _writeOutputsAtomically(outDir, outputs);
    final totalBytes = outputs.values.fold<int>(0, (sum, b) => sum + b.length);
    stdout.writeln(
      'Bundled assets/kernel_host/ ($version, ${_formatBytes(totalBytes)}).',
    );
  } finally {
    try {
      tempDir.deleteSync(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }
}

Future<void> _bunBuild(
  String bun, {
  required String entry,
  required String outfile,
  required List<String> externals,
  required String workingDirectory,
}) async {
  if (!File(entry).existsSync()) {
    throw StateError('Missing entrypoint: $entry');
  }
  final args = [
    'build',
    '--target=bun',
    '--outfile=$outfile',
    for (final ext in externals) ...['--external', ext],
    entry,
  ];
  final result = await Process.run(
    bun,
    args,
    workingDirectory: workingDirectory,
  );
  if (result.exitCode != 0) {
    throw StateError(
      'bun build failed for $entry:\n${result.stdout}\n${result.stderr}'.trim(),
    );
  }
}

const _hostProvidedPackages = {'@baocode/kernel-sdk', '@baocode/kernel-acp'};

/// One self-contained official plugin produced by [buildOfficialPlugins].
class BuiltOfficialPlugin {
  const BuiltOfficialPlugin({
    required this.id,
    required this.version,
    required this.rev,
    required this.dir,
    this.minAppVersion,
  });

  final String id;
  final String version;
  final String rev;
  final String dir;
  final String? minAppVersion;
}

/// Compiles every official plugin under `<kernelsDir>/plugins/*` into a
/// self-contained directory `<stagingDir>/<id>/` whose `index.js` inlines
/// `@baocode/kernel-sdk`, `@baocode/kernel-acp`, and local TypeScript sources.
///
/// The original `kernels/plugins/*` TypeScript sources remain untouched so
/// local development stays zero-compile. Any third-party npm packages declared
/// in `dependencies` / `optionalDependencies` remain external.
Future<List<BuiltOfficialPlugin>> buildOfficialPlugins(
  String bun, {
  required String kernelsDir,
  required String stagingDir,
}) async {
  final pluginsRoot = Directory(p.join(kernelsDir, 'plugins'));
  final stagingRoot = Directory(stagingDir);
  if (stagingRoot.existsSync()) stagingRoot.deleteSync(recursive: true);
  stagingRoot.createSync(recursive: true);
  if (!pluginsRoot.existsSync()) return const [];

  final pluginDirs = [
    for (final entity in pluginsRoot.listSync(followLinks: false))
      if (entity is Directory &&
          File(p.join(entity.path, 'package.json')).existsSync())
        entity,
  ]..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

  final built = <BuiltOfficialPlugin>[];
  for (final pluginDir in pluginDirs) {
    final folderId = p.basename(pluginDir.path);
    final pkgFile = File(p.join(pluginDir.path, 'package.json'));
    final rawPkg = jsonDecode(pkgFile.readAsStringSync());
    if (rawPkg is! Map) {
      throw StateError('Invalid package.json in ${pluginDir.path}');
    }
    final pkg = Map<String, Object?>.from(rawPkg.cast<String, Object?>());
    final baocode = pkg['baocode'] is Map
        ? (pkg['baocode']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final id =
        (baocode['id'] is String && (baocode['id']! as String).isNotEmpty)
        ? (baocode['id']! as String).trim()
        : folderId;
    final version =
        (pkg['version'] is String && (pkg['version']! as String).isNotEmpty)
        ? (pkg['version']! as String).trim()
        : '0.0.0';
    final minAppVersion =
        (baocode['minAppVersion'] is String &&
            (baocode['minAppVersion']! as String).trim().isNotEmpty)
        ? (baocode['minAppVersion']! as String).trim()
        : null;
    final entryRel =
        (baocode['entry'] is String &&
            (baocode['entry']! as String).trim().isNotEmpty)
        ? (baocode['entry']! as String).trim()
        : (pkg['main'] is String && (pkg['main']! as String).trim().isNotEmpty)
        ? (pkg['main']! as String).trim()
        : './src/index.ts';
    final entryPath = p.normalize(p.join(pluginDir.path, entryRel));

    final runtimeDeps = <String>{
      for (final section in const ['dependencies', 'optionalDependencies'])
        if (pkg[section] is Map)
          for (final key in (pkg[section]! as Map).keys)
            if (key is String && !_hostProvidedPackages.contains(key)) key,
    }.toList()..sort();

    final outPluginDir = Directory(p.join(stagingDir, folderId))
      ..createSync(recursive: true);
    await _bunBuild(
      bun,
      entry: entryPath,
      outfile: p.join(outPluginDir.path, 'index.js'),
      externals: runtimeDeps,
      workingDirectory: kernelsDir,
    );

    _copyPluginAssets(pluginDir, outPluginDir);

    pkg['main'] = './index.js';
    if (pkg['baocode'] is Map) {
      final baocodeMap = Map<String, Object?>.from(
        (pkg['baocode']! as Map).cast<String, Object?>(),
      );
      if (baocodeMap.containsKey('entry')) {
        baocodeMap['entry'] = './index.js';
      }
      pkg['baocode'] = baocodeMap;
    }
    final rawExports = pkg['exports'];
    if (rawExports is String) {
      pkg['exports'] = './index.js';
    } else if (rawExports is Map) {
      final exportsMap = Map<String, Object?>.from(
        rawExports.cast<String, Object?>(),
      );
      if (exportsMap.containsKey('.')) {
        exportsMap['.'] = './index.js';
      }
      pkg['exports'] = exportsMap;
    }
    final rawFiles = pkg['files'];
    if (rawFiles is List) {
      final nextFiles = <Object?>[];
      var addedIndex = false;
      for (final item in rawFiles) {
        if (item == 'src' || item == './src' || item == 'src/') {
          if (!addedIndex) {
            nextFiles.add('index.js');
            addedIndex = true;
          }
        } else {
          if (item == 'index.js' || item == './index.js') addedIndex = true;
          nextFiles.add(item);
        }
      }
      if (!addedIndex) nextFiles.insert(0, 'index.js');
      pkg['files'] = nextFiles;
    }
    File(
      p.join(outPluginDir.path, 'package.json'),
    ).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(pkg)}\n');

    final rev = computePluginContentRev(outPluginDir.path);
    built.add(
      BuiltOfficialPlugin(
        id: id,
        version: version,
        minAppVersion: minAppVersion,
        rev: rev,
        dir: outPluginDir.path,
      ),
    );
  }
  return built;
}

void _copyPluginAssets(Directory srcDir, Directory destDir) {
  final children = srcDir.listSync(followLinks: false)
    ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
  for (final entity in children) {
    final name = p.basename(entity.path);
    if (name == 'src' || name == 'package.json' || _shouldExclude(name)) {
      continue;
    }
    final targetPath = p.join(destDir.path, name);
    if (entity is Directory) {
      final sub = Directory(targetPath)..createSync(recursive: true);
      _copyPluginAssetsRecursive(entity, sub);
    } else if (entity is File) {
      entity.copySync(targetPath);
    }
  }
}

void _copyPluginAssetsRecursive(Directory srcDir, Directory destDir) {
  final children = srcDir.listSync(followLinks: false)
    ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
  for (final entity in children) {
    final name = p.basename(entity.path);
    if (_shouldExclude(name)) continue;
    final targetPath = p.join(destDir.path, name);
    if (entity is Directory) {
      final sub = Directory(targetPath)..createSync(recursive: true);
      _copyPluginAssetsRecursive(entity, sub);
    } else if (entity is File) {
      entity.copySync(targetPath);
    }
  }
}

/// Packs all files under [rootDir] into a deterministic gzipped POSIX ustar
/// tar archive (sorted entries, mtime 0, mode 0644, Unix gzip OS header byte).
///
/// When [topLevelPrefix] is provided, every entry is placed beneath
/// `<topLevelPrefix>/`.
Uint8List buildDeterministicTarGz(Directory rootDir, {String? topLevelPrefix}) {
  final entries = <({String tarPath, File file})>[];
  if (rootDir.existsSync()) {
    _collectFiles(rootDir, topLevelPrefix ?? '', entries);
  }
  entries.sort((a, b) => a.tarPath.compareTo(b.tarPath));

  final tar = BytesBuilder(copy: false);
  for (final entry in entries) {
    final bytes = entry.file.readAsBytesSync();
    _writeTarEntry(tar, entry.tarPath, bytes);
  }
  // End-of-archive marker: two 512-byte zero blocks.
  tar.add(Uint8List(1024));

  final compressed = Uint8List.fromList(gzip.encode(tar.takeBytes()));
  // Normalize gzip header mtime (bytes 4..7) to 0 and OS (byte 9) to Unix (3)
  // so builds match across operating systems and timestamps.
  if (compressed.length >= 10 &&
      compressed[0] == 0x1f &&
      compressed[1] == 0x8b) {
    compressed[4] = 0;
    compressed[5] = 0;
    compressed[6] = 0;
    compressed[7] = 0;
    compressed[9] = 3;
  }
  return compressed;
}

void _collectFiles(
  Directory dir,
  String posixPrefix,
  List<({String tarPath, File file})> out,
) {
  final children = dir.listSync(followLinks: false)
    ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
  for (final entity in children) {
    final name = p.basename(entity.path);
    if (_shouldExclude(name)) continue;
    final nextPath = posixPrefix.isEmpty ? name : '$posixPrefix/$name';
    if (entity is Directory) {
      _collectFiles(entity, nextPath, out);
    } else if (entity is File) {
      out.add((tarPath: nextPath, file: entity));
    }
  }
}

bool _shouldExclude(String name) =>
    name == 'node_modules' ||
    name == 'test' ||
    name == 'dist' ||
    name == '.DS_Store' ||
    name.contains('.test.');

void _writeTarEntry(BytesBuilder out, String path, Uint8List data) {
  final nameBytes = utf8.encode(path);
  String nameField = path;
  String prefixField = '';
  if (nameBytes.length > 100) {
    // Emit a GNU LongLink ('L') header when the path does not fit in ustar.
    final split = _splitUstar(path);
    if (split != null) {
      prefixField = split.$1;
      nameField = split.$2;
    } else {
      final longBytes = Uint8List.fromList([...nameBytes, 0]);
      out.add(_tarHeader('././@LongLink', '', longBytes.length, 0x4c));
      out.add(longBytes);
      _padBlock(out, longBytes.length);
      nameField = utf8.decode(nameBytes.sublist(0, 100), allowMalformed: true);
    }
  }

  out.add(_tarHeader(nameField, prefixField, data.length, 0x30));
  out.add(data);
  _padBlock(out, data.length);
}

(String, String)? _splitUstar(String path) {
  for (var i = path.lastIndexOf('/'); i > 0; i = path.lastIndexOf('/', i - 1)) {
    final prefix = path.substring(0, i);
    final name = path.substring(i + 1);
    if (utf8.encode(prefix).length <= 155 && utf8.encode(name).length <= 100) {
      return (prefix, name);
    }
  }
  return null;
}

Uint8List _tarHeader(String name, String prefix, int size, int typeFlag) {
  final header = Uint8List(512);
  void writeString(int offset, int length, String value) {
    final bytes = utf8.encode(value);
    final count = bytes.length < length ? bytes.length : length;
    header.setRange(offset, offset + count, bytes);
  }

  void writeOctal(int offset, int length, int value) {
    final digits = value.toRadixString(8).padLeft(length - 1, '0');
    writeString(offset, length - 1, digits);
    header[offset + length - 1] = 0;
  }

  writeString(0, 100, name);
  writeOctal(100, 8, 0x1a4); // 0644
  writeOctal(108, 8, 0); // uid
  writeOctal(116, 8, 0); // gid
  writeOctal(124, 12, size);
  writeOctal(136, 12, 0); // mtime
  // Checksum field filled with spaces while computing checksum.
  for (var i = 148; i < 156; i++) {
    header[i] = 0x20;
  }
  header[156] = typeFlag;
  writeString(257, 6, 'ustar\x00');
  writeString(263, 2, '00');
  writeString(345, 155, prefix);

  var checksum = 0;
  for (final byte in header) {
    checksum += byte;
  }
  final chk = checksum.toRadixString(8).padLeft(6, '0');
  writeString(148, 6, chk);
  header[154] = 0;
  header[155] = 0x20;
  return header;
}

void _padBlock(BytesBuilder out, int length) {
  final rem = length % 512;
  if (rem != 0) out.add(Uint8List(512 - rem));
}

List<String> _diffOutputs(String outDir, Map<String, Uint8List> expected) {
  final diffs = <String>[];
  final dir = Directory(outDir);
  if (!dir.existsSync()) {
    return ['directory $outDir does not exist'];
  }
  for (final MapEntry(:key, :value) in expected.entries) {
    final file = File(p.join(outDir, key));
    if (!file.existsSync()) {
      diffs.add('missing $key');
      continue;
    }
    final actual = file.readAsBytesSync();
    if (!_bytesEqual(actual, value)) {
      diffs.add(
        'changed $key (existing ${actual.length} B, built ${value.length} B)',
      );
    }
  }
  for (final entity in dir.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (name == '.DS_Store' || name.endsWith('.tmp')) continue;
    if (!expected.containsKey(name)) {
      diffs.add('unexpected $name');
    }
  }
  return diffs;
}

void _writeOutputsAtomically(String outDir, Map<String, Uint8List> outputs) {
  final dir = Directory(outDir);
  dir.createSync(recursive: true);
  for (final MapEntry(:key, :value) in outputs.entries) {
    final target = File(p.join(outDir, key));
    final tmp = File(p.join(outDir, '$key.$pid.tmp'));
    try {
      tmp.writeAsBytesSync(value, flush: true);
      tmp.renameSync(target.path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }
  for (final entity in dir.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (name == '.DS_Store' || outputs.containsKey(name)) continue;
    entity.deleteSync(recursive: true);
  }
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String findRepoRoot() {
  for (var dir = Directory.current.path, i = 0; i < 8; i++) {
    if (File(p.join(dir, 'pubspec.yaml')).existsSync() &&
        Directory(p.join(dir, 'lib', 'kernel')).existsSync()) {
      return dir;
    }
    final parent = p.dirname(dir);
    if (parent == dir) break;
    dir = parent;
  }
  return Directory.current.path;
}

String? _readBunVersion(String bun) {
  final result = Process.runSync(bun, const ['--version']);
  if (result.exitCode != 0) return null;
  final out = '${result.stdout}'.trim();
  return out.isEmpty ? null : out;
}

String? findBun(String? override) {
  final isWindows = Platform.isWindows;
  final name = isWindows ? 'bun.exe' : 'bun';
  final env = Platform.environment;
  final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
  final sep = isWindows ? ';' : ':';
  final candidates = [
    if (override != null && override.trim().isNotEmpty) override.trim(),
    if (env['BUN'] case final b? when b.trim().isNotEmpty) b.trim(),
    for (final dir in (env['PATH'] ?? env['Path'] ?? '').split(sep))
      if (dir.trim().isNotEmpty) p.join(dir.trim(), name),
    if (env['BUN_INSTALL'] case final bi? when bi.trim().isNotEmpty)
      p.join(bi.trim(), 'bin', name),
    if (home.isNotEmpty) p.join(home, '.bun', 'bin', name),
    if (!isWindows) ...['/opt/homebrew/bin/bun', '/usr/local/bin/bun'],
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}
