import 'dart:convert';
import 'dart:typed_data';

import 'search/text_query.dart';

/// The methods and notifications between the app and the server, and the
/// shapes of what they carry that are not plain JSON.
///
/// A stream (a watch, a search) is opened by a request that answers with
/// its id; its items come as [streamData], then [streamDone] or
/// [streamError]; the app ends it early with [streamCancel]. A process
/// (Claude Code, a language server, a command) is the same with its own
/// notifications: [processOutput] for stdout and stderr, [processExit]
/// once it is gone.
abstract final class RemoteProtocol {
  /// Raise it whenever a method or a shape changes: an app and a server of
  /// another version do not talk, and the app puts its own server in place.
  static const version = 15;

  static const initialize = 'initialize';
  static const shutdown = 'shutdown';

  // Streams.
  static const streamData = 'stream/data';
  static const streamError = 'stream/error';
  static const streamDone = 'stream/done';
  static const streamCancel = 'stream/cancel';

  // Files.
  static const fsList = 'fs/list';
  static const fsRead = 'fs/read';
  static const fsWrite = 'fs/write';
  static const fsReadEncoded = 'fs/readEncoded';
  static const fsWriteEncoded = 'fs/writeEncoded';
  static const fsCreate = 'fs/create';
  static const fsRename = 'fs/rename';
  static const fsCopy = 'fs/copy';
  static const fsDelete = 'fs/delete';
  static const fsReadBytes = 'fs/readBytes';

  /// A stretch of a file's bytes and its size: a big file is downloaded a
  /// stretch at a time, not in one message holding up all the others.
  static const fsReadRange = 'fs/readRange';

  /// How many bytes files and folders take, counted up to a limit.
  static const fsSize = 'fs/size';
  static const fsWriteBytes = 'fs/writeBytes';

  /// `{path, offset, data}`: bytes added to the end of a file
  /// [fsWriteBytes] made, which is [offset] long: a big file is uploaded a
  /// stretch at a time, as [fsReadRange] downloads it.
  static const fsAppendBytes = 'fs/appendBytes';
  static const fsWalk = 'fs/walk';
  static const fsWatch = 'fs/watch';
  static const fsStat = 'fs/stat';
  static const fsEntries = 'fs/entries';
  static const fsRealPath = 'fs/realPath';

  /// Where to browse the machine from: its drives on Windows, `/` elsewhere
  /// (`BrowseRoot`s).
  static const fsRoots = 'fs/roots';

  /// A folder's entries as a file browser lists them, each with whether
  /// the system hides it (`BrowseEntry`s).
  static const fsBrowse = 'fs/browse';

  // Search and Git.
  static const searchText = 'search/text';
  static const gitRun = 'git/run';
  static const gitWatch = 'git/watch';

  // Processes.
  static const processStart = 'process/start';
  static const processRun = 'process/run';
  static const processWrite = 'process/write';
  static const processCloseStdin = 'process/closeStdin';
  static const processKill = 'process/kill';
  static const processOutput = 'process/output';
  static const processExit = 'process/exit';

  // Claude Code.
  static const claudeStart = 'claude/start';
  static const claudeLocate = 'claude/locate';
  static const claudeProjects = 'claude/projects';
  static const claudeRead = 'claude/read';
  static const claudeGoal = 'claude/goal';
  static const claudeDelete = 'claude/delete';
  static const claudeFork = 'claude/fork';
  static const claudeUsageOffBy = 'claude/usageOffBy';
  static const claudeUpdate = 'claude/update';
  static const claudeInstall = 'claude/install';
  static const claudeUpload = 'claude/upload';
  static const claudeStageSkills = 'claude/stageSkills';

  /// `{cwd, sessionId, maxBytes?}` → `{file, text, truncated?}` or `null`.
  /// When `maxBytes` is positive, returns at most the trailing `maxBytes`
  /// aligned to a complete UTF-8 line boundary (expanding up to a single
  /// bounded trailing line if the last line itself exceeds `maxBytes`), with
  /// `truncated: true` whenever earlier bytes were omitted.
  static const claudeReadRaw = 'claude/readRaw';
  static const claudeAppend = 'claude/append';

  // Remote tool execution (session-scoped, isolated from IDE file caches).
  static const toolRead = 'tool/read';
  static const toolEdit = 'tool/edit';
  static const toolWrite = 'tool/write';
  static const toolBash = 'tool/bash';
  static const toolTaskStop = 'tool/taskStop';

  /// Server-to-client notification emitted when a background `tool/bash` task
  /// starts, produces new output (throttled), or exits.
  static const toolTaskUpdate = 'tool/taskUpdate';
  static const toolEnsureBash = 'tool/ensureBash';
  static const toolInstallBash = 'tool/installBash';
  static const toolCloseSession = 'tool/closeSession';

