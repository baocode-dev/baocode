import 'dart:async';

import 'package:flutter/services.dart';

import 'models.dart';
import 'protocol.dart';

/// Shared Flutter platform channel names for `bao_screen`.
abstract final class BaoScreenChannels {
  static const String control = 'dev.baocode.bao_screen/control';
  static const String encodedFrames = 'dev.baocode.bao_screen/encoded_frames';
  static const String decodeFrame = 'dev.baocode.bao_screen/decode_frame';
}

/// Permission category passed to `openPermissionSettings`.
enum ScreenPermissionKind { screen, input }

/// Host-side native plugin bridge (desktop capture, H.264 encoding, input
/// injection, and clipboard access).
///
/// Use `BaoScreenHost()` in production or implement this class in unit tests.
abstract class BaoScreenHost {
  BaoScreenHost.base();

  factory BaoScreenHost({BinaryMessenger? binaryMessenger}) =>
      MethodChannelBaoScreenHost(binaryMessenger: binaryMessenger);

  /// Broadcast stream of Annex-B H.264 frames produced by the native encoder.
  Stream<EncodedVideoFrame> get frames;

  /// Broadcast stream emitting `true` when the local desktop user starts
  /// operating mouse/keyboard (yielding remote input) and `false` once local
  /// input goes idle again. Platforms without native yield monitoring default
  /// to an empty stream.
  Stream<bool> get localInputYielding => const Stream.empty();

  /// Broadcast stream of OS screen/input permission updates pushed by the
  /// native plugin (for example when macOS Accessibility or Screen Recording
  /// changes in System Settings or when the app becomes active). Platforms
  /// without native permission push notifications default to an empty stream.
  Stream<ScreenPermissions> get permissionsChanged => const Stream.empty();

  /// Broadcast stream emitting whenever the local desktop user dismisses an
  /// active privacy screen overlay via the physical escape shortcut (e.g.
  /// `Esc × 3` or `Ctrl+Option+P` / `Ctrl+Alt+P`) or preview click.
  Stream<void> get privacyScreenDismissed => const Stream.empty();

  /// Whether this host platform can display a local full-screen privacy
  /// overlay while excluding it from remote screen capture.
  Future<bool> isPrivacyScreenSupported() async => false;

  /// Shows, updates, or hides the local privacy screen overlay across physical
  /// displays while excluding it from remote screen capture.
  ///
  /// Returns `true` when the privacy screen is active on screen after the call.
  Future<bool> setPrivacyScreen({
    required bool enabled,
    PrivacyScreenConfig config = PrivacyScreenConfig.defaults,
    String? escapeHint,
    bool preview = false,
  }) async => false;

  /// Checks current OS screen capture and input injection permissions.
  Future<ScreenPermissions> checkPermissions();

