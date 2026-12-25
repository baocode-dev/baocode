import 'dart:typed_data';

import 'text_encodings.dart';

/// Result of decoding a file's raw bytes into text.
class DecodedFileText {
  const DecodedFileText(
    this.text, {
    required this.encoding,
    this.guessed = false,
  });

  final String text;

  /// Canonical encoding id from [TextEncodings] (e.g. `utf8`, `utf8bom`,
  /// `utf16le`, `gbk`, `shiftjis`, `windows1252`).
  final String encoding;

  /// Whether [encoding] was auto-guessed from non-UTF-8 content rather than
  /// explicitly requested, BOM-marked, or valid UTF-8.
  final bool guessed;
}

/// Returns the canonical BOM encoding id (`utf8bom`, `utf16le`, `utf16be`) if
/// [bytes] start with a supported byte order mark, or null otherwise.
String? detectBomEncoding(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return TextEncodings.utf8BomId;
  }
  if (bytes.length >= 2) {
    // Reject UTF-32 LE BOM (FF FE 00 00): treated as binary, matching VS Code.
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      if (bytes.length >= 4 && bytes[2] == 0x00 && bytes[3] == 0x00) {
        return null;
      }
      return TextEncodings.utf16LeId;
    }
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return TextEncodings.utf16BeId;
    }
  }
  return null;
}

/// Detects BOM-less UTF-16 LE or UTF-16 BE from alternating zero high bytes.
/// Returns `utf16le`, `utf16be`, or null.
String? detectUtf16WithoutBom(List<int> bytes) {
  final len = bytes.length;
  if (len < 4 || (len & 1) != 0) return null;
  final sample = len < 4096 ? len : 4096;
  final pairs = sample >> 1;
  var leAscii = 0;
  var beAscii = 0;
  var leBadControl = 0;
  var beBadControl = 0;
  for (var i = 0; i < pairs; i++) {
    final a = bytes[i * 2];
    final b = bytes[i * 2 + 1];
    final leUnit = a | (b << 8);
    final beUnit = (a << 8) | b;
    if (b == 0 && _isPrintableAsciiOrWhitespace(a)) leAscii++;
    if (a == 0 && _isPrintableAsciiOrWhitespace(b)) beAscii++;
    if (_isBadUtf16Control(leUnit)) leBadControl++;
    if (_isBadUtf16Control(beUnit)) beBadControl++;
  }
  if (leBadControl == 0 && leAscii * 4 >= pairs && beAscii * 20 < pairs) {
    return TextEncodings.utf16LeId;
  }
  if (beBadControl == 0 && beAscii * 4 >= pairs && leAscii * 20 < pairs) {
    return TextEncodings.utf16BeId;
  }
  return null;
}

bool _isPrintableAsciiOrWhitespace(int b) =>
    (b >= 0x20 && b <= 0x7E) || b == 0x09 || b == 0x0A || b == 0x0D;

bool _isBadUtf16Control(int unit) =>
    unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D;

/// Whether [bytes] appear to be binary rather than text in any supported
/// encoding.
///
/// UTF-16 (with or without BOM) is recognized as text, and ANSI escape bytes
/// (0x1B) are allowed as in log files. Non-UTF-8 high bytes (GBK, Shift JIS,
/// Big5, Windows-1252, …) are NOT treated as binary.
bool isBinaryBytes(List<int> bytes) {
  if (bytes.isEmpty) return false;
  if (detectBomEncoding(bytes) != null) return false;
  if (detectUtf16WithoutBom(bytes) != null) return false;
  final sampleLen = bytes.length < 65536 ? bytes.length : 65536;
  var suspiciousControl = 0;
  for (var i = 0; i < sampleLen; i++) {
    final b = bytes[i];
    if (b == 0) return true;
    if (b < 0x07 || (b > 0x0D && b < 0x20 && b != 0x1B)) {
      suspiciousControl++;
    }
  }
  return suspiciousControl * 10 > sampleLen;
}

