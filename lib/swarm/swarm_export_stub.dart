import 'dart:typed_data';

Future<void> exportSwarmBytes(String path, Uint8List bytes) =>
    Future.error(UnsupportedError('Native file export is unavailable'));
