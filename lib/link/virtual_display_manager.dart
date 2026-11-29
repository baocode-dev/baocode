import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Official signed Virtual-Display-Driver (MIT, SignPath Foundation EV-signed)
/// release metadata used for on-demand Windows headless display installation.
class VirtualDisplayDriverPackage {
  const VirtualDisplayDriverPackage({
    required this.arch,
    required this.fileName,
    required this.sha256,
    required this.urls,
  });

  final String arch;
  final String fileName;
  final String sha256;
  final List<Uri> urls;

  static const String version = '25.7.23';

  static final VirtualDisplayDriverPackage windowsX64 =
      VirtualDisplayDriverPackage(
        arch: 'x64',
        fileName: 'VirtualDisplayDriver-x86.Driver.Only.zip',
        sha256:
            'e24210692b442b39af763536330ce78b423f19342b7a7792c26de3944e418b3a',
        urls: [
          Uri.parse(
            'https://dl.baocode.dev/deps/vdd/$version/'
            'VirtualDisplayDriver-x86.Driver.Only.zip',
          ),
          Uri.parse(
            'https://github.com/VirtualDrivers/Virtual-Display-Driver/'
            'releases/download/$version/'
            'VirtualDisplayDriver-x86.Driver.Only.zip',
          ),
        ],
      );

  static final VirtualDisplayDriverPackage windowsArm64 =
      VirtualDisplayDriverPackage(
        arch: 'arm64',
        fileName: 'VirtualDisplayDriver-ARM64.Driver.Only.zip',
        sha256:
            'dcd487161469c726bab60f174a7e7f70ee02afd437cad0d5c0e6755953de5a25',
        urls: [
          Uri.parse(
            'https://dl.baocode.dev/deps/vdd/$version/'
            'VirtualDisplayDriver-ARM64.Driver.Only.zip',
          ),
          Uri.parse(
            'https://github.com/VirtualDrivers/Virtual-Display-Driver/'
            'releases/download/$version/'
            'VirtualDisplayDriver-ARM64.Driver.Only.zip',
          ),
        ],
      );

  static VirtualDisplayDriverPackage? forCurrentPlatform() {
    if (!Platform.isWindows) return null;
    return switch (Abi.current()) {
      Abi.windowsArm64 => windowsArm64,
      Abi.windowsX64 => windowsX64,
      _ => null,
    };
  }
}

/// Downloads, verifies (SHA-256), and extracts the signed Virtual Display
/// Driver archive into a temporary directory ready for
/// `baocode-vdd-helper.exe --install`.
class VirtualDisplayDriverFetcher {
  VirtualDisplayDriverFetcher({
    Future<Uint8List> Function(Uri uri)? downloadBytes,
  }) : _downloadBytes = downloadBytes ?? _defaultDownloadBytes;

  final Future<Uint8List> Function(Uri uri) _downloadBytes;

  static const Set<String> requiredDriverFiles = {
    'mttvdd.inf',
    'mttvdd.dll',
    'mttvdd.cat',
    'vdd_settings.xml',
  };

