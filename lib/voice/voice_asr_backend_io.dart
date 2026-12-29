import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_asr/bao_asr.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'tinyasr_catalog.dart';
import 'voice_asr_backend.dart';

VoiceAsrBackend createPlatformAsrBackend() => IsolateAsrBackend();
VoiceLidBackend createPlatformLidBackend() => IsolateLidBackend();

/// Runs `bao_asr` model loading, live streaming, replay, and second-pass
/// `beam=4` decoding on a dedicated background worker [Isolate].
class IsolateAsrBackend implements VoiceAsrBackend {
  IsolateAsrBackend({@visibleForTesting void Function(SendPort)? entryPoint})
    : _entryPoint = entryPoint ?? _asrIsolateEntry;

  final void Function(SendPort) _entryPoint;
  Isolate? _isolate;
  SendPort? _sendPort;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  Future<void>? _starting;
  int _nextId = 1;
  final Map<int, Completer<Object?>> _pending = {};
  bool _disposed = false;

  Future<void> _ensureStarted() {
    if (_disposed) throw StateError('IsolateAsrBackend already disposed');
    if (_sendPort != null) return Future.value();
    return _starting ??= _spawn().whenComplete(() => _starting = null);
  }

  void _failAllPending(String reason) {
    final pending = List<Completer<Object?>>.of(_pending.values);
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(AsrException(reason));
      }
    }
  }

  void _resetWorkerPorts() {
    _sendPort = null;
    _receivePort?.close();
    _receivePort = null;
    _exitPort?.close();
    _exitPort = null;
    _isolate = null;
  }

  Future<void> _spawn() async {
    final ready = Completer<SendPort>();
    final rx = ReceivePort();
    final exitPort = ReceivePort();
    _receivePort = rx;
    _exitPort = exitPort;
    rx.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is List && message.length == 3) {
        final id = message[0] as int;
        final ok = message[1] as bool;
        final payload = message[2];
        final completer = _pending.remove(id);
        if (completer == null) return;
        if (ok) {
          completer.complete(payload);
        } else {
          completer.completeError(AsrException('$payload'));
        }
      }
    });
    exitPort.listen((_) {
      if (!ready.isCompleted) {
        ready.completeError(
          const AsrException('ASR worker isolate exited before startup'),
        );
      }
      if (identical(_exitPort, exitPort)) {
        _resetWorkerPorts();
      } else {
        rx.close();
        exitPort.close();
      }
      _failAllPending('ASR worker isolate exited unexpectedly');
    });

    final isolate = await Isolate.spawn(
      _entryPoint,
      rx.sendPort,
      onExit: exitPort.sendPort,
      errorsAreFatal: true,
    );
    if (_disposed) {
      isolate.kill(priority: Isolate.immediate);
      rx.close();
      exitPort.close();
      if (identical(_receivePort, rx)) _receivePort = null;
      if (identical(_exitPort, exitPort)) _exitPort = null;
      throw const AsrException('ASR worker disposed');
    }
    _isolate = isolate;

    final port = await ready.future;
    if (_disposed) {
      isolate.kill(priority: Isolate.immediate);
      rx.close();
      exitPort.close();
      if (identical(_isolate, isolate)) _resetWorkerPorts();
      throw const AsrException('ASR worker disposed');
    }
    _sendPort = port;
  }

  Future<T> _request<T>(String cmd, Map<String, Object?> args) async {
    await _ensureStarted();
    final port = _sendPort;
    if (port == null || _disposed) {
      throw const AsrException('ASR worker unavailable');
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    port.send([id, cmd, args]);
    return (await completer.future) as T;
  }

  @override
  Future<List<String>> loadModel({
    required String modelKey,
    required String asrPath,
    required String vadPath,
    String? paraPath,
  }) async {
    final raw = await _request<List<Object?>>('loadModel', {
      'key': modelKey,
      'asrPath': asrPath,
      'vadPath': vadPath,
      'paraPath': paraPath,
    });
    return [for (final s in raw) s as String];
  }

  @override
  Future<String> startSession({
    required String modelKey,
    required String language,
    int beam = asrDefaultBeam,
  }) => _request<String>('startSession', {
    'key': modelKey,
    'lang': language,
    'beam': beam,
  });

  @override
  Future<List<VoiceAsrEvent>> push(Float32List pcm) async {
    if (pcm.isEmpty) return const [];
    final raw = await _request<List<Object?>>('push', {
      'pcm': TransferableTypedData.fromList([pcm]),
      'len': pcm.length,
    });
    return _decodeEvents(raw);
  }

  @override
  Future<List<VoiceAsrEvent>> replay({
    required String modelKey,
    required String language,
    required List<Float32List> chunks,
    int beam = asrDefaultBeam,
    bool finish = false,
  }) async {
    final raw = await _request<List<Object?>>('replay', {
      'key': modelKey,
      'lang': language,
      'beam': beam,
      'finish': finish,
      'chunks': [
        for (final c in chunks)
          [
            TransferableTypedData.fromList([c]),
            c.length,
          ],
      ],
    });
    return _decodeEvents(raw);
  }

  @override
  Future<List<VoiceAsrEvent>> finish() async {
    final raw = await _request<List<Object?>>('finish', const {});
    return _decodeEvents(raw);
  }

  @override
  Future<void> discard() async {
    if (_sendPort == null || _disposed) return;
    await _request<void>('discard', const {});
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final port = _sendPort;
    _sendPort = null;
    if (port != null) {
      try {
        final id = _nextId++;
        final completer = Completer<Object?>();
        _pending[id] = completer;
        port.send([id, 'shutdown', const <String, Object?>{}]);
        await completer.future.timeout(const Duration(seconds: 2));
      } on Object {
        // Fall through to isolate kill.
      }
    }
    _failAllPending('ASR worker disposed');
    final iso = _isolate;
    _resetWorkerPorts();
    iso?.kill(priority: Isolate.immediate);
  }
}

