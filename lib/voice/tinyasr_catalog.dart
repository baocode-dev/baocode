import 'dart:math' as math;
import 'dart:typed_data';

/// Static catalog matching upstream `dkaraush/tinyasr` (`web/index.html`,
/// commit `8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0`).
///
/// Used for instant offline language display names, variant resolution, and
/// fallback mapping when a manifest has not been fetched yet.
abstract final class TinyAsrCatalog {
  /// Upstream commit SHA matching `packages/bao_asr/rust/vendor/tinyasr`.
  static const String upstreamCommit =
      '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0';

  /// Default CDN endpoint for `latest.json`.
  static const String defaultLatestUrl =
      'https://dl.baocode.dev/models/tinyasr/latest.json';

  /// Default `tinylid` thresholds: `(speechSeconds, minProbability)`.
  /// Mirrors `LID_AT` in `tinyasr/web/index.html`.
  static const List<(double seconds, double minProbability)>
  defaultLidThresholds = [
    (1.0, 0.85),
    (2.0, 0.75),
    (5.0, 0.60),
    (10.0, 0.60),
    (20.0, 0.60),
  ];

  /// Minimum probability to switch on an unsure final verdict (`LID_MOVE`).
  static const double defaultLidMoveThreshold = 0.40;

  /// Minimum probability to switch away from an already confirmed language.
  static const double confirmedSwitchThreshold = 0.80;

  /// Fallback `tinylid` language code → recognizer `.tzf.gz` filename.
  static const Map<String, String> defaultLanguageMap = {
    'en': 'en-ru-uk.tzf.gz',
    'ru': 'en-ru-uk.tzf.gz',
    'uk': 'en-ru-uk.tzf.gz',
    'es': 'en-es-it-pt.tzf.gz',
    'it': 'en-es-it-pt.tzf.gz',
    'pt': 'en-es-it-pt.tzf.gz',
    'uz': 'uz.tzf.gz',
    'fa': 'fa.tzf.gz',
    'km': 'en-km.tzf.gz',
    'ar': 'ar.tzf.gz',
    'id': 'id-ms.tzf.gz',
    'ms': 'id-ms.tzf.gz',
    'fr': 'fr-de.tzf.gz',
    'de': 'fr-de.tzf.gz',
    'zh': 'zh.tzf.gz',
    'tr': 'tr-az.tzf.gz',
    'az': 'tr-az.tzf.gz',
    'hi': 'hi-mr-ur.tzf.gz',
    'mr': 'hi-mr-ur.tzf.gz',
    'ur': 'hi-mr-ur.tzf.gz',
    'pl': 'pl-cs-sk.tzf.gz',
    'cs': 'pl-cs-sk.tzf.gz',
    'sk': 'pl-cs-sk.tzf.gz',
    'bg': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'sr': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'hr': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'bs': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'sl': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'mk': 'bg-sr-hr-bs-sl-mk.tzf.gz',
    'ko': 'ko.tzf.gz',
    'vi': 'vi.tzf.gz',
    'nl': 'nl-sv-no-da-is-af.tzf.gz',
    'sv': 'nl-sv-no-da-is-af.tzf.gz',
    'no': 'nl-sv-no-da-is-af.tzf.gz',
    'nn': 'nl-sv-no-da-is-af.tzf.gz',
    'da': 'nl-sv-no-da-is-af.tzf.gz',
    'is': 'nl-sv-no-da-is-af.tzf.gz',
    'af': 'nl-sv-no-da-is-af.tzf.gz',
    'ja': 'ja.tzf.gz',
    'he': 'he.tzf.gz',
    'kk': 'kk-ky.tzf.gz',
    'ky': 'kk-ky.tzf.gz',
    'th': 'th-lo.tzf.gz',
    'lo': 'th-lo.tzf.gz',
    'my': 'my.tzf.gz',
    'gu': 'gu-bn-pa-si-or-as.tzf.gz',
    'bn': 'gu-bn-pa-si-or-as.tzf.gz',
    'pa': 'gu-bn-pa-si-or-as.tzf.gz',
    'si': 'gu-bn-pa-si-or-as.tzf.gz',
    'or': 'gu-bn-pa-si-or-as.tzf.gz',
    'as': 'gu-bn-pa-si-or-as.tzf.gz',
    'ta': 'ta-te-kn-ml.tzf.gz',
    'te': 'ta-te-kn-ml.tzf.gz',
    'kn': 'ta-te-kn-ml.tzf.gz',
    'ml': 'ta-te-kn-ml.tzf.gz',
    'hu': 'hu-fi-et.tzf.gz',
    'fi': 'hu-fi-et.tzf.gz',
    'et': 'hu-fi-et.tzf.gz',
    'ro': 'ro-sq.tzf.gz',
    'sq': 'ro-sq.tzf.gz',
    'el': 'el.tzf.gz',
    'ka': 'ka-hy.tzf.gz',
    'hy': 'ka-hy.tzf.gz',
    'yue': 'yue.tzf.gz',
    'lt': 'lt-lv.tzf.gz',
    'lv': 'lt-lv.tzf.gz',
    'ku': 'ku.tzf.gz',
    'kmr': 'ku.tzf.gz',
    'ckb': 'ku.tzf.gz',
    'tt': 'tt-ba.tzf.gz',
    'ba': 'tt-ba.tzf.gz',
    'mn': 'mn.tzf.gz',
    'tg': 'tg.tzf.gz',
    'tk': 'tk.tzf.gz',
    'am': 'am.tzf.gz',
    'be': 'be.tzf.gz',
  };

