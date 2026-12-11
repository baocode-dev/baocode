import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import '../remote/remote_location.dart';

/// Normalizes a project [cwd] for stable storage and lookup across both local
/// filesystem paths and remote SSH/WSL locations (`ssh://<host>/path`).
String normalizeProjectCwd(String cwd) {
  final trimmed = cwd.trim();
  if (trimmed.isEmpty) return '';
  if (RemoteLocation.isRemote(trimmed)) {
    final host = RemoteLocation.hostOf(trimmed);
    final path = RemoteLocation.pathOf(trimmed);
    return RemoteLocation.of(host, path);
  }
  return p.normalize(trimmed);
}

/// A BaoCode-owned project asset, decoupled from any external CLI's private
/// project registry (such as `~/.claude/projects/`).
class BaoProjectAsset {
  const BaoProjectAsset({
    required this.id,
    required this.name,
    required this.cwd,
    this.workspaceFolders = const [],
    this.hostId,
    this.icon,
    required this.createdAt,
    required this.updatedAt,
    this.archived = false,
  });

  /// Creates a new [BaoProjectAsset] with normalized paths and sensible
  /// defaults for [id], [name], [hostId], [createdAt], and [updatedAt].
  factory BaoProjectAsset.create({
    String? id,
    String? name,
    required String cwd,
    List<String> workspaceFolders = const [],
    String? hostId,
    String? icon,
    DateTime? now,
    bool archived = false,
  }) {
    final normalizedCwd = normalizeProjectCwd(cwd);
    if (normalizedCwd.isEmpty) {
      throw ArgumentError.value(cwd, 'cwd', 'must not be empty');
    }
    final ts = (now ?? DateTime.now()).toUtc();
    final resolvedHost = _nonEmptyOrNull(hostId) ??
        RemoteLocation.hostOf(normalizedCwd);
    final resolvedName = _nonEmptyOrNull(name) ??
        RemoteLocation.nameOf(normalizedCwd);
    final resolvedId = _nonEmptyOrNull(id) ?? _generateProjectId(ts);
    return BaoProjectAsset(
      id: resolvedId,
      name: resolvedName,
      cwd: normalizedCwd,
      workspaceFolders: List.unmodifiable([
        for (final folder in workspaceFolders)
          if (normalizeProjectCwd(folder).isNotEmpty)
            normalizeProjectCwd(folder),
      ]),
      hostId: resolvedHost,
      icon: _nonEmptyOrNull(icon),
      createdAt: ts,
      updatedAt: ts,
      archived: archived,
    );
  }

  /// Stable BaoCode project identifier (also used as the folder name under
  /// `<data>/sessions/<projectId>/`).
  final String id;

  /// Human-readable project name.
  final String name;

  /// Canonical working directory: a local filesystem path or
  /// `ssh://<host>/path`.
  final String cwd;

  /// Additional folders belonging to a multi-folder workspace.
  final List<String> workspaceFolders;

  /// Optional host identifier (e.g. SSH host alias or `wsl+<distro>`).
  final String? hostId;

  /// Optional project icon identifier (emoji, built-in name, or icon library
  /// asset id).
  final String? icon;

  final DateTime createdAt;
  final DateTime updatedAt;
  final bool archived;

  /// Whether this project lives on a remote host (SSH or WSL).
  bool get isRemote =>
      RemoteLocation.isRemote(cwd) || (hostId != null && hostId!.isNotEmpty);

  /// The explicit [hostId], or the host extracted from an `ssh://` [cwd].
  String? get effectiveHostId => hostId ?? RemoteLocation.hostOf(cwd);

  BaoProjectAsset copyWith({
    String? id,
    String? name,
    String? cwd,
    List<String>? workspaceFolders,
    String? hostId,
    bool clearHostId = false,
    String? icon,
    bool clearIcon = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? archived,
  }) => BaoProjectAsset(
    id: id ?? this.id,
    name: name ?? this.name,
    cwd: cwd ?? this.cwd,
    workspaceFolders: workspaceFolders ?? this.workspaceFolders,
    hostId: clearHostId ? null : (hostId ?? this.hostId),
    icon: clearIcon ? null : (icon ?? this.icon),
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    archived: archived ?? this.archived,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'cwd': cwd,
    'workspaceFolders': workspaceFolders,
    if (hostId != null) 'hostId': hostId,
    if (icon != null) 'icon': icon,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'archived': archived,
  };

  static BaoProjectAsset? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final cwd = json['cwd'];
    if (id is! String || id.trim().isEmpty) return null;
    if (cwd is! String || cwd.trim().isEmpty) return null;

    final normalizedCwd = normalizeProjectCwd(cwd);
    final resolvedName = name is String && name.trim().isNotEmpty
        ? name.trim()
        : RemoteLocation.nameOf(normalizedCwd);

    final rawFolders = json['workspaceFolders'];
    final folders = <String>[];
    if (rawFolders is List) {
      for (final item in rawFolders) {
        if (item is String) {
          final normalized = normalizeProjectCwd(item);
          if (normalized.isNotEmpty) folders.add(normalized);
        }
      }
    }

