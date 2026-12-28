import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart' show writeFileAtomically;
import 'swarm_board.dart';
import 'swarm_files.dart';

// A new file may not exist yet, but its parent can be a symlink.
String editPath(String path) {
  var at = p.normalize(path);
  final suffix = <String>[];
  while (true) {
    try {
      final real = File(at).resolveSymbolicLinksSync();
      return p.joinAll([real, ...suffix.reversed]);
    } on FileSystemException {
      final parent = p.dirname(at);
      if (at == parent) return path;
      suffix.add(p.basename(at));
      at = parent;
    }
  }
}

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
        final board = _board(swarm);
        final snapshot = _members(swarm);
        // A crash can leave the first append without a members snapshot.
        // Recover the board and the lead only, never invent worker sessions.
        final members = await snapshot.exists()
            ? jsonDecode(await snapshot.readAsString()) as Map
            : (SwarmBoard()
                    ..members[SwarmBoard.coordinator] = SwarmBoardMember(
                      SwarmBoard.coordinator,
                      conversation: swarm,
                      wake: SwarmWake.mentions,
                    ))
                  .toJson();
        final text = await board.exists()
            ? utf8.decode(await board.readAsBytes(), allowMalformed: true)
            : '';
        // A line cut short does not take the next post with it.
        if (text.isNotEmpty && !text.endsWith('\n')) {
          await board.writeAsString('\n', mode: FileMode.append);
        }
        final restored = SwarmBoard.fromJson(
          members,
          const LineSplitter().convert(text),
        );
        if (restored.posts.isNotEmpty || await snapshot.exists()) {
          boards[swarm] = restored;
        }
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

  final Map<String, String> _savedViews = {};

  @override
  void keep(String swarm, SwarmBoard board) {
    final view = board.overview == null
        ? null
        : jsonEncode({
            'headline': board.overview,
            'as_of_seq': board.overviewSeq,
          });
    // Capture this snapshot now. A later keep may refer to an append
    // queued after this write, so it cannot replace this one's contents.
    final snapshot = const JsonEncoder.withIndent('  ').convert(board.toJson());
    _then(() async {
      final file = _members(swarm);
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, snapshot);
      if (view != null && _savedViews[swarm] != view) {
        await writeFileAtomically(
          File(p.join(_folder(swarm), 'view.json')),
          view,
        );
        _savedViews[swarm] = view;
      }
    });
  }

  File _prefs() => File(p.join(root, 'prefs.json'));

  @override
  Future<bool> readAutoLaunch() async {
    try {
      final file = _prefs();
      if (!await file.exists()) return false;
      final data = jsonDecode(await file.readAsString());
      return data is Map && data['auto_launch'] == true;
    } on Object {
      return false;
    }
  }

  @override
  void writeAutoLaunch(bool value) {
    final encoded = jsonEncode({'auto_launch': value});
    _then(() async {
      final file = _prefs();
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, encoded);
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
