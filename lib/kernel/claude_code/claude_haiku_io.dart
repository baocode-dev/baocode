import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../chat/chat_models.dart' show ImageAttachment;
import '../../models/launch_environment.dart';
import '../../models/model_provider.dart';
import '../../models/model_providers.dart';
import '../../network/network_proxy_io.dart';
import '../../network/tls.dart';
import '../../usage/usage_ledger.dart';
import '../acp/acp_connection.dart';
import '../antigravity/agy_runtime.dart';
import 'claude_core_setting.dart';
import 'claude_environment.dart';
import 'claude_haiku.dart';
import 'claude_settings_file.dart';
import 'local_claude_io.dart';

/// `claude -p --model haiku`: the prompt on stdin, one JSON result on
/// stdout. No tools, MCP servers or slash commands, and no session kept;
/// run outside the project so that its CLAUDE.md is not read.
///
/// On a provider: [model] of it, [env] its environment, given as flag
/// settings in a file (it holds the key), as a session's are. [images] go
/// with the prompt, as a stream-json message, whose answer streams.
///
/// Claude's own (no [env]: not through the proxy) is kept here, as the
/// proxy keeps a provider's: under [session].
Future<String> askClaudeHaiku(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  Map<String, String>? env,
  List<({String name, ImageAttachment image})> images = const [],
  ClaudeHaikuTools? tools,
  String? session,
}) async {
  void kept(String line) {
    if (env != null || !line.contains('"result"')) return;
    try {
      if (jsonDecode(line) case {'type': 'result'} && final Map result) {
        final call = claudeHaikuCall(
          result.cast<String, Object?>(),
          at: DateTime.now(),
          session: session,
        );
        if (call != null) UsageLedger.current.record(call);
      }
    } on FormatException {
      // Not a message.
    }
  }

  if (images.isNotEmpty) {
    final timer = ClaudeAnswerTimer();
    final clock = Stopwatch()..start();
    final (stderr, code) = await _run(
      system,
      // One line.
      '${claudeHaikuMessage(prompt, images)}\n',
      cancel: cancel,
      model: model,
      env: env,
      stream: true,
      message: true,
      tools: tools,
      onLine: (line) {
        timer.add(line, clock.elapsed);
        kept(line);
      },
    );
    return timer.answer(stderr, code).text;
  }
  final stdout = StringBuffer();
  final (stderr, code) = await _run(
    system,
    prompt,
    cancel: cancel,
    model: model,
    env: env,
    tools: tools,
    stream: false,
    onLine: (line) {
      stdout.writeln(line);
      kept(line);
    },
  );
  return claudeHaikuAnswer(stdout.toString(), stderr, code);
}

/// As [askClaudeHaiku], its answer streamed and timed.
Future<ClaudeTimedAnswer> timeClaudeAnswer(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  Map<String, String>? env,
}) async {
  final timer = ClaudeAnswerTimer();
  final clock = Stopwatch();
  final (stderr, code) = await _run(
    system,
    prompt,
    cancel: cancel,
    model: model,
    env: env,
    stream: true,
    onStart: clock.start,
    onLine: (line) => timer.add(line, clock.elapsed),
  );
  return timer.answer(stderr, code);
}

