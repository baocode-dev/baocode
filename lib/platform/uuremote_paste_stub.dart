import '../chat/composer/composer_files.dart';
import 'uuremote_paste.dart' show PasteboardStateReader;

Future<List<ComposerFile>> resolveUuRemotePasteFiles(
  List<ComposerFile> files, {
  PasteboardStateReader? readPasteboardState,
}) async => files;

Future<List<ComposerFile>> uuRemoteClearedPasteFallback({
  PasteboardStateReader? readPasteboardState,
}) async => const [];
