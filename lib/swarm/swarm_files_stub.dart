import 'swarm_board.dart';
import 'swarm_files.dart';

String editPath(String path) => path;

class DiskSwarmFiles implements SwarmFiles {
  DiskSwarmFiles(String root);

  @override
  Future<Map<String, SwarmBoard>> load() async => {};

  @override
  void append(String swarm, SwarmPost post) {}

  @override
  void keep(String swarm, SwarmBoard board) {}

  @override
  Future<void> get written async {}

  @override
  Future<String?> writeSkill(String text) async => null;

  @override
  Future<bool> readAutoLaunch() async => false;

  @override
  void writeAutoLaunch(bool value) {}
}