/// Validates [bytes] as strict UTF-8 and reports whether any non-ASCII byte
/// appeared.
({bool valid, bool hasNonAscii}) checkUtf8(List<int> bytes) {
  var hasNonAscii = false;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b0 = bytes[i];
    if (b0 < 0x80) {
      i++;
      continue;
    }
    hasNonAscii = true;
    if (b0 >= 0xC2 && b0 <= 0xDF) {
      if (i + 1 >= len || (bytes[i + 1] & 0xC0) != 0x80) {
        return (valid: false, hasNonAscii: true);
      }
      i += 2;
    } else if (b0 >= 0xE0 && b0 <= 0xEF) {
      if (i + 2 >= len) return (valid: false, hasNonAscii: true);
      final b1 = bytes[i + 1];
      final b2 = bytes[i + 2];
      if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) {
        return (valid: false, hasNonAscii: true);
      }
      if (b0 == 0xE0 && b1 < 0xA0) return (valid: false, hasNonAscii: true);
      if (b0 == 0xED && b1 >= 0xA0) return (valid: false, hasNonAscii: true);
      i += 3;
    } else if (b0 >= 0xF0 && b0 <= 0xF4) {
      if (i + 3 >= len) return (valid: false, hasNonAscii: true);
      final b1 = bytes[i + 1];
      final b2 = bytes[i + 2];
      final b3 = bytes[i + 3];
      if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) {
        return (valid: false, hasNonAscii: true);
      }
      if (b0 == 0xF0 && b1 < 0x90) return (valid: false, hasNonAscii: true);
      if (b0 == 0xF4 && b1 > 0x8F) return (valid: false, hasNonAscii: true);
      i += 4;
    } else {
      return (valid: false, hasNonAscii: true);
    }
  }
  return (valid: true, hasNonAscii: hasNonAscii);
}

/// Detects the text encoding of [bytes].
///
/// Order of precedence (matching VS Code):
/// 1. BOM (`utf8bom`, `utf16le`, `utf16be`).
/// 2. BOM-less UTF-16 heuristic (`utf16le` / `utf16be`).
/// 3. Strict UTF-8 (if non-ASCII valid UTF-8 is present, returns `utf8`; if
///    pure ASCII, returns [defaultEncoding]).
/// 4. If [autoGuess] is true, statistically guesses among CJK and legacy
///    single-byte encodings (`gbk`, `gb18030`, `cp950`, `shiftjis`, `eucjp`,
///    `euckr`, `windows1251`, `koi8r`, `windows1253`, `windows1255`,
///    `windows1256`, `windows874`, `windows1252`).
/// 5. Falls back to [defaultEncoding].
({String encoding, bool guessed}) detectTextEncoding(
  List<int> bytes, {
  String defaultEncoding = TextEncodings.utf8Id,
  bool autoGuess = true,
}) {
  final fallback = TextEncodings.normalizeId(defaultEncoding);
  final bom = detectBomEncoding(bytes);
  if (bom != null) return (encoding: bom, guessed: false);

  final utf16 = detectUtf16WithoutBom(bytes);
  if (utf16 != null) return (encoding: utf16, guessed: true);

  final utf8Check = checkUtf8(bytes);
  if (utf8Check.valid) {
    if (!utf8Check.hasNonAscii) {
      return (encoding: fallback, guessed: false);
    }
    return (encoding: TextEncodings.utf8Id, guessed: false);
  }

  if (!autoGuess) {
    return (encoding: fallback, guessed: false);
  }

  final guessed = guessNonUtf8Encoding(bytes);
  return (encoding: guessed ?? fallback, guessed: guessed != null);
}

/// Decodes [bytes] using [encoding] if given, or auto-detecting otherwise.
DecodedFileText decodeTextBytes(
  List<int> bytes, {
  String? encoding,
  String defaultEncoding = TextEncodings.utf8Id,
  bool autoGuess = true,
}) {
  if (encoding != null && encoding.isNotEmpty) {
    final canonical = TextEncodings.normalizeId(encoding);
    return DecodedFileText(
      TextEncodings.decode(bytes, canonical),
      encoding: canonical,
    );
  }
  final detected = detectTextEncoding(
    bytes,
    defaultEncoding: defaultEncoding,
    autoGuess: autoGuess,
  );
  return DecodedFileText(
    TextEncodings.decode(bytes, detected.encoding),
    encoding: detected.encoding,
    guessed: detected.guessed,
  );
}

