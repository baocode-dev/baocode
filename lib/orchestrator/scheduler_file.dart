import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'orchestrator_mode.dart';
import 'scheduler_file_stub.dart'
    if (dart.library.io) 'scheduler_file_io.dart'
    as storage_impl;

/// Low-level persistence and watching abstraction for `.scheduler` JSON files
/// and sibling `.board.md` consensus boards.
abstract interface class SchedulerFileStorage {
  /// Directory where newly allocated `<rand>.scheduler` and `<rand>.board.md`
  /// files live.
  String get directoryPath;

  Future<String?> readString(String path);

  Future<void> writeStringAtomic(String path, String contents);

  Future<bool> exists(String path);

  /// Watches [path] for external writes/edits/renames and returns a cancel handle.
  VoidCallback watch(String path, VoidCallback onChanged);
}

/// In-memory storage backend used on web and under `FLUTTER_TEST` when no
/// explicit [dirPath] is passed.
class MemorySchedulerFileStorage implements SchedulerFileStorage {
  MemorySchedulerFileStorage({this.directoryPath = '/memory/schedulers'});

  @override
  final String directoryPath;

  final Map<String, String> _files = {};
  final Map<String, List<VoidCallback>> _watchers = {};

  String _key(String path) => p.normalize(path);

  @override
  Future<String?> readString(String path) async => _files[_key(path)];

  @override
  Future<void> writeStringAtomic(String path, String contents) async {
    final key = _key(path);
    _files[key] = contents;
  }

  /// Simulates an external agent `Write` / `Edit` to [path] and triggers active
  /// watchers registered via [watch].
  Future<void> writeExternal(String path, String contents) async {
    final key = _key(path);
    _files[key] = contents;
    final listeners = List<VoidCallback>.of(_watchers[key] ?? const []);
    for (final listener in listeners) {
      scheduleMicrotask(listener);
    }
  }

  @override
  Future<bool> exists(String path) async => _files.containsKey(_key(path));

  @override
  VoidCallback watch(String path, VoidCallback onChanged) {
    final key = _key(path);
    (_watchers[key] ??= []).add(onChanged);
    return () {
      final list = _watchers[key];
      list?.remove(onChanged);
      if (list != null && list.isEmpty) {
        _watchers.remove(key);
      }
    };
  }

  void clear() {
    _files.clear();
    _watchers.clear();
  }
}

/// Parsed v2 `.scheduler` JSON document defining one orchestration team.
@immutable
class SchedulerFrame {
  const SchedulerFrame({
    this.version = 1,
    required this.title,
    this.leader = const OrchestratorLeader(),
    this.fallback = defaultFallback,
    required this.roles,
    this.rules = const OrchestratorRules(),
  });

  static const String defaultFallback = 'auto';

  final int version;
  final String title;
  final OrchestratorLeader leader;

  /// Top-level fallback policy; always normalized to `"auto"` in v2.
  final String fallback;
  final List<OrchestratorRole> roles;
  final OrchestratorRules rules;

  List<OrchestratorRole> get buildRoles => [
    for (final role in roles)
      if (role.stage == OrchestratorRoleStage.build) role,
  ];

  List<OrchestratorRole> get verifyRoles => [
    for (final role in roles)
      if (role.stage == OrchestratorRoleStage.verify) role,
  ];

  /// Looks up a role by exact `id` or `name`, falling back to case-insensitive
  /// match.
  OrchestratorRole? roleByNameOrId(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    for (final role in roles) {
      if (role.id == trimmed || role.name == trimmed) return role;
    }
    final lower = trimmed.toLowerCase();
    for (final role in roles) {
      if (role.id.toLowerCase() == lower || role.name.toLowerCase() == lower) {
        return role;
      }
    }
    return null;
  }

  /// Non-fatal validation warnings (e.g. missing model id).
  List<String> validate() {
    final warnings = <String>[];
    if (roles.isEmpty) {
      warnings.add('roles 不能为空，至少需要定义一个执行或审查角色。');
    }
    for (final role in roles) {
      if (role.model.trim().isEmpty) {
        warnings.add('角色「${role.name}」未指定模型。');
      }
    }
    return warnings;
  }