  /// Prompts the user for OS permissions where supported.
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  });

  /// Opens the platform privacy/settings page for [kind].
  Future<bool> openPermissionSettings(ScreenPermissionKind kind);

  /// Lists available displays on the host machine.
  Future<List<ScreenDisplay>> listDisplays();

  /// Lists supported OS resolution modes for [displayId].
  /// Platforms without resolution switching return an empty list.
  Future<List<ScreenDisplayMode>> listDisplayModes(int displayId) async =>
      const [];

  /// Switches [displayId] to [width]×[height] using the OS display API
  /// (session-only / non-persistent where supported). Returns `true` on success.
  Future<bool> setDisplayResolution({
    required int displayId,
    required int width,
    required int height,
  }) async => false;

  /// Starts native screen capture and H.264 encoding on [displayId].
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  });

  /// Dynamically updates capture/encoder parameters and/or forces an IDR frame.
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  });

  /// Stops native capture and releases encoder resources.
  Future<void> stopCapture();

  /// Injects a raw InputEvent payload (`[kind:u8][...]`) into the host OS.
  Future<bool> injectInput(Uint8List payload);

  /// Convenience helper that encodes [event] via `toNativePayload()` and calls
  /// [injectInput].
  Future<bool> injectInputEvent(ScreenInputEvent event) =>
      injectInput(event.toNativePayload());

  /// Reads plain UTF-8 text from the host system clipboard.
  Future<String?> readClipboard();

  /// Writes plain UTF-8 text to the host system clipboard.
  Future<bool> writeClipboard(String text);

  /// Queries the status of the managed headless virtual display driver.
  /// Platforms without managed virtual display support return
  /// [VirtualDisplayStatus.unsupported].
  Future<VirtualDisplayStatus> getVirtualDisplayStatus() async =>
      VirtualDisplayStatus.unsupported;

  /// Installs the signed virtual display driver from [driverDir] and registers
  /// the local auto-toggle service (triggers a one-time UAC prompt on Windows).
  Future<VirtualDisplayActionResult> installVirtualDisplay({
    required String driverDir,
  }) async => VirtualDisplayActionResult.unsupported;

  /// Uninstalls the managed virtual display driver and auto-toggle service.
  Future<VirtualDisplayActionResult> uninstallVirtualDisplay() async =>
      VirtualDisplayActionResult.unsupported;

  /// Enables or disables the installed virtual display via the local service.
  Future<VirtualDisplayActionResult> setVirtualDisplayEnabled(
    bool enabled,
  ) async => VirtualDisplayActionResult.unsupported;

  /// Releases channel listeners and closes the [frames] stream.
  Future<void> dispose();
}

/// Shared control-channel callback router so multiple [MethodChannelBaoScreenHost]
/// and [MethodChannelBaoScreenViewer] instances on the same [BinaryMessenger]
/// never overwrite each other's `MethodChannel.setMethodCallHandler`.
final class BaoScreenControlCallbackRouter {
  BaoScreenControlCallbackRouter._(BinaryMessenger? binaryMessenger)
    : _channel = MethodChannel(
        BaoScreenChannels.control,
        const StandardMethodCodec(),
        binaryMessenger,
      );

  static final Object _defaultKey = Object();
  static final Map<Object, BaoScreenControlCallbackRouter> _instances = {};

  final MethodChannel _channel;
  final Set<void Function(MethodCall)> _listeners = {};

  static void register(
    BinaryMessenger? binaryMessenger,
    void Function(MethodCall) listener,
  ) {
    final key = binaryMessenger ?? _defaultKey;
    final router = _instances.putIfAbsent(
      key,
      () => BaoScreenControlCallbackRouter._(binaryMessenger),
    );
    final wasEmpty = router._listeners.isEmpty;
    router._listeners.add(listener);
    if (wasEmpty) {
      router._channel.setMethodCallHandler(router._handleMethodCall);
    }
  }

  static void unregister(
    BinaryMessenger? binaryMessenger,
    void Function(MethodCall) listener,
  ) {
    final key = binaryMessenger ?? _defaultKey;
    final router = _instances[key];
    if (router == null) return;
    router._listeners.remove(listener);
    if (router._listeners.isEmpty) {
      router._channel.setMethodCallHandler(null);
      _instances.remove(key);
    }
  }

  Future<Object?> _handleMethodCall(MethodCall call) async {
    for (final listener in List.of(_listeners)) {
      listener(call);
    }
    return null;
  }
}

/// Default `MethodChannel` + `BasicMessageChannel(BinaryCodec)` implementation
/// of [BaoScreenHost].
class MethodChannelBaoScreenHost extends BaoScreenHost {
  MethodChannelBaoScreenHost({BinaryMessenger? binaryMessenger})
    : _binaryMessenger = binaryMessenger,
      _control = MethodChannel(
        BaoScreenChannels.control,
        const StandardMethodCodec(),
        binaryMessenger,
      ),
      _encodedFrames = BasicMessageChannel<ByteData?>(
        BaoScreenChannels.encodedFrames,
        const BinaryCodec(),
        binaryMessenger: binaryMessenger,
      ),
      super.base() {
    _encodedFrames.setMessageHandler(_handleEncodedFrame);
    BaoScreenControlCallbackRouter.register(
      _binaryMessenger,
      _handleControlCallback,
    );
  }