/// Guesses the most likely legacy encoding for non-UTF-8, non-binary [bytes].
String? guessNonUtf8Encoding(List<int> bytes) {
  final sample = bytes.length <= 65536
      ? bytes
      : (bytes is Uint8List
            ? Uint8List.sublistView(bytes, 0, 65536)
            : bytes.sublist(0, 65536));

  // Analyze high-byte run lengths (single isolated high bytes strongly suggest
  // Western European Latin encodings like Windows-1252 rather than CJK).
  var highBytes = 0;
  var runCount = 0;
  var longRuns = 0;
  var curRun = 0;
  for (var i = 0; i < sample.length; i++) {
    if (sample[i] >= 0x80) {
      highBytes++;
      curRun++;
    } else if (curRun > 0) {
      runCount++;
      if (curRun >= 3) longRuns++;
      curRun = 0;
    }
  }
  if (curRun > 0) {
    runCount++;
    if (curRun >= 3) longRuns++;
  }
  if (highBytes == 0) return null;

  // Score multi-byte East Asian candidates.
  final gb = _scoreGb(sample);
  final big5 = _scoreBig5(sample);
  final sjis = _scoreShiftJis(sample);
  final eucjp = _scoreEucJp(sample);
  final euckr = _scoreEucKr(sample);

  final candidates = <({String id, double score, int valid, int invalid})>[
    (
      id: gb.fourByte > 0 ? 'gb18030' : 'gbk',
      score: gb.score,
      valid: gb.valid,
      invalid: gb.invalid,
    ),
    (id: 'cp950', score: big5.score, valid: big5.valid, invalid: big5.invalid),
    (
      id: 'shiftjis',
      score: sjis.score,
      valid: sjis.valid,
      invalid: sjis.invalid,
    ),
    (
      id: 'eucjp',
      score: eucjp.score,
      valid: eucjp.valid,
      invalid: eucjp.invalid,
    ),
    (
      id: 'euckr',
      score: euckr.score,
      valid: euckr.valid,
      invalid: euckr.invalid,
    ),
  ];

  candidates.sort((a, b) => b.score.compareTo(a.score));
  final bestCjk = candidates.first;
  final cjkPerChar = bestCjk.valid > 0 ? bestCjk.score / bestCjk.valid : 0.0;
  final strongCjk =
      bestCjk.valid > 0 && bestCjk.invalid == 0 && cjkPerChar >= 2.8;

  // If a multi-byte CJK encoding decoded cleanly with strong common-character,
  // kana, or hangul confidence, prefer it immediately (single-byte scripts
  // almost always produce odd-length runs or low-frequency CJK pairs).
  if (strongCjk) {
    return bestCjk.id;
  }

  // Otherwise check single-byte scripts (Cyrillic, Greek, Hebrew, Arabic,
  // Thai) when high-byte runs are word-like (not isolated accented Latin).
  final avgRun = runCount > 0 ? highBytes / runCount : 0.0;
  if (longRuns > 0 && avgRun >= 2.2) {
    final singleScript = _guessNonLatinSingleByte(sample, highBytes);
    if (singleScript != null &&
        (bestCjk.invalid > 0 || singleScript.score > bestCjk.score)) {
      return singleScript.id;
    }
  }

  // Accept the top CJK candidate when it decoded cleanly with a positive score.
  if (bestCjk.valid > 0 &&
      bestCjk.score > 0 &&
      bestCjk.invalid * 20 <= bestCjk.valid) {
    return bestCjk.id;
  }

  // Fallback for single-byte scripts even on shorter texts, else Windows-1252.
  final singleScript = _guessNonLatinSingleByte(sample, highBytes);
  if (singleScript != null && avgRun >= 2.0) {
    return singleScript.id;
  }
  return 'windows1252';
}

// --- Multi-byte CJK scorers --------------------------------------------------