  /// `tinylid` code → specific `.tzf` model language code when they differ.
  static const Map<String, String> defaultCodeAliases = {
    'nn': 'no-Nynorsk',
    'kmr': 'ku-Kurmanji',
    'ckb': 'ku-Sorani',
  };

  /// Native display names of languages (matches `NAMES` in `tinyasr/web/index.html`).
  static const Map<String, String> nativeNames = {
    'en': 'English',
    'ru': 'Русский',
    'uk': 'Українська',
    'es': 'Español',
    'it': 'Italiano',
    'pt': 'Português',
    'uz': 'Oʻzbekcha',
    'fa': 'فارسی',
    'km': 'ខ្មែរ',
    'ar': 'العربية',
    'id': 'Bahasa Indonesia',
    'ms': 'Bahasa Melayu',
    'fr': 'Français',
    'de': 'Deutsch',
    'zh': '中文',
    'tr': 'Türkçe',
    'az': 'Azərbaycan dili',
    'hi': 'हिन्दी',
    'mr': 'मराठी',
    'ur': 'اردو',
    'pl': 'Polski',
    'cs': 'Čeština',
    'sk': 'Slovenčina',
    'bg': 'Български',
    'sr': 'Српски',
    'sr_latn': 'Srpski',
    'hr': 'Hrvatski',
    'bs': 'Bosanski',
    'sl': 'Slovenščina',
    'mk': 'Македонски',
    'ko': '한국어',
    'vi': 'Tiếng Việt',
    'nl': 'Nederlands',
    'sv': 'Svenska',
    'no': 'Norsk',
    'nn': 'Nynorsk',
    'da': 'Dansk',
    'is': 'Íslenska',
    'af': 'Afrikaans',
    'ja': '日本語',
    'he': 'עברית',
    'kk': 'Қазақша',
    'ky': 'Кыргызча',
    'th': 'ไทย',
    'lo': 'ລາວ',
    'my': 'မြန်မာ',
    'gu': 'ગુજરાતી',
    'bn': 'বাংলা',
    'pa': 'ਪੰਜਾਬੀ',
    'si': 'සිංහල',
    'or': 'ଓଡ଼ିଆ',
    'as': 'অসমীয়া',
    'ta': 'தமிழ்',
    'te': 'తెలుగు',
    'kn': 'ಕನ್ನಡ',
    'ml': 'മലയാളം',
    'hu': 'Magyar',
    'fi': 'Suomi',
    'et': 'Eesti',
    'ro': 'Română',
    'sq': 'Shqip',
    'el': 'Ελληνικά',
    'ka': 'ქართული',
    'hy': 'Հայերեն',
    'yue': '廣東話',
    'lt': 'Lietuvių',
    'lv': 'Latviešu',
    'ku': 'Kurdî',
    'kmr': 'Kurmancî',
    'ckb': 'کوردیی ناوەندی',
    'tt': 'Татарча',
    'ba': 'Башҡортса',
    'mn': 'Монгол',
    'tg': 'Тоҷикӣ',
    'tk': 'Türkmençe',
    'am': 'አማርኛ',
    'be': 'Беларуская',
  };

