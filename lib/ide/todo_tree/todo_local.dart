import 'todo_local_stub.dart'
    if (dart.library.io) 'todo_local_io.dart'
    as platform;
import 'todo_tag.dart';

/// One direct entry in a watched directory for single-level incremental checks.
class TodoDirEntry {
  const TodoDirEntry({required this.path, required this.isDirectory});

  final String path;
  final bool isDirectory;
}

/// Result of off-isolate block-comment verification or full-file scanning for
/// one local file.
///
/// When [hasBlockComment] is false (and [missing]/[binary]/[skipped] are all
/// false), the file contains no multiline block comment or docstring delimiters
/// (`/*`, `<!--`, `"""`, `'''`), so the caller can keep its fast-path
/// single-line matches without scanning the whole file.
class TodoLocalVerifyResult {
  const TodoLocalVerifyResult.noBlockComment()
    : missing = false,
      binary = false,
      skipped = false,
      hasBlockComment = false,
      matches = const [];

  const TodoLocalVerifyResult.matched(this.matches)
    : missing = false,
      binary = false,
      skipped = false,
      hasBlockComment = true;

  const TodoLocalVerifyResult.missing()
    : missing = true,
      binary = false,
      skipped = false,
      hasBlockComment = false,
      matches = const [];

  const TodoLocalVerifyResult.binary()
    : missing = false,
      binary = true,
      skipped = false,
      hasBlockComment = false,
      matches = const [];

  const TodoLocalVerifyResult.skipped()
    : missing = false,
      binary = false,
      skipped = true,
      hasBlockComment = false,
      matches = const [];

  final bool missing;
  final bool binary;
  final bool skipped;
  final bool hasBlockComment;
  final List<TodoCommentMatch> matches;
}

/// Verifies a batch of local files for multiline block-comment Todo tags on a
/// background isolate without touching `LocalFiles._serialize` or
/// `LocalFiles._snapshots`.
///
/// Returns `null` when the platform has no `dart:io` filesystem access.
Future<Map<String, TodoLocalVerifyResult>?> verifyLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) => platform.verifyLocalTodoFiles(
  paths,
  tags: tags,
  maxMatchesPerFile: maxMatchesPerFile,
  maxBytes: maxBytes,
);

/// Scans a batch of local files completely in a single background isolate run
/// for incremental edit/watch refreshes (returns `null` on web).
Future<Map<String, TodoLocalVerifyResult>?> scanLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) => platform.scanLocalTodoFiles(
  paths,
  tags: tags,
  maxMatchesPerFile: maxMatchesPerFile,
  maxBytes: maxBytes,
);

/// Scans a single local file on a background isolate (or returns null on web).
Future<TodoLocalVerifyResult?> scanLocalTodoFile(
  String path, {
  required List<String> tags,
  required int maxMatches,
  required int maxBytes,
}) => platform.scanLocalTodoFile(
  path,
  tags: tags,
  maxMatches: maxMatches,
  maxBytes: maxBytes,
);

/// Lists direct non-recursive entries of a local [directory] without polluting
/// `LocalFiles` caches. Returns `null` on web or if [directory] is unreadable;
/// returns `exists: false` when [directory] no longer exists.
Future<({bool exists, List<TodoDirEntry> entries})?> listLocalTodoDirectory(
  String directory,
) => platform.listLocalTodoDirectory(directory);