/// As [timeClaudeAnswer], spoken over ACP to Google's Antigravity CLI (`agy`):
/// starts an isolated session outside any project, selects [model] via
/// `session/set_config_option`, times the streamed `agent_message_chunk` reply
/// to [prompt], and deletes the temporary session once done.
Future<ClaudeTimedAnswer> timeAgyAnswer(
  String system,
  String prompt, {
  required String model,
  Future<void>? cancel,
  AgyRuntime? runtime,
  String? cwd,
  Duration setupTimeout = const Duration(seconds: 60),
  Duration timeout = const Duration(minutes: 3),
}) async {
  final agy = runtime ?? AgyRuntime.local;
  var cancelled = false;
  AcpConnection? connection;
  String? sessionId;
  unawaited(
    cancel?.then((_) {
      cancelled = true;
      if (sessionId case final id?) {
        connection?.notify('session/cancel', {'sessionId': id});
      }
      connection?.close();
    }),
  );

  try {
    if (await agy.version() == null) {
      throw const ClaudeHaikuException(
        'Antigravity is not installed. Install it in Settings → Models → Antigravity.',
      );
    }
    if (cancelled) throw const ClaudeHaikuCancelled();

    final workDir = cwd ?? Directory.systemTemp.resolveSymbolicLinksSync();
    final transport = await agy.start(workDir);
    if (cancelled) {
      transport.close();
      throw const ClaudeHaikuCancelled();
    }

    final clock = Stopwatch();
    final reply = StringBuffer();
    Duration? firstText;
    Duration? lastText;
    int? streamedOutputTokens;

    connection = AcpConnection(
      transport,
      onRequest: (method, params) async {
        if (method == 'elicitation/create') {
          return const {'action': 'decline'};
        }
        if (method == 'session/request_permission') {
          final options = [
            for (final option in params['options'] as List? ?? const [])
              if (option is Map) option.cast<String, Object?>(),
          ];
          String? optionOf(String kind) => options
              .where((option) => option['kind'] == kind)
              .map((option) => option['optionId'] as String?)
              .firstOrNull;
          final reject = optionOf('reject_once') ?? optionOf('reject_always');
          return reject == null
              ? const {
                  'outcome': {'outcome': 'cancelled'},
                }
              : {
                  'outcome': {'outcome': 'selected', 'optionId': reject},
                };
        }
        throw AcpError(-32601, 'Method not found: $method');
      },
      onNotification: (method, params) {
        if (method != 'session/update') return;
        if (sessionId == null || params['sessionId'] != sessionId) return;
        final update = (params['update'] as Map?)?.cast<String, Object?>();
        if (update == null) return;
        switch (update['sessionUpdate']) {
          case 'agent_message_chunk':
            final text = switch (update['content']) {
              {'type': 'text', 'text': final String text} => text,
              _ => '',
            };
            if (text.isNotEmpty) {
              final at = clock.elapsed;
              firstText ??= at;
              lastText = at;
              reply.write(text);
            }
          case 'usage_update':
            if (update['outputTokens'] case final num output when output > 0) {
              streamedOutputTokens =
                  (streamedOutputTokens ?? 0) + output.toInt();
            }
        }
      },
    );

    await connection.request('initialize', agyHello).timeout(setupTimeout);
    if (cancelled) throw const ClaudeHaikuCancelled();

    final started = await connection
        .request('session/new', {
          'cwd': workDir,
          'mcpServers': const <Map<String, Object?>>[],
          if (system.isNotEmpty)
            '_meta': {
              'antigravity': {
                'systemPrompt': {'append': system},
              },
            },
        })
        .timeout(setupTimeout);
    final id = started['sessionId'] as String?;
    if (id == null || id.isEmpty) {
      throw const ClaudeHaikuException('Antigravity started no session.');
    }
    sessionId = id;
    if (cancelled) throw const ClaudeHaikuCancelled();

    await connection
        .request('session/set_config_option', {
          'sessionId': sessionId,
          'configId': 'model',
          'value': model,
        })
        .timeout(setupTimeout);
    if (cancelled) throw const ClaudeHaikuCancelled();

    clock.start();
    final response = await connection
        .request('session/prompt', {
          'sessionId': sessionId,
          'prompt': [
            {'type': 'text', 'text': prompt},
          ],
        })
        .timeout(timeout);
    if (cancelled) throw const ClaudeHaikuCancelled();

    final text = reply.toString();
    if (text.trim().isEmpty) {
      throw const ClaudeHaikuException('Antigravity gave no answer.');
    }
    final responseOutputTokens = switch (response['usage']) {
      {'outputTokens': final num output} when output > 0 => output.toInt(),
      _ => null,
    };
    final first = firstText ?? lastText ?? clock.elapsed;
    final last = lastText ?? first;
    return ClaudeTimedAnswer(
      text,
      firstText: first,
      lastText: last,
      outputTokens: responseOutputTokens ?? streamedOutputTokens,
    );
  } on ClaudeHaikuCancelled {
    rethrow;
  } on ClaudeHaikuException {
    rethrow;
  } on AgyUnavailable catch (error) {
    if (cancelled) throw const ClaudeHaikuCancelled();
    throw ClaudeHaikuException(
      error.signIn
          ? 'Sign in to Antigravity in Settings → Models → Antigravity.'
          : '$error',
    );
  } on TimeoutException {
    if (cancelled) throw const ClaudeHaikuCancelled();
    throw const ClaudeHaikuException('Antigravity took too long to answer.');
  } on AcpError catch (error) {
    if (cancelled) throw const ClaudeHaikuCancelled();
    String? stderr;
    if (error.closed && connection != null) {
      try {
        final exit = await connection.exited.timeout(
          const Duration(seconds: 1),
        );
        final trimmed = exit.stderr.trim();
        if (trimmed.isNotEmpty) stderr = trimmed;
      } on Object {
        // Exit details unavailable.
      }
    }
    throw ClaudeHaikuException(
      stderr ?? _acpErrorMessage(error.message, error.data),
    );
  } finally {
    connection?.close();
    try {
      await connection?.exited.timeout(const Duration(seconds: 5));
    } on Object {
      // Best-effort wait before removing session files.
    }
    if (sessionId case final id?) {
      try {
        await agy.deleteSession(id);
      } on Object {
        // Best-effort cleanup of the temporary test session.
      }
    }
  }
}