({double score, int valid, int invalid, int fourByte}) _scoreGb(
  List<int> bytes,
) {
  final table = TextEncodings.gb18030TwoByteTable;
  var score = 0.0;
  var valid = 0;
  var invalid = 0;
  var fourByte = 0;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      i++;
      continue;
    }
    if (b1 == 0x80) {
      score += 0.5;
      valid++;
      i++;
      continue;
    }
    if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
      final b2 = bytes[i + 1];
      if ((b2 >= 0x40 && b2 <= 0x7E) || (b2 >= 0x80 && b2 <= 0xFE)) {
        final offset = b2 < 0x7F ? b2 - 0x40 : b2 - 0x41;
        final cp = table[(b1 - 0x81) * 190 + offset];
        if (cp != 0) {
          valid++;
          if (_commonSimplifiedChars.contains(cp)) {
            score += 7.0;
          } else if (b1 >= 0xB0 && b1 <= 0xD7 && b2 >= 0xA1 && b2 <= 0xFE) {
            // GB2312 Level 1 (3,755 most common Simplified Chinese chars).
            score += 3.5;
          } else if (b1 >= 0xA1 && b1 <= 0xA9 && b2 >= 0xA1 && b2 <= 0xFE) {
            // GB2312 punctuation / full-width symbols.
            score += 2.5;
          } else if (cp >= 0x4E00 && cp <= 0x9FFF) {
            score += 1.2;
          } else {
            score += 0.3;
          }
          i += 2;
          continue;
        }
      } else if (b2 >= 0x30 &&
          b2 <= 0x39 &&
          i + 3 < len &&
          bytes[i + 2] >= 0x81 &&
          bytes[i + 2] <= 0xFE &&
          bytes[i + 3] >= 0x30 &&
          bytes[i + 3] <= 0x39) {
        valid++;
        fourByte++;
        score += 5.0;
        i += 4;
        continue;
      }
    }
    invalid++;
    score -= 12.0;
    i++;
  }
  return (score: score, valid: valid, invalid: invalid, fourByte: fourByte);
}

({double score, int valid, int invalid}) _scoreBig5(List<int> bytes) {
  final table = TextEncodings.big5Table;
  var score = 0.0;
  var valid = 0;
  var invalid = 0;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      i++;
      continue;
    }
    if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
      final b2 = bytes[i + 1];
      final offset = b2 >= 0x40 && b2 <= 0x7E
          ? b2 - 0x40
          : b2 >= 0xA1 && b2 <= 0xFE
          ? 63 + (b2 - 0xA1)
          : -1;
      if (offset >= 0) {
        final cp = table[(b1 - 0x81) * 157 + offset];
        if (cp != 0) {
          valid++;
          if (_commonTraditionalChars.contains(cp)) {
            score += 7.0;
          } else if (b1 >= 0xA4 && b1 <= 0xC6) {
            // Big5 Level 1 common Traditional Chinese.
            score += 3.0;
          } else if (b1 >= 0xA1 && b1 <= 0xA3 && b2 >= 0x40 && b2 <= 0x7E) {
            // Big5 punctuation.
            score += 2.5;
          } else if (cp >= 0x4E00 && cp <= 0x9FFF) {
            score += 1.0;
          } else {
            score += 0.2;
          }
          i += 2;
          continue;
        }
      }
    }
    invalid++;
    score -= 12.0;
    i++;
  }
  return (score: score, valid: valid, invalid: invalid);
}

