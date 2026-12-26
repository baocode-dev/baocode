import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../remote/remote_location.dart' show RemoteLocation;
import '../claude_code/claude_sdk_tools.dart';
import '../kernel_types.dart'
    show ApprovalDecision, ApprovalRequest, KernelHealthStatus, TextPreview;
import 'kernel_plugin_manager.dart';
import 'plugin_tools_stub.dart'
    if (dart.library.io) 'plugin_tools_io.dart'
    as platform;

/// SDK MCP tools (`mcp__baocode__plugin_*`) allowing agents to list, validate,
/// install, toggle, reload, check, inspect logs for, and uninstall BaoCode
/// agent plugins directly inside chat.
abstract final class PluginTools {
  static const list = 'plugin_list';
  static const validate = 'plugin_validate';
  static const install = 'plugin_install';
  static const setEnabled = 'plugin_set_enabled';
  static const reload = 'plugin_reload';
  static const check = 'plugin_check';
  static const logs = 'plugin_logs';
  static const uninstall = 'plugin_uninstall';

  static const names = [
    list,
    validate,
    install,
    setEnabled,
    reload,
    check,
    logs,
    uninstall,
  ];

  static const _unavailableMessage =
      'Plugin manager is not available on this platform.';
  static const _defaultLogTail = 120;
  static const _maxLogTail = 500;
  static const _maxLogBytes = 32 * 1024;
  static const _minRedactedSecretLength = 4;

  static final _bunRuntimePattern = RegExp(
    r'\bbunx?(?:\.exe)?\s+runtime\b',
    caseSensitive: false,
  );
  static final _bunWordPattern = RegExp(
    r'\bbunx?(?:\.exe)?\b',
    caseSensitive: false,
  );
  static final _ignoreScriptsPattern = RegExp(r'\s*--ignore-scripts\b');
  static final _leadingErrorPrefix = RegExp(
    r'^(?:Exception|Bad state|Unsupported operation|FormatException):\s*',
  );

  /// Installs/refreshes the built-in `baocode-plugins` skill and registers all
  /// `plugin_*` SDK MCP tools once on desktop (no-op on web and under
  /// `FLUTTER_TEST`).
  static void start() {
    platform.startPluginTools(() {
      for (final tool in buildTools()) {
        ClaudeSdkTools.register(tool);
      }
    });
  }

  /// Writes the built-in `baocode-plugins` skill into [configDir] (or the
  /// default Claude config directory) when absent or stale.
  @visibleForTesting
  static Future<void> installSkill({String? configDir}) =>
      platform.installPluginSkill(configDir: configDir);

