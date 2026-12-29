import 'voice_input_controller.dart';
import 'voice_runtime_stub.dart'
    if (dart.library.io) 'voice_runtime_io.dart'
    as platform;

/// Shared desktop [VoiceInputController] singleton (null on unsupported/web
/// platforms), created lazily on first voice activation.
abstract final class VoiceRuntime {
  static bool get supported => platform.isVoiceInputSupported;

  static VoiceInputController? _shared;

  /// Lazily creates or returns the shared desktop [VoiceInputController].
  static VoiceInputController? shared() {
    if (!supported) return null;
    return _shared ??= platform.createDefaultVoiceInputController();
  }

  /// Cancels any active capture and disposes the shared controller (e.g. on
  /// app exit).
  static Future<void> disposeShared() async {
    final shared = _shared;
    _shared = null;
    if (shared == null) return;
    await shared.cancel();
    shared.dispose();
  }
}