  final BinaryMessenger? _binaryMessenger;
  final MethodChannel _control;
  final BasicMessageChannel<ByteData?> _encodedFrames;
  final StreamController<EncodedVideoFrame> _framesController =
      StreamController<EncodedVideoFrame>.broadcast();
  final StreamController<bool> _localInputYieldController =
      StreamController<bool>.broadcast();
  final StreamController<ScreenPermissions> _permissionsController =
      StreamController<ScreenPermissions>.broadcast();
  final StreamController<void> _privacyScreenDismissedController =
      StreamController<void>.broadcast();
  bool _disposed = false;

  @override
  Stream<EncodedVideoFrame> get frames => _framesController.stream;

  @override
  Stream<bool> get localInputYielding => _localInputYieldController.stream;

  @override
  Stream<ScreenPermissions> get permissionsChanged =>
      _permissionsController.stream;

  @override
  Stream<void> get privacyScreenDismissed =>
      _privacyScreenDismissedController.stream;

  void _handleControlCallback(MethodCall call) {
    if (_disposed) return;
    if (call.method == 'onLocalInputYield' &&
        !_localInputYieldController.isClosed &&
        call.arguments is Map) {
      final active = (call.arguments as Map<Object?, Object?>)['active'];
      if (active is bool) {
        _localInputYieldController.add(active);
      }
    } else if (call.method == 'onPermissionsChanged' &&
        !_permissionsController.isClosed &&
        call.arguments is Map) {
      _permissionsController.add(
        ScreenPermissions.fromMap(call.arguments as Map<Object?, Object?>),
      );
    } else if (call.method == 'onPrivacyScreenDismissed' &&
        !_privacyScreenDismissedController.isClosed) {
      _privacyScreenDismissedController.add(null);
    }
  }

  Future<ByteData?> _handleEncodedFrame(ByteData? message) async {
    if (_disposed || message == null || _framesController.isClosed) {
      return null;
    }
    try {
      final frame = ScreenProtocol.decodeNativeEncodedFrame(message);
      _framesController.add(frame);
    } on FormatException catch (error, stack) {
      _framesController.addError(error, stack);
    }
    return null;
  }

