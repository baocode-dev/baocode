import '../chat/composer/composer_files.dart';
import 'uuremote_paste_stub.dart'
    if (dart.library.io) 'uuremote_paste_io.dart'
    as platform;

/// Snapshot of the macOS general pasteboard used to detect UU Remote clearing
/// the pasteboard immediately after a sentinel transfer finishes.
typedef PasteboardState = ({int changeCount, bool isEmpty});

typedef PasteboardStateReader = Future<PasteboardState?> Function();

/// Resolves macOS UU Remote lazy-transfer clipboard sentinels
/// (`.../com.netease.uuremote.server/Clipboard/.uuremote_*`, 0 bytes) into the
/// real files they represent. Non-sentinel entries pass through unchanged.
Future<List<ComposerFile>> resolveUuRemotePasteFiles(
  List<ComposerFile> files, {
  PasteboardStateReader? readPasteboardState,
}) => platform.resolveUuRemotePasteFiles(
  files,
  readPasteboardState: readPasteboardState,
);

/// Returns the last materialized UU Remote paste files when `UURemoteServer`
/// cleared `NSPasteboard.general` right after the first paste and nothing new
/// has been copied since.
Future<List<ComposerFile>> uuRemoteClearedPasteFallback({
  PasteboardStateReader? readPasteboardState,
}) => platform.uuRemoteClearedPasteFallback(
  readPasteboardState: readPasteboardState,
);
