import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/link/virtual_display_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Builds a minimal valid Store-method ZIP archive in memory for unit tests.
Uint8List _buildStoreZip(Map<String, List<int>> files) {
  final body = BytesBuilder();
  final central = BytesBuilder();
  var entryCount = 0;

  for (final MapEntry(:key, :value) in files.entries) {
    final nameBytes = key.codeUnits;
    final offset = body.length;
    final dataLen = value.length;

    // Local file header (30 bytes + name + data).
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, 0, Endian.little) // method: store
      ..setUint32(18, dataLen, Endian.little)
      ..setUint32(22, dataLen, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    body
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(value);

    // Central directory header (46 bytes + name).
    final cdh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint32(20, dataLen, Endian.little)
      ..setUint32(24, dataLen, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central
      ..add(cdh.buffer.asUint8List())
      ..add(nameBytes);
    entryCount++;
  }

  final cdOffset = body.length;
  final cdBytes = central.toBytes();
  body.add(cdBytes);

  // End of central directory (22 bytes).
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entryCount, Endian.little)
    ..setUint16(10, entryCount, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  body.add(eocd.buffer.asUint8List());
  return body.toBytes();
}

void main() {
  test(
    'verifies SHA-256, falls back across mirrors, and extracts driver files',
    () async {
      final zipBytes = _buildStoreZip({
        'VirtualDisplayDriver/MttVDD.inf': 'inf-content'.codeUnits,
        'VirtualDisplayDriver/MttVDD.dll': [1, 2, 3, 4],
        'VirtualDisplayDriver/mttvdd.cat': [5, 6, 7],
        'VirtualDisplayDriver/vdd_settings.xml': '<vdd_settings/>'.codeUnits,
        '../../evil.txt': 'ignored'.codeUnits,
      });
      final expectedSha = sha256.convert(zipBytes).toString();

      final attempted = <Uri>[];
      final fetcher = VirtualDisplayDriverFetcher(
        downloadBytes: (uri) async {
          attempted.add(uri);
          if (attempted.length == 1) {
            return Uint8List.fromList([0, 1, 2]); // Bad hash on first mirror.
          }
          return zipBytes;
        },
      );

      final pkg = VirtualDisplayDriverPackage(
        arch: 'x64',
        fileName: 'test.zip',
        sha256: expectedSha,
        urls: [
          Uri.parse('https://mirror1.invalid/test.zip'),
          Uri.parse('https://mirror2.invalid/test.zip'),
        ],
      );

      final res = await fetcher.fetchAndExtract(pkg);
      addTearDown(() async {
        if (await res.tempRoot.exists()) {
          await res.tempRoot.delete(recursive: true);
        }
      });

      expect(attempted, hasLength(2));
      expect(
        await File(p.join(res.driverDir, 'MttVDD.inf')).readAsString(),
        'inf-content',
      );
      expect(await File(p.join(res.driverDir, 'MttVDD.dll')).readAsBytes(), [
        1,
        2,
        3,
        4,
      ]);
      expect(await File(p.join(res.driverDir, 'evil.txt')).exists(), isFalse);
    },
  );

  test('rejects archive missing required driver files', () async {
    final zipBytes = _buildStoreZip({
      'VirtualDisplayDriver/MttVDD.inf': 'only-inf'.codeUnits,
    });
    final tmp = await Directory.systemTemp.createTemp('vdd_missing_test_');
    addTearDown(() => tmp.delete(recursive: true));

    await expectLater(
      VirtualDisplayDriverFetcher.extractDriverZip(zipBytes, tmp),
      throwsA(isA<FormatException>()),
    );
  });
}
