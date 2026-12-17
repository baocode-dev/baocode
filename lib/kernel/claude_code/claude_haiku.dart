// One question to Claude Haiku, through Claude Code, for the small jobs
// the app does itself: commit messages, agents' titles.

import 'dart:async';
import 'dart:convert';

import 'package:bao_remote/client.dart' show RpcCancelled, SshCore;

import '../../channel/channel_setup.dart';
import '../../chat/chat_models.dart' show ImageAttachment;
import '../../models/model_providers.dart';
import '../../models/model_runtime.dart';
import '../../remote/remote_claude.dart';
import '../../remote/remote_location.dart';
import '../../remote/ssh_host.dart';
import '../../models/launch_environment.dart';
import '../../usage/usage_capture.dart';
import '../../usage/usage_ledger.dart';
import '../../usage/usage_record.dart';
import '../agent_kernel.dart' show KernelCapability;
import '../plugins/kernel_plugin_manager.dart'
    show KernelPluginManager, parsePluginModelRef, pluginDefaultModelId;
import 'claude_code_transport.dart' show ClaudeLaunch;
import 'claude_core_setting.dart';
import 'claude_haiku_stub.dart'
    if (dart.library.io) 'claude_haiku_io.dart'
    as platform;

/// Asks Claude Haiku [prompt], with [system] as its system prompt (one
/// line, so that it passes through a shell unchanged): one turn, no tools,
/// no session kept. Completing [cancel] stops it, and it then throws
/// [ClaudeHaikuCancelled]; it throws [ClaudeHaikuException] when it gets
/// no answer.
///
/// With [model] a provider's ([modelRef]), the provider is asked instead:
/// its Haiku model, or [model] itself when it sets none (or when [exact]).
/// BaoCode's own core has no Haiku of its own: on it, without one of a
/// provider's, the first upstream's is asked as automatic would.
///
/// It runs where [location] is (a project's): on its host for a remote
/// one, this machine otherwise.
///
/// [images] go with the prompt, before it, each after a line naming it
/// (see [claudeHaikuMessage]): the model sees them without tools. With
/// [tools], it may look at files (see [ClaudeHaikuTools]). Both only on
/// this machine; a remote host is asked the prompt alone.
///
/// Its call is kept (Settings → Usage) as an auxiliary one, under the
/// conversation [session] when it is for one (a title).
Future<String> askClaudeHaiku(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  bool exact = false,
  String? location,
  List<({String name, ImageAttachment image})> images = const [],
  ClaudeHaikuTools? tools,
  String? session,
}) async {
  final host = location == null ? null : RemoteLocation.hostOf(location);
  final providers = ModelProviders.current;
  final remappedModel = providers.remapLegacyModelRef(model);
  if (parsePluginModelRef(remappedModel) case final pluginRef?) {
    final answer = await _tryPluginAuxiliaryPrompt(
      pluginRef.pluginId,
      pluginRef.modelId,
      system: system,
      prompt: prompt,
      cwd: location,
      cancel: cancel,
      strict: exact,
      hasAttachments: images.isNotEmpty || tools != null,
    );
    if (answer != null) return answer;
  }
  final builtinAvailable = host != null
      ? !ChannelSetup.channelBuild && remoteCoreOf(host) != SshCore.builtin
      : providers.builtinAvailable;
  var custom = providers.resolve(remappedModel);
  if (custom == null && !builtinAvailable) {
    for (final provider in providers.enabled) {
      for (final info in provider.enabledModels) {
        custom = (provider, info);
        break;
      }
      if (custom != null) break;
    }
    if (custom == null) {
      final fallback = await _firstAuxiliaryPluginAnswer(
        system: system,
        prompt: prompt,
        cwd: location,
        cancel: cancel,
        hasAttachments: images.isNotEmpty || tools != null,
      );
      if (fallback != null) return fallback;
      throw const ClaudeHaikuException(ClaudeCore.noModel);
    }
    exact = false;
  }
  if (custom == null) {
    if (host != null) {
      return askRemoteHaiku(
        SshHosts.instance[host],
        system,
        prompt,
        cancel: cancel,
      );
    }
    return platform.askClaudeHaiku(
      system,
      prompt,
      cancel: cancel,
      images: images,
      tools: tools,
      session: session,
    );
  }
  final (provider, info) = custom;
  final name = exact ? info.id : provider.roles.haiku ?? info.id;
  Map<String, String> env;
  try {
    env = await providerLaunchEnvironment(provider, name);
  } on Object catch (error) {
    throw ClaudeHaikuException('${provider.name}: $error');
  }
  // Through the proxy, which keeps it under [session].
  if (session != null && UsageLedger.current.enabled) {
    env = withUsageSession(env, session);
  }
  if (host != null) {
    return askRemoteHaiku(
      SshHosts.instance[host],
      system,
      prompt,
      cancel: cancel,
      model: name,
      env: env,
    );
  }
  return platform.askClaudeHaiku(
    system,
    prompt,
    cancel: cancel,
    model: name,
    env: env,
    images: images,
    tools: tools,
  );
}

