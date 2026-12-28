// Packs or verifies offline `baocode-server` bundles for air-gapped / intranet
// deployments (#1732).
//
// Usage:
//   dart run tool/bundle_remote_servers.dart pack [--from <dir>] [--out <tar>]
//                                                 [--platforms <p1,p2,...>]
//   dart run tool/bundle_remote_servers.dart verify <bundle.tar>
//
// A bundle is a standard POSIX ustar `.tar` archive containing:
//   - VERSION
//   - servers.json
//   - baocode-server-<platform>.gz (one per selected platform)
//   - SHA256SUMS (SHA-256 digests of VERSION, servers.json, and every .gz)
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

const _allowedPlatforms = {
  'linux-x64',
  'linux-arm64',
  'linux-riscv64',
  'darwin-x64',
  'darwin-arm64',
  'windows-x64',
  'windows-arm64',
};
final _strictVersionPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$');
final _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
final _octalPattern = RegExp(r'^[0-7]+$');

bool _isSafeVersion(String version) =>
    _strictVersionPattern.hasMatch(version) &&
    version != '.' &&
    version != '..' &&
    !version.contains('..');

const _usage = '''
Usage:
  dart run tool/bundle_remote_servers.dart pack [--from <dir>] [--out <tar>] [--platforms <p1,p2,...>]
  dart run tool/bundle_remote_servers.dart verify <bundle.tar>
''';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) {
    stderr.write(_usage);
    exit(64);
  }
  final command = arguments.first;
  try {
    switch (command) {
      case 'pack':
        await _pack(arguments.sublist(1));
      case 'verify':
        if (arguments.length != 2) {
          stderr.write(_usage);
          exit(64);
        }
        await _verify(arguments[1]);
      default:
        stderr.write('Unknown command "$command".\n$_usage');
        exit(64);
    }
  } on Object catch (error) {
    stderr.writeln('Error: $error');
    exit(1);
  }
}

String? _option(List<String> args, String name) {
  final idx = args.indexOf(name);
  return idx >= 0 && idx + 1 < args.length ? args[idx + 1] : null;
}

