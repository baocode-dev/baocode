import 'dart:io';

export 'package:bao_remote/local.dart' show runGit, watchRepository;

/// Has [to] as [from] is: the same file or link, or gone where it is. A
/// folder at [from] is left out, but nothing else stays in its place.
Future<void> mirrorFile(String from, String to) async {
  const folder = FileSystemEntityType.directory;
  final type = await FileSystemEntity.type(from, followLinks: false);
  final there = await FileSystemEntity.type(to, followLinks: false);
  if (type == folder && there == folder) return;
  // Never written over: a link would have what it leads to, outside the
  // working tree, written instead.
  if (there != FileSystemEntityType.notFound) {
    await File(to).delete(recursive: true);
  }
  if (type == FileSystemEntityType.file) {
    await File(to).parent.create(recursive: true);
    await File(from).copy(to);
  } else if (type == FileSystemEntityType.link) {
    await Link(to).create(await Link(from).target(), recursive: true);
  }
}

/// [data] inflated from zlib's format.
List<int> zlibInflate(List<int> data) => ZLibDecoder().convert(data);