({double score, int valid, int invalid}) _scoreShiftJis(List<int> bytes) {
  final table = TextEncodings.shiftJisTable;
  var score = 0.0;
  var valid = 0;
  var invalid = 0;
  var kanaCount = 0;
  var doubleByteCount = 0;
  var halfWidthCount = 0;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      i++;
      continue;
    }
    if (b1 >= 0xA1 && b1 <= 0xDF) {
      // Half-width katakana: low weight on its own so Western single-byte
      // bytes in 0xA1..0xDF (e.g. ©, °, ß) do not false-trigger Shift JIS.
      valid++;
      halfWidthCount++;
      score += 0.2;
      i++;
      continue;
    }
    final leadIdx = b1 >= 0x81 && b1 <= 0x9F
        ? b1 - 0x81
        : b1 >= 0xE0 && b1 <= 0xFC
        ? 31 + (b1 - 0xE0)
        : -1;
    if (leadIdx >= 0 && i + 1 < len) {
      final b2 = bytes[i + 1];
      if ((b2 >= 0x40 && b2 <= 0x7E) || (b2 >= 0x80 && b2 <= 0xFC)) {
        final offset = b2 < 0x7F ? b2 - 0x40 : b2 - 0x41;
        final cp = table[leadIdx * 188 + offset];
        if (cp != 0) {
          valid++;
          doubleByteCount++;
          if ((cp >= 0x3041 && cp <= 0x3096) ||
              (cp >= 0x30A1 && cp <= 0x30FA) ||
              cp == 0x30FC) {
            kanaCount++;
            score += 10.0;
          } else if (cp == 0x3001 ||
              cp == 0x3002 ||
              cp == 0x300C ||
              cp == 0x300D) {
            score += 4.0;
          } else if (cp >= 0x4E00 && cp <= 0x9FFF) {
            score += 2.0;
          } else {
            score += 0.5;
          }
          i += 2;
          continue;
        }
      }
    }
    invalid++;
    score -= 12.0;
    i++;
  }
  // Pure half-width bytes with no kana/double-byte Japanese are likely Latin.
  if (doubleByteCount == 0 && halfWidthCount > 0 && kanaCount == 0) {
    score = -1.0;
  }
  return (score: score, valid: valid, invalid: invalid);
}

({double score, int valid, int invalid}) _scoreEucJp(List<int> bytes) {
  final jis0208 = TextEncodings.eucJp0208Table;
  var score = 0.0;
  var valid = 0;
  var invalid = 0;
  var kanaCount = 0;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      i++;
      continue;
    }
    if (b1 == 0x8E &&
        i + 1 < len &&
        bytes[i + 1] >= 0xA1 &&
        bytes[i + 1] <= 0xDF) {
      valid++;
      kanaCount++;
      score += 4.0;
      i += 2;
      continue;
    }
    if (b1 == 0x8F &&
        i + 2 < len &&
        bytes[i + 1] >= 0xA1 &&
        bytes[i + 1] <= 0xFE &&
        bytes[i + 2] >= 0xA1 &&
        bytes[i + 2] <= 0xFE) {
      valid++;
      score += 2.0;
      i += 3;
      continue;
    }
    if (b1 >= 0xA1 && b1 <= 0xFE && i + 1 < len) {
      final b2 = bytes[i + 1];
      if (b2 >= 0xA1 && b2 <= 0xFE) {
        final cp = jis0208[(b1 - 0xA1) * 94 + (b2 - 0xA1)];
        if (cp != 0) {
          valid++;
          if ((cp >= 0x3041 && cp <= 0x3096) ||
              (cp >= 0x30A1 && cp <= 0x30FA) ||
              cp == 0x30FC) {
            kanaCount++;
            score += 10.0;
          } else if (cp == 0x3001 ||
              cp == 0x3002 ||
              cp == 0x300C ||
              cp == 0x300D) {
            score += 3.0;
          } else if (cp >= 0x4E00 && cp <= 0x9FFF) {
            score += 1.5;
          } else {
            score += 0.3;
          }
          i += 2;
          continue;
        }
      }
    }
    invalid++;
    score -= 12.0;
    i++;
  }
  // EUC-JP and GBK overlap heavily in 0xA1..0xFE; without Hiragana/Katakana,
  // slightly discount EUC-JP so pure Chinese text prefers GBK.
  if (kanaCount == 0 && score > 0) score *= 0.6;
  return (score: score, valid: valid, invalid: invalid);
}