Future<void> _pack(List<String> args) async {
  final fromDir = _option(args, '--from') ?? 'build/remote';
  final sep = Platform.pathSeparator;
  final versionFile = File('$fromDir${sep}VERSION');
  final manifestFile = File('$fromDir${sep}servers.json');
  if (!versionFile.existsSync()) {
    throw StateError('Missing VERSION in $fromDir');
  }
  if (!manifestFile.existsSync()) {
    throw StateError('Missing servers.json in $fromDir');
  }
  final version = versionFile.readAsStringSync().trim();
  if (!_isSafeVersion(version)) {
    throw FormatException('Invalid VERSION "$version"');
  }
  final decodedManifest = jsonDecode(manifestFile.readAsStringSync());
  if (decodedManifest is! Map<String, Object?>) {
    throw const FormatException('servers.json must be a JSON object');
  }
  final manifest = decodedManifest;
  if (manifest['version'] != version) {
    throw FormatException(
      'servers.json version "${manifest['version']}" != VERSION "$version"',
    );
  }
  final allFiles = (manifest['files'] as Map<String, Object?>?) ?? const {};
  final filter = _option(
    args,
    '--platforms',
  )?.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();

  final selectedFiles = <String, Object?>{};
  final entries = <String, Uint8List>{};
  final checksums = <String>[];

  for (final MapEntry(:key, :value) in allFiles.entries) {
    if (!_allowedPlatforms.contains(key)) {
      throw FormatException('Unsupported platform "$key"');
    }
    if (filter != null && !filter.contains(key)) continue;
    if (value is! Map<String, Object?>) {
      throw FormatException('Invalid entry for platform "$key"');
    }
    final size = value['size'];
    final sha = value['sha256'];
    if (size is! int ||
        size < 0 ||
        sha is! String ||
        !_sha256HexPattern.hasMatch(sha.toLowerCase())) {
      throw FormatException('Incomplete metadata for platform "$key"');
    }
    final expectedSha = sha.toLowerCase();
    final gzName = 'baocode-server-$key.gz';
    final gzFile = File('$fromDir$sep$gzName');
    if (!gzFile.existsSync()) {
      throw StateError('Missing $gzName in $fromDir');
    }
    final bytes = await gzFile.readAsBytes();
    final actualSha = '${crypto.sha256.convert(bytes)}';
    if (bytes.length != size) {
      throw FormatException(
        '$gzName size mismatch (expected $size, got ${bytes.length})',
      );
    }
    if (actualSha != expectedSha) {
      throw FormatException(
        '$gzName SHA-256 mismatch (expected $expectedSha, got $actualSha)',
      );
    }
    selectedFiles[key] = value;
    entries[gzName] = bytes;
    checksums.add('$actualSha  $gzName');
  }
  if (filter != null) {
    final missing = filter.where((p) => !selectedFiles.containsKey(p)).toList();
    if (missing.isNotEmpty) {
      throw StateError(
        'Platforms not found in $fromDir: ${missing.join(', ')}',
      );
    }
  }
  if (selectedFiles.isEmpty) {
    throw StateError('No server archives selected to bundle.');
  }

  final versionBytes = Uint8List.fromList(utf8.encode('$version\n'));
  final manifestBytes = Uint8List.fromList(
    utf8.encode(
      '${const JsonEncoder.withIndent('  ').convert({'version': version, 'files': selectedFiles})}\n',
    ),
  );
  final shaManifest = [
    '${crypto.sha256.convert(versionBytes)}  VERSION',
    '${crypto.sha256.convert(manifestBytes)}  servers.json',
    ...checksums,
  ]..sort();
  final sumsBytes = Uint8List.fromList(
    utf8.encode('${shaManifest.join('\n')}\n'),
  );

  final ordered = <String, Uint8List>{
    'VERSION': versionBytes,
    'servers.json': manifestBytes,
    'SHA256SUMS': sumsBytes,
    ...entries,
  };
  final tarBytes = _encodeTar(ordered);
  final outPath =
      _option(args, '--out') ??
      '$fromDir${sep}baocode-remote-bundle-$version.tar';
  final outFile = File(outPath);
  await outFile.parent.create(recursive: true);
  final part = File('$outPath.part');
  var renamed = false;
  try {
    await part.writeAsBytes(tarBytes, flush: true);
    await part.rename(outPath);
    renamed = true;
  } finally {
    if (!renamed && await part.exists()) {
      await part.delete();
    }
  }

  final bundleSha = '${crypto.sha256.convert(tarBytes)}';
  stdout
    ..writeln('Bundled ${selectedFiles.length} platform(s) for $version')
    ..writeln('  Output:    $outPath')
    ..writeln('  Platforms: ${selectedFiles.keys.join(', ')}')
    ..writeln('  Size:      ${tarBytes.length} bytes')
    ..writeln('  SHA-256:   $bundleSha');
}