/// [env] with a header naming the conversation [session] a call is for
/// ([UsageHeaders.session]), after the provider's own.
Map<String, String> withUsageSession(Map<String, String> env, String session) {
  const name = ClaudeModelVariables.customHeadersVariable;
  final own = env[name]?.trim() ?? '';
  return {
    ...env,
    name: [
      if (own.isNotEmpty) own,
      '${UsageHeaders.session}: $session',
    ].join('\n'),
  };
}

/// The call Claude Code's [result] (its `result` message) tells of, as
/// the [UsageLedger] keeps it: an auxiliary one, under [session]. Null
/// when it tells of no tokens.
UsageCall? claudeHaikuCall(
  Map<String, Object?> result, {
  required DateTime at,
  String? session,
}) {
  int count(Object? value) => value is num ? value.toInt() : 0;
  final usage = switch (result['usage']) {
    final Map<Object?, Object?> usage => usage,
    _ => const <Object?, Object?>{},
  };
  final input = count(usage['input_tokens']);
  final output = count(usage['output_tokens']);
  final cacheRead = count(usage['cache_read_input_tokens']);
  final cacheWrite = count(usage['cache_creation_input_tokens']);
  if (input + output + cacheRead + cacheWrite == 0) return null;
  final models = switch (result['modelUsage']) {
    final Map<Object?, Object?> models => models.keys.whereType<String>(),
    _ => const <String>[],
  };
  final model =
      models.where((model) => model.contains('haiku')).firstOrNull ??
      models.firstOrNull ??
      'haiku';
  final duration = Duration(milliseconds: count(result['duration_ms']));
  return UsageCall(
    at: at.subtract(duration),
    duration: duration,
    status: result['is_error'] == true ? 500 : 200,
    provider: 'claude-code',
    protocol: 'anthropic',
    model: model
        .replaceFirst(RegExp(r'\[[^\]]*\]$'), '')
        .replaceFirst(RegExp(r'-\d{8}$'), ''),
    stream: false,
    session: session,
    requestClass: UsageClass.auxiliary,
    input: input,
    output: output,
    cacheRead: cacheRead,
    cacheWrite: cacheWrite,
  );
}

/// What a question may look at, read only: [tools] (Claude Code's), run
/// in [directory] (a project's folder on this machine, whose files they
/// read without asking, its CLAUDE.md read too; a temporary folder when
/// null) and reading the [readable] folders besides; nothing else, and
/// nothing written. At most [maxTurns] turns, its answer the last.
class ClaudeHaikuTools {
  const ClaudeHaikuTools({
    this.tools = const ['Read'],
    this.directory,
    this.readable = const [],
    this.maxTurns = 12,
  });

  final List<String> tools;
  final String? directory;
  final List<String> readable;
  final int maxTurns;

  /// Its flag settings: the rules that let it read [readable].
  Map<String, Object?> get settings => {
    if (readable.isNotEmpty)
      'permissions': {
        'allow': [for (final folder in readable) ClaudeLaunch.readRule(folder)],
      },
  };
}

/// [prompt] with [images] before it, as the one user message Claude Code
/// reads with `--input-format stream-json` (see [claudeHaikuArguments]):
/// each picture after a line naming it.
String claudeHaikuMessage(
  String prompt,
  List<({String name, ImageAttachment image})> images,
) => jsonEncode({
  'type': 'user',
  'message': {
    'role': 'user',
    'content': [
      for (final (:name, :image) in images) ...[
        {'type': 'text', 'text': '[Picture: $name]'},
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': image.mediaType,
            'data': base64Encode(image.bytes),
          },
        },
      ],
      {'type': 'text', 'text': prompt},
    ],
  },
});

