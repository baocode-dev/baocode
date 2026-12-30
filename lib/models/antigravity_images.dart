import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../kernel/plugins/kernel_plugin_manager.dart';
import '../update/version.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_runtime.dart' show UpstreamException;

/// Antigravity's native image-generator agent, not one of its chat models or
/// an HTTP upstream. This descriptor is only used in the image pickers.
class AntigravityImages extends ValueNotifier<bool> {
  AntigravityImages._() : super(false) {
    KernelPluginManager.currentChanges.addListener(_bind);
    _bind();
  }

  static final AntigravityImages _instance = AntigravityImages._();
  static ValueListenable<bool> get available => _instance;
  static const _id = 'antigravity';
  static const model = ProviderModel(
    id: 'image-generator',
    label: 'Image Generator (Experimental)',
    kind: ModelKind.image,
  );
  static const provider = ModelProvider(
    id: 'plugin:$_id',
    name: 'Antigravity ACP',
    models: [model],
  );
  static final ref = pluginModelRef(_id, model.id);
  static const maxReferences = 8;
  static const _maxBytes = 20 << 20;
  static const _types = {'image/jpeg', 'image/png', 'image/webp'};

  /// Masked Google account for attribution in image steps and pickers,
  /// matching ChatGPT subscription display.
  static String? get maskedAccount => _instance._account;

  KernelPluginManager? _manager;
  InstalledPluginRecord? _record;
  String? _account;

  void _bind() {
    _manager?.removeListener(_sync);
    _manager = KernelPluginManager.current?..addListener(_sync);
    _record = null;
    _sync();
  }

  void _sync() {
    final manager = _manager;
    final record = manager?.installedById(_id);
    if (manager == null ||
        !manager.initialized ||
        record == null ||
        !record.enabled ||
        record.id != _id ||
        (AppVersion.tryParse(record.version) ?? const AppVersion(0, 0, 0)) <
            const AppVersion(0, 1, 9) ||
        manager.configOf(_id)['authMode'] == 'apiKey') {
      _record = null;
      final accountChanged = _account != null;
      _account = null;
      if (value) {
        value = false;
      } else if (accountChanged) {
        notifyListeners();
      }
      return;
    }
    // On startup or re-enable the status panel may not have been opened.
    // Probe once per installation, never in response to the probe's own
    // notifications (and not synchronously in a widget's build).
    if (_record != record) {
      _record = record;
      scheduleMicrotask(() {
        if (_record == record && !manager.isLoadingStatus(_id)) {
          unawaited(manager.refreshPluginStatus(_id));
        }
      });
    }
    final status = manager.statusOf(_id);
    final ready =
        manager.statusError(_id) == null &&
        status?.setupStage == PluginSetupStage.ready;
    final rawAccount = ready ? status?.account : null;
    final nextAccount = rawAccount == null
        ? null
        : switch (maskSubscriptionAccount(rawAccount)) {
            final masked when masked.isNotEmpty => masked,
            _ => null,
          };
    final accountChanged = _account != nextAccount;
    _account = nextAccount;
    if (value != ready) {
      value = ready;
    } else if (accountChanged) {
      notifyListeners();
    }
  }

  /// One action per request. The plugin owns its login, ACP session and
  /// native tool; never retry here or fall back to another upstream.
  static Future<List<GeneratedImage>> generate(
    ImageRequest request, {
    Future<void>? cancel,
  }) async {
    final manager = KernelPluginManager.current;
    if (manager == null || !available.value) {
      throw const UpstreamException('Antigravity ACP is not ready.');
    }
    if (request.count != 1 ||
        (request.size ?? 'auto') != 'auto' ||
        (request.quality ?? 'auto') != 'auto' ||
        (request.background ?? 'auto') != 'auto') {
      throw const UpstreamException(
        'Antigravity ACP generates one image per call. Use aspect_ratio, '
        'not size, quality or background.',
      );
    }
    var total = 0;
    for (final image in request.references) {
      total += image.bytes.length;
      if (!_types.contains(image.mediaType) || total > _maxBytes) {
        throw const UpstreamException(
          'Use PNG, JPEG or WebP reference images (20 MiB total at most).',
        );
      }
    }
    final stop = Completer<void>();
    void cancelAction() {
      if (!stop.isCompleted) stop.complete();
    }

    cancel?.then((_) => cancelAction());
    final result = await manager
        .runPluginAction(
          _id,
          'generateImage',
          params: {
            'prompt': request.prompt,
            'aspectRatio': ?request.aspectRatio,
            'references': [
              for (final image in request.references)
                {
                  'mediaType': image.mediaType,
                  'data': base64Encode(image.bytes),
                },
            ],
          },
          cancel: stop.future,
        )
        .timeout(
          const Duration(minutes: 5),
          onTimeout: () {
            cancelAction();
            throw const UpstreamException('Antigravity ACP timed out.');
          },
        );
    if (!result.ok) {
      throw UpstreamException(
        result.message?.resolve() ?? 'Image generation failed.',
      );
    }
    if (result.data case {
      'mediaType': final String type,
      'data': final String data,
    }) {
      if (_types.contains(type) && data.length <= ((_maxBytes + 2) ~/ 3) * 4) {
        try {
          final bytes = base64Decode(data);
          if (bytes.length <= _maxBytes && imageMediaType(bytes) == type) {
            return [GeneratedImage(bytes: bytes)];
          }
        } on FormatException {
          // Do not echo a malformed base64 payload into the conversation.
        }
      }
    }
    throw const UpstreamException(
      'Invalid or oversized Antigravity ACP image.',
    );
  }
}