  /// Builds the 8 `plugin_*` [ClaudeSdkTool] definitions, reading the active
  /// [KernelPluginManager] from [manager] (defaults to
  /// [KernelPluginManager.current]).
  @visibleForTesting
  static List<ClaudeSdkTool> buildTools({
    KernelPluginManager? Function()? manager,
  }) {
    KernelPluginManager? resolveManager() =>
        manager != null ? manager() : KernelPluginManager.current;

    return [
      ClaudeSdkTool(
        name: list,
        description:
            'Lists installed BaoCode agent plugins (without secret values) '
            'along with CLI detection status. Set include_catalog to true to '
            'also list official available plugins.',
        inputSchema: _listSchema,
        summary: (input, _) =>
            input['include_catalog'] == true ? 'list + catalog' : 'list',
        run: (input, _) async =>
            jsonEncode(await listOf(input, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: validate,
        description:
            'Statically validates a local BaoCode plugin directory '
            '(package.json, entry file, icons, dependencies, and config schema) '
            'without installing or executing it.',
        inputSchema: _validateSchema,
        summary: (input, _) => _nonEmptyString(input['path']) ?? 'validate',
        run: (input, call) async =>
            jsonEncode(await validateOf(input, cwd: call.cwd)),
      ),
      ClaudeSdkTool(
        name: install,
        description:
            'Installs a BaoCode plugin from a local directory (linked in place '
            'by default for development), GitHub repository, npm package, or '
            'official bundled archive. Third-party and local plugins always '
            'require interactive user approval.',
        inputSchema: _installSchema,
        asksItself: true,
        summary: (input, _) => _nonEmptyString(input['source']) ?? 'install',
        run: (input, call) async =>
            jsonEncode(await installOf(input, call, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: setEnabled,
        description: 'Enables or disables an installed BaoCode plugin by id.',
        inputSchema: _setEnabledSchema,
        summary: (input, _) {
          final id = _nonEmptyString(input['id']) ?? '';
          final verb = input['enabled'] == true ? 'enable' : 'disable';
          return id.isEmpty ? verb : '$verb $id';
        },
        run: (input, _) async =>
            jsonEncode(await setEnabledOf(input, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: reload,
        description:
            'Reloads an installed BaoCode plugin by stopping its running '
            'process and re-reading its package.json manifest without '
            'reinstalling.',
        inputSchema: _reloadSchema,
        summary: (input, _) => _nonEmptyString(input['id']) ?? 'reload',
        run: (input, _) async =>
            jsonEncode(await reloadOf(input, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: check,
        description:
            'Runs the health check for an installed BaoCode plugin and '
            'optionally refreshes its available model list.',
        inputSchema: _checkSchema,
        summary: (input, _) => _nonEmptyString(input['id']) ?? 'check',
        run: (input, call) async =>
            jsonEncode(await checkOf(input, call, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: logs,
        description:
            'Reads the most recent host and stderr log lines for a BaoCode '
            'plugin (capped at 500 lines and 32 KB).',
        inputSchema: _logsSchema,
        summary: (input, _) => _nonEmptyString(input['id']) ?? 'logs',
        run: (input, _) async =>
            jsonEncode(await logsOf(input, manager: resolveManager())),
      ),
      ClaudeSdkTool(
        name: uninstall,
        description:
            'Uninstalls an installed BaoCode plugin. Always requires '
            'interactive user approval. Optionally deletes saved plugin '
            'settings and data; linked local source files are never deleted.',
        inputSchema: _uninstallSchema,
        asksItself: true,
        summary: (input, _) => _nonEmptyString(input['id']) ?? 'uninstall',
        run: (input, call) async => jsonEncode(
          await uninstallOf(input, call, manager: resolveManager()),
        ),
      ),
    ];
  }

  /// Handler for `plugin_list`.
  @visibleForTesting
  static Future<Map<String, Object?>> listOf(
    Map<String, Object?> input, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) return const {'error': _unavailableMessage};

    await manager.ready;

    final includeCatalog = input['include_catalog'] == true;
    final hasCliSpec =
        manager.installed.any((record) => record.manifest.cli != null) ||
        (includeCatalog &&
            manager.catalog.any((entry) => entry.cli != null));
    if (manager.cliProbes.isEmpty && hasCliSpec) {
      await manager.probeClis().catchError((Object _) {});
    }
    final probes = manager.cliProbes;

    final installed = [
      for (final record in manager.installed)
        _encodeInstalled(
          record,
          probes[record.id],
          account:
              manager.statusOf(record.id)?.account ??
              manager.quotaOf(record.id)?.account,
        ),
    ];

    if (!includeCatalog) {
      return {'installed': installed};
    }

    final installedIds = {for (final record in manager.installed) record.id};
    final catalog = [
      for (final entry in manager.catalog)
        _encodeCatalogEntry(
          entry,
          installed: installedIds.contains(entry.id),
          probe: probes[entry.id],
        ),
    ];

    return {'installed': installed, 'catalog': catalog};
  }

  /// Handler for `plugin_validate`.
  @visibleForTesting
  static Future<Map<String, Object?>> validateOf(
    Map<String, Object?> input, {
    String? cwd,
    String? homeDir,
  }) async {
    final rawPath = input['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return const {
        'valid': false,
        'errors': ['path must be a non-empty string.'],
        'warnings': <String>[],
      };
    }
    return platform.validatePluginDirectory(
      rawPath,
      cwd: cwd,
      homeDir: homeDir,
    );
  }

  /// Handler for `plugin_install`.
  @visibleForTesting
  static Future<Map<String, Object?>> installOf(
    Map<String, Object?> input,
    ClaudeSdkCall call, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) {
      return const {'installed': false, 'error': _unavailableMessage};
    }

    final rawSource = _nonEmptyString(input['source']);
    if (rawSource == null) {
      return const {
        'installed': false,
        'error': 'source must be a non-empty string.',
      };
    }

    PluginSource parsed;
    try {
      parsed = PluginSource.parse(rawSource);
    } on FormatException catch (error) {
      return {'installed': false, 'error': _sanitizeMessage(error.message)};
    }

    if (parsed is LocalPluginSource) {
      final link = input['link'] is bool ? input['link']! as bool : true;
      var localPath = parsed.path;
      if ((localPath.startsWith('./') || localPath.startsWith('../')) &&
          call.cwd.trim().isNotEmpty) {
        localPath = p.normalize(p.join(call.cwd, localPath));
      }
      parsed = parsed.copyWith(path: localPath, link: link);
    }

    if (!parsed.isOfficial) {
      final ask = call.ask;
      if (ask == null) {
        return const {
          'installed': false,
          'error':
              'Installing third-party or local plugins requires interactive '
              'user approval.',
        };
      }
      final decision = await ask(
        ApprovalRequest(
          id: call.toolUseId ?? install,
          title: 'Install plugin',
          toolName: install,
          reason:
              'This plugin will run on your computer with your current user '
              'permissions. Automatic install scripts are disabled.',
          preview: TextPreview('Source: ${parsed.displayLabel}'),
        ),
      );
      if (decision != ApprovalDecision.allowOnce &&
          decision != ApprovalDecision.allowAlways) {
        return const {
          'installed': false,
          'error': 'Plugin installation was not approved by the user.',
        };
      }
    }

    try {
      final record = await manager.install(parsed);
      return {
        'installed': true,
        'plugin': {
          'id': record.id,
          'label': record.manifest.label,
          'version': record.version,
          'enabled': record.enabled,
          'source': record.source,
          'linkedPath': record.linkedPath,
        },
      };
    } on Object catch (error) {
      return {'installed': false, 'error': _sanitizeException(error)};
    }
  }

  /// Handler for `plugin_set_enabled`.
  @visibleForTesting
  static Future<Map<String, Object?>> setEnabledOf(
    Map<String, Object?> input, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) {
      return const {'ok': false, 'error': _unavailableMessage};
    }
    final id = _nonEmptyString(input['id']);
    if (id == null) {
      return const {'ok': false, 'error': 'id must be a non-empty string.'};
    }
    final enabled = input['enabled'];
    if (enabled is! bool) {
      return const {'ok': false, 'error': 'enabled must be a boolean.'};
    }
    if (manager.installedById(id) == null) {
      return {'ok': false, 'error': 'Plugin "$id" is not installed.'};
    }
    try {
      await manager.setEnabled(id, enabled);
      return {'ok': true, 'id': id, 'enabled': enabled};
    } on Object catch (error) {
      return {'ok': false, 'error': _sanitizeException(error)};
    }
  }

  /// Handler for `plugin_reload`.
  @visibleForTesting
  static Future<Map<String, Object?>> reloadOf(
    Map<String, Object?> input, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) {
      return const {'ok': false, 'error': _unavailableMessage};
    }
    final id = _nonEmptyString(input['id']);
    if (id == null) {
      return const {'ok': false, 'error': 'id must be a non-empty string.'};
    }
    if (manager.installedById(id) == null) {
      return {'ok': false, 'error': 'Plugin "$id" is not installed.'};
    }
    try {
      await manager.reload(id);
      final updated = manager.installedById(id);
      return {'ok': true, 'id': id, 'version': updated?.version};
    } on Object catch (error) {
      return {'ok': false, 'error': _sanitizeException(error)};
    }
  }

  /// Handler for `plugin_check`.
  @visibleForTesting
  static Future<Map<String, Object?>> checkOf(
    Map<String, Object?> input,
    ClaudeSdkCall call, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) return const {'error': _unavailableMessage};
    final id = _nonEmptyString(input['id']);
    if (id == null) {
      return const {'error': 'id must be a non-empty string.'};
    }

    final refreshModels = input['refresh_models'] == true;
    final PluginHealthCheck health;
    try {
      health = await manager.checkHealth(id);
    } on Object catch (error) {
      return {
        'id': id,
        'status': KernelHealthStatus.failed.name,
        'message': _sanitizeException(error),
        'detail': null,
        'version': null,
        'installCommand': null,
        'loginHint': null,
      };
    }

    List<Map<String, Object?>>? models;
    String? modelError;
    if (refreshModels) {
      final rawCwd = call.cwd.trim().isEmpty ? null : call.cwd;
      final cwd = rawCwd != null && RemoteLocation.isRemote(rawCwd)
          ? null
          : rawCwd;
      if (health.status != KernelHealthStatus.failed) {
        try {
          await manager.refreshPluginModels(id, cwd: cwd);
        } on Object catch (error) {
          modelError = _sanitizeException(error);
        }
      }
      models = [
        for (final option in manager.cachedModelsOf(id))
          {
            'id': option.id,
            'label': option.label,
            if (option.description.isNotEmpty)
              'description': option.description,
          },
      ];
      if (modelError == null) {
        if (manager.modelLoadError(id) case final err?
            when err.trim().isNotEmpty) {
          modelError = _sanitizeMessage(err);
        }
      }
    }

    return {
      'id': id,
      'status': health.status.name,
      'message': health.message == null
          ? null
          : _sanitizeMessage(health.message!),
      'detail': health.detail == null ? null : _sanitizeMessage(health.detail!),
      'version': health.version,
      'installCommand': health.installCommand,
      'loginHint': health.loginHint,
      'models': ?models,
      'modelError': ?modelError,
    };
  }

  /// Handler for `plugin_logs`.
  @visibleForTesting
  static Future<Map<String, Object?>> logsOf(
    Map<String, Object?> input, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) return const {'error': _unavailableMessage};
    final id = _nonEmptyString(input['id']);
    if (id == null) {
      return const {'error': 'id must be a non-empty string.'};
    }
    final record = manager.installedById(id);
    if (record == null) {
      return {'error': 'Plugin "$id" is not installed.'};
    }

    final tail = switch (input['tail']) {
      final num n => n.toInt().clamp(1, _maxLogTail),
      _ => _defaultLogTail,
    };

    final String raw;
    try {
      raw = await manager.readLogs(id);
    } on Object catch (error) {
      return {'error': _sanitizeException(error)};
    }

    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final allLines = normalized.isEmpty ? <String>[] : normalized.split('\n');
    if (allLines.isNotEmpty && allLines.last.isEmpty) {
      allLines.removeLast();
    }

    final totalLines = allLines.length;
    var truncated = totalLines > tail;
    var selected = truncated ? allLines.sublist(totalLines - tail) : allLines;

    if (selected.isNotEmpty) {
      final List<String> secretValues;
      try {
        secretValues = await _readRedactionSecrets(manager, record);
      } on Object {
        return {
          'error':
              'Could not read plugin secrets to safely redact logs for "$id".',
        };
      }
      selected = [
        for (final line in selected) _sanitizeLogLine(line, secretValues),
      ];
    }

    final keptReversed = <String>[];
    var usedBytes = 0;
    for (var i = selected.length - 1; i >= 0; i--) {
      final line = selected[i];
      final lineBytes = utf8.encode(line).length;
      final separatorBytes = keptReversed.isEmpty ? 0 : 1;
      if (usedBytes + separatorBytes + lineBytes <= _maxLogBytes) {
        keptReversed.add(line);
        usedBytes += separatorBytes + lineBytes;
      } else {
        truncated = true;
        if (keptReversed.isEmpty) {
          keptReversed.add(_truncateTailUtf8(line, _maxLogBytes));
        }
        break;
      }
    }

    return {
      'id': id,
      'lines': keptReversed.reversed.toList(),
      'totalLines': totalLines,
      'truncated': truncated,
    };
  }

  /// Handler for `plugin_uninstall`.
  @visibleForTesting
  static Future<Map<String, Object?>> uninstallOf(
    Map<String, Object?> input,
    ClaudeSdkCall call, {
    required KernelPluginManager? manager,
  }) async {
    if (manager == null) {
      return const {'uninstalled': false, 'error': _unavailableMessage};
    }
    final id = _nonEmptyString(input['id']);
    if (id == null) {
      return const {
        'uninstalled': false,
        'error': 'id must be a non-empty string.',
      };
    }
    final deleteData = input['delete_data'] == true;
    final record = manager.installedById(id);
    if (record == null) {
      return {'uninstalled': false, 'error': 'Plugin "$id" is not installed.'};
    }

    final ask = call.ask;
    if (ask == null) {
      return const {
        'uninstalled': false,
        'error': 'Uninstalling plugins requires interactive user approval.',
      };
    }

    final dataClause = deleteData
        ? 'Saved plugin settings, secrets, and data will also be deleted.'
        : 'Saved plugin settings and data will be kept.';
    final previewLines = [
      'Plugin: ${record.manifest.label} ($id)',
      if (record.linkedPath case final path?) 'Linked folder (kept): $path',
      'Delete plugin data: ${deleteData ? 'yes' : 'no'}',
    ];
    final decision = await ask(
      ApprovalRequest(
        id: call.toolUseId ?? uninstall,
        title: 'Uninstall plugin',
        toolName: uninstall,
        reason: '$dataClause Linked local source files are not deleted.',
        preview: TextPreview(previewLines.join('\n')),
      ),
    );
    if (decision != ApprovalDecision.allowOnce &&
        decision != ApprovalDecision.allowAlways) {
      return const {
        'uninstalled': false,
        'error': 'Plugin uninstallation was not approved by the user.',
      };
    }

    try {
      await manager.uninstall(id, deleteData: deleteData);
      return {
        'uninstalled': true,
        'id': id,
        'deleteData': deleteData,
        'wasLinked': record.isLinked,
      };
    } on Object catch (error) {
      return {'uninstalled': false, 'error': _sanitizeException(error)};
    }
  }

  // --- Helpers ---------------------------------------------------------------

  static Map<String, Object?> _encodeInstalled(
    InstalledPluginRecord record,
    PluginCliProbe? probe, {
    String? account,
  }) {
    final cli = record.manifest.cli;
    final parsed = _tryParseSource(record.source);
    return {
      'id': record.id,
      'name': record.name,
      'label': record.manifest.label,
      'version': record.version,
      'enabled': record.enabled,
      'source': record.source,
      'isOfficial': parsed?.isOfficial ?? false,
      'linkedPath': record.linkedPath,
      'supportsRemote': record.manifest.supportsRemote,
      'protocolMode': record.manifest.protocolMode,
      'account': ?account,
      'cliFound': probe?.available,
      'cliBinary': probe?.binary ?? cli?.binary,
      'cliPath': probe?.executable,
      'installCommand': cli?.installCommand,
    };
  }

  static Map<String, Object?> _encodeCatalogEntry(
    CatalogEntry entry, {
    required bool installed,
    PluginCliProbe? probe,
  }) => {
    'id': entry.id,
    'name': entry.name,
    'label': entry.label,
    'description': entry.description,
    'source': entry.source,
    'bundled': entry.bundled,
    'installed': installed,
    'supportsRemote': entry.supportsRemote,
    'protocolMode': entry.protocolMode,
    'cliFound': probe?.available,
    'cliBinary': probe?.binary ?? entry.cli?.binary,
    'cliPath': probe?.executable,
    'installCommand': entry.cli?.installCommand,
  };

  static PluginSource? _tryParseSource(String raw) {
    try {
      return PluginSource.parse(raw);
    } on FormatException {
      return null;
    }
  }

  static Future<List<String>> _readRedactionSecrets(
    KernelPluginManager manager,
    InstalledPluginRecord record,
  ) async {
    if (record.manifest.secretKeys.isEmpty) return const [];
    final secrets = await manager.secretsOf(record.id);
    final values = [
      for (final value in secrets.values)
        if (value.length >= _minRedactedSecretLength) value,
    ]..sort((a, b) => b.length.compareTo(a.length));
    return values;
  }

  static String _sanitizeLogLine(String line, List<String> secrets) {
    var result = line;
    for (final secret in secrets) {
      result = result.replaceAll(secret, '[REDACTED]');
    }
    return result
        .replaceAll(_ignoreScriptsPattern, '')
        .replaceAll(_bunRuntimePattern, 'plugin runtime')
        .replaceAll(_bunWordPattern, 'runtime');
  }

  static String _sanitizeException(Object error) {
    if (error is PluginInstallException) {
      final message = _sanitizeMessage(error.message);
      final rawDetail = error.detail?.trim() ?? '';
      if (rawDetail.isEmpty) return message;
      final detail = _sanitizeMessage(rawDetail);
      if (detail.isEmpty || detail == message) return message;
      return '$message ($detail)';
    }
    return _sanitizeMessage('$error');
  }

  static String _sanitizeMessage(String raw) {
    final cleaned = raw
        .replaceFirst(_leadingErrorPrefix, '')
        .replaceAll(_ignoreScriptsPattern, '')
        .replaceAll(_bunRuntimePattern, 'plugin runtime')
        .replaceAll(_bunWordPattern, 'plugin runtime')
        .trim();
    return cleaned.isEmpty ? 'Could not complete the operation.' : cleaned;
  }

  static String _truncateTailUtf8(String text, int maxBytes) {
    final bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    var start = bytes.length - maxBytes;
    // Advance past leading UTF-8 continuation bytes so we don't split a scalar.
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return const Utf8Decoder(allowMalformed: true)
        .convert(bytes.sublist(start));
  }

  static String? _nonEmptyString(Object? raw) => switch (raw) {
    final String value when value.trim().isNotEmpty => value.trim(),
    _ => null,
  };

  // --- JSON Schemas ----------------------------------------------------------

  static const _listSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'include_catalog': {
        'type': 'boolean',
        'description':
            'When true, also returns the official available plugin catalog.',
      },
    },
  };

  static const _validateSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'path': {
        'type': 'string',
        'description': 'Path to a local plugin package directory.',
      },
    },
    'required': ['path'],
  };

  static const _installSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'source': {
        'type': 'string',
        'description':
            'Local folder path, GitHub URL or github:owner/repo[/subdir][#ref], '
            'npm package spec (e.g. npm:@scope/pkg), or bundled:<id>.',
      },
      'link': {
        'type': 'boolean',
        'description':
            'For local folders, link in place without copying (default true).',
      },
    },
    'required': ['source'],
  };

  static const _setEnabledSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Installed plugin id.'},
      'enabled': {
        'type': 'boolean',
        'description': 'True to enable the plugin, false to disable it.',
      },
    },
    'required': ['id', 'enabled'],
  };

  static const _reloadSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Installed plugin id.'},
    },
    'required': ['id'],
  };

  static const _checkSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Installed plugin id.'},
      'refresh_models': {
        'type': 'boolean',
        'description':
            'When true and health check does not fail, also refreshes the '
            'plugin model list.',
      },
    },
    'required': ['id'],
  };

  static const _logsSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Plugin id.'},
      'tail': {
        'type': 'integer',
        'description':
            'Number of trailing lines to return (default 120, 1–500).',
      },
    },
    'required': ['id'],
  };

  static const _uninstallSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Installed plugin id.'},
      'delete_data': {
        'type': 'boolean',
        'description':
            'When true, also deletes saved plugin settings, secrets, and data '
            '(default false).',
      },
    },
    'required': ['id'],
  };
}
