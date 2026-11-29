import 'package:path/path.dart' as p;

bool get defaultPluginSlotsEnabled => false;

Future<String?> verifyLocalPluginConfigPath(
  String target, {
  required String configDir,
  required bool Function(String segment) isProtected,
  required p.Context paths,
}) async => target;