String _acpErrorMessage(String message, Object? data) => switch (data) {
  final String detail when detail.isNotEmpty => '$message: $detail',
  {'details': final String detail} when detail.isNotEmpty =>
    '$message: $detail',
  _ => message,
};

/// Runs Claude Code, giving each line it prints to [onLine]: what it
/// wrote to stderr and exited with.
Future<(String, int)> _run(
  String system,
  String prompt, {
  required Future<void>? cancel,
  required String? model,
  required Map<String, String>? env,
  required bool stream,
  required void Function(String line) onLine,
  bool message = false,
  ClaudeHaikuTools? tools,
  void Function()? onStart,
}) async {
  if (ClaudeCore.current() == ClaudeCore.builtin ||
      claudeHaikuBuiltinOnly(env, model)) {
    return _runBuiltin(
      system,
      prompt,
      cancel: cancel,
      model: model,
      env: env,
      stream: stream,
      message: message,
      tools: tools,
      onLine: onLine,
      onStart: onStart,
    );
  }
  var cancelled = false;
  Process? started;
  unawaited(
    cancel?.then((_) {
      cancelled = true;
      started?.kill();
    }),
  );
  final cli = await LocalClaude.locate(install: false);
  if (cancelled) throw const ClaudeHaikuCancelled();
  // In a file: it may hold a provider's key, and a shell (Windows') would
  // mangle it on the command line. Disable commit/PR attribution so auxiliary
  // calls (such as Generate Commit Message) never pick up agent signatures.
  final settings = {
    'attribution': const {'commit': '', 'pr': ''},
    'env': ?env,
    // A provider's model, not swapped for one of Claude's (#219).
    if (env != null && model != null)
      'availableModels': allowedModels(env, [model]),
    ...?tools?.settings,
  };
  final settingsFile = await ClaudeSettingsFile.write(settings);
  final proxy = await NetworkProxy.instance.environment();
  // The machine's own certificates, as the app's requests trust them.
  final certificates = await nodeCertificatesEnvironment(cli.environment);
  if (cancelled) {
    await ClaudeSettingsFile.delete(settingsFile);
    throw const ClaudeHaikuCancelled();
  }
  final Process process;
  try {
    process = await Process.start(
      cli.executable,
      claudeHaikuArguments(
        system,
        model: model,
        settingsFile: settingsFile,
        stream: stream,
        message: message,
        tools: tools,
      ),
      // Elsewhere than a project, unless it is to look at one: its
      // CLAUDE.md is not read.
      workingDirectory: switch (tools?.directory) {
        final directory? when Directory(directory).existsSync() => directory,
        _ => Directory.systemTemp.path,
      },
      environment: {
        ...cli.environment,
        ...proxy,
        ...certificates,
        if (env != null)
          for (final name in ClaudeModelVariables.inherited) name: '',
        ...ClaudeEntrypoint.of(env, cli.environment),
        ...ClaudeEnvironment.stateDirectory(cli.environment),
      },
      includeParentEnvironment: Platform.isWindows,
      runInShell: cli.throughShell,
    );
  } on ProcessException catch (error) {
    await ClaudeSettingsFile.delete(settingsFile);
    throw ClaudeHaikuException('Claude Code could not start: ${error.message}');
  }
  started = process;
  unawaited(
    process.exitCode.then((_) => ClaudeSettingsFile.delete(settingsFile)),
  );
  if (cancelled) {
    process.kill();
    unawaited(process.stdin.close().catchError((Object _) {}));
    unawaited(process.stdout.drain<void>().catchError((Object _) {}));
    unawaited(process.stderr.drain<void>().catchError((Object _) {}));
    throw const ClaudeHaikuCancelled();
  }
  onStart?.call();
  final stdout = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach(onLine);
  final stderr = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  process.stdin.add(utf8.encode(prompt));
  unawaited(process.stdin.close().catchError((Object _) {}));
  final code = await process.exitCode.timeout(
    // Looking at files takes turns.
    Duration(minutes: tools == null ? 2 : 5),
    onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      throw const ClaudeHaikuException('Claude Code took too long to answer.');
    },
  );
  if (cancelled) throw const ClaudeHaikuCancelled();
  await stdout;
  return (await stderr, code);
}