  @override
  Future<ScreenPermissions> checkPermissions() async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'checkPermissions',
      );
      if (result == null) return ScreenPermissions.unsupported;
      return ScreenPermissions.fromMap(result);
    } on MissingPluginException {
      return ScreenPermissions.unsupported;
    }
  }

  @override
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  }) async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'requestPermissions',
        {'screen': screen, 'input': input},
      );
      if (result == null) return ScreenPermissions.unsupported;
      return ScreenPermissions.fromMap(result);
    } on MissingPluginException {
      return ScreenPermissions.unsupported;
    }
  }

  @override
  Future<bool> openPermissionSettings(ScreenPermissionKind kind) async {
    try {
      final result = await _control.invokeMethod<bool>(
        'openPermissionSettings',
        {'kind': kind.name},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<List<ScreenDisplay>> listDisplays() async {
    try {
      final result = await _control.invokeListMethod<Object?>('listDisplays');
      if (result == null) return const [];
      return [
        for (final item in result)
          if (item is Map) ScreenDisplay.fromMap(item),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'startCapture',
        {
          'displayId': displayId,
          'maxWidth': maxWidth,
          'maxHeight': maxHeight,
          'fps': fps,
          'bitrateKbps': bitrateKbps,
        },
      );
      if (result == null) {
        return const ScreenCaptureResult(ok: false, error: 'null_response');
      }
      return ScreenCaptureResult.fromMap(result);
    } on MissingPluginException {
      return const ScreenCaptureResult(ok: false, error: 'unsupported');
    }
  }

  @override
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  }) async {
    try {
      final args = <String, Object?>{
        'displayId': ?displayId,
        'maxWidth': ?maxWidth,
        'maxHeight': ?maxHeight,
        'fps': ?fps,
        'bitrateKbps': ?bitrateKbps,
        'forceIdr': ?forceIdr,
      };
      final result = await _control.invokeMethod<bool>('updateCapture', args);
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> stopCapture() async {
    try {
      await _control.invokeMethod<void>('stopCapture');
    } on MissingPluginException {
      // No-op on platforms without host capture support.
    }
  }

  @override
  Future<bool> injectInput(Uint8List payload) async {
    try {
      final result = await _control.invokeMethod<bool>('injectInput', payload);
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<String?> readClipboard() async {
    try {
      return await _control.invokeMethod<String>('readClipboard');
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool> writeClipboard(String text) async {
    try {
      final result = await _control.invokeMethod<bool>('writeClipboard', {
        'text': text,
      });
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<VirtualDisplayStatus> getVirtualDisplayStatus() async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'getVirtualDisplayStatus',
      );
      if (result == null) return VirtualDisplayStatus.unsupported;
      return VirtualDisplayStatus.fromMap(result);
    } on MissingPluginException {
      return VirtualDisplayStatus.unsupported;
    }
  }

  @override
  Future<VirtualDisplayActionResult> installVirtualDisplay({
    required String driverDir,
  }) async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'installVirtualDisplay',
        {'driverDir': driverDir},
      );
      if (result == null) {
        return const VirtualDisplayActionResult(
          ok: false,
          error: 'null_response',
        );
      }
      return VirtualDisplayActionResult.fromMap(result);
    } on MissingPluginException {
      return VirtualDisplayActionResult.unsupported;
    }
  }

  @override
  Future<VirtualDisplayActionResult> uninstallVirtualDisplay() async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'uninstallVirtualDisplay',
      );
      if (result == null) {
        return const VirtualDisplayActionResult(
          ok: false,
          error: 'null_response',
        );
      }
      return VirtualDisplayActionResult.fromMap(result);
    } on MissingPluginException {
      return VirtualDisplayActionResult.unsupported;
    }
  }

  @override
  Future<VirtualDisplayActionResult> setVirtualDisplayEnabled(
    bool enabled,
  ) async {
    try {
      final result = await _control.invokeMapMethod<Object?, Object?>(
        'setVirtualDisplayEnabled',
        {'enabled': enabled},
      );
      if (result == null) {
        return const VirtualDisplayActionResult(
          ok: false,
          error: 'null_response',
        );
      }
      return VirtualDisplayActionResult.fromMap(result);
    } on MissingPluginException {
      return VirtualDisplayActionResult.unsupported;
    }
  }

  @override
  Future<List<ScreenDisplayMode>> listDisplayModes(int displayId) async {
    try {
      final result = await _control.invokeListMethod<Object?>(
        'listDisplayModes',
        {'displayId': displayId},
      );
      if (result == null) return const [];
      return [
        for (final entry in result)
          if (entry is Map) ScreenDisplayMode.fromMap(entry),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<bool> setDisplayResolution({
    required int displayId,
    required int width,
    required int height,
  }) async {
    try {
      final ok = await _control.invokeMethod<bool>('setDisplayResolution', {
        'displayId': displayId,
        'width': width,
        'height': height,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> isPrivacyScreenSupported() async {
    try {
      final supported = await _control.invokeMethod<bool>(
        'isPrivacyScreenSupported',
      );
      return supported ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> setPrivacyScreen({
    required bool enabled,
    PrivacyScreenConfig config = PrivacyScreenConfig.defaults,
    String? escapeHint,
    bool preview = false,
  }) async {
    try {
      final ok = await _control.invokeMethod<bool>('setPrivacyScreen', {
        'enabled': enabled,
        'mode': config.mode.name,
        'imagePath': ?config.imagePath,
        'htmlPath': ?config.htmlPath,
        'fit': config.fit.name,
        'title': ?config.title,
        'subtitle': ?config.subtitle,
        'escapeHint': ?escapeHint,
        'preview': preview,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _encodedFrames.setMessageHandler(null);
    BaoScreenControlCallbackRouter.unregister(
      _binaryMessenger,
      _handleControlCallback,
    );
    await _framesController.close();
    await _localInputYieldController.close();
    await _permissionsController.close();
    await _privacyScreenDismissedController.close();
  }
}