({double score, int valid, int invalid}) _scoreEucKr(List<int> bytes) {
  final table = TextEncodings.eucKrTable;
  var score = 0.0;
  var valid = 0;
  var invalid = 0;
  var hangulCount = 0;
  final len = bytes.length;
  var i = 0;
  while (i < len) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      i++;
      continue;
    }
    if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
      final b2 = bytes[i + 1];
      final offset = b2 >= 0x41 && b2 <= 0x5A
          ? b2 - 0x41
          : b2 >= 0x61 && b2 <= 0x7A
          ? 26 + (b2 - 0x61)
          : b2 >= 0x81 && b2 <= 0xFE
          ? 52 + (b2 - 0x81)
          : -1;
      if (offset >= 0) {
        final cp = table[(b1 - 0x81) * 178 + offset];
        if (cp != 0) {
          valid++;
          if (cp >= 0xAC00 && cp <= 0xD7A3) {
            hangulCount++;
            // Only high-frequency Korean syllables score strongly; random GBK
            // bytes in 0xB0..0xC8 x 0xA1..0xFE map to rare Hangul syllables
            // and must not outscore Simplified Chinese.
            if (_commonHangulSyllables.contains(cp)) {
              score += 8.0;
            } else {
              score += 0.6;
            }
          } else if (cp >= 0x4E00 && cp <= 0x9FFF) {
            score += 0.6;
          } else {
            score += 0.2;
          }
          i += 2;
          continue;
        }
      }
    }
    invalid++;
    score -= 12.0;
    i++;
  }
  if (hangulCount == 0 && score > 0) score *= 0.5;
  return (score: score, valid: valid, invalid: invalid);
}

// --- Single-byte non-Latin script scorer -------------------------------------

({String id, double score})? _guessNonLatinSingleByte(
  List<int> bytes,
  int highBytes,
) {
  if (highBytes < 4) return null;
  var win1251Lower = 0;
  var win1251Upper = 0;
  var win1251Common = 0;
  var koi8rLower = 0;
  var koi8rUpper = 0;
  var koi8rCommon = 0;
  var greek = 0;
  var hebrew = 0;
  var arabic = 0;
  var thai = 0;

  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    if (b < 0x80) continue;

    // Windows-1251 Cyrillic: uppercase 0xC0..0xDF, lowercase 0xE0..0xFF.
    if (b >= 0xE0 && b <= 0xFF) {
      win1251Lower++;
      // Frequent Russian lowercase: а(E0) е(E5) и(E8) н(ED) о(EE) р(F0) с(F1) т(F2) в(E2) л(EB)
      if (b == 0xE0 ||
          b == 0xE5 ||
          b == 0xE8 ||
          b == 0xED ||
          b == 0xEE ||
          b == 0xF0 ||
          b == 0xF1 ||
          b == 0xF2 ||
          b == 0xE2 ||
          b == 0xEB) {
        win1251Common++;
      }
    } else if (b >= 0xC0 && b <= 0xDF) {
      win1251Upper++;
    }

    // KOI8-R Cyrillic: lowercase 0xC0..0xDF, uppercase 0xE0..0xFF.
    if (b >= 0xC0 && b <= 0xDF) {
      koi8rLower++;
      // Frequent Russian lowercase in KOI8-R: а(C1) е(C5) и(C9) н(CE) о(CF) р(D2) с(D3) т(D4) в(D7) л(CC)
      if (b == 0xC1 ||
          b == 0xC5 ||
          b == 0xC9 ||
          b == 0xCE ||
          b == 0xCF ||
          b == 0xD2 ||
          b == 0xD3 ||
          b == 0xD4 ||
          b == 0xD7 ||
          b == 0xCC) {
        koi8rCommon++;
      }
    } else if (b >= 0xE0 && b <= 0xFF) {
      koi8rUpper++;
    }

    // Windows-1253 Greek: 0xC1..0xD9 (upper), 0xE1..0xF9 (lower).
    if ((b >= 0xC1 && b <= 0xD9 && b != 0xD2) || (b >= 0xE1 && b <= 0xF9)) {
      greek++;
    }
    // Windows-1255 Hebrew: 0xE0..0xFA.
    if (b >= 0xE0 && b <= 0xFA) hebrew++;
    // Windows-1256 Arabic: 0xC1..0xDA, 0xE1..0xED.
    if ((b >= 0xC1 && b <= 0xDA) || (b >= 0xE1 && b <= 0xED)) arabic++;
    // Windows-874 Thai: 0xA1..0xDA, 0xDF..0xFB.
    if ((b >= 0xA1 && b <= 0xDA) || (b >= 0xDF && b <= 0xFB)) thai++;
  }

  final cyr1251Total = win1251Lower + win1251Upper;
  final koiTotal = koi8rLower + koi8rUpper;
  if (cyr1251Total * 10 >= highBytes * 8) {
    // Distinguish Windows-1251 vs KOI8-R by lowercase/frequent Russian letters.
    final winScore = win1251Lower * 2.0 + win1251Common * 3.0;
    final koiScore = koi8rLower * 2.0 + koi8rCommon * 3.0;
    if (koiScore > winScore * 1.15 && koiTotal * 10 >= highBytes * 8) {
      return (id: 'koi8r', score: koiScore);
    }
    if (win1251Lower >= win1251Upper) {
      return (id: 'windows1251', score: winScore);
    }
  }
  if (thai * 10 >= highBytes * 8 && bytes.any((b) => b >= 0xA1 && b <= 0xBF)) {
    return (id: 'windows874', score: thai * 3.0);
  }
  // Hebrew / Greek / Arabic overlap 0xC0..0xFF with Cyrillic, so only trigger
  // when Cyrillic common-letter ratio was low.
  if (hebrew * 10 >= highBytes * 9 && win1251Common * 3 < highBytes) {
    return (id: 'windows1255', score: hebrew * 2.5);
  }
  if (arabic * 10 >= highBytes * 8 && win1251Lower < win1251Upper) {
    return (id: 'windows1256', score: arabic * 2.5);
  }
  if (greek * 10 >= highBytes * 9 && win1251Common * 3 < highBytes) {
    return (id: 'windows1253', score: greek * 2.5);
  }
  return null;
}

