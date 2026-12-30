import 'voice_input_controller.dart';

bool get isVoiceInputSupported => false;

VoiceInputController createDefaultVoiceInputController() =>
    throw UnsupportedError('Voice input is only supported on desktop.');