/// Asks [model] (a [modelRef], or `@plugin:<id>/<model>`) [prompt] through
/// Claude Code — or through an enabled plugin's `auxiliaryPrompt` RPC — and
/// times its answer: how soon its first text came, how fast the rest.
Future<ClaudeTimedAnswer> timeClaudeAnswer(
  String system,
  String prompt, {
  required String model,
  String? location,
  Future<void>? cancel,
}) async {
  final remapped = ModelProviders.current.remapLegacyModelRef(model) ?? model;
  if (parsePluginModelRef(remapped) case final pluginRef?) {
    final clock = Stopwatch()..start();
    final text = await _tryPluginAuxiliaryPrompt(
      pluginRef.pluginId,
      pluginRef.modelId,
      system: system,
      prompt: prompt,
      cwd: location,
      cancel: cancel,
      strict: true,
      hasAttachments: false,
    );
    final elapsed = clock.elapsed;
    return ClaudeTimedAnswer(text!, firstText: elapsed, lastText: elapsed);
  }
  final custom = ModelProviders.current.resolve(remapped);
  if (custom == null) throw ClaudeHaikuException('No model $model.');
  final (provider, info) = custom;
  final Map<String, String> env;
  try {
    env = await providerLaunchEnvironment(provider, info.id);
  } on Object catch (error) {
    throw ClaudeHaikuException('${provider.name}: $error');
  }
  return platform.timeClaudeAnswer(
    system,
    prompt,
    cancel: cancel,
    model: info.id,
    env: env,
  );
}

/// An answer, and how it came.
class ClaudeTimedAnswer {
  const ClaudeTimedAnswer(
    this.text, {
    required this.firstText,
    required this.lastText,
    this.outputTokens,
  });

  final String text;

  /// From Claude Code starting its request to the first text, and to the
  /// last.
  final Duration firstText;
  final Duration lastText;

  /// As the upstream counted them, if it did.
  final int? outputTokens;

  /// Tokens a second, while it wrote: none without a count, or with all
  /// the text at once.
  double? get tokensPerSecond {
    final writing = lastText - firstText;
    if (outputTokens == null || writing <= Duration.zero) return null;
    return outputTokens! / (writing.inMicroseconds / 1000000);
  }
}

/// Times an answer from what Claude Code prints, as stream-json, each
/// line as it comes ([add]); [answer] once it has exited.
class ClaudeAnswerTimer {
  Duration? _start;
  Duration? _firstText;
  Duration? _lastText;
  Map<String, Object?>? _result;

  /// [line], printed [at] (since Claude Code started).
  void add(String line, Duration at) {
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return;
    }
    switch (message) {
      // Ready, its request about to go.
      case {'type': 'system', 'subtype': 'init'}:
        _start ??= at;
      case {
            'type': 'stream_event',
            'event': {
              'type': 'content_block_delta',
              'delta': {'type': 'text_delta', 'text': final String text},
            },
          }
          when text.isNotEmpty:
        _firstText ??= at;
        _lastText = at;
      case {'type': 'result'}:
        _result = message as Map<String, Object?>;
    }
  }

  /// The answer, with what Claude Code wrote to [stderr] and exited with
  /// ([code]); throws [ClaudeHaikuException] for none.
  ClaudeTimedAnswer answer(String stderr, int code) {
    final text = claudeHaikuAnswer(jsonEncode(_result), stderr, code);
    final start = _start ?? Duration.zero;
    final first = _firstText ?? _lastText ?? start;
    final tokens = switch (_result?['usage']) {
      {'output_tokens': final int tokens} when tokens > 0 => tokens,
      _ => null,
    };
    return ClaudeTimedAnswer(
      text,
      firstText: first - start,
      lastText: (_lastText ?? first) - start,
      outputTokens: tokens,
    );
  }
}

/// The arguments of one question to Claude Haiku: [model] (`haiku` by
/// default), the flag settings in [settingsFile] if any; its answer
/// streamed when [stream]. With [message], the question is a message of
/// stream-json (see [claudeHaikuMessage]), which streams the answer too.
List<String> claudeHaikuArguments(
  String system, {
  String? model,
  String? settingsFile,
  bool stream = false,
  bool message = false,
  ClaudeHaikuTools? tools,
}) => [
  '-p',
  '--model',
  model ?? 'haiku',
  if (settingsFile != null) ...['--settings', settingsFile],
  if (tools != null) ...['--max-turns', '${tools.maxTurns}'],
  if (message) ...['--input-format', 'stream-json'],
  '--output-format',
  if (stream || message) ...[
    'stream-json',
    '--verbose',
    '--include-partial-messages',
  ] else
    'json',
  '--no-session-persistence',
  '--strict-mcp-config',
  '--disable-slash-commands',
  // Takes several: the next option ends the list.
  '--tools',
  tools?.tools.join(',') ?? '',
  '--system-prompt',
  system,
];