/// [_run] on BaoCode's own core: one turn of an engine in an isolate of its
/// own, set up as [claudeHaikuArguments] sets up the CLI, its messages
/// given to [onLine] as the CLI prints them (only its result, unless
/// [stream] or [message]).
Future<(String, int)> _runBuiltin(
  String system,
  String prompt, {
  required Future<void>? cancel,
  required String? model,
  required Map<String, String>? env,
  required bool stream,
  required bool message,
  required ClaudeHaikuTools? tools,
  required void Function(String line) onLine,
  void Function()? onStart,
}) async {
  var cancelled = false;
  final ended = Completer<int>();
  unawaited(
    cancel?.then((_) {
      cancelled = true;
      if (!ended.isCompleted) ended.complete(130);
    }),
  );
  final base = await ClaudeEnvironment.of();
  final proxy = await NetworkProxy.instance.environment();
  if (cancelled) throw const ClaudeHaikuCancelled();
  final environment = <String, String>{...base, ...proxy};
  if (env != null) {
    for (final name in ClaudeModelVariables.inherited) {
      environment.remove(name);
    }
  }
  environment.addAll(ClaudeEnvironment.stateDirectory(base));
  final options = EngineOptions(
    // Elsewhere than a project, unless it is to look at one.
    cwd: switch (tools?.directory) {
      final directory? when Directory(directory).existsSync() => directory,
      _ => Directory.systemTemp.resolveSymbolicLinksSync(),
    },
    model: model ?? 'haiku',
    // Nothing asked: what is not allowed is refused.
    permissionMode: 'dontAsk',
    persist: false,
    flagSettings: {
      'attribution': const {'commit': '', 'pr': ''},
      'env': ?env,
      if (env != null && model != null)
        'availableModels': allowedModels(env, [model]),
      ...?tools?.settings,
    },
    environment: environment,
    systemPrompt: system,
    tools: tools?.tools ?? const [],
    maxTurns: tools?.maxTurns,
    strictMcpConfig: true,
    slashCommands: false,
  );
  final AgentIsolate agent;
  try {
    agent = await AgentIsolate.spawn(options, debugName: 'bao-agent-haiku');
  } on Object catch (error) {
    throw ClaudeHaikuException('The built-in core could not start: $error');
  }
  if (cancelled) {
    agent.close();
    throw const ClaudeHaikuCancelled();
  }
  onStart?.call();
  final subscription = agent.messages.listen(
    (line) {
      final isResult = line['type'] == 'result';
      if (stream || message || isResult) onLine(jsonEncode(line));
      if (isResult && !ended.isCompleted) {
        ended.complete(line['is_error'] == true ? 1 : 0);
      }
    },
    onDone: () {
      if (!ended.isCompleted) ended.complete(1);
    },
  );
  agent.write(
    message
        ? (jsonDecode(prompt.trim()) as Map).cast<String, Object?>()
        : {
            'type': 'user',
            'message': {'role': 'user', 'content': prompt},
          },
  );
  try {
    final code = await ended.future.timeout(
      Duration(minutes: tools == null ? 2 : 5),
      onTimeout: () => throw const ClaudeHaikuException(
        'Claude Code took too long to answer.',
      ),
    );
    if (cancelled) throw const ClaudeHaikuCancelled();
    return (agent.errors.join('\n'), code);
  } finally {
    unawaited(subscription.cancel());
    agent.close();
  }
}

/// Whether [env] points Claude Code at an upstream only BaoCode's own core
/// runs on, through the proxy's `/p/<provider>`, or [model] is one of
/// such an upstream's (Antigravity's: see ModelProviders.builtinCoreOnly).
@visibleForTesting
bool claudeHaikuBuiltinOnly(
  Map<String, String>? env,
  String? model, {
  ModelProviders? providers,
}) {
  providers ??= ModelProviders.current;
  if (parseModelRef(model) case (:final provider, model: _)
      when providers.provider(provider)?.protocol ==
          ProviderProtocol.antigravity) {
    return true;
  }
  final base = env?[ClaudeModelVariables.baseUrl];
  if (base == null) return false;
  final segments = Uri.tryParse(base)?.pathSegments ?? const [];
  final at = segments.indexOf('p');
  if (at < 0 || at + 1 >= segments.length) return false;
  final provider = providers.provider(segments[at + 1]);
  return provider != null && providers.builtinCoreOnly(provider);
}
