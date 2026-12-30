import 'dart:io';

import '../settings/user_settings.dart';
import 'tinyasr_model_manager.dart';
import 'voice_asr_backend_io.dart';
import 'voice_audio_capture.dart';
import 'voice_input_controller.dart';

bool get isVoiceInputSupported =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

VoiceInputController createDefaultVoiceInputController() =>
    VoiceInputController(
      capture: createPlatformVoiceAudioCapture(),
      models: TinyAsrModelManager(),
      asr: createPlatformAsrBackend(),
      lid: createPlatformLidBackend(),
      languagePreference: _GlobalStorageLanguagePreference(),
    );

class _GlobalStorageLanguagePreference implements VoiceLanguagePreference {
  static const _key = 'voice.tinyasr.lastLang';

  @override
  String? readLastLanguage() =>
      SettingsFiles.instance.storage.get<String>(_key);

  @override
  Future<void> saveLastLanguage(String lang) =>
      SettingsFiles.instance.storage.set(_key, lang);
}