  SchedulerFrame copyWith({
    int? version,
    String? title,
    OrchestratorLeader? leader,
    String? fallback,
    List<OrchestratorRole>? roles,
    OrchestratorRules? rules,
  }) => SchedulerFrame(
    version: version ?? this.version,
    title: title ?? this.title,
    leader: leader ?? this.leader,
    fallback: defaultFallback,
    roles: roles ?? this.roles,
    rules: rules ?? this.rules,
  );

  /// Serializes to the clean v2 `.scheduler` JSON schema:
  /// - top-level `fallback` fixed to `"auto"`
  /// - per-role `permission` and `fallback` omitted
  Map<String, Object?> toJson() => {
    'version': version,
    'title': title,
    'leader': leader.toSchedulerJson(),
    'fallback': defaultFallback,
    'roles': [for (final role in roles) role.toSchedulerJson()],
    'rules': rules.toSchedulerJson(),
  };

  /// Pretty-printed JSON string suitable for writing to `<rand>.scheduler`.
  String toPrettyJson() =>
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n';

  /// Converts into an [OrchestratorMode] for canvas rendering compatibility.
  OrchestratorMode toOrchestratorMode({String? id}) {
    final mode = OrchestratorMode(
      id: id ?? 'scheduler-${generateOrchestratorRoleId(title)}',
      name: title,
      description: '',
      leader: leader,
      roles: roles,
      rules: rules.copyWith(autoFallback: true),
    );
    return mode.copyWith(description: mode.autoDescription);
  }

  /// Builds a v2 [SchedulerFrame] from an [OrchestratorMode] (e.g. after canvas
  /// node edits), stripping legacy per-role `permission` and `fallback`.
  factory SchedulerFrame.fromOrchestratorMode(OrchestratorMode mode) {
    final taken = <String>{};
    final normalizedRoles = <OrchestratorRole>[];
    for (var i = 0; i < mode.roles.length; i++) {
      final role = mode.roles[i];
      final rawId = role.id.trim();
      final id = (rawId.isEmpty || taken.contains(rawId))
          ? generateOrchestratorRoleId(
              role.name,
              fallbackIndex: i,
              taken: taken,
            )
          : rawId;
      taken.add(id);
      normalizedRoles.add(
        OrchestratorRole(
          id: id,
          stage: role.stage,
          name: role.name.trim().isEmpty ? '角色 ${i + 1}' : role.name.trim(),
          duty: role.duty.trim(),
          agentId: canonicalOrchestratorAgentId(role.agentId),
          agentLabel: role.agentLabel.trim().isEmpty
              ? defaultOrchestratorAgentLabel(role.agentId)
              : role.agentLabel.trim(),
          model: role.model.trim(),
          effort: role.effort.trim(),
          countPolicy: role.countPolicy,
          permission: role.stage == OrchestratorRoleStage.verify
              ? OrchestratorRolePermission.readOnly
              : OrchestratorRolePermission.write,
        ),
      );
    }
    return SchedulerFrame(
      version: 1,
      title: mode.name.trim().isEmpty ? '编排方案' : mode.name.trim(),
      leader: mode.leader,
      fallback: defaultFallback,
      roles: List.unmodifiable(normalizedRoles),
      rules: mode.rules.copyWith(autoFallback: true),
    );
  }

