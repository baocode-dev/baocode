import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'host_bridge.dart';
import 'models.dart';
import 'protocol.dart';

/// Lifecycle states emitted by native Picture-in-Picture (PiP) controllers.
enum BaoScreenPipState {
  started,
  stopped,
  restored,
  failed;

  static BaoScreenPipState? fromName(String? name) {
    return switch (name) {
      'started' => BaoScreenPipState.started,
      'stopped' => BaoScreenPipState.stopped,
      'restored' => BaoScreenPipState.restored,
      'failed' => BaoScreenPipState.failed,
      _ => null,
    };
  }
}

/// Native Picture-in-Picture state transition event for a specific viewer.
@immutable
class BaoScreenPipEvent {
  const BaoScreenPipEvent({
    required this.viewerId,
    required this.state,
    this.error,
  });

  final int viewerId;
  final BaoScreenPipState state;
  final String? error;

  static BaoScreenPipEvent? fromMap(Map<Object?, Object?> map) {
    final viewerId = (map['viewerId'] as num?)?.toInt();
    final state = BaoScreenPipState.fromName(map['state'] as String?);
    if (viewerId == null || state == null) return null;
    return BaoScreenPipEvent(
      viewerId: viewerId,
      state: state,
      error: map['error'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BaoScreenPipEvent &&
      other.viewerId == viewerId &&
      other.state == state &&
      other.error == error;

  @override
  int get hashCode => Object.hash(viewerId, state, error);

  @override
  String toString() =>
      'BaoScreenPipEvent(viewerId: $viewerId, state: ${state.name}'
      '${error != null ? ', error: $error' : ''})';
}

/// Client-side native plugin bridge managing a hardware H.264 decoder bound to
/// a zero-copy Flutter `Texture`.
///
/// Use `BaoScreenViewer()` in production or implement/extend this class in
/// unit tests.
abstract class BaoScreenViewer {
  BaoScreenViewer.base();

  factory BaoScreenViewer({BinaryMessenger? binaryMessenger}) =>
      MethodChannelBaoScreenViewer(binaryMessenger: binaryMessenger);

  /// Native viewer identifier assigned by `createViewer`.
  int? get viewerId;

  /// Flutter texture identifier suitable for `Texture(textureId: textureId!)`.
  int? get textureId;

  bool get isInitialized => viewerId != null && textureId != null;
  bool get isDisposed;

  /// Broadcast stream of Picture-in-Picture lifecycle events for this viewer.
  Stream<BaoScreenPipEvent> get pipEvents => const Stream.empty();

  /// Broadcast stream of decoder recovery requests (`{"type": "needIdr"}`)
  /// emitted when a bounded native decode queue drops frames.
  Stream<void> get needIdrEvents => const Stream.empty();

  /// Allocates a native decoder and Flutter texture. Idempotent if already
  /// initialized.
  Future<ScreenViewerHandle> initialize();

  /// Feeds an encoded Annex-B H.264 frame to the native decoder.
  Future<void> feedFrame(EncodedVideoFrame frame);

  /// Convenience wrapper around [feedFrame] for a decoded [VideoFramePacket].
  Future<void> feedPacket(VideoFramePacket packet) =>
      feedFrame(packet.toEncodedFrame());

  /// Returns whether Picture-in-Picture is supported on the current platform.
  Future<bool> isPipSupported() async => false;

  /// Starts Picture-in-Picture for [viewerId].
  Future<bool> startPip(int viewerId, {bool autoOnBackground = false}) async =>
      false;

  /// Stops Picture-in-Picture for [viewerId].
  Future<void> stopPip(int viewerId) async {}

  /// Configures whether Picture-in-Picture starts automatically when the app
  /// moves to the background.
  Future<void> setPipAutoOnBackground(int viewerId, bool enabled) async {}

  /// Disposes the native decoder and releases its Flutter texture. Idempotent.
  Future<void> dispose();
}

/// Default `MethodChannel` + `BasicMessageChannel(BinaryCodec)` implementation
/// of [BaoScreenViewer].
class MethodChannelBaoScreenViewer extends BaoScreenViewer {
  MethodChannelBaoScreenViewer({BinaryMessenger? binaryMessenger})
    : _binaryMessenger = binaryMessenger,
      _control = MethodChannel(
        BaoScreenChannels.control,
        const StandardMethodCodec(),
        binaryMessenger,
      ),
      _decodeFrame = BasicMessageChannel<ByteData>(
        BaoScreenChannels.decodeFrame,
        const BinaryCodec(),
        binaryMessenger: binaryMessenger,
      ),
      super.base() {
    BaoScreenControlCallbackRouter.register(
      _binaryMessenger,
      _handleControlCallback,
    );
  }

  final BinaryMessenger? _binaryMessenger;
  final MethodChannel _control;
  final BasicMessageChannel<ByteData> _decodeFrame;
  final StreamController<BaoScreenPipEvent> _pipEventsController =
      StreamController<BaoScreenPipEvent>.broadcast();
  final StreamController<void> _needIdrEventsController =
      StreamController<void>.broadcast();

  int? _viewerId;
  int? _textureId;
  bool _disposed = false;

  @override
  int? get viewerId => _viewerId;

  @override
  int? get textureId => _textureId;

  @override
  bool get isDisposed => _disposed;

  @override
  Stream<BaoScreenPipEvent> get pipEvents => _pipEventsController.stream;

  @override
  Stream<void> get needIdrEvents => _needIdrEventsController.stream;

  void _handleControlCallback(MethodCall call) {
    if (_disposed || call.arguments is! Map) return;
    final args = call.arguments as Map<Object?, Object?>;
    if (call.method == 'onPipEvent') {
      if (_pipEventsController.isClosed) return;
      final event = BaoScreenPipEvent.fromMap(args);
      if (event == null) return;
      final currentId = _viewerId;
      if (currentId != null && event.viewerId != currentId) return;
      _pipEventsController.add(event);
      return;
    }
    if (call.method == 'onDecodeEvent' && args['type'] == 'needIdr') {
      if (_needIdrEventsController.isClosed) return;
      final eventViewerId = (args['viewerId'] as num?)?.toInt();
      final currentId = _viewerId;
      if (eventViewerId != null &&
          currentId != null &&
          eventViewerId != currentId) {
        return;
      }
      _needIdrEventsController.add(null);
    }
  }

  @override
  Future<ScreenViewerHandle> initialize() async {
    if (_disposed) {
      throw StateError('BaoScreenViewer has already been disposed');
    }
    final existingViewer = _viewerId;
    final existingTexture = _textureId;
    if (existingViewer != null && existingTexture != null) {
      return ScreenViewerHandle(
        viewerId: existingViewer,
        textureId: existingTexture,
      );
    }

    final result = await _control.invokeMapMethod<Object?, Object?>(
      'createViewer',
    );
    if (result == null) {
      throw StateError('Native createViewer returned null');
    }
    final handle = ScreenViewerHandle.fromMap(result);
    _viewerId = handle.viewerId;
    _textureId = handle.textureId;
    return handle;
  }

  @override
  Future<void> feedFrame(EncodedVideoFrame frame) async {
    final id = _viewerId;
    if (_disposed || id == null) return;
    final payload = ScreenProtocol.encodeNativeDecodeFrame(id, frame);
    await _decodeFrame.send(payload);
  }

  @override
  Future<bool> isPipSupported() async {
    if (_disposed) return false;
    try {
      final result = await _control.invokeMethod<bool>('isPipSupported');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (_isUnimplementedPlatformError(e)) return false;
      rethrow;
    }
  }

  @override
  Future<bool> startPip(int viewerId, {bool autoOnBackground = false}) async {
    if (_disposed) return false;
    try {
      final result = await _control.invokeMethod<bool>('startPip', {
        'viewerId': viewerId,
        'autoOnBackground': autoOnBackground,
      });
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (_isUnimplementedPlatformError(e)) return false;
      rethrow;
    }
  }

  @override
  Future<void> stopPip(int viewerId) async {
    if (_disposed) return;
    try {
      await _control.invokeMethod<void>('stopPip', {'viewerId': viewerId});
    } on MissingPluginException {
      // No-op on platforms without PiP support.
    } on PlatformException catch (e) {
      if (_isUnimplementedPlatformError(e)) return;
      rethrow;
    }
  }

  @override
  Future<void> setPipAutoOnBackground(int viewerId, bool enabled) async {
    if (_disposed) return;
    try {
      await _control.invokeMethod<void>('setPipAutoOnBackground', {
        'viewerId': viewerId,
        'enabled': enabled,
      });
    } on MissingPluginException {
      // No-op on platforms without PiP support.
    } on PlatformException catch (e) {
      if (_isUnimplementedPlatformError(e)) return;
      rethrow;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    BaoScreenControlCallbackRouter.unregister(
      _binaryMessenger,
      _handleControlCallback,
    );
    await _pipEventsController.close();
    await _needIdrEventsController.close();
    final id = _viewerId;
    _viewerId = null;
    _textureId = null;
    if (id != null) {
      try {
        await _control.invokeMethod<void>('disposeViewer', {'viewerId': id});
      } on MissingPluginException {
        // Ignore on unsupported/detached test platforms.
      }
    }
  }

  static bool _isUnimplementedPlatformError(PlatformException e) {
    final code = e.code.toLowerCase();
    return code == 'unimplemented' || code == 'unsupported';
  }
}