  /// Downloads and extracts [pkg] into a new temp directory and returns the
  /// directory containing `MttVDD.inf` and its sibling driver files.
  ///
  /// The caller is responsible for deleting the returned parent temp folder
  /// (`result.tempRoot`) when installation completes.
  Future<({Directory tempRoot, String driverDir})> fetchAndExtract(
    VirtualDisplayDriverPackage pkg,
  ) async {
    Object? lastError;
    Uint8List? zipBytes;

    for (final uri in pkg.urls) {
      try {
        final bytes = await _downloadBytes(uri);
        final digest = sha256.convert(bytes).toString().toLowerCase();
        if (digest != pkg.sha256.toLowerCase()) {
          lastError = StateError(
            'SHA-256 mismatch for ${pkg.fileName}: expected ${pkg.sha256}, '
            'got $digest',
          );
          continue;
        }
        zipBytes = bytes;
        break;
      } catch (e) {
        lastError = e;
      }
    }

    if (zipBytes == null) {
      throw StateError('Failed to download virtual display driver: $lastError');
    }

    final tempRoot = await Directory.systemTemp.createTemp('baocode_vdd_');
    try {
      final driverDir = await extractDriverZip(zipBytes, tempRoot);
      return (tempRoot: tempRoot, driverDir: driverDir);
    } catch (_) {
      try {
        await tempRoot.delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  /// Extracts the four required driver files from [zipBytes] into [targetDir]
  /// (flattened safely into `targetDir/VirtualDisplayDriver`) using pure Dart
  /// ZIP parsing (supports Store method 0 and Deflate method 8) with Zip-Slip
  /// protection.
  static Future<String> extractDriverZip(
    Uint8List zipBytes,
    Directory targetDir,
  ) async {
    final outDir = Directory(p.join(targetDir.path, 'VirtualDisplayDriver'));
    await outDir.create(recursive: true);

    final entries = _parseZipEntries(zipBytes);
    final extracted = <String>{};

    for (final entry in entries) {
      if (entry.name.endsWith('/')) continue;
      final base = p.posix.basename(entry.name.replaceAll('\\', '/'));
      final lower = base.toLowerCase();
      if (!requiredDriverFiles.contains(lower)) continue;

      final List<int> data;
      if (entry.method == 0) {
        data = entry.compressedData;
      } else if (entry.method == 8) {
        data = ZLibCodec(raw: true).decode(entry.compressedData);
      } else {
        throw FormatException('Unsupported ZIP method ${entry.method}');
      }

      final file = File(p.join(outDir.path, base));
      await file.writeAsBytes(data, flush: true);
      extracted.add(lower);
    }

    if (!extracted.containsAll(requiredDriverFiles)) {
      final missing = requiredDriverFiles.difference(extracted);
      throw FormatException(
        'Driver archive missing required files: ${missing.join(', ')}',
      );
    }

    return outDir.path;
  }

  static Future<Uint8List> _defaultDownloadBytes(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'BaoCode');
      final resp = await req.close().timeout(const Duration(seconds: 45));
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        throw HttpException('HTTP ${resp.statusCode}', uri: uri);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  /// Parses ZIP entries using the End of Central Directory (EOCD) + Central
  /// Directory so data-descriptor entries (flag bit 3) work reliably.
  static List<_ZipEntry> _parseZipEntries(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    // Find EOCD signature 0x06054b50 from the tail (comment <= 65535 bytes).
    final minOffset = (bytes.length - 22 - 65535).clamp(0, bytes.length);
    var eocdOffset = -1;
    for (var i = bytes.length - 22; i >= minOffset; i--) {
      if (bd.getUint32(i, Endian.little) == 0x06054b50) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset < 0) {
      throw const FormatException('Invalid ZIP: missing EOCD');
    }

    final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    final cdSize = bd.getUint32(eocdOffset + 12, Endian.little);
    final cdOffset = bd.getUint32(eocdOffset + 16, Endian.little);
    if (cdOffset + cdSize > bytes.length) {
      throw const FormatException(
        'Invalid ZIP: central directory out of bounds',
      );
    }

    final entries = <_ZipEntry>[];
    var pos = cdOffset;
    for (var i = 0; i < totalEntries; i++) {
      if (pos + 46 > bytes.length ||
          bd.getUint32(pos, Endian.little) != 0x02014b50) {
        throw const FormatException(
          'Invalid ZIP: bad central directory header',
        );
      }
      final method = bd.getUint16(pos + 10, Endian.little);
      final compSize = bd.getUint32(pos + 20, Endian.little);
      final nameLen = bd.getUint16(pos + 28, Endian.little);
      final extraLen = bd.getUint16(pos + 30, Endian.little);
      final commentLen = bd.getUint16(pos + 32, Endian.little);
      final localOffset = bd.getUint32(pos + 42, Endian.little);

      final nameBytes = bytes.sublist(pos + 46, pos + 46 + nameLen);
      final name = String.fromCharCodes(nameBytes);
      pos += 46 + nameLen + extraLen + commentLen;

      if (localOffset + 30 > bytes.length ||
          bd.getUint32(localOffset, Endian.little) != 0x04034b50) {
        throw const FormatException('Invalid ZIP: bad local file header');
      }
      final localNameLen = bd.getUint16(localOffset + 26, Endian.little);
      final localExtraLen = bd.getUint16(localOffset + 28, Endian.little);
      final dataStart = localOffset + 30 + localNameLen + localExtraLen;
      final dataEnd = dataStart + compSize;
      if (dataEnd > bytes.length) {
        throw const FormatException('Invalid ZIP: entry data out of bounds');
      }

      entries.add(
        _ZipEntry(
          name: name,
          method: method,
          compressedData: Uint8List.sublistView(bytes, dataStart, dataEnd),
        ),
      );
    }
    return entries;
  }
}

class _ZipEntry {
  const _ZipEntry({
    required this.name,
    required this.method,
    required this.compressedData,
  });

  final String name;
  final int method;
  final Uint8List compressedData;
}