Future<void> _verify(String bundlePath) async {
  final file = File(bundlePath);
  if (!file.existsSync()) {
    throw StateError('Bundle not found: $bundlePath');
  }
  final tarBytes = await file.readAsBytes();
  final entries = _decodeTar(tarBytes);

  final versionBytes = entries['VERSION'];
  final manifestBytes = entries['servers.json'];
  final sumsBytes = entries['SHA256SUMS'];
  if (versionBytes == null || manifestBytes == null) {
    throw const FormatException('Bundle is missing VERSION or servers.json');
  }
  if (sumsBytes == null) {
    throw const FormatException('Bundle is missing required SHA256SUMS');
  }
  final version = utf8.decode(versionBytes).trim();
  if (!_isSafeVersion(version)) {
    throw FormatException('Invalid VERSION "$version"');
  }
  final decodedManifest = jsonDecode(utf8.decode(manifestBytes));
  if (decodedManifest is! Map<String, Object?>) {
    throw const FormatException('servers.json must be a JSON object');
  }
  final manifest = decodedManifest;
  if (manifest['version'] != version) {
    throw FormatException(
      'servers.json version "${manifest['version']}" != VERSION "$version"',
    );
  }
  final sumsCovered = <String>{};
  for (final raw in const LineSplitter().convert(utf8.decode(sumsBytes))) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final sep = line.indexOf('  ');
    if (sep != 64) {
      throw FormatException('Malformed SHA256SUMS line: $line');
    }
    final expected = line.substring(0, 64).toLowerCase();
    if (!_sha256HexPattern.hasMatch(expected)) {
      throw FormatException('Invalid SHA-256 digest in SHA256SUMS: $expected');
    }
    final name = line.substring(66);
    if (!sumsCovered.add(name)) {
      throw FormatException('Duplicate entry in SHA256SUMS: $name');
    }
    final content = entries[name];
    if (content == null) {
      throw FormatException('SHA256SUMS references missing file: $name');
    }
    final actual = '${crypto.sha256.convert(content)}';
    if (actual != expected) {
      throw FormatException(
        'SHA-256 mismatch for $name (expected $expected, got $actual)',
      );
    }
  }
  final files = manifest['files'];
  if (files is! Map<String, Object?> || files.isEmpty) {
    throw const FormatException('servers.json contains no files.');
  }
  final requiredSums = <String>{'VERSION', 'servers.json'};
  final platforms = <String>[];
  for (final MapEntry(:key, :value) in files.entries) {
    if (!_allowedPlatforms.contains(key)) {
      throw FormatException('Unsupported platform in manifest: $key');
    }
    if (platforms.contains(key)) {
      throw FormatException('Duplicate platform in manifest: $key');
    }
    if (value is! Map<String, Object?>) {
      throw FormatException('Invalid manifest entry for $key');
    }
    final size = value['size'];
    final sha = value['sha256'];
    if (size is! int ||
        size < 0 ||
        sha is! String ||
        !_sha256HexPattern.hasMatch(sha.toLowerCase())) {
      throw FormatException('Incomplete manifest entry for $key');
    }
    final gzName = 'baocode-server-$key.gz';
    final content = entries[gzName];
    if (content == null) {
      throw FormatException('Bundle is missing $gzName');
    }
    if (content.length != size) {
      throw FormatException(
        '$gzName size mismatch (expected $size, got ${content.length})',
      );
    }
    final actual = '${crypto.sha256.convert(content)}';
    if (actual != sha.toLowerCase()) {
      throw FormatException(
        '$gzName SHA-256 mismatch (expected ${sha.toLowerCase()}, got $actual)',
      );
    }
    requiredSums.add(gzName);
    platforms.add(key);
  }
  for (final name in requiredSums) {
    if (!sumsCovered.contains(name)) {
      throw FormatException('SHA256SUMS is missing required entry: $name');
    }
  }
  stdout
    ..writeln('Verified bundle: $bundlePath')
    ..writeln('  Version:   $version')
    ..writeln('  Platforms: ${platforms.join(', ')}')
    ..writeln('  SHA-256:   ${crypto.sha256.convert(tarBytes)}');
}

