/// The C interface of rust/src/lib.rs, built by hook/build.dart.
///
/// Long-running calls (model loading, inference) intentionally omit `isLeaf`
/// so Dart GC safepoints on other isolates never stall while Rust computes.
@DefaultAsset('package:bao_asr/src/ffi.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class BaoAsrModels extends Opaque {}

final class BaoAsrSession extends Opaque {}

final class BaoAsrLid extends Opaque {}

@Native<Uint32 Function()>(symbol: 'bao_asr_version', isLeaf: true)
external int baoAsrVersion();

@Native<Uint32 Function()>(symbol: 'bao_asr_default_threads', isLeaf: true)
external int baoAsrDefaultThreads();

@Native<Void Function(Pointer<Utf8>)>(
  symbol: 'bao_asr_string_free',
  isLeaf: true,
)
external void baoAsrStringFree(Pointer<Utf8> s);

@Native<
  Pointer<BaoAsrModels> Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Uint32,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_models_load_file')
external Pointer<BaoAsrModels> baoAsrModelsLoadFile(
  Pointer<Utf8> asrPath,
  Pointer<Utf8> vadPath,
  Pointer<Utf8> paraPath,
  int threads,
  Pointer<Utf8> err,
  int errLen,
);

@Native<
  Pointer<BaoAsrModels> Function(
    Pointer<Uint8>,
    Size,
    Pointer<Uint8>,
    Size,
    Pointer<Uint8>,
    Size,
    Uint32,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_models_load_bytes')
external Pointer<BaoAsrModels> baoAsrModelsLoadBytes(
  Pointer<Uint8> asr,
  int asrLen,
  Pointer<Uint8> vad,
  int vadLen,
  Pointer<Uint8> para,
  int paraLen,
  int threads,
  Pointer<Utf8> err,
  int errLen,
);

@Native<Void Function(Pointer<BaoAsrModels>)>(symbol: 'bao_asr_models_free')
external void baoAsrModelsFree(Pointer<BaoAsrModels> models);

@Native<Uint32 Function(Pointer<BaoAsrModels>)>(
  symbol: 'bao_asr_models_chunk_ms',
  isLeaf: true,
)
external int baoAsrModelsChunkMs(Pointer<BaoAsrModels> models);

@Native<Uint32 Function(Pointer<BaoAsrModels>)>(
  symbol: 'bao_asr_models_lang_count',
  isLeaf: true,
)
external int baoAsrModelsLangCount(Pointer<BaoAsrModels> models);

@Native<Pointer<Utf8> Function(Pointer<BaoAsrModels>, Uint32)>(
  symbol: 'bao_asr_models_lang',
  isLeaf: true,
)
external Pointer<Utf8> baoAsrModelsLang(Pointer<BaoAsrModels> models, int i);

@Native<
  Pointer<BaoAsrSession> Function(
    Pointer<BaoAsrModels>,
    Pointer<Utf8>,
    Uint32,
    Int32,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_session_new')
external Pointer<BaoAsrSession> baoAsrSessionNew(
  Pointer<BaoAsrModels> models,
  Pointer<Utf8> lang,
  int beam,
  int lowCpu,
  Pointer<Utf8> err,
  int errLen,
);

@Native<Pointer<Utf8> Function(Pointer<BaoAsrSession>, Pointer<Float>, Size)>(
  symbol: 'bao_asr_session_push',
)
external Pointer<Utf8> baoAsrSessionPush(
  Pointer<BaoAsrSession> session,
  Pointer<Float> pcm,
  int n,
);

@Native<Pointer<Utf8> Function(Pointer<BaoAsrSession>)>(
  symbol: 'bao_asr_session_finish',
)
external Pointer<Utf8> baoAsrSessionFinish(Pointer<BaoAsrSession> session);

@Native<Pointer<Utf8> Function(Pointer<BaoAsrSession>)>(
  symbol: 'bao_asr_session_lang',
  isLeaf: true,
)
external Pointer<Utf8> baoAsrSessionLang(Pointer<BaoAsrSession> session);

@Native<Void Function(Pointer<BaoAsrSession>)>(symbol: 'bao_asr_session_free')
external void baoAsrSessionFree(Pointer<BaoAsrSession> session);

@Native<
  Pointer<Utf8> Function(
    Pointer<BaoAsrModels>,
    Pointer<Utf8>,
    Uint32,
    Pointer<Float>,
    Size,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_transcribe')
external Pointer<Utf8> baoAsrTranscribe(
  Pointer<BaoAsrModels> models,
  Pointer<Utf8> lang,
  int beam,
  Pointer<Float> pcm,
  int n,
  Pointer<Utf8> err,
  int errLen,
);

@Native<
  Pointer<BaoAsrLid> Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Uint32,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_lid_load_file')
external Pointer<BaoAsrLid> baoAsrLidLoadFile(
  Pointer<Utf8> lidPath,
  Pointer<Utf8> vadPath,
  int threads,
  Pointer<Utf8> err,
  int errLen,
);

@Native<
  Pointer<BaoAsrLid> Function(
    Pointer<Uint8>,
    Size,
    Pointer<Uint8>,
    Size,
    Uint32,
    Pointer<Utf8>,
    Size,
  )
>(symbol: 'bao_asr_lid_load_bytes')
external Pointer<BaoAsrLid> baoAsrLidLoadBytes(
  Pointer<Uint8> lidData,
  int lidLen,
  Pointer<Uint8> vadData,
  int vadLen,
  int threads,
  Pointer<Utf8> err,
  int errLen,
);

@Native<Void Function(Pointer<BaoAsrLid>)>(symbol: 'bao_asr_lid_free')
external void baoAsrLidFree(Pointer<BaoAsrLid> lid);

@Native<Uint32 Function(Pointer<BaoAsrLid>)>(
  symbol: 'bao_asr_lid_num_languages',
  isLeaf: true,
)
external int baoAsrLidNumLanguages(Pointer<BaoAsrLid> lid);

@Native<Pointer<Utf8> Function(Pointer<BaoAsrLid>, Uint32)>(
  symbol: 'bao_asr_lid_language',
  isLeaf: true,
)
external Pointer<Utf8> baoAsrLidLanguage(Pointer<BaoAsrLid> lid, int i);

@Native<
  Int64 Function(Pointer<BaoAsrLid>, Pointer<Float>, Size, Pointer<Float>)
>(symbol: 'bao_asr_lid_speech')
external int baoAsrLidSpeech(
  Pointer<BaoAsrLid> lid,
  Pointer<Float> audio,
  int n,
  Pointer<Float> out,
);

@Native<
  Int32 Function(
    Pointer<BaoAsrLid>,
    Pointer<Float>,
    Size,
    Uint32,
    Int32,
    Pointer<Float>,
  )
>(symbol: 'bao_asr_lid_predict')
external int baoAsrLidPredict(
  Pointer<BaoAsrLid> lid,
  Pointer<Float> audio,
  int n,
  int sampleRate,
  int exact,
  Pointer<Float> probsOut,
);

@Native<
  Int32 Function(
    Pointer<BaoAsrLid>,
    Pointer<Float>,
    Size,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Size,
    Pointer<Float>,
  )
>(symbol: 'bao_asr_lid_detect')
external int baoAsrLidDetect(
  Pointer<BaoAsrLid> lid,
  Pointer<Float> audio,
  int n,
  Pointer<Utf8> candidates,
  Pointer<Utf8> langOut,
  int langLen,
  Pointer<Float> pOut,
);