  /// Parses and validates a decoded `.scheduler` JSON object.
  ///
  /// Throws a descriptive [FormatException] when `roles` is missing or empty.
  factory SchedulerFrame.fromJson(Map<Object?, Object?> json) {
    final versionRaw = json['version'];
    final version = switch (versionRaw) {
      final num n when n.toInt() > 0 => n.toInt(),
      _ => 1,
    };
    final rawTitle = '${json['title'] ?? json['name'] ?? ''}'.trim();
    final title = rawTitle.isEmpty ? '编排方案' : rawTitle;

    final leader = json['leader'] is Map
        ? OrchestratorLeader.fromJson(json['leader'] as Map<Object?, Object?>)
        : const OrchestratorLeader();

    final rawRoles = json['roles'];
    if (rawRoles is! List || rawRoles.isEmpty) {
      throw const FormatException(
        '.scheduler JSON 必须包含非空的 "roles" 数组。',
      );
    }

    final takenIds = <String>{};
    final roles = <OrchestratorRole>[];
    for (var i = 0; i < rawRoles.length; i++) {
      final entry = rawRoles[i];
      if (entry is! Map) {
        throw FormatException('.scheduler roles[$i] 必须是 JSON 对象。');
      }
      final map = entry.cast<Object?, Object?>();
      final rawName = '${map['name'] ?? ''}'.trim();
      final rawId = '${map['id'] ?? ''}'.trim();
      if (rawName.isEmpty && rawId.isEmpty) {
        throw FormatException('.scheduler roles[$i] 缺少必填字段 "name"。');
      }
      final name = rawName.isEmpty ? rawId : rawName;
      final id = (rawId.isEmpty || takenIds.contains(rawId))
          ? generateOrchestratorRoleId(name, fallbackIndex: i, taken: takenIds)
          : rawId;
      takenIds.add(id);

      final parsed = OrchestratorRole.fromJson(
        {...map, 'id': id, 'name': name},
        fallbackIndex: i,
      );
      final stage = parsed.stage;
      roles.add(
        OrchestratorRole(
          id: id,
          stage: stage,
          name: parsed.name,
          duty: parsed.duty,
          agentId: parsed.agentId,
          agentLabel: parsed.agentLabel,
          model: parsed.model,
          effort: parsed.effort,
          countPolicy: parsed.countPolicy,
          // In v2 `.scheduler`, permission is behavioral by stage and never
          // serialized back out.
          permission: stage == OrchestratorRoleStage.verify
              ? OrchestratorRolePermission.readOnly
              : OrchestratorRolePermission.write,
        ),
      );
    }

    final rules = json['rules'] is Map
        ? OrchestratorRules.fromJson(
            json['rules'] as Map<Object?, Object?>,
          ).copyWith(autoFallback: true)
        : const OrchestratorRules(autoFallback: true);

    return SchedulerFrame(
      version: version,
      title: title,
      leader: leader,
      fallback: defaultFallback,
      roles: List.unmodifiable(roles),
      rules: rules,
    );
  }

  /// Parses and validates a raw `.scheduler` JSON string.
  static SchedulerFrame parse(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('.scheduler 文件内容为空。');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      throw FormatException('.scheduler JSON 解析失败: ${error.message}');
    }
    if (decoded is! Map) {
      throw const FormatException('.scheduler 根节点必须是 JSON 对象。');
    }
    return SchedulerFrame.fromJson(decoded);
  }

  @override
  bool operator ==(Object other) =>
      other is SchedulerFrame &&
      other.version == version &&
      other.title == title &&
      other.leader == leader &&
      other.fallback == fallback &&
      listEquals(other.roles, roles) &&
      other.rules == rules;

  @override
  int get hashCode => Object.hash(
    version,
    title,
    leader,
    fallback,
    Object.hashAll(roles),
    rules,
  );
}

/// One parsed entry from `<rand>.board.md`.
@immutable
class BoardEntry {
  const BoardEntry({
    required this.seq,
    required this.timestamp,
    required this.author,
    required this.section,
    required this.content,
  });

  final int seq;

  /// `HH:mm:ss` timestamp recorded when appended.
  final String timestamp;

  /// Readable short name of the author (e.g. `"后端"`, `"前端-2"`, `"指挥官"`).
  final String author;

  /// Section tag (e.g. `"共识"`, `"进度"`, `"接口约定"`, `"风险"`).
  final String section;

  final String content;

  String formatMarkdown() =>
      '### #$seq | $timestamp | $author | $section\n${content.trim()}\n';

  @override
  bool operator ==(Object other) =>
      other is BoardEntry &&
      other.seq == seq &&
      other.timestamp == timestamp &&
      other.author == author &&
      other.section == section &&
      other.content == content;

  @override
  int get hashCode => Object.hash(seq, timestamp, author, section, content);
}

/// Manages `.scheduler` JSON files and sibling mutex-protected `.board.md`
/// consensus boards under `<DataDirectory.current.stateDir>/schedulers/`.
class SchedulerFile {
  SchedulerFile({
    SchedulerFileStorage? storage,
    String? dirPath,
    DateTime Function()? clock,
    Random? random,
  }) : storage =
           storage ??
           storage_impl.createSchedulerFileStorage(dirPath: dirPath),
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  static final SchedulerFile instance = SchedulerFile();

  final SchedulerFileStorage storage;
  final DateTime Function() _clock;
  final Random _random;

