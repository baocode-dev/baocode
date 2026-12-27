import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show writeFileAtomically;
import 'swarm_board.dart';
import 'swarm_files.dart';

class DiskSwarmFiles implements SwarmFiles {
  DiskSwarmFiles(this.root);

  final String root;

  /// One write after another, as asked.
  Future<void> _written = Future.value();

  String _folder(String swarm) =>
      p.join(root, 'boards', swarm.replaceAll(RegExp(r'[^\w-]'), '_'));
  File _board(String swarm) => File(p.join(_folder(swarm), 'board.jsonl'));
  File _members(String swarm) => File(p.join(_folder(swarm), 'members.json'));

  void _then(Future<void> Function() write) =>
      _written = _written.then((_) => write()).catchError((Object error) {
        debugPrint('A swarm was not kept: $error');
      });

  @override
  Future<void> get written => _written;

  @override
  Future<Map<String, SwarmBoard>> load() async {
    final boards = <String, SwarmBoard>{};
    final folder = Directory(p.join(root, 'boards'));
    if (!await folder.exists()) return boards;
    await for (final entry in folder.list()) {
      if (entry is! Directory) continue;
      final swarm = p.basename(entry.path);
      try {
        final members = jsonDecode(await _members(swarm).readAsString());
        final board = _board(swarm);
        final text = await board.exists()
            ? utf8.decode(await board.readAsBytes(), allowMalformed: true)
            : '';
        // A line cut short does not take the next post with it.
        if (text.isNotEmpty && !text.endsWith('\n')) {
          await board.writeAsString('\n', mode: FileMode.append);
        }
        boards[swarm] = SwarmBoard.fromJson(
          members as Map,
          const LineSplitter().convert(text),
        );
      } on Object catch (error) {
        debugPrint('The swarm in ${entry.path} is not read: $error');
      }
    }
    return boards;
  }

  @override
  void append(String swarm, SwarmPost post) {
    final line = '${jsonEncode(post.toJson())}\n';
    _then(() async {
      final file = _board(swarm);
      await file.parent.create(recursive: true);
      await file.writeAsString(line, mode: FileMode.append, flush: true);
    });
  }

  @override
  void keep(String swarm, SwarmBoard board) {
    // Capture this snapshot now. A later keep may refer to an append
    // queued after this write, so it cannot replace this one's contents.
    final snapshot = const JsonEncoder.withIndent('  ').convert(board.toJson());
    _then(() async {
      final file = _members(swarm);
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, snapshot);
    });
  }

  @override
  Future<String?> writeSkill(String text) async {
    final folder = p.join(root, 'skill');
    final file = File(p.join(folder, '.claude', 'skills', 'swarm', 'SKILL.md'));
    try {
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, text);
      return folder;
    } on Object catch (error) {
      debugPrint('There is no /swarm, its text was not written: $error');
      return null;
    }
  }
}