/// High-frequency Simplified Chinese characters (including programming/game
/// terms) to decisively distinguish GBK/GB18030 from Big5/EUC-JP.
final Set<int> _commonSimplifiedChars = {
  ...'的了一是在不有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经十三之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题党程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严配置初始函数变量模块数据地图玩家物品任务技能属性怪物角色日志错误成功失败参数列表对象文件目录路径服务客户登录密码账号金币经验等级攻击防御生命魔法伤害效果全局缓存加载'
      .runes,
};

/// High-frequency Traditional Chinese characters (especially distinct forms)
/// to decisively distinguish Big5 from GBK/Shift JIS.
final Set<int> _commonTraditionalChars = {
  ...'這為個國時來們於對會發動過說產種面後學經進著電裡現實兩體機當從業開還與關重新線數點問無結解條變設管長頭邊級圖統接組見別運區強決戰回則處隊給門即保治造規熱領海東導器壓世增爭濟階思術極交聯認權收證改清採轉單風切白教速帶場車例務具萬每達議聲報鬥類離華確張馬節話整況溫傳許廣記需段研界拉律究觀織裝影算持音書複容兒須際商驗連斷深難近礦週委素技備辦列響約史勞團歷克除構稱準號族維劃選標寫候親快效查型按養易置層始卻專狀廠識適屬圓滿縣參紅細引聽該鐵價嚴設置檔案目錄錯誤參數物件變數模組伺服器用戶端登入帳號密碼經驗等級攻擊防禦傷害載入快取繁體中文台灣香港'
      .runes,
};

/// Top ~350 most frequent Korean Hangul syllables (accounting for >85% of real
/// Korean text, including programming/UI terms) so EUC-KR cleanly wins on
/// Korean without false-triggering on GBK bytes overlapping 0xB0..0xC8.
final Set<int> _commonHangulSyllables = {
  ...'이다는에가의을하고로를서기지도한아사어그나수정인대시리만과요우라주해부저스은무전내일동상연중여모원세미신구제방성소조공위계용유영안발간결문개비명등장학분화되물할본국선통알업관현남바마법경처역차생예민초당음산오노력합재체거작호출입며께때즉보되면않없있것수등들및또는위해대한통해따라가지않고때문경우사용가능필요설정파일코드문자열인코딩테스트안녕하세한국어주석함수변수객체배열값오류성공실패결과입력출력저장열기닫기편집검색변경확인취소선택목록항목속성메서드클래스모듈서버클라이언트데이터베이스연결요청응답상태정보메시지로그디버그빌드실행완료시작종료생성삭제추가수정복사이동이름경로폴더프로젝트작업공간터미널브랜치커밋푸시풀병합충돌해결지원버전업데이트설치제거활성비활성자동수동기본사용자시스템환경옵션'
      .runes,
};
