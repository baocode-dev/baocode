import '../chat/composer/composer_files.dart';
import 'uuremote_paste_stub.dart'
    if (dart.library.io) 'uuremote_paste_io.dart'
    as platform;

/// Resolves macOS UU Remote lazy-transfer clipboard sentinels
/// (`.../com.netease.uuremote.server/Clipboard/.uuremote_*`, 0 bytes) into the
/// real files they represent. Non-sentinel entries pass through unchanged.
Future<List<ComposerFile>> resolveUuRemotePasteFiles(
  List<ComposerFile> files,
) => platform.resolveUuRemotePasteFiles(files);
