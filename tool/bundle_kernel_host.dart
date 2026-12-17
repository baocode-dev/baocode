import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

/// Builds `assets/kernel_host/` from `kernels/`:
/// - `runner.js` (`kernels/host/src/runner.ts`)
/// - `sdk.js` (`kernels/sdk/src/index.ts`)
/// - `acp.js` (`kernels/acp/src/index.ts`, with `@baocode/kernel-sdk` external)
/// - `bundled.tar.gz` (deterministic gzipped tar of `kernels/plugins/*`)
/// - `catalog.json` (`kernels/catalog.json`)
/// - `VERSION` (first 16 hex chars of SHA-256 over the five outputs above)
///
/// Usage:
///   dart run tool/bundle_kernel_host.dart [--check] [--bun /path/to/bun]
Future<void> main(List<String> args) async {
  var checkOnly = false;
  String? bunOverride;
  String? rootOverride;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--check':
        checkOnly = true;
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
          '[--check] [--bun /path/to/bun] [--root /path/to/repo]',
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
      : _findRepoRoot();
  final kernelsDir = p.join(root, 'kernels');
  final outDir = p.join(root, 'assets', 'kernel_host');

  if (!Directory(kernelsDir).existsSync()) {
    stderr.writeln('kernels/ directory not found at $kernelsDir');
    exitCode = 1;
    return;
  }

  final bun = _findBun(bunOverride);
  if (bun == null) {
    stderr.writeln(
      'Could not find bun executable. Pass --bun /path/to/bun or install Bun.',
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

    final pluginsDir = p.join(kernelsDir, 'plugins');
    final bundledBytes = _buildBundledArchive(pluginsDir);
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

/// Packs all valid plugin directories under [pluginsDir] into a deterministic
/// gzipped POSIX ustar tar archive (sorted entries, mtime 0, mode 0644, Unix
/// gzip OS header byte).
Uint8List _buildBundledArchive(String pluginsDir) {
  final root = Directory(pluginsDir);
  final entries = <({String tarPath, File file})>[];
  if (root.existsSync()) {
    final pluginDirs = [
      for (final entity in root.listSync(followLinks: false))
        if (entity is Directory &&
            File(p.join(entity.path, 'package.json')).existsSync())
          entity,
    ]..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

    for (final pluginDir in pluginDirs) {
      final pluginId = p.basename(pluginDir.path);
      _collectFiles(pluginDir, pluginId, entries);
    }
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
    final nextPath = '$posixPrefix/$name';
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

String _findRepoRoot() {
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

String? _findBun(String? override) {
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