/// The answer in what Claude Code printed ([output], [stderr]) and exited
/// with ([code]); throws [ClaudeHaikuException] for none.
String claudeHaikuAnswer(String output, String stderr, int code) {
  Object? result;
  try {
    result = jsonDecode(output);
  } on FormatException {
    result = null;
  }
  // With "viewMode": "verbose" in the user's settings, `json` prints every
  // event as an array, the result last.
  if (result is List) {
    result = result.lastWhere(
      (event) => event is Map && event['type'] == 'result',
      orElse: () => null,
    );
  }
  if (result case {'is_error': false, 'result': final String text}
      when text.trim().isNotEmpty) {
    return text;
  }
  final reason = switch (result) {
    {'result': final String text} when text.trim().isNotEmpty => text.trim(),
    _ => stderr.trim(),
  };
  throw ClaudeHaikuException(
    reason.isEmpty ? 'Claude Code gave no answer (exit $code).' : reason,
  );
}

class ClaudeHaikuCancelled implements Exception {
  const ClaudeHaikuCancelled();
}

class ClaudeHaikuException implements Exception {
  const ClaudeHaikuException(this.message);

  final String message;

  @override
  String toString() => message;
}

Future<String?> _tryPluginAuxiliaryPrompt(
  String pluginId,
  String modelId, {
  required String system,
  required String prompt,
  required String? cwd,
  required Future<void>? cancel,
  required bool strict,
  required bool hasAttachments,
}) async {
  final manager = KernelPluginManager.current;
  final record = manager?.findByKernelId(pluginId);
  if (manager == null || record == null || !record.enabled) {
    if (strict) {
      throw ClaudeHaikuException('Plugin "$pluginId" is not available.');
    }
    return null;
  }
  final label = record.manifest.label;
  if (!record.manifest.capabilities.contains(KernelCapability.auxiliary)) {
    if (strict) {
      throw ClaudeHaikuException('$label does not support auxiliary prompts.');
    }
    return null;
  }
  final isRemote = cwd != null && RemoteLocation.isRemote(cwd);
  if (isRemote && !record.manifest.supportsRemote) {
    if (strict) {
      throw ClaudeHaikuException('$label is not available on remote hosts.');
    }
    return null;
  }
  if (hasAttachments) {
    if (strict) {
      throw ClaudeHaikuException(
        '$label does not support images or tools for auxiliary prompts.',
      );
    }
    return null;
  }
  var cancelled = false;
  if (cancel != null) {
    unawaited(cancel.then((_) => cancelled = true));
  }
  final String? text;
  try {
    text = await manager.auxiliaryPrompt(
      record.id,
      prompt: prompt,
      systemPrompt: system.isEmpty ? null : system,
      model: modelId == pluginDefaultModelId ? null : modelId,
      cwd: cwd,
      cancel: cancel,
    );
  } on RpcCancelled {
    throw const ClaudeHaikuCancelled();
  } on Object catch (error) {
    if (cancelled) throw const ClaudeHaikuCancelled();
    if (strict) throw ClaudeHaikuException('$label: $error');
    return null;
  }
  if (cancelled) throw const ClaudeHaikuCancelled();
  if (text == null || text.trim().isEmpty) {
    if (strict) throw ClaudeHaikuException('$label gave no answer.');
    return null;
  }
  return text;
}

Future<String?> _firstAuxiliaryPluginAnswer({
  required String system,
  required String prompt,
  required String? cwd,
  required Future<void>? cancel,
  required bool hasAttachments,
}) async {
  if (hasAttachments) return null;
  final manager = KernelPluginManager.current;
  if (manager == null) return null;
  final isRemote = cwd != null && RemoteLocation.isRemote(cwd);
  for (final plugin in manager.enabledPlugins) {
    if (!plugin.manifest.capabilities.contains(KernelCapability.auxiliary)) {
      continue;
    }
    if (isRemote && !plugin.manifest.supportsRemote) continue;
    final answer = await _tryPluginAuxiliaryPrompt(
      plugin.id,
      pluginDefaultModelId,
      system: system,
      prompt: prompt,
      cwd: cwd,
      cancel: cancel,
      strict: false,
      hasAttachments: false,
    );
    if (answer != null) return answer;
  }
  return null;
}