  // Agent plugins.
  static const pluginStatus = 'plugin.status';
  static const pluginEnsureRuntime = 'plugin.ensureRuntime';
  static const pluginUploadBegin = 'plugin.uploadBegin';
  static const pluginUploadChunk = 'plugin.uploadChunk';
  static const pluginUploadCommit = 'plugin.uploadCommit';
  static const pluginStart = 'plugin.start';
  static const pluginWrite = 'plugin.write';
  static const pluginClose = 'plugin.close';
  static const pluginBrief = 'plugin.brief';
  static const pluginMcpOpen = 'plugin.mcpOpen';
  static const pluginMcpUpdateSwitches = 'plugin.mcpUpdateSwitches';
  static const pluginMcpClose = 'plugin.mcpClose';

  // Review snapshots.
  static const reviewOpen = 'review/open';
  static const reviewCall = 'review/call';

  // Terminals.
  static const ptyStart = 'pty/start';
  static const ptyWrite = 'pty/write';
  static const ptyResize = 'pty/resize';
  static const ptyKill = 'pty/kill';
  static const ptyOutput = 'pty/output';

  /// `{id, bytes}`: of a terminal started with `flow`, how much of its
  /// output the app took in. Past [ptyHighWatermark] not taken in, the
  /// server reads no more of it until it is down to [ptyLowWatermark]:
  /// what it prints does not crowd out the rest of the connection.
  static const ptyAck = 'pty/ack';
  static const ptyHighWatermark = 128 * 1024;
  static const ptyLowWatermark = 32 * 1024;
  static const ptyExit = 'pty/exit';
  static const ptyProfiles = 'pty/profiles';

  // Language servers.
  static const lspLocate = 'lsp/locate';
  static const lspInstall = 'lsp/install';
  static const lspInstalled = 'lsp/installed';
  static const lspUninstall = 'lsp/uninstall';

  // Port forwarding (the remote host's port to one of the app's), and
  // the app's connections to a port there ([tcpConnect]).
  static const tcpListen = 'tcp/listen';
  static const tcpUnlisten = 'tcp/unlisten';
  static const tcpOpen = 'tcp/open';
  static const tcpConnect = 'tcp/connect';
  static const tcpData = 'tcp/data';
  static const tcpClose = 'tcp/close';

  /// The server's request of the app: `{cwd, args}`, what the `code`
  /// command was given in a terminal there (see ServerCli), to open as the
  /// app's own `code` command would; answered with `{error}` for the
  /// command to print, or null.
  static const cliOpen = 'cli/open';
}

/// Bytes as JSON carries them.
String encodeBytes(List<int> bytes) => base64Encode(bytes);

Uint8List decodeBytes(Object? data) =>
    data is String ? base64Decode(data) : Uint8List(0);

/// The machine the server runs on, as mason names platforms.
class RemotePlatform {
  const RemotePlatform(this.os, this.arch, {this.libc});

  factory RemotePlatform.fromJson(Map<String, Object?> json) => RemotePlatform(
    json['os'] as String,
    json['arch'] as String,
    libc: json['libc'] as String?,
  );

  /// `linux`, `darwin`, `win`.
  final String os;

  /// `x64`, `arm64`, …
  final String arch;

  /// `gnu` or `musl` on Linux.
  final String? libc;

  Map<String, Object?> toJson() => {'os': os, 'arch': arch, 'libc': ?libc};

  @override
  String toString() => libc == null ? '$os-$arch' : '$os-$arch-$libc';
}

/// What the server says of itself when the app connects.
class RemoteHello {
  const RemoteHello({
    required this.protocol,
    required this.version,
    required this.platform,
    required this.pid,
    required this.home,
    required this.dataDir,
    this.muxPort,
    this.muxToken,
  });

  factory RemoteHello.fromJson(Map<String, Object?> json) => RemoteHello(
    protocol: json['protocol'] as int,
    version: json['version'] as String? ?? '',
    platform: RemotePlatform.fromJson(
      (json['platform'] as Map).cast<String, Object?>(),
    ),
    pid: json['pid'] as int,
    home: json['home'] as String? ?? '',
    dataDir: json['dataDir'] as String? ?? '',
    muxPort: json['muxPort'] as int?,
    muxToken: json['muxToken'] as String?,
  );

  /// [RemoteProtocol.version] of the server.
  final int protocol;

  /// The build of the server (the app's version it came with).
  final String version;
  final RemotePlatform platform;

  /// The server's process id: what language servers are told to outlive
  /// no longer than.
  final int pid;

  /// The user's home folder there.
  final String home;

  /// Where the server keeps its own state there (`~/.baocode-server/data`).
  final String dataDir;

