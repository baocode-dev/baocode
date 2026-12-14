import 'dart:io';

import 'package:path/path.dart' as p;

/// Whether [path] is in a folder the system keeps temporary things in (or is
/// one): what an agent makes there, a clone to run another agent in say, is
/// not a project of the user's.
bool isTempFolder(String path) =>
    p.isAbsolute(path) &&
    tempFolderRoots.any(
      (root) => p.equals(root, path) || p.isWithin(root, path),
    );

/// The system's temporary folders, as given and as resolved on disk (macOS's
/// `/tmp` and `$TMPDIR` link into `/private`; Windows's `TEMP` may use an 8.3
/// short name while tools print the long path).
final List<String> tempFolderRoots = () {
  final roots = <String>{};
  void add(String path) {
    if (path.isEmpty) return;
    final normalized = p.normalize(path);
    if (!p.isAbsolute(normalized) || normalized == p.rootPrefix(normalized)) {
      return;
    }
    roots.add(normalized);
    try {
      final resolved = p.normalize(Directory(path).resolveSymbolicLinksSync());
      if (p.isAbsolute(resolved) && resolved != p.rootPrefix(resolved)) {
        roots.add(resolved);
      }
    } on FileSystemException {
      // Not there: as given.
    }
  }

  add(Directory.systemTemp.path);
  if (Platform.isWindows) {
    for (final name in ['TEMP', 'TMP']) {
      final value = Platform.environment[name];
      if (value != null && value.isNotEmpty) add(value);
    }
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      add(p.join(localAppData, 'Temp'));
    }
  } else {
    final tmpDir = Platform.environment['TMPDIR'];
    if (tmpDir != null && tmpDir.isNotEmpty) add(tmpDir);
    for (final path in ['/tmp', '/var/tmp']) {
      add(path);
    }
  }
  if (Platform.isMacOS) add('/private/var/folders');
  return List<String>.unmodifiable(roots);
}();