Uint8List _encodeTar(Map<String, Uint8List> entries) {
  final out = BytesBuilder(copy: false);
  for (final MapEntry(:key, :value) in entries.entries) {
    final nameBytes = utf8.encode(key);
    if (nameBytes.length > 100) {
      throw FormatException('Tar entry name too long: $key');
    }
    final header = Uint8List(512);
    header.setRange(0, nameBytes.length, nameBytes);
    _writeOctal(header, 100, 8, 0x1A4); // 0644
    _writeOctal(header, 108, 8, 0);
    _writeOctal(header, 116, 8, 0);
    _writeOctal(header, 124, 12, value.length);
    _writeOctal(header, 136, 12, DateTime.now().millisecondsSinceEpoch ~/ 1000);
    // Checksum placeholder: 8 ASCII spaces.
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = 0x30; // '0' regular file
    header.setRange(257, 263, ascii.encode('ustar\u0000'));
    header.setRange(263, 265, ascii.encode('00'));
    var checksum = 0;
    for (final byte in header) {
      checksum += byte;
    }
    final checksumText = checksum.toRadixString(8).padLeft(6, '0');
    header.setRange(148, 154, ascii.encode(checksumText));
    header[154] = 0;
    header[155] = 0x20;
    out.add(header);
    out.add(value);
    final pad = (512 - (value.length % 512)) % 512;
    if (pad > 0) out.add(Uint8List(pad));
  }
  out.add(Uint8List(1024));
  return out.takeBytes();
}

void _writeOctal(Uint8List buffer, int offset, int length, int value) {
  final text = value.toRadixString(8).padLeft(length - 1, '0');
  if (text.length >= length) {
    throw FormatException('Tar header value overflow: $value');
  }
  buffer.setRange(offset, offset + text.length, ascii.encode(text));
  buffer[offset + text.length] = 0;
}

Map<String, Uint8List> _decodeTar(Uint8List bytes) {
  final entries = <String, Uint8List>{};
  var offset = 0;
  while (offset + 512 <= bytes.length) {
    final header = Uint8List.sublistView(bytes, offset, offset + 512);
    offset += 512;
    if (header.every((b) => b == 0)) break;

    var expectedChecksum = 0;
    for (var i = 0; i < 512; i++) {
      expectedChecksum += (i >= 148 && i < 156) ? 0x20 : header[i];
    }
    final storedChecksum = _readOctal(header, 148, 8);
    if (storedChecksum != expectedChecksum) {
      throw const FormatException('Corrupted tar header checksum');
    }

    final rawName = _readCString(header, 0, 100);
    final prefix = _readCString(header, 345, 155);
    final fullName = prefix.isEmpty ? rawName : '$prefix/$rawName';
    if (fullName.isEmpty ||
        fullName.startsWith('/') ||
        fullName.endsWith('/') ||
        fullName.contains('/') ||
        fullName.contains('\\') ||
        fullName == '.' ||
        fullName == '..' ||
        fullName.contains('..')) {
      throw FormatException('Unsafe tar entry path: $fullName');
    }
    final typeFlag = header[156];
    if (typeFlag != 0 && typeFlag != 0x30 /* '0' regular file */ ) {
      throw FormatException(
        'Unsupported tar entry type ($typeFlag) for $fullName',
      );
    }
    if (entries.containsKey(fullName)) {
      throw FormatException('Duplicate tar entry: $fullName');
    }
    final size = _readOctal(header, 124, 12);
    if (size < 0 || size > bytes.length - offset) {
      throw FormatException('Truncated tar entry: $fullName');
    }
    entries[fullName] = Uint8List.fromList(
      Uint8List.sublistView(bytes, offset, offset + size),
    );
    offset += size;
    final pad = (512 - (size % 512)) % 512;
    if (pad > bytes.length - offset) {
      throw FormatException('Truncated tar padding for $fullName');
    }
    offset += pad;
  }
  return entries;
}

String _readCString(Uint8List bytes, int offset, int length) {
  var end = offset;
  final limit = offset + length;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(Uint8List.sublistView(bytes, offset, end));
}

int _readOctal(Uint8List bytes, int offset, int length) {
  final text = _readCString(bytes, offset, length).trim();
  if (text.isEmpty) return 0;
  if (!_octalPattern.hasMatch(text)) {
    throw FormatException('Invalid octal value in tar header: $text');
  }
  final value = int.parse(text, radix: 8);
  if (value < 0) {
    throw FormatException('Negative octal value in tar header: $text');
  }
  return value;
}