  /// Optional loopback port for `baocode-server`'s binary multiplexing socket
  /// (`--mux-port`). Null when mux is disabled.
  final int? muxPort;

  /// Optional bearer token required on the first line of each mux connection.
  final String? muxToken;

  Map<String, Object?> toJson() => {
    'protocol': protocol,
    'version': version,
    'platform': platform.toJson(),
    'pid': pid,
    'home': home,
    'dataDir': dataDir,
    if (muxPort != null) 'muxPort': muxPort,
    if (muxToken != null) 'muxToken': muxToken,
  };
}

/// [IdeTextQuery] as JSON.
Map<String, Object?> textQueryToJson(IdeTextQuery query) => {
  'pattern': query.pattern,
  'isRegExp': query.isRegExp,
  'isCaseSensitive': query.isCaseSensitive,
  'isWordMatch': query.isWordMatch,
  'includes': query.includes,
  'excludes': query.excludes,
  'useExcludesAndIgnoreFiles': query.useExcludesAndIgnoreFiles,
  'maxResults': query.maxResults,
};

IdeTextQuery textQueryFromJson(Map<String, Object?> json) => IdeTextQuery(
  json['pattern'] as String,
  isRegExp: json['isRegExp'] as bool? ?? false,
  isCaseSensitive: json['isCaseSensitive'] as bool? ?? false,
  isWordMatch: json['isWordMatch'] as bool? ?? false,
  includes: json['includes'] as String? ?? '',
  excludes: json['excludes'] as String? ?? '',
  useExcludesAndIgnoreFiles: json['useExcludesAndIgnoreFiles'] as bool? ?? true,
  maxResults: json['maxResults'] as int? ?? 20000,
);

/// A search's item ([IdeFileMatches] or [IdeTextSearchComplete]) as JSON.
Map<String, Object?> searchItemToJson(Object item) => switch (item) {
  IdeFileMatches(:final path, :final matches) => {
    'path': path,
    'matches': [
      for (final match in matches)
        [
          match.line,
          match.start,
          match.end,
          match.text,
          if (match.isMultiline) match.endLine,
        ],
    ],
  },
  IdeTextSearchComplete(:final limitHit) => {'complete': limitHit},
  _ => throw ArgumentError.value(item, 'item', 'not a search item'),
};

Object searchItemFromJson(Map<String, Object?> json) {
  if (json['complete'] case final bool limitHit) {
    return IdeTextSearchComplete(limitHit: limitHit);
  }
  return IdeFileMatches(json['path'] as String, [
    for (final match in json['matches'] as List)
      if (match case [
        final int line,
        final int start,
        final int end,
        final String text,
        ...final rest,
      ])
        IdeTextMatch(
          line,
          start,
          end,
          text,
          endLine: rest.firstOrNull is int ? rest.first as int : null,
        ),
  ]);
}

/// The build of BaoCode Bash `latest.json` names for a Windows architecture
/// (`.github/workflows/bash-exe.yml` publishes them): `bash.exe` gzipped, the
/// [size] and [sha256] (lowercase hex) of the compressed `.exe.gz` download,
/// and its [unpacked] size.
class BaoBashRelease {
  const BaoBashRelease({
    required this.version,
    required this.url,
    required this.size,
    required this.sha256,
    this.unpacked,
  });

  /// Where the builds are named.
  static final latestUrl = Uri.parse(
    'https://dl.baocode.dev/tools/bash-exe/latest.json',
  );

  /// Whether [version] is safe to name a single folder beneath `bash-exe/`
  /// (no separators, `.`, or `..`, starting with an ASCII letter or digit).
  static bool isSafeVersion(String version) => _folderName.hasMatch(version);

  /// The build for [arch] (`x64`, `arm64`) in [json], `latest.json`; null
  /// when it names none, or its version could not name a folder.
  static BaoBashRelease? parse(Object? json, String arch) {
    if (json
        case {
          'version': final String version,
          'files': final Map<Object?, Object?> files,
        }
        when isSafeVersion(version)) {
      if (files[arch] case {
        'url': final String url,
        'size': final int size,
        'sha256': final String sha256,
      }) {
        final parsedUrl = Uri.tryParse(url);
        if (parsedUrl == null || !parsedUrl.hasScheme) return null;
        final unpacked = (files[arch]! as Map)['unpacked'];
        return BaoBashRelease(
          version: version,
          url: parsedUrl,
          size: size,
          sha256: sha256.toLowerCase(),
          unpacked: unpacked is int ? unpacked : null,
        );
      }
    }
    return null;
  }

  static final _folderName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

  final String version;
  final Uri url;
  final int size;
  final String sha256;
  final int? unpacked;
}

/// BaoCode Bash as installed: its version, and its `bash.exe`.
typedef BaoBashInstall = ({String version, String executable});
