// Builds self-contained per-plugin `.tar.gz` archives for all official plugins
// under `kernels/plugins/*` and writes a signed `api-<pluginHostApi>/index.json`
// suitable for upload to `https://dl.baocode.dev/plugins/`.
//
// Usage:
//   BAOCODE_UPDATE_SIGNING_KEY=/path/to/key \
//     dart run tool/publish_plugins.dart --out dist/plugins \
//       [--previous prev-index.json] [--generation <epoch>] \
//       [--base-url https://dl.baocode.dev/plugins] [--bun /path/to/bun] \
//       [--smoke] [--no-sign] [--print-host-api]
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/plugins/plugin_registry.dart';
import 'package:baocode/update/update_signature.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'bundle_kernel_host.dart'
    show
        BuiltOfficialPlugin,
        buildDeterministicTarGz,
        buildOfficialPlugins,
        findBun,
        findRepoRoot;

const _keyVariable = 'BAOCODE_UPDATE_SIGNING_KEY';

Future<void> main(List<String> args) async {
  String? outDir;
  String? previousPath;
  String? bunOverride;
  String? rootOverride;
  var baseUrl = defaultPluginRegistryBaseUrl;
  int? generation;
  var noSign = false;
  var smoke = false;
  var printHostApi = false;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--out':
        outDir = _nextArg(args, ++i, '--out');
      case '--previous':
        previousPath = _nextArg(args, ++i, '--previous');
      case '--base-url':
        baseUrl = _nextArg(args, ++i, '--base-url');
      case '--generation':
        final raw = _nextArg(args, ++i, '--generation');
        generation = int.tryParse(raw);
        if (generation == null || generation <= 0) {
          _fail('--generation must be a positive integer (got "$raw").');
        }
      case '--bun':
        bunOverride = _nextArg(args, ++i, '--bun');
      case '--root':
        rootOverride = _nextArg(args, ++i, '--root');
      case '--no-sign':
        noSign = true;
      case '--smoke':
        smoke = true;
      case '--print-host-api':
        printHostApi = true;
      case '-h' || '--help':
        stdout.writeln(
          'Usage: dart run tool/publish_plugins.dart --out <dir> '
          '[--previous <index.json>] [--generation <epoch>] '
          '[--base-url <url>] [--bun <path>] [--smoke] [--no-sign] '
          '[--print-host-api]',
        );
        return;
      default:
        _fail('Unknown argument: $arg');
    }
  }

  if (printHostApi) {
    stdout.writeln('$pluginHostApi');
    return;
  }

  if (outDir == null || outDir.trim().isEmpty) {
    _fail('Missing required --out <dir>.');
  }
  while (baseUrl.endsWith('/')) {
    baseUrl = baseUrl.substring(0, baseUrl.length - 1);
  }

  String? seed;
  if (!noSign) {
    seed = _readKey();
    final publicKey = UpdateSignature.publicKeyOf(seed);
    if (publicKey != updatePublicKey) {
      _fail(
        'The key in \$$_keyVariable does not match updatePublicKey.\n'
        '  its public key: $publicKey\n'
        '  expected:       $updatePublicKey',
      );
    }
  }

  final root = rootOverride != null
      ? p.normalize(p.absolute(rootOverride))
      : findRepoRoot();
  final kernelsDir = p.join(root, 'kernels');
  final bun = findBun(bunOverride);
  if (bun == null) {
    _fail('Could not find runtime executable. Pass --bun <path>.');
  }

  final previousEntries = _loadPreviousEntries(previousPath);
  final now = DateTime.now().toUtc();
  final effectiveGen = generation ?? (now.millisecondsSinceEpoch ~/ 1000);
  final bucketName = 'api-$pluginHostApi';
  final bucketDir = Directory(p.join(outDir, bucketName))
    ..createSync(recursive: true);

  final tempDir = Directory.systemTemp.createTempSync('baocode-publish-plug-');
  try {
    final stagingDir = p.join(tempDir.path, 'plugins');
    final built = await buildOfficialPlugins(
      bun,
      kernelsDir: kernelsDir,
      stagingDir: stagingDir,
    );
    if (built.isEmpty) {
      _fail('No official plugins found under $kernelsDir/plugins.');
    }

    if (smoke) {
      await _smokeTestInlinedPlugins(
        bun,
        root: root,
        tempDir: tempDir.path,
        plugins: built,
      );
    }

    final entries = <String, PluginRegistryEntry>{};
    var changedCount = 0;
    for (final plugin in built) {
      final archiveBytes = buildDeterministicTarGz(
        Directory(plugin.dir),
        topLevelPrefix: plugin.id,
      );
      final sha256 = '${crypto.sha256.convert(archiveBytes)}'.toLowerCase();
      final fileName = '${plugin.id}-${plugin.rev}.tar.gz';
      File(p.join(bucketDir.path, fileName)).writeAsBytesSync(archiveBytes);

      final prev = previousEntries[plugin.id];
      final unchanged =
          prev != null &&
          prev.rev == plugin.rev &&
          prev.sha256 == sha256 &&
          prev.minAppVersion == plugin.minAppVersion;
      final entryGen = unchanged ? prev.generation : effectiveGen;
      if (!unchanged) changedCount++;

      final payload = PluginRegistrySignature.entryPayload(
        hostApi: pluginHostApi,
        id: plugin.id,
        rev: plugin.rev,
        generation: entryGen,
        minAppVersion: plugin.minAppVersion,
        size: archiveBytes.length,
        sha256: sha256,
      );
      final signature = seed != null
          ? UpdateSignature.sign(payload: payload, seed: seed)
          : 'unsigned';
      final entry = PluginRegistryEntry(
        hostApi: pluginHostApi,
        id: plugin.id,
        version: plugin.version,
        rev: plugin.rev,
        generation: entryGen,
        minAppVersion: plugin.minAppVersion,
        url: Uri.parse('$baseUrl/$bucketName/$fileName'),
        size: archiveBytes.length,
        sha256: sha256,
        signature: signature,
      );
      entries[plugin.id] = entry;
    }

    final maxEntryGen = entries.values.fold<int>(
      effectiveGen,
      (acc, e) => e.generation > acc ? e.generation : acc,
    );
    final indexPayload = PluginRegistrySignature.indexPayload(
      hostApi: pluginHostApi,
      generation: maxEntryGen,
      entries: entries.values,
    );
    final indexSignature = seed != null
        ? UpdateSignature.sign(payload: indexPayload, seed: seed)
        : 'unsigned';
    final index = PluginRegistryIndex(
      hostApi: pluginHostApi,
      generation: maxEntryGen,
      generatedAt: now.toIso8601String(),
      plugins: entries,
      signature: indexSignature,
    );
    if (seed != null && !index.verifySignature()) {
      _fail('Self-verification of generated index signature failed.');
    }

    final indexFile = File(p.join(bucketDir.path, 'index.json'));
    indexFile.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(index.toJson())}\n',
    );
    stdout.writeln(
      'Built ${built.length} plugins for $bucketName '
      '($changedCount changed, generation $maxEntryGen, '
      '${noSign ? "unsigned" : "signed"}) -> ${bucketDir.path}',
    );
  } finally {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

/// Boots every compiled official plugin through `runner` against minimal stub
/// `sdk.js` / `acp.js` files (containing zero plugin helpers) and confirms it
/// completes the `initialize` JSON-RPC handshake.
Future<void> _smokeTestInlinedPlugins(
  String bun, {
  required String root,
  required String tempDir,
  required List<BuiltOfficialPlugin> plugins,
}) async {
  final builtRunner = File(p.join(root, 'assets', 'kernel_host', 'runner.js'));
  final srcRunner = File(p.join(root, 'kernels', 'host', 'src', 'runner.ts'));
  final runnerPath = builtRunner.existsSync()
      ? builtRunner.path
      : srcRunner.path;
  if (!File(runnerPath).existsSync()) {
    _fail('Missing runner entrypoint for smoke test.');
  }

  final stubDir = Directory(p.join(tempDir, 'stub-host'))..createSync();
  final stubSdk = File(p.join(stubDir.path, 'sdk.js'))
    ..writeAsStringSync('export const PROTOCOL_VERSION = 2;\n');
  final stubAcp = File(p.join(stubDir.path, 'acp.js'))
    ..writeAsStringSync('export {};\n');

  for (final plugin in plugins) {
    final pkgJson = jsonDecode(
      File(p.join(plugin.dir, 'package.json')).readAsStringSync(),
    ) as Map<String, Object?>;
    final baocode = pkgJson['baocode'] as Map<String, Object?>? ?? const {};
    final resolvedEntry =
        (baocode['entry'] as String?) ??
        (pkgJson['main'] as String?) ??
        'index.js';
    final entryFile = File(p.normalize(p.join(plugin.dir, resolvedEntry)));
    if (!entryFile.existsSync()) {
      _fail(
        'Compiled plugin "${plugin.id}" points to missing entry '
        '"$resolvedEntry".',
      );
    }
    final dataDir = Directory(p.join(tempDir, 'smoke-data-${plugin.id}'))
      ..createSync();
    final proc = await Process.start(bun, [
      'run',
      runnerPath,
      '--plugin',
      plugin.dir,
      '--entry',
      resolvedEntry,
      '--sdk',
      stubSdk.path,
      '--acp',
      stubAcp.path,
    ]);
    final stderrBuf = StringBuffer();
    final errSub = proc.stderr.transform(utf8.decoder).listen(stderrBuf.write);
    final initDone = Completer<void>();
    final outSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (initDone.isCompleted || !line.trimLeft().startsWith('{')) return;
          try {
            final msg = jsonDecode(line);
            if (msg is Map && msg['id'] == 1) {
              if (msg['error'] != null) {
                initDone.completeError(
                  StateError('initialize error: ${msg['error']}'),
                );
              } else {
                initDone.complete();
              }
            }
          } on Object {
            // Ignore non-JSON lines.
          }
        });
    try {
      proc.stdin.writeln(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'protocolVersion': 2,
            'appVersion': '2.0.0',
            'platform': Platform.operatingSystem,
            'arch': 'arm64',
            'dataDir': dataDir.path,
            'pluginDataDir': dataDir.path,
            'locale': 'en',
            'config': const <String, Object?>{},
            'secrets': const <String, String>{},
            'proxyEnv': const <String, String>{},
          },
        }),
      );
      await proc.stdin.flush();
      await initDone.future.timeout(const Duration(seconds: 10));
      proc.stdin.writeln(
        jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'shutdown'}),
      );
      await proc.stdin.close();
      await proc.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
    } on Object catch (error) {
      proc.kill();
      _fail(
        'Smoke test failed for inlined plugin "${plugin.id}": $error\n'
        '${stderrBuf.toString().trim()}',
      );
    } finally {
      await outSub.cancel();
      await errSub.cancel();
    }
  }
  stdout.writeln(
    'Smoke-tested ${plugins.length} inlined plugins against stub sdk/acp.',
  );
}