/// Runs `tinylid` + Silero VAD on a dedicated background worker [Isolate]
/// concurrently with live ASR streaming.
class IsolateLidBackend implements VoiceLidBackend {
  IsolateLidBackend({@visibleForTesting void Function(SendPort)? entryPoint})
    : _entryPoint = entryPoint ?? _lidIsolateEntry;

  final void Function(SendPort) _entryPoint;
  Isolate? _isolate;
  SendPort? _sendPort;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  Future<void>? _starting;
  int _nextId = 1;
  final Map<int, Completer<Object?>> _pending = {};
  bool _disposed = false;

  Future<void> _ensureStarted() {
    if (_disposed) throw StateError('IsolateLidBackend already disposed');
    if (_sendPort != null) return Future.value();
    return _starting ??= _spawn().whenComplete(() => _starting = null);
  }

  void _failAllPending(String reason) {
    final pending = List<Completer<Object?>>.of(_pending.values);
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(AsrException(reason));
      }
    }
  }

  void _resetWorkerPorts() {
    _sendPort = null;
    _receivePort?.close();
    _receivePort = null;
    _exitPort?.close();
    _exitPort = null;
    _isolate = null;
  }

  Future<void> _spawn() async {
    final ready = Completer<SendPort>();
    final rx = ReceivePort();
    final exitPort = ReceivePort();
    _receivePort = rx;
    _exitPort = exitPort;
    rx.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is List && message.length == 3) {
        final id = message[0] as int;
        final ok = message[1] as bool;
        final payload = message[2];
        final completer = _pending.remove(id);
        if (completer == null) return;
        if (ok) {
          completer.complete(payload);
        } else {
          completer.completeError(AsrException('$payload'));
        }
      }
    });
    exitPort.listen((_) {
      if (!ready.isCompleted) {
        ready.completeError(
          const AsrException('LID worker isolate exited before startup'),
        );
      }
      if (identical(_exitPort, exitPort)) {
        _resetWorkerPorts();
      } else {
        rx.close();
        exitPort.close();
      }
      _failAllPending('LID worker isolate exited unexpectedly');
    });

    final isolate = await Isolate.spawn(
      _entryPoint,
      rx.sendPort,
      onExit: exitPort.sendPort,
      errorsAreFatal: true,
    );
    if (_disposed) {
      isolate.kill(priority: Isolate.immediate);
      rx.close();
      exitPort.close();
      if (identical(_receivePort, rx)) _receivePort = null;
      if (identical(_exitPort, exitPort)) _exitPort = null;
      throw const AsrException('LID worker disposed');
    }
    _isolate = isolate;

    final port = await ready.future;
    if (_disposed) {
      isolate.kill(priority: Isolate.immediate);
      rx.close();
      exitPort.close();
      if (identical(_isolate, isolate)) _resetWorkerPorts();
      throw const AsrException('LID worker disposed');
    }
    _sendPort = port;
  }

  Future<T> _request<T>(String cmd, Map<String, Object?> args) async {
    await _ensureStarted();
    final port = _sendPort;
    if (port == null || _disposed) {
      throw const AsrException('LID worker unavailable');
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    port.send([id, cmd, args]);
    return (await completer.future) as T;
  }

  @override
  Future<void> load({required String lidPath, required String vadPath}) async {
    await _request<void>('load', {'lidPath': lidPath, 'vadPath': vadPath});
  }

  @override
  Future<VoiceLidVerdict> predict({
    required Float32List audio,
    required double minSpeechSeconds,
    double maxSpeechSeconds = 30.0,
    bool useAllSpeech = false,
  }) async {
    if (audio.isEmpty) {
      return const VoiceLidVerdict(enoughSpeech: false, speechSeconds: 0.0);
    }
    final raw = await _request<Map<Object?, Object?>>('predict', {
      'pcm': TransferableTypedData.fromList([audio]),
      'len': audio.length,
      'minSec': minSpeechSeconds,
      'maxSec': maxSpeechSeconds,
      'useAll': useAllSpeech,
    });
    final enough = raw['enough'] as bool? ?? false;
    final speechSec = (raw['speechSec'] as num?)?.toDouble() ?? 0.0;
    final rawTop = raw['top'] as List<Object?>? ?? const [];
    final top = [
      for (final entry in rawTop)
        if (entry is List && entry.length == 2)
          VoiceLidCandidate(entry[0] as String, (entry[1] as num).toDouble()),
    ];
    return VoiceLidVerdict(
      enoughSpeech: enough,
      speechSeconds: speechSec,
      top: top,
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final port = _sendPort;
    _sendPort = null;
    if (port != null) {
      try {
        final id = _nextId++;
        final completer = Completer<Object?>();
        _pending[id] = completer;
        port.send([id, 'shutdown', const <String, Object?>{}]);
        await completer.future.timeout(const Duration(seconds: 2));
      } on Object {
        // Fall through to isolate kill.
      }
    }
    _failAllPending('LID worker disposed');
    final iso = _isolate;
    _resetWorkerPorts();
    iso?.kill(priority: Isolate.immediate);
  }
}

// --- ASR worker isolate ------------------------------------------------------

void _asrIsolateEntry(SendPort replyPort) {
  final rx = ReceivePort();
  replyPort.send(rx.sendPort);

  // Keep up to 3 recently used recognizer models loaded for instant switching.
  const maxCachedModels = 3;
  final models = <String, AsrModels>{};
  final lru = <String>[];
  AsrSession? session;

  void touchModel(String key) {
    lru.remove(key);
    lru.add(key);
    while (lru.length > maxCachedModels) {
      final evict = lru.removeAt(0);
      models.remove(evict)?.dispose();
    }
  }

  Float32List materialize(TransferableTypedData data, int len) =>
      data.materialize().asFloat32List(0, len);

  rx.listen((message) {
    if (message is! List || message.length != 3) return;
    final id = message[0] as int;
    final cmd = message[1] as String;
    final args = message[2] as Map<String, Object?>;

    try {
      switch (cmd) {
        case 'loadModel':
          final key = args['key'] as String;
          var loaded = models[key];
          if (loaded == null) {
            loaded = AsrModels.loadFile(
              asrPath: args['asrPath'] as String,
              vadPath: args['vadPath'] as String,
              paraPath: args['paraPath'] as String?,
            );
            models[key] = loaded;
          }
          touchModel(key);
          replyPort.send([id, true, loaded.languages]);

        case 'startSession':
          session?.dispose();
          session = null;
          final key = args['key'] as String;
          final m = models[key];
          if (m == null) throw AsrException('ASR model "$key" not loaded');
          touchModel(key);
          final s = m.startSession(
            args['lang'] as String,
            beam: args['beam'] as int? ?? asrDefaultBeam,
          );
          session = s;
          replyPort.send([id, true, s.language]);

        case 'push':
          final s = session;
          if (s == null) {
            replyPort.send([id, true, const <Object?>[]]);
            return;
          }
          final pcm = materialize(
            args['pcm'] as TransferableTypedData,
            args['len'] as int,
          );
          final events = s.push(pcm);
          replyPort.send([id, true, _encodeEvents(events)]);

        case 'replay':
          session?.dispose();
          session = null;
          final key = args['key'] as String;
          final m = models[key];
          if (m == null) throw AsrException('ASR model "$key" not loaded');
          touchModel(key);
          final s = m.startSession(
            args['lang'] as String,
            beam: args['beam'] as int? ?? asrDefaultBeam,
          );
          session = s;
          final allEvents = <AsrEvent>[];
          final rawChunks = args['chunks'] as List<Object?>;
          for (final item in rawChunks) {
            final pair = item as List<Object?>;
            final pcm = materialize(
              pair[0] as TransferableTypedData,
              pair[1] as int,
            );
            if (pcm.isNotEmpty) {
              allEvents.addAll(s.push(pcm));
            }
          }
          if (args['finish'] == true) {
            allEvents.addAll(s.finish());
            s.dispose();
            session = null;
          }
          replyPort.send([id, true, _encodeEvents(allEvents)]);

        case 'finish':
          final s = session;
          session = null;
          if (s == null) {
            replyPort.send([id, true, const <Object?>[]]);
            return;
          }
          final events = s.finish();
          s.dispose();
          replyPort.send([id, true, _encodeEvents(events)]);

        case 'discard':
          session?.dispose();
          session = null;
          replyPort.send([id, true, null]);

        case 'shutdown':
          session?.dispose();
          session = null;
          for (final m in models.values) {
            m.dispose();
          }
          models.clear();
          lru.clear();
          replyPort.send([id, true, null]);
          rx.close();
      }
    } on Object catch (err) {
      replyPort.send([id, false, '$err']);
    }
  });
}

// --- LID worker isolate ------------------------------------------------------

void _lidIsolateEntry(SendPort replyPort) {
  final rx = ReceivePort();
  replyPort.send(rx.sendPort);

  AsrLid? lid;
  String? loadedLidPath;
  String? loadedVadPath;

  rx.listen((message) {
    if (message is! List || message.length != 3) return;
    final id = message[0] as int;
    final cmd = message[1] as String;
    final args = message[2] as Map<String, Object?>;

    try {
      switch (cmd) {
        case 'load':
          final lidPath = args['lidPath'] as String;
          final vadPath = args['vadPath'] as String;
          if (lid == null ||
              loadedLidPath != lidPath ||
              loadedVadPath != vadPath) {
            lid?.dispose();
            lid = AsrLid.loadFile(lidPath: lidPath, vadPath: vadPath);
            loadedLidPath = lidPath;
            loadedVadPath = vadPath;
          }
          replyPort.send([id, true, null]);

        case 'predict':
          final model = lid;
          if (model == null) {
            replyPort.send([
              id,
              true,
              {'enough': false, 'speechSec': 0.0, 'top': const <Object?>[]},
            ]);
            return;
          }
          final data = args['pcm'] as TransferableTypedData;
          final len = args['len'] as int;
          final minSec = (args['minSec'] as num).toDouble();
          final maxSec = (args['maxSec'] as num).toDouble();
          final useAll = args['useAll'] as bool? ?? false;

          final audio = data.materialize().asFloat32List(0, len);
          final speech =
              model.extractSpeech(audio) ??
              TinyAsrCatalog.extractSpeechByEnergy(audio);
          final speechSec = speech.length / asrSampleRate;

          if (speechSec < minSec) {
            replyPort.send([
              id,
              true,
              {
                'enough': false,
                'speechSec': speechSec,
                'top': const <Object?>[],
              },
            ]);
            return;
          }

          final targetSamples = useAll
              ? math.min(speech.length, (maxSec * asrSampleRate).round())
              : math.min(speech.length, (minSec * asrSampleRate).round());
          final slice = targetSamples == speech.length
              ? speech
              : Float32List.sublistView(speech, 0, targetSamples);
          final scores = model.predict(slice, exact: false);
          final top = [
            for (final s in scores.take(5)) [s.language, s.probability],
          ];
          replyPort.send([
            id,
            true,
            {'enough': true, 'speechSec': speechSec, 'top': top},
          ]);

        case 'shutdown':
          lid?.dispose();
          lid = null;
          replyPort.send([id, true, null]);
          rx.close();
      }
    } on Object catch (err) {
      replyPort.send([id, false, '$err']);
    }
  });
}

// --- Event encoding across isolates ------------------------------------------

List<Object?> _encodeEvents(List<AsrEvent> events) => [
  for (final e in events)
    switch (e) {
      AsrCommitEvent(:final words) => ['commit', _encodeWords(words)],
      AsrReplaceEvent(:final words) => ['replace', _encodeWords(words)],
      AsrPartialEvent(:final open, :final tail) => [
        'partial',
        _encodeWords(open),
        _encodeWords(tail),
      ],
      AsrEouEvent(:final at, :final probability) => ['eou', at, probability],
    },
];

List<Object?> _encodeWords(List<AsrWord> words) => [
  for (final w in words) [w.text, w.start, w.end, w.join],
];

List<VoiceAsrEvent> _decodeEvents(List<Object?> raw) {
  final out = <VoiceAsrEvent>[];
  for (final item in raw) {
    if (item is! List || item.isEmpty) continue;
    switch (item[0]) {
      case 'commit':
        out.add(VoiceCommitEvent(_decodeWords(item[1] as List<Object?>)));
      case 'replace':
        out.add(VoiceReplaceEvent(_decodeWords(item[1] as List<Object?>)));
      case 'partial':
        out.add(
          VoicePartialEvent(
            open: _decodeWords(item[1] as List<Object?>),
            tail: _decodeWords(item[2] as List<Object?>),
          ),
        );
      case 'eou':
        out.add(
          VoiceEouEvent(
            at: (item[1] as num).toDouble(),
            probability: (item[2] as num).toDouble(),
          ),
        );
    }
  }
  return out;
}

List<VoiceWord> _decodeWords(List<Object?> raw) => [
  for (final item in raw)
    if (item is List && item.length == 4)
      VoiceWord(
        text: item[0] as String,
        start: (item[1] as num).toDouble(),
        end: (item[2] as num).toDouble(),
        join: item[3] as bool,
      ),
];
