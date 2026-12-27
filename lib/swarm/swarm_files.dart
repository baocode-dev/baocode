import 'swarm_board.dart';
import 'swarm_files_stub.dart'
    if (dart.library.io) 'swarm_files_io.dart'
    as platform;

/// Where swarms are kept, a folder each, by their coordinator's session: the
/// board (`board.jsonl`, a post a line, only ever added to) and the members
/// (`members.json`). A post is written before the members it moves: cut
/// short between the two, no post is lost, and one is read again.
abstract interface class SwarmFiles {
  /// The path used for a file claim, resolving aliases on disk.
  static String editPath(String path) => platform.editPath(path);

  /// In the folder [root]; none kept on the web.
  factory SwarmFiles(String root) = platform.DiskSwarmFiles;

  /// Those kept, by their coordinators' sessions.
  Future<Map<String, SwarmBoard>> load();

  void append(String swarm, SwarmPost post);

  /// Keeps [board]'s members and title, as they are now.
  void keep(String swarm, SwarmBoard board);

  /// Done with what was asked of it so far.
  Future<void> get written;

  /// Writes the `/swarm` skill: the folder to give sessions for it
  /// (ClaudeLaunchAddition.skills); null where there is none.
  Future<String?> writeSkill(String text);

  /// Whether the user chose to skip the launch confirmation card next time.
  Future<bool> readAutoLaunch();

  void writeAutoLaunch(bool value);
}
