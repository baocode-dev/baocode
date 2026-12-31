import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:bao_remote/local.dart';
import 'package:path/path.dart' as p;

import '../../platform/data_dir.dart';
import '../agent_kernel.dart';
import '../plugins/kernel_plugin_manager.dart' show KernelPluginManager;

/// Claude Code's own record of its sessions on this machine (see
/// [ClaudeSessions]).
class ClaudeStorage
    implements SessionCatalog, MovesSessions, ReadsNamedSessions {
  const ClaudeStorage({this.configDir, this.tempDir, this.cacheFile});

  /// Where Claude Code keeps its state; by default `BAOCODE_CLAUDE_DATA_PATH`
  /// as the login shell has it, else `CLAUDE_CONFIG_DIR`, else
  /// `<home>/.claude`.
  final String? configDir;

  /// Where it keeps what a session's tasks print (`claude-<uid>/`); the
  /// system's temporary folder by default.
  final String? tempDir;

  /// Where what was made of each session file is kept between runs; in the
  /// app's cache folder by default.
  final String? cacheFile;

  ClaudeSessions get _sessions => ClaudeSessions(
    configDir: configDir,
    tempDir: tempDir,
    cacheFile:
        cacheFile ??
        p.join(DataDirectory.current.cacheDir, 'claude-sessions.json'),
  );

  @override
  Future<void> delete(String id) async {
    final sessions = _sessions;
    // What any plugin (e.g. Antigravity) kept of it, if it ran there: its
    // process ended and its backend session files gone with the conversation's.
    final manager = KernelPluginManager.current;
    if (manager != null) {
      try {
        final linked = await sessions.linkedPluginSessions(id);
        await forgetLinkedPlugins(manager, id, linked);
      } on Object {
        // The conversation goes all the same.
      }
    }
    await sessions.delete(id);
  }

  /// Tells each plugin recorded in [linked] to drop backend state for
  /// [sessionId]. Errors are ignored per session so one failing plugin does not
  /// skip the rest or fail conversation deletion.
  static Future<void> forgetLinkedPlugins(
    KernelPluginManager manager,
    String sessionId,
    Map<String, Iterable<String>> linked, {
    String? cwd,
  }) async {
    for (final MapEntry(key: pluginId, value: remoteIds) in linked.entries) {
      for (final remoteId in remoteIds) {
        if (remoteId.isEmpty) continue;
        try {
          await manager.forgetSession(
            pluginId,
            sessionId: sessionId,
            remoteSessionId: remoteId,
            cwd: cwd,
          );
        } on Object {
          // Best-effort cleanup.
        }
      }
    }
  }

  @override
  Future<int> moveSessions(String from, String to) => _sessions.move(from, to);

  /// Read from the head of each file, the listing hiding some of them.
  @override
  Future<List<SessionRecord>> sessionsNamed(Set<String> ids) async {
    final root = p.join(
      configDir ?? await ClaudeEnvironment.configDir(),
      'projects',
    );
    return Isolate.run(() => _named(root, ids));
  }

  static List<SessionRecord> _named(String root, Set<String> ids) {
    final directory = Directory(root);
    if (!directory.existsSync()) return const [];
    final found = <SessionRecord>[];
    for (final project in directory.listSync().whereType<Directory>()) {
      for (final file in project.listSync().whereType<File>()) {
        if (p.extension(file.path) != '.jsonl') continue;
        final id = p.basenameWithoutExtension(file.path);
        if (!ids.contains(id)) continue;
        try {
          final (:cwd, :title) = _head(file);
          if (cwd == null) continue;
          found.add(
            SessionRecord(
              id: id,
              title: title,
              updatedAt: file.lastModifiedSync(),
              cwd: cwd,
              path: file.path,
            ),
          );
        } on FileSystemException {
          // Gone meanwhile, or not to be read: not listed.
        }
      }
    }
    return found;
  }

  /// Where the session in [file] works and the title it was given, as its
  /// first lines say.
  static ({String? cwd, String title}) _head(File file) {
    final opened = file.openSync();
    final String text;
    try {
      // A worker's brief, in its first message, is long.
      text = utf8.decode(opened.readSync(512 * 1024), allowMalformed: true);
    } finally {
      opened.closeSync();
    }
    String? cwd;
    var title = '';
    for (final line in const LineSplitter().convert(text)) {
      final Object? entry;
      try {
        entry = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (entry is! Map) continue;
      if (entry['cwd'] case final String at) cwd ??= at;
      if (entry case {
        'type': 'custom-title',
        'customTitle': final String given,
      }) {
        title = given;
      }
      if (cwd != null && title.isNotEmpty) break;
    }
    return (cwd: cwd, title: title);
  }

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final project in await _sessions.projects()) projectRecord(project),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    return sessionsFor(
      await _sessions.projects(),
      path: cwd,
      realPath: _localRealPath(cwd),
      cwd: cwd,
    );
  }

  static String? _localRealPath(String path) {
    try {
      return p.normalize(Directory(path).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
  }

  /// The sessions of every project in [projects] that refers to [path]
  /// (matching through symbolic links via [realPath] and each project's
  /// resolved path), newest first and deduplicated by id, with each record's
  /// `cwd` set to [cwd].
  static List<SessionRecord> sessionsFor(
    Iterable<ClaudeProjectSummary> projects, {
    required String path,
    String? realPath,
    required String cwd,
    p.Context? paths,
  }) {
    final matched = [
      for (final project in projects)
        if (project.matchesPath(path, targetRealPath: realPath, context: paths))
          ...project.sessions,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final seen = <String>{};
    return [
      for (final session in matched)
        if (seen.add(session.id))
          SessionRecord(
            id: session.id,
            title: session.title,
            updatedAt: session.updatedAt,
            cwd: cwd,
            path: session.path,
            lastUserMessage: session.lastPrompt,
          ),
    ];
  }

  /// What the session [id] kept of its goal (see [ClaudeSessions.goal]).
  Future<List<Map<String, Object?>>> goal(String id) => _sessions.goal(id);

  /// Copies the session [id] into a new one, [into] (see
  /// [ClaudeSessions.fork]): its file.
  Future<String> fork(
    String id,
    String into, {
    String? before,
    String? title,
  }) => _sessions.fork(id, into, before: before, title: title);

  /// The session's conversation along the branch it ended on.
  static Future<List<Map<String, Object?>>> read(SessionRecord session) async {
    final path =
        session.path ??
        await ClaudeSessions.findFile(session.id, cwd: session.cwd);
    if (path == null) return const [];
    return ClaudeSessions.read(path);
  }

  /// Where per-session `.idx.gz` turn indexes are kept on this machine.
  static String get indexCacheDir =>
      p.join(DataDirectory.current.cacheDir, 'session-index');

  /// Some of it (see [ClaudeSessions.readPage]).
  static Future<ClaudeHistoryPage> readPage(
    SessionRecord session, {
    required int turns,
    String? before,
    String? until,
  }) async {
    final path =
        session.path ??
        await ClaudeSessions.findFile(session.id, cwd: session.cwd);
    if (path == null) return const ClaudeHistoryPage([]);
    return ClaudeSessions.readPage(
      path,
      turns: turns,
      before: before,
      until: until,
      indexDir: indexCacheDir,
    );
  }

  /// Searches unloaded turns of [session] before [before] using its persisted
  /// [SessionIndex].
  static Future<List<IndexedTurnHit>> searchEarlier(
    SessionRecord session,
    String patternSource, {
    required bool caseSensitive,
    String? before,
  }) async {
    final path =
        session.path ??
        await ClaudeSessions.findFile(session.id, cwd: session.cwd);
    if (path == null) return const [];
    return ClaudeSessions.searchEarlier(
      path,
      patternSource,
      caseSensitive: caseSensitive,
      before: before,
      indexDir: indexCacheDir,
    );
  }

  /// [project] as the kernels list it, its folder and sessions' given by
  /// [location] (on another machine, see host.dart).
  static ProjectRecord projectRecord(
    ClaudeProjectSummary project, {
    String Function(String path)? location,
  }) => ProjectRecord(
    path: location?.call(project.path) ?? project.path,
    sessions: [
      for (final session in project.sessions)
        SessionRecord(
          id: session.id,
          title: session.title,
          updatedAt: session.updatedAt,
          cwd: location?.call(session.cwd) ?? session.cwd,
          path: session.path,
          lastUserMessage: session.lastPrompt,
        ),
    ],
  );
}