  static final RegExp _pathSeparators = RegExp(r'[/\\]');
  static final RegExp _boardHeaderPattern = RegExp(
    r'^###\s+#(\d+)\s*\|\s*([^|\n]+?)\s*\|\s*([^|\n]+?)\s*\|\s*([^\n]+?)\s*$',
    multiLine: true,
  );

  /// Process-wide per-board async mutex tails ensuring concurrent workers never
  /// clobber `<rand>.board.md`.
  static final Map<String, Future<void>> _boardLocks = {};

  /// Whether [path] points to a `.scheduler` file under a `schedulers/` folder.
  static bool isSchedulerPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final segments = trimmed
        .split(_pathSeparators)
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.length < 2) return false;
    final hasSchedulersDir = segments
        .sublist(0, segments.length - 1)
        .any((s) => s.toLowerCase() == 'schedulers');
    if (!hasSchedulersDir) return false;
    final fileName = segments.last.toLowerCase();
    return fileName.endsWith('.scheduler') &&
        fileName.length > '.scheduler'.length;
  }

  /// Whether [path] points to a `.board.md` file under a `schedulers/` folder.
  static bool isBoardPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final segments = trimmed
        .split(_pathSeparators)
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.length < 2) return false;
    final hasSchedulersDir = segments
        .sublist(0, segments.length - 1)
        .any((s) => s.toLowerCase() == 'schedulers');
    if (!hasSchedulersDir) return false;
    final fileName = segments.last.toLowerCase();
    return fileName.endsWith('.board.md') &&
        fileName.length > '.board.md'.length;
  }

  /// Derives the sibling `.board.md` path for a given [schedulerPath].
  static String boardPathFor(String schedulerPath) {
    final trimmed = schedulerPath.trim();
    if (trimmed.toLowerCase().endsWith('.scheduler')) {
      return '${trimmed.substring(0, trimmed.length - '.scheduler'.length)}.board.md';
    }
    return '$trimmed.board.md';
  }

  /// Allocates a fresh random pair `<rand>.scheduler` and `<rand>.board.md`
  /// inside [storage.directoryPath].
  ({String schedulerPath, String boardPath}) allocatePaths() {
    final slug = _randomSlug();
    final schedulerPath = p.join(storage.directoryPath, '$slug.scheduler');
    final boardPath = p.join(storage.directoryPath, '$slug.board.md');
    return (schedulerPath: schedulerPath, boardPath: boardPath);
  }

  String _randomSlug() {
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final buf = StringBuffer();
    for (var i = 0; i < 12; i++) {
      buf.write(alphabet[_random.nextInt(alphabet.length)]);
    }
    return buf.toString();
  }

  /// Atomically writes [frame] as formatted v2 `.scheduler` JSON to [path].
  Future<void> writeScheduler(String path, SchedulerFrame frame) =>
      storage.writeStringAtomic(path, frame.toPrettyJson());

  /// Reads and parses [path]. Returns `null` if the file does not exist yet.
  /// Throws [FormatException] if the file exists but contains invalid JSON/schema.
  Future<SchedulerFrame?> readScheduler(String path) async {
    final raw = await storage.readString(path);
    if (raw == null) return null;
    return SchedulerFrame.parse(raw);
  }

  /// Non-throwing variant of [readScheduler] for live watchers and UI cards.
  Future<({SchedulerFrame? frame, String? error, String? rawText})>
  tryReadScheduler(String path) async {
    final raw = await storage.readString(path);
    if (raw == null) return (frame: null, error: null, rawText: null);
    try {
      return (frame: SchedulerFrame.parse(raw), error: null, rawText: raw);
    } on FormatException catch (error) {
      return (frame: null, error: error.message, rawText: raw);
    }
  }

  /// Watches [path] for external `Write`/`Edit` updates.
  VoidCallback watchScheduler(String path, VoidCallback onChanged) =>
      storage.watch(path, onChanged);

  /// Appends one consensus entry into [boardPath] under a process-wide async
  /// mutex keyed by normalized [boardPath] so concurrent workers never clobber
  /// each other's entries.
  Future<BoardEntry> appendBoardEntry({
    required String boardPath,
    required String authorShortName,
    required String content,
    String section = '共识',
  }) {
    final cleanContent = content.trim();
    if (cleanContent.isEmpty) {
      return Future.error(ArgumentError('Board entry content must not be empty.'));
    }
    final cleanAuthor = authorShortName.trim().isEmpty
        ? '成员'
        : authorShortName.trim();
    final cleanSection = section.trim().isEmpty ? '共识' : section.trim();

    return _withBoardLock(boardPath, () async {
      final existing = await storage.readString(boardPath) ?? '';
      final parsed = parseBoardEntries(existing);
      var maxSeq = 0;
      for (final item in parsed) {
        if (item.seq > maxSeq) maxSeq = item.seq;
      }
      final now = _clock();
      final timeLabel =
          '${now.hour.toString().padLeft(2, '0')}:'
          '${now.minute.toString().padLeft(2, '0')}:'
          '${now.second.toString().padLeft(2, '0')}';

      final entry = BoardEntry(
        seq: maxSeq + 1,
        timestamp: timeLabel,
        author: cleanAuthor,
        section: cleanSection,
        content: cleanContent,
      );

      final buf = StringBuffer();
      if (existing.trim().isNotEmpty) {
        buf.write(existing.trimRight());
        buf.write('\n\n');
      }
      buf.write(entry.formatMarkdown());

      await storage.writeStringAtomic(boardPath, buf.toString());
      return entry;
    });
  }

  /// Reads and parses all entries currently in [boardPath].
  Future<List<BoardEntry>> readBoardEntries(String boardPath) async {
    final raw = await storage.readString(boardPath);
    if (raw == null || raw.trim().isEmpty) return const [];
    return parseBoardEntries(raw);
  }

  /// Returns the number of entries recorded in [boardPath].
  Future<int> boardEntryCount(String boardPath) async =>
      (await readBoardEntries(boardPath)).length;

  /// Returns a compact multi-line summary of the latest [maxEntries] entries in
  /// [boardPath] suitable for coordinator reminders and dock cards.
  Future<String> recentBoardSummary(
    String boardPath, {
    int maxEntries = 6,
  }) async {
    final entries = await readBoardEntries(boardPath);
    return formatRecentBoardSummary(entries, maxEntries: maxEntries);
  }

  /// Parses structured [BoardEntry] records from `<rand>.board.md` text.
  static List<BoardEntry> parseBoardEntries(String markdown) {
    if (markdown.trim().isEmpty) return const [];
    final matches = _boardHeaderPattern.allMatches(markdown).toList();
    if (matches.isEmpty) return const [];
    final entries = <BoardEntry>[];
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final bodyStart = m.end;
      final bodyEnd = i + 1 < matches.length
          ? matches[i + 1].start
          : markdown.length;
      final body = markdown.substring(bodyStart, bodyEnd).trim();
      entries.add(
        BoardEntry(
          seq: int.parse(m.group(1)!),
          timestamp: m.group(2)!.trim(),
          author: m.group(3)!.trim(),
          section: m.group(4)!.trim(),
          content: body,
        ),
      );
    }
    return List.unmodifiable(entries);
  }

  /// Formats up to [maxEntries] latest entries into compact 1-line bullets.
  static String formatRecentBoardSummary(
    List<BoardEntry> entries, {
    int maxEntries = 6,
  }) {
    if (entries.isEmpty || maxEntries <= 0) return '（尚无共识记录）';
    final slice = entries.length > maxEntries
        ? entries.sublist(entries.length - maxEntries)
        : entries;
    return slice
        .map((e) {
          final oneLine = e.content.replaceAll(RegExp(r'\s+'), ' ').trim();
          final snippet = oneLine.length > 100
              ? '${oneLine.substring(0, 100)}…'
              : oneLine;
          return '- #${e.seq} [${e.section}] ${e.author}: $snippet';
        })
        .join('\n');
  }

  static Future<T> _withBoardLock<T>(
    String boardPath,
    Future<T> Function() action,
  ) {
    final key = p.normalize(boardPath);
    final prev = _boardLocks[key] ?? Future<void>.value();
    final done = Completer<void>();
    final tail = prev.whenComplete(() {}).then((_) => done.future);
    _boardLocks[key] = tail;

    return prev.whenComplete(() {}).then((_) async {
      try {
        return await action();
      } finally {
        done.complete();
        if (identical(_boardLocks[key], tail)) {
          _boardLocks.remove(key);
        }
      }
    });
  }
}