Map<
  String,
  ({String rev, String sha256, String? minAppVersion, int generation})
>
_loadPreviousEntries(String? path) {
  if (path == null || path.trim().isEmpty) return const {};
  final file = File(path);
  if (!file.existsSync() || file.lengthSync() == 0) return const {};
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map || decoded['hostApi'] != pluginHostApi) return const {};
    final rawPlugins = decoded['plugins'];
    if (rawPlugins is! Map) return const {};
    final out =
        <
          String,
          ({String rev, String sha256, String? minAppVersion, int generation})
        >{};
    for (final MapEntry(:key, :value) in rawPlugins.entries) {
      if (key is! String || value is! Map) continue;
      final rev = value['rev'];
      final sha = value['sha256'];
      final gen = value['generation'];
      final minApp = value['minAppVersion'];
      if (rev is String && sha is String && gen is int && gen >= 0) {
        out[key] = (
          rev: rev,
          sha256: sha.toLowerCase(),
          minAppVersion: minApp is String && minApp.isNotEmpty ? minApp : null,
          generation: gen,
        );
      }
    }
    return out;
  } on Object {
    return const {};
  }
}

String _readKey() {
  final path = Platform.environment[_keyVariable]?.trim();
  if (path == null || path.isEmpty) {
    _fail('Set \$$_keyVariable to the Ed25519 signing key file path.');
  }
  final file = File(path);
  if (!file.existsSync()) {
    _fail('Signing key file not found: $path');
  }
  return file.readAsStringSync().trim();
}

String _nextArg(List<String> args, int index, String flag) {
  if (index >= args.length) _fail('Missing value for $flag.');
  return args[index];
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(1);
}