  /// Extracts the lowercase base subtag (`zh-Hans` -> `zh`, `en_US` -> `en`).
  static String baseLanguage(String tag) {
    final trimmed = tag.trim();
    if (trimmed.isEmpty) return 'en';
    final split = trimmed.split(RegExp(r'[-_]'));
    return split.first.toLowerCase();
  }

  /// Resolves the initial auto-detect language from a saved language and/or UI
  /// locale tag (e.g. `zh_CN` -> `zh`, `vi` -> `vi`, unknown -> `en`).
  static String resolveInitialLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
    Map<String, String> languageMap = defaultLanguageMap,
  }) {
    if (savedLanguage != null && savedLanguage.isNotEmpty) {
      final saved = baseLanguage(savedLanguage);
      if (languageMap.containsKey(saved)) return saved;
    }
    if (uiLocaleTag != null && uiLocaleTag.isNotEmpty) {
      final ui = baseLanguage(uiLocaleTag);
      if (languageMap.containsKey(ui)) return ui;
    }
    return languageMap.containsKey('en') ? 'en' : languageMap.keys.first;
  }

  /// Resolves the exact session language code to pass to `tinyasr` given the
  /// model's supported [modelLangs] and optional [codeAliases].
  static String resolveSessionLanguage(
    String detectedLang, {
    required List<String> modelLangs,
    Map<String, String> codeAliases = defaultCodeAliases,
    String? preferredUiLocale,
  }) {
    final normalized = detectedLang.trim();
    final mapped = codeAliases[normalized] ?? normalized;
    if (modelLangs.contains(mapped)) return mapped;

    final wantedBase = baseLanguage(mapped);
    // Prefer Traditional Chinese when UI locale explicitly requests Hant/TW/HK.
    if (wantedBase == 'zh' && preferredUiLocale != null) {
      final lower = preferredUiLocale.toLowerCase();
      if ((lower.contains('hant') ||
              lower.contains('tw') ||
              lower.contains('hk') ||
              lower.contains('mo')) &&
          modelLangs.contains('zh-Hant')) {
        return 'zh-Hant';
      }
    }
    for (final candidate in modelLangs) {
      if (baseLanguage(candidate) == wantedBase) return candidate;
    }
    return modelLangs.isNotEmpty ? modelLangs.first : mapped;
  }

  /// Human-readable native language label for compact status display.
  static String displayName(String langCode) {
    final base = baseLanguage(langCode);
    return nativeNames[langCode] ?? nativeNames[base] ?? langCode;
  }

  /// Energy-based speech-only filter (exact port of `speechOnly` from
  /// `tinyasr/web/index.html`), used as fallback when Silero VAD is unavailable
  /// (e.g. unit tests or VAD-less LID).
  ///
  /// Keeps 30 ms frames louder than `max(noiseFloor + 12 dB, -55 dBFS)` plus
  /// 200 ms padding around them.
  static Float32List extractSpeechByEnergy(Float32List audio) {
    const hop = 480; // 30 ms at 16 kHz
    final nf = audio.length ~/ hop;
    if (nf == 0) return Float32List(0);
    final db = Float32List(nf);
    for (var f = 0; f < nf; f++) {
      var e = 0.0;
      final start = f * hop;
      for (var i = start; i < start + hop; i++) {
        final s = audio[i];
        e += s * s;
      }
      db[f] = 10.0 * math.log(e / hop + 1e-12) / math.ln10;
    }
    final sorted = Float32List.fromList(db)..sort();
    final floor = sorted[(nf * 0.1).floor()];
    final threshold = math.max(floor + 12.0, -55.0);
    final pad = (0.2 / 0.03).round();
    final keep = Uint8List(nf);
    var keptFrames = 0;
    for (var f = 0; f < nf; f++) {
      if (db[f] > threshold) {
        final lo = math.max(0, f - pad);
        final hi = math.min(nf - 1, f + pad);
        for (var g = lo; g <= hi; g++) {
          if (keep[g] == 0) {
            keep[g] = 1;
            keptFrames++;
          }
        }
      }
    }
    final out = Float32List(keptFrames * hop);
    var o = 0;
    for (var f = 0; f < nf; f++) {
      if (keep[f] == 1) {
        out.setRange(o, o + hop, audio, f * hop);
        o += hop;
      }
    }
    return out;
  }
}
