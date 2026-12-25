/// This machine's files, Git, search, review stores and Claude Code:
/// what the app runs for a local project, and the server for a remote one.
library;

export 'claude.dart';
export 'files.dart';
export 'git.dart';
export 'review.dart';
export 'search.dart';
export 'src/claude/claude_environment.dart';
export 'src/claude/claude_release.dart';
export 'src/claude/claude_runtime.dart';
export 'src/claude/claude_sessions.dart';
export 'src/claude/claude_settings_file.dart';
export 'src/claude/cli_locator.dart';
export 'src/claude/session_index.dart';
export 'src/files/git_ignore.dart';
export 'src/files/local_files.dart';
export 'src/files/recursive_watch.dart';
export 'src/git/git_runner.dart';
export 'src/platform/app_paths.dart';
export 'src/platform/machine_platform.dart';
export 'src/platform/process_isolate.dart';
export 'src/platform/process_tree.dart';
export 'src/review/blob_review_store.dart';
export 'src/search/local_search.dart';
export 'src/terminal/shell_integration_files.dart';
export 'terminal.dart';