    final createdAt = _parseDateTime(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final updatedAt = _parseDateTime(json['updatedAt']) ?? createdAt;

    return BaoProjectAsset(
      id: id.trim(),
      name: resolvedName,
      cwd: normalizedCwd,
      workspaceFolders: List.unmodifiable(folders),
      hostId: json['hostId'] is String ? _nonEmptyOrNull(json['hostId'] as String) : null,
      icon: json['icon'] is String ? _nonEmptyOrNull(json['icon'] as String) : null,
      createdAt: createdAt,
      updatedAt: updatedAt,
      archived: json['archived'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BaoProjectAsset &&
      other.id == id &&
      other.name == name &&
      other.cwd == cwd &&
      _listEquals(other.workspaceFolders, workspaceFolders) &&
      other.hostId == hostId &&
      other.icon == icon &&
      other.createdAt.toUtc() == createdAt.toUtc() &&
      other.updatedAt.toUtc() == updatedAt.toUtc() &&
      other.archived == archived;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    cwd,
    Object.hashAll(workspaceFolders),
    hostId,
    icon,
    createdAt.toUtc(),
    updatedAt.toUtc(),
    archived,
  );

  @override
  String toString() =>
      'BaoProjectAsset(id: $id, name: $name, cwd: $cwd, archived: $archived)';
}

/// Persistent store for BaoCode-owned project assets at `<data>/projects.json`.
///
/// All mutations are serialized through an internal async lock and persisted
/// atomically via [writeFileAtomically] so concurrent writes or crashes never
/// leave a half-written JSON file.
class BaoProjectStore {
  BaoProjectStore({
    String? filePath,
    DataDirectory? dataDirectory,
    DateTime Function()? now,
  }) : filePath =
           filePath ?? (dataDirectory ?? DataDirectory.current).projectsFile,
       _now = now ?? DateTime.now;

  static const int schemaVersion = 1;

  /// Absolute path to `projects.json`.
  final String filePath;

  final DateTime Function() _now;
  Future<void> _queue = Future<void>.value();

  /// Lists stored projects ordered by [BaoProjectAsset.updatedAt] descending.
  ///
  /// Archived projects are excluded by default unless [includeArchived] is
  /// true.
  Future<List<BaoProjectAsset>> list({bool includeArchived = false}) =>
      _synchronized(() async {
        final projects = await _readAll();
        final filtered = includeArchived
            ? projects
            : [
                for (final project in projects)
                  if (!project.archived) project,
              ];
        filtered.sort(_compareProjects);
        return List.unmodifiable(filtered);
      });

  /// Finds a project by its stable [id] (including archived projects).
  Future<BaoProjectAsset?> findById(String id) => _synchronized(() async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    final projects = await _readAll();
    for (final project in projects) {
      if (project.id == trimmed) return project;
    }
    return null;
  });

  /// Finds a project by its working directory [cwd] (normalized for both local
  /// paths and `ssh://<host>/path`).
  ///
  /// When multiple records share the same normalized path (e.g. an archived
  /// entry and an active one), prefers the active entry.
  Future<BaoProjectAsset?> findByCwd(
    String cwd, {
    bool includeArchived = true,
  }) => _synchronized(() async {
    final normalized = normalizeProjectCwd(cwd);
    if (normalized.isEmpty) return null;
    final projects = await _readAll();
    BaoProjectAsset? archivedMatch;
    for (final project in projects) {
      if (normalizeProjectCwd(project.cwd) != normalized) continue;
      if (!project.archived) return project;
      if (includeArchived) archivedMatch ??= project;
    }
    return archivedMatch;
  });

  /// Inserts or replaces [project] by [BaoProjectAsset.id] and persists
  /// atomically.
  Future<BaoProjectAsset> upsert(BaoProjectAsset project) =>
      _synchronized(() async {
        final normalized = _normalizeAsset(project);
        final projects = await _readAll();
        final index = projects.indexWhere((item) => item.id == normalized.id);
        if (index >= 0) {
          projects[index] = normalized;
        } else {
          projects.add(normalized);
        }
        await _writeAll(projects);
        return normalized;
      });

  /// Returns an existing project for [cwd] if present, otherwise creates and
  /// persists a new [BaoProjectAsset].
  Future<BaoProjectAsset> ensureForCwd({
    required String cwd,
    String? name,
    String? id,
    List<String> workspaceFolders = const [],
    String? hostId,
    String? icon,
  }) => _synchronized(() async {
    final normalized = normalizeProjectCwd(cwd);
    if (normalized.isEmpty) {
      throw ArgumentError.value(cwd, 'cwd', 'must not be empty');
    }
    final projects = await _readAll();
    for (final project in projects) {
      if (normalizeProjectCwd(project.cwd) == normalized && !project.archived) {
        return project;
      }
    }
    final created = BaoProjectAsset.create(
      id: id,
      name: name,
      cwd: normalized,
      workspaceFolders: workspaceFolders,
      hostId: hostId,
      icon: icon,
      now: _now(),
    );
    projects.add(created);
    await _writeAll(projects);
    return created;
  });

  /// Updates [BaoProjectAsset.updatedAt] for [id] to [at] (defaulting to now)
  /// and persists atomically. Returns null if no project with [id] exists.
  Future<BaoProjectAsset?> touch(String id, {DateTime? at}) =>
      _synchronized(() async {
        final trimmed = id.trim();
        if (trimmed.isEmpty) return null;
        final projects = await _readAll();
        final index = projects.indexWhere((item) => item.id == trimmed);
        if (index < 0) return null;
        final updated = projects[index].copyWith(
          updatedAt: (at ?? _now()).toUtc(),
        );
        projects[index] = updated;
        await _writeAll(projects);
        return updated;
      });

  /// Marks project [id] as [archived] (default true), refreshes
  /// [BaoProjectAsset.updatedAt], and persists atomically. Returns null if not
  /// found.
  Future<BaoProjectAsset?> archive(String id, {bool archived = true}) =>
      _synchronized(() async {
        final trimmed = id.trim();
        if (trimmed.isEmpty) return null;
        final projects = await _readAll();
        final index = projects.indexWhere((item) => item.id == trimmed);
        if (index < 0) return null;
        final updated = projects[index].copyWith(
          archived: archived,
          updatedAt: _now().toUtc(),
        );
        projects[index] = updated;
        await _writeAll(projects);
        return updated;
      });

  /// Permanently removes project [id] from `projects.json`. Returns true if a
  /// matching project was removed.
  Future<bool> remove(String id) => _synchronized(() async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return false;
    final projects = await _readAll();
    final before = projects.length;
    projects.removeWhere((item) => item.id == trimmed);
    if (projects.length == before) return false;
    await _writeAll(projects);
    return true;
  });

