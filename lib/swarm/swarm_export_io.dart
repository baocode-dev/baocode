import 'dart:io';
import 'dart:typed_data';

import '../platform/data_dir.dart' show writeBytesAtomically;

Future<void> exportSwarmBytes(String path, Uint8List bytes) =>
    writeBytesAtomically(File(path), bytes);