  BaoProjectAsset _normalizeAsset(BaoProjectAsset project) {
    final id = project.id.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(project.id, 'project.id', 'must not be empty');
    }
    final normalizedCwd = normalizeProjectCwd(project.cwd);
    if (normalizedCwd.isEmpty) {
      throw ArgumentError.value(
        project.cwd,
        'project.cwd',
        'must not be empty',
      );
    }
    final normalizedName = project.name.trim().isEmpty
        ? RemoteLocation.nameOf(normalizedCwd)
        : project.name.trim();
    final normalizedFolders = <String>[
      for (final folder in project.workspaceFolders)
        if (normalizeProjectCwd(folder).isNotEmpty) normalizeProjectCwd(folder),
    ];
    return BaoProjectAsset(
      id: id,
      name: normalizedName,
      cwd: normalizedCwd,
      workspaceFolders: List.unmodifiable(normalizedFolders),
      hostId: _nonEmptyOrNull(project.hostId),
      icon: _nonEmptyOrNull(project.icon),
      createdAt: project.createdAt.toUtc(),
      updatedAt: project.updatedAt.toUtc(),
      archived: project.archived,
    );
  }

  Future<List<BaoProjectAsset>> _readAll() async {
    final file = File(filePath);
    if (!await file.exists()) return <BaoProjectAsset>[];
    final String raw;
    try {
      raw = await file.readAsString();
    } on FileSystemException {
      return <BaoProjectAsset>[];
    }
    if (raw.trim().isEmpty) return <BaoProjectAsset>[];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return <BaoProjectAsset>[];
    }
    final List<Object?> items;
    if (decoded is Map && decoded['projects'] is List) {
      items = (decoded['projects'] as List).cast<Object?>();
    } else if (decoded is List) {
      items = decoded.cast<Object?>();
    } else {
      return <BaoProjectAsset>[];
    }
    final projects = <BaoProjectAsset>[];
    final seen = <String>{};
    for (final entry in items) {
      final parsed = BaoProjectAsset.fromJson(entry);
      if (parsed != null && seen.add(parsed.id)) {
        projects.add(parsed);
      }
    }
    return projects;
  }

  Future<void> _writeAll(List<BaoProjectAsset> projects) async {
    final file = File(filePath);
    await file.parent.create(recursive: true);
    final sorted = [...projects]..sort(_compareProjects);
    final payload = {
      'version': schemaVersion,
      'projects': [for (final project in sorted) project.toJson()],
    };
    final encoded = '${const JsonEncoder.withIndent('  ').convert(payload)}\n';
    await writeFileAtomically(file, encoded);
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final prev = _queue;
    _queue = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  static int _compareProjects(BaoProjectAsset a, BaoProjectAsset b) {
    final byUpdated = b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc());
    if (byUpdated != 0) return byUpdated;
    final byCreated = b.createdAt.toUtc().compareTo(a.createdAt.toUtc());
    if (byCreated != 0) return byCreated;
    return a.id.compareTo(b.id);
  }
}

final Random _random = Random.secure();

String _generateProjectId(DateTime timestamp) {
  final millis = timestamp.toUtc().millisecondsSinceEpoch.toRadixString(36);
  final randA = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  final randB = _random.nextInt(1 << 16).toRadixString(16).padLeft(4, '0');
  return 'proj_${millis}_$randA$randB';
}

String? _nonEmptyOrNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim())?.toUtc();
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
