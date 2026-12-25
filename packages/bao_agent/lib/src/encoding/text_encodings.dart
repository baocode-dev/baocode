import 'dart:convert';
import 'dart:typed_data';

import 'encoding_tables.g.dart';

/// Metadata for a supported text encoding, aligned with VS Code's
/// `SUPPORTED_ENCODINGS` (`src/vs/workbench/services/textfile/common/encoding.ts`).
class TextEncodingInfo {
  const TextEncodingInfo({
    required this.id,
    required this.labelLong,
    required this.labelShort,
    required this.order,
    this.encodeOnly = false,
    this.aliases = const [],
  });

  /// Canonical encoding id used in `files.encoding` (e.g. `utf8`, `gbk`).
  final String id;

  /// Full label shown in encoding pickers (e.g. `Simplified Chinese (GBK)`).
  final String labelLong;

  /// Short label shown in the status bar (e.g. `GBK`, `UTF-8 with BOM`).
  final String labelShort;

  /// Display order in pickers (matching VS Code's order).
  final int order;

  /// True for encodings distinguished only on save / via BOM (e.g. `utf8bom`).
  final bool encodeOnly;

  /// Accepted lowercase/normalized aliases (e.g. `utf-8`, `cp936`, `big5`).
  final List<String> aliases;
}

/// Registry, encoder, and decoder for all 48 VS Code text encodings.
abstract final class TextEncodings {
  static const utf8Id = 'utf8';
  static const utf8BomId = 'utf8bom';
  static const utf16LeId = 'utf16le';
  static const utf16BeId = 'utf16be';

  /// All 48 supported encodings in VS Code's display order.
  static const List<TextEncodingInfo> all = [
    TextEncodingInfo(
      id: 'utf8',
      labelLong: 'UTF-8',
      labelShort: 'UTF-8',
      order: 1,
      aliases: ['utf-8', 'utf_8', 'unicode'],
    ),
    TextEncodingInfo(
      id: 'utf8bom',
      labelLong: 'UTF-8 with BOM',
      labelShort: 'UTF-8 with BOM',
      order: 2,
      encodeOnly: true,
      aliases: ['utf-8-bom', 'utf8-bom', 'utf-8-sig'],
    ),
    TextEncodingInfo(
      id: 'utf16le',
      labelLong: 'UTF-16 LE',
      labelShort: 'UTF-16 LE',
      order: 3,
      aliases: ['utf-16le', 'utf-16-le', 'ucs2', 'ucs-2'],
    ),
    TextEncodingInfo(
      id: 'utf16be',
      labelLong: 'UTF-16 BE',
      labelShort: 'UTF-16 BE',
      order: 4,
      aliases: ['utf-16be', 'utf-16-be'],
    ),
    TextEncodingInfo(
      id: 'windows1252',
      labelLong: 'Western (Windows 1252)',
      labelShort: 'Windows 1252',
      order: 5,
      aliases: ['cp1252', 'windows-1252', 'win1252', 'ansi'],
    ),
    TextEncodingInfo(
      id: 'iso88591',
      labelLong: 'Western (ISO 8859-1)',
      labelShort: 'ISO 8859-1',
      order: 6,
      aliases: ['iso-8859-1', 'latin1', 'latin-1'],
    ),
    TextEncodingInfo(
      id: 'iso88593',
      labelLong: 'Western (ISO 8859-3)',
      labelShort: 'ISO 8859-3',
      order: 7,
      aliases: ['iso-8859-3', 'latin3'],
    ),
    TextEncodingInfo(
      id: 'iso885915',
      labelLong: 'Western (ISO 8859-15)',
      labelShort: 'ISO 8859-15',
      order: 8,
      aliases: ['iso-8859-15', 'latin9'],
    ),
    TextEncodingInfo(
      id: 'macroman',
      labelLong: 'Western (Mac Roman)',
      labelShort: 'Mac Roman',
      order: 9,
      aliases: ['mac-roman', 'macintosh'],
    ),
    TextEncodingInfo(
      id: 'cp437',
      labelLong: 'DOS (CP 437)',
      labelShort: 'CP 437',
      order: 10,
      aliases: ['ibm437', 'cp-437'],
    ),
    TextEncodingInfo(
      id: 'windows1256',
      labelLong: 'Arabic (Windows 1256)',
      labelShort: 'Windows 1256',
      order: 11,
      aliases: ['cp1256', 'windows-1256'],
    ),
    TextEncodingInfo(
      id: 'iso88596',
      labelLong: 'Arabic (ISO 8859-6)',
      labelShort: 'ISO 8859-6',
      order: 12,
      aliases: ['iso-8859-6'],
    ),
    TextEncodingInfo(
      id: 'windows1257',
      labelLong: 'Baltic (Windows 1257)',
      labelShort: 'Windows 1257',
      order: 13,
      aliases: ['cp1257', 'windows-1257'],
    ),
    TextEncodingInfo(
      id: 'iso88594',
      labelLong: 'Baltic (ISO 8859-4)',
      labelShort: 'ISO 8859-4',
      order: 14,
      aliases: ['iso-8859-4', 'latin4'],
    ),
    TextEncodingInfo(
      id: 'iso885914',
      labelLong: 'Celtic (ISO 8859-14)',
      labelShort: 'ISO 8859-14',
      order: 15,
      aliases: ['iso-8859-14', 'latin8'],
    ),
    TextEncodingInfo(
      id: 'windows1250',
      labelLong: 'Central European (Windows 1250)',
      labelShort: 'Windows 1250',
      order: 16,
      aliases: ['cp1250', 'windows-1250'],
    ),
    TextEncodingInfo(
      id: 'iso88592',
      labelLong: 'Central European (ISO 8859-2)',
      labelShort: 'ISO 8859-2',
      order: 17,
      aliases: ['iso-8859-2', 'latin2'],
    ),
    TextEncodingInfo(
      id: 'cp852',
      labelLong: 'Central European (CP 852)',
      labelShort: 'CP 852',
      order: 18,
      aliases: ['ibm852', 'cp-852'],
    ),
    TextEncodingInfo(
      id: 'windows1251',
      labelLong: 'Cyrillic (Windows 1251)',
      labelShort: 'Windows 1251',
      order: 19,
      aliases: ['cp1251', 'windows-1251'],
    ),
    TextEncodingInfo(
      id: 'cp866',
      labelLong: 'Cyrillic (CP 866)',
      labelShort: 'CP 866',
      order: 20,
      aliases: ['ibm866', 'cp-866'],
    ),
    TextEncodingInfo(
      id: 'cp1125',
      labelLong: 'Cyrillic (CP 1125)',
      labelShort: 'CP 1125',
      order: 21,
      aliases: ['ibm1125', 'cp-1125'],
    ),
    TextEncodingInfo(
      id: 'iso88595',
      labelLong: 'Cyrillic (ISO 8859-5)',
      labelShort: 'ISO 8859-5',
      order: 22,
      aliases: ['iso-8859-5'],
    ),
    TextEncodingInfo(
      id: 'koi8r',
      labelLong: 'Cyrillic (KOI8-R)',
      labelShort: 'KOI8-R',
      order: 23,
      aliases: ['koi8-r', 'koi8_r'],
    ),
    TextEncodingInfo(
      id: 'koi8u',
      labelLong: 'Cyrillic (KOI8-U)',
      labelShort: 'KOI8-U',
      order: 24,
      aliases: ['koi8-u', 'koi8_u'],
    ),
    TextEncodingInfo(
      id: 'iso885913',
      labelLong: 'Estonian (ISO 8859-13)',
      labelShort: 'ISO 8859-13',
      order: 25,
      aliases: ['iso-8859-13', 'latin7'],
    ),
    TextEncodingInfo(
      id: 'windows1253',
      labelLong: 'Greek (Windows 1253)',
      labelShort: 'Windows 1253',
      order: 26,
      aliases: ['cp1253', 'windows-1253'],
    ),
    TextEncodingInfo(
      id: 'iso88597',
      labelLong: 'Greek (ISO 8859-7)',
      labelShort: 'ISO 8859-7',
      order: 27,
      aliases: ['iso-8859-7'],
    ),
    TextEncodingInfo(
      id: 'windows1255',
      labelLong: 'Hebrew (Windows 1255)',
      labelShort: 'Windows 1255',
      order: 28,
      aliases: ['cp1255', 'windows-1255'],
    ),
    TextEncodingInfo(
      id: 'iso88598',
      labelLong: 'Hebrew (ISO 8859-8)',
      labelShort: 'ISO 8859-8',
      order: 29,
      aliases: ['iso-8859-8'],
    ),
    TextEncodingInfo(
      id: 'iso885910',
      labelLong: 'Nordic (ISO 8859-10)',
      labelShort: 'ISO 8859-10',
      order: 30,
      aliases: ['iso-8859-10', 'latin6'],
    ),
    TextEncodingInfo(
      id: 'iso885916',
      labelLong: 'Romanian (ISO 8859-16)',
      labelShort: 'ISO 8859-16',
      order: 31,
      aliases: ['iso-8859-16', 'latin10'],
    ),
    TextEncodingInfo(
      id: 'windows1254',
      labelLong: 'Turkish (Windows 1254)',
      labelShort: 'Windows 1254',
      order: 32,
      aliases: ['cp1254', 'windows-1254'],
    ),
    TextEncodingInfo(
      id: 'iso88599',
      labelLong: 'Turkish (ISO 8859-9)',
      labelShort: 'ISO 8859-9',
      order: 33,
      aliases: ['iso-8859-9', 'latin5'],
    ),
    TextEncodingInfo(
      id: 'windows1258',
      labelLong: 'Vietnamese (Windows 1258)',
      labelShort: 'Windows 1258',
      order: 34,
      aliases: ['cp1258', 'windows-1258'],
    ),
    TextEncodingInfo(
      id: 'gbk',
      labelLong: 'Simplified Chinese (GBK)',
      labelShort: 'GBK',
      order: 35,
      aliases: ['cp936', 'ms936', 'x-gbk'],
    ),
    TextEncodingInfo(
      id: 'gb18030',
      labelLong: 'Simplified Chinese (GB18030)',
      labelShort: 'GB18030',
      order: 36,
      aliases: ['gb-18030'],
    ),
    TextEncodingInfo(
      id: 'cp950',
      labelLong: 'Traditional Chinese (Big5)',
      labelShort: 'Big5',
      order: 37,
      aliases: ['big5', 'big-5', 'ms950', 'cp-950'],
    ),
    TextEncodingInfo(
      id: 'big5hkscs',
      labelLong: 'Traditional Chinese (Big5-HKSCS)',
      labelShort: 'Big5-HKSCS',
      order: 38,
      aliases: ['big5-hkscs', 'big5_hkscs', 'hkscs'],
    ),
    TextEncodingInfo(
      id: 'shiftjis',
      labelLong: 'Japanese (Shift JIS)',
      labelShort: 'Shift JIS',
      order: 39,
      aliases: [
        'shift-jis',
        'shift_jis',
        'sjis',
        'cp932',
        'ms932',
        'windows-31j',
      ],
    ),
    TextEncodingInfo(
      id: 'eucjp',
      labelLong: 'Japanese (EUC-JP)',
      labelShort: 'EUC-JP',
      order: 40,
      aliases: ['euc-jp', 'euc_jp'],
    ),
    TextEncodingInfo(
      id: 'euckr',
      labelLong: 'Korean (EUC-KR)',
      labelShort: 'EUC-KR',
      order: 41,
      aliases: ['euc-kr', 'euc_kr', 'cp949', 'ms949', 'uhc', 'ks_c_5601-1987'],
    ),
    TextEncodingInfo(
      id: 'windows874',
      labelLong: 'Thai (Windows 874)',
      labelShort: 'Windows 874',
      order: 42,
      aliases: ['cp874', 'windows-874', 'tis-620', 'tis620'],
    ),
    TextEncodingInfo(
      id: 'iso885911',
      labelLong: 'Latin/Thai (ISO 8859-11)',
      labelShort: 'ISO 8859-11',
      order: 43,
      aliases: ['iso-8859-11'],
    ),
    TextEncodingInfo(
      id: 'koi8ru',
      labelLong: 'Cyrillic (KOI8-RU)',
      labelShort: 'KOI8-RU',
      order: 44,
      aliases: ['koi8-ru', 'koi8_ru'],
    ),
    TextEncodingInfo(
      id: 'koi8t',
      labelLong: 'Tajik (KOI8-T)',
      labelShort: 'KOI8-T',
      order: 45,
      aliases: ['koi8-t', 'koi8_t'],
    ),
    TextEncodingInfo(
      id: 'gb2312',
      labelLong: 'Simplified Chinese (GB 2312)',
      labelShort: 'GB 2312',
      order: 46,
      aliases: ['gb-2312', 'gb_2312', 'euc-cn', 'euccn'],
    ),
    TextEncodingInfo(
      id: 'cp865',
      labelLong: 'Nordic (CP 865)',
      labelShort: 'CP 865',
      order: 47,
      aliases: ['ibm865', 'cp-865'],
    ),
    TextEncodingInfo(
      id: 'cp850',
      labelLong: 'Western (CP 850)',
      labelShort: 'CP 850',
      order: 48,
      aliases: ['ibm850', 'cp-850'],
    ),
  ];

  static final Map<String, TextEncodingInfo> _byId = {
    for (final info in all) info.id: info,
  };

  static final Map<String, TextEncodingInfo> _byNormalized = () {
    final map = <String, TextEncodingInfo>{};
    for (final info in all) {
      map[_normalize(info.id)] = info;
      for (final alias in info.aliases) {
        map[_normalize(alias)] = info;
      }
    }
    return map;
  }();

  static String _normalize(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-]'), '');

  /// Looks up an encoding by exact canonical id.
  static TextEncodingInfo? byId(String id) => _byId[id];

  /// Resolves an encoding id or alias (case- and punctuation-insensitive).
  static TextEncodingInfo? resolve(String? name) {
    if (name == null || name.isEmpty) return null;
    return _byId[name] ?? _byNormalized[_normalize(name)];
  }

  /// Resolves [name] to a canonical encoding id, falling back to [fallback].
  static String normalizeId(String? name, {String fallback = utf8Id}) =>
      resolve(name)?.id ?? fallback;

  /// Short display label for [id] (e.g. `GBK`, `UTF-8`, `UTF-8 with BOM`).
  static String labelShortOf(String id) =>
      resolve(id)?.labelShort ?? id.toUpperCase();

  /// Long display label for [id] (e.g. `Simplified Chinese (GBK)`).
  static String labelLongOf(String id) =>
      resolve(id)?.labelLong ?? id.toUpperCase();

  // --- Lazy table caches -----------------------------------------------------

  static final Map<String, Uint32List> _singleByteDecode = {};
  static final Map<String, Map<int, int>> _singleByteEncode = {};

  static Uint32List? _gb18030TwoByte;
  static Map<int, int>? _gb18030Reverse;

  static Uint32List? _big5Decode;
  static Map<int, int>? _big5Reverse;

  static Uint32List? _big5HkscsDecode;
  static Map<int, int>? _big5HkscsReverse;
  static Map<String, int>? _big5HkscsMultiReverse;

  static Uint32List? _shiftJisDecode;
  static Map<int, int>? _shiftJisReverse;

  static Uint32List? _eucJp0208Decode;
  static Uint32List? _eucJp0212Decode;
  static Map<int, int>? _eucJp0208Reverse;
  static Map<int, int>? _eucJp0212Reverse;

  static Uint32List? _eucKrDecode;
  static Map<int, int>? _eucKrReverse;

  static Uint32List _singleByteTable(String id) => _singleByteDecode[id] ??=
      unpackEncodingTable(singleByteTableData[id]!, 128);

  static Map<int, int> _singleByteReverseMap(String id) =>
      _singleByteEncode[id] ??= () {
        final table = _singleByteTable(id);
        final map = <int, int>{};
        for (var i = 0; i < 128; i++) {
          final cp = table[i];
          if (cp != 0) map.putIfAbsent(cp, () => 0x80 + i);
        }
        return map;
      }();

  static Uint32List get gb18030TwoByteTable => _gb18030TwoByte ??=
      unpackEncodingTable(gb18030TwoByteData, gb18030TwoByteLength);

  static Map<int, int> get _gb18030ReverseMap => _gb18030Reverse ??= () {
    final table = gb18030TwoByteTable;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0x81; b1 <= 0xFE; b1++) {
      for (var b2 = 0x40; b2 <= 0xFE; b2++) {
        if (b2 == 0x7F) continue;
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Uint32List get big5Table =>
      _big5Decode ??= unpackEncodingTable(big5TableData, big5TableLength);

  static Map<int, int> get _big5ReverseMap => _big5Reverse ??= () {
    final table = big5Table;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0x81; b1 <= 0xFE; b1++) {
      for (var b2 = 0x40; b2 <= 0x7E; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
      for (var b2 = 0xA1; b2 <= 0xFE; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Uint32List get big5HkscsTable => _big5HkscsDecode ??=
      unpackEncodingTable(big5HkscsTableData, big5HkscsTableLength);

  static Map<int, int> get _big5HkscsReverseMap => _big5HkscsReverse ??= () {
    final table = big5HkscsTable;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0x81; b1 <= 0xFE; b1++) {
      for (var b2 = 0x40; b2 <= 0x7E; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
      for (var b2 = 0xA1; b2 <= 0xFE; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Map<String, int> get _big5HkscsMultiReverseMap =>
      _big5HkscsMultiReverse ??= () {
        final map = <String, int>{};
        for (final MapEntry(:key, :value) in big5HkscsMulti.entries) {
          final b1 = 0x81 + (key ~/ 157);
          final rem = key % 157;
          final b2 = rem < 63 ? 0x40 + rem : 0xA1 + (rem - 63);
          map[value] = (b1 << 8) | b2;
        }
        return map;
      }();

  static Uint32List get shiftJisTable => _shiftJisDecode ??=
      unpackEncodingTable(shiftJisTableData, shiftJisTableLength);

  static Map<int, int> get _shiftJisReverseMap => _shiftJisReverse ??= () {
    final table = shiftJisTable;
    final map = <int, int>{};
    var idx = 0;
    for (var leadIdx = 0; leadIdx < 60; leadIdx++) {
      final b1 = leadIdx < 31 ? 0x81 + leadIdx : 0xE0 + (leadIdx - 31);
      for (var b2 = 0x40; b2 <= 0xFC; b2++) {
        if (b2 == 0x7F) continue;
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Uint32List get eucJp0208Table =>
      _eucJp0208Decode ??= unpackEncodingTable(eucJp0208Data, eucJp0208Length);

  static Uint32List get eucJp0212Table =>
      _eucJp0212Decode ??= unpackEncodingTable(eucJp0212Data, eucJp0212Length);

  static Map<int, int> get _eucJp0208ReverseMap => _eucJp0208Reverse ??= () {
    final table = eucJp0208Table;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0xA1; b1 <= 0xFE; b1++) {
      for (var b2 = 0xA1; b2 <= 0xFE; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Map<int, int> get _eucJp0212ReverseMap => _eucJp0212Reverse ??= () {
    final table = eucJp0212Table;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0xA1; b1 <= 0xFE; b1++) {
      for (var b2 = 0xA1; b2 <= 0xFE; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  static Uint32List get eucKrTable =>
      _eucKrDecode ??= unpackEncodingTable(eucKrTableData, eucKrTableLength);

  static Map<int, int> get _eucKrReverseMap => _eucKrReverse ??= () {
    final table = eucKrTable;
    final map = <int, int>{};
    var idx = 0;
    for (var b1 = 0x81; b1 <= 0xFE; b1++) {
      for (var b2 = 0x41; b2 <= 0x5A; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
      for (var b2 = 0x61; b2 <= 0x7A; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
      for (var b2 = 0x81; b2 <= 0xFE; b2++) {
        final cp = table[idx++];
        if (cp != 0) map.putIfAbsent(cp, () => (b1 << 8) | b2);
      }
    }
    return map;
  }();

  // --- Decode ----------------------------------------------------------------

  /// Decodes [bytes] using [encodingId] (accepting canonical ids or aliases).
  ///
  /// Strips a matching leading BOM for `utf8bom`, `utf16le`, and `utf16be`.
  /// Malformed byte sequences are replaced with U+FFFD.
  static String decode(List<int> bytes, String encodingId) {
    final id = normalizeId(encodingId);
    switch (id) {
      case utf8Id:
        return utf8.decode(bytes, allowMalformed: true);
      case utf8BomId:
        final start =
            bytes.length >= 3 &&
                bytes[0] == 0xEF &&
                bytes[1] == 0xBB &&
                bytes[2] == 0xBF
            ? 3
            : 0;
        return utf8.decode(
          start == 0 ? bytes : _sublist(bytes, start),
          allowMalformed: true,
        );
      case utf16LeId:
        return _decodeUtf16(bytes, bigEndian: false);
      case utf16BeId:
        return _decodeUtf16(bytes, bigEndian: true);
      case 'gbk':
      case 'gb2312':
        return _decodeGb(bytes, fourByte: false);
      case 'gb18030':
        return _decodeGb(bytes, fourByte: true);
      case 'cp950':
        return _decodeBig5(bytes, hkscs: false);
      case 'big5hkscs':
        return _decodeBig5(bytes, hkscs: true);
      case 'shiftjis':
        return _decodeShiftJis(bytes);
      case 'eucjp':
        return _decodeEucJp(bytes);
      case 'euckr':
        return _decodeEucKr(bytes);
      default:
        if (singleByteTableData.containsKey(id)) {
          return _decodeSingleByte(bytes, _singleByteTable(id));
        }
        return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// Encodes [text] into bytes using [encodingId] (canonical id or alias).
  ///
  /// Prepends the BOM for `utf8bom`, `utf16le`, and `utf16be`. Characters
  /// unrepresentable in legacy encodings are written as `?` (0x3F).
  static Uint8List encode(String text, String encodingId) {
    final id = normalizeId(encodingId);
    switch (id) {
      case utf8Id:
        final stripped = text.startsWith('\uFEFF') ? text.substring(1) : text;
        return Uint8List.fromList(utf8.encode(stripped));
      case utf8BomId:
        final stripped = text.startsWith('\uFEFF') ? text.substring(1) : text;
        final body = utf8.encode(stripped);
        final out = Uint8List(3 + body.length);
        out[0] = 0xEF;
        out[1] = 0xBB;
        out[2] = 0xBF;
        out.setRange(3, out.length, body);
        return out;
      case utf16LeId:
        return _encodeUtf16(text, bigEndian: false);
      case utf16BeId:
        return _encodeUtf16(text, bigEndian: true);
      case 'gbk':
      case 'gb2312':
        return _encodeGb(text, fourByte: false);
      case 'gb18030':
        return _encodeGb(text, fourByte: true);
      case 'cp950':
        return _encodeBig5(text, hkscs: false);
      case 'big5hkscs':
        return _encodeBig5(text, hkscs: true);
      case 'shiftjis':
        return _encodeShiftJis(text);
      case 'eucjp':
        return _encodeEucJp(text);
      case 'euckr':
        return _encodeEucKr(text);
      default:
        if (singleByteTableData.containsKey(id)) {
          return _encodeSingleByte(text, _singleByteReverseMap(id));
        }
        return Uint8List.fromList(utf8.encode(text));
    }
  }

  // --- Codec implementations -------------------------------------------------

  static List<int> _sublist(List<int> bytes, int start) => bytes is Uint8List
      ? Uint8List.sublistView(bytes, start)
      : bytes.sublist(start);

  static String _decodeUtf16(List<int> bytes, {required bool bigEndian}) {
    var start = 0;
    if (bytes.length >= 2) {
      if (!bigEndian && bytes[0] == 0xFF && bytes[1] == 0xFE) {
        start = 2;
      } else if (bigEndian && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        start = 2;
      }
    }
    final remaining = bytes.length - start;
    final pairs = remaining >> 1;
    final hasOdd = (remaining & 1) != 0;
    final units = Uint16List(pairs + (hasOdd ? 1 : 0));
    for (var i = 0; i < pairs; i++) {
      final a = bytes[start + i * 2];
      final b = bytes[start + i * 2 + 1];
      units[i] = bigEndian ? ((a << 8) | b) : (a | (b << 8));
    }
    if (hasOdd) units[pairs] = 0xFFFD;
    return String.fromCharCodes(units);
  }

  static Uint8List _encodeUtf16(String text, {required bool bigEndian}) {
    final stripped = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final units = stripped.codeUnits;
    final out = Uint8List(2 + units.length * 2);
    if (bigEndian) {
      out[0] = 0xFE;
      out[1] = 0xFF;
      for (var i = 0; i < units.length; i++) {
        final u = units[i];
        out[2 + i * 2] = (u >> 8) & 0xFF;
        out[3 + i * 2] = u & 0xFF;
      }
    } else {
      out[0] = 0xFF;
      out[1] = 0xFE;
      for (var i = 0; i < units.length; i++) {
        final u = units[i];
        out[2 + i * 2] = u & 0xFF;
        out[3 + i * 2] = (u >> 8) & 0xFF;
      }
    }
    return out;
  }

  static String _decodeSingleByte(List<int> bytes, Uint32List table) {
    final units = Uint16List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      final b = bytes[i];
      if (b < 0x80) {
        units[i] = b;
      } else {
        final cp = table[b - 0x80];
        units[i] = cp == 0 ? 0xFFFD : cp;
      }
    }
    return String.fromCharCodes(units);
  }

  static Uint8List _encodeSingleByte(String text, Map<int, int> reverse) {
    final out = BytesBuilder(copy: false);
    for (final rune in text.runes) {
      if (rune < 0x80) {
        out.addByte(rune);
      } else {
        out.addByte(reverse[rune] ?? 0x3F);
      }
    }
    return out.takeBytes();
  }

  static String _decodeGb(List<int> bytes, {required bool fourByte}) {
    final table = gb18030TwoByteTable;
    final out = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i < len) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 == 0x80) {
        out.writeCharCode(0x20AC);
        i++;
        continue;
      }
      if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
        final b2 = bytes[i + 1];
        if ((b2 >= 0x40 && b2 <= 0x7E) || (b2 >= 0x80 && b2 <= 0xFE)) {
          final offset = b2 < 0x7F ? b2 - 0x40 : b2 - 0x41;
          final cp = table[(b1 - 0x81) * 190 + offset];
          if (cp != 0) {
            out.writeCharCode(cp);
            i += 2;
            continue;
          }
        } else if (fourByte &&
            b2 >= 0x30 &&
            b2 <= 0x39 &&
            i + 3 < len &&
            bytes[i + 2] >= 0x81 &&
            bytes[i + 2] <= 0xFE &&
            bytes[i + 3] >= 0x30 &&
            bytes[i + 3] <= 0x39) {
          final b3 = bytes[i + 2];
          final b4 = bytes[i + 3];
          final pointer =
              ((b1 - 0x81) * 10 + (b2 - 0x30)) * 1260 +
              (b3 - 0x81) * 10 +
              (b4 - 0x30);
          final cp = _gb18030PointerToCodePoint(pointer);
          if (cp != null) {
            out.writeCharCode(cp);
            i += 4;
            continue;
          }
        }
      }
      out.writeCharCode(0xFFFD);
      i++;
    }
    return out.toString();
  }

  static int? _gb18030PointerToCodePoint(int pointer) {
    if (pointer >= 189000 && pointer <= 1237575) {
      return pointer - 189000 + 0x10000;
    }
    if (pointer > 39419) return null;
    // Binary search paired (pointer, codePoint) ranges.
    var lo = 0;
    var hi = (gb18030Ranges.length >> 1) - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final p = gb18030Ranges[mid * 2];
      if (p <= pointer) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (hi < 0) return null;
    final basePointer = gb18030Ranges[hi * 2];
    final baseCp = gb18030Ranges[hi * 2 + 1];
    return baseCp + (pointer - basePointer);
  }

  static int? _gb18030CodePointToPointer(int cp) {
    if (cp >= 0x10000 && cp <= 0x10FFFF) {
      return cp - 0x10000 + 189000;
    }
    if (cp < 0x80 || (cp >= 0xD800 && cp <= 0xDFFF) || cp > 0xFFFF) return null;
    var lo = 0;
    var hi = (gb18030Ranges.length >> 1) - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final startCp = gb18030Ranges[mid * 2 + 1];
      if (startCp <= cp) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (hi < 0) return null;
    final basePointer = gb18030Ranges[hi * 2];
    final baseCp = gb18030Ranges[hi * 2 + 1];
    return basePointer + (cp - baseCp);
  }

  static Uint8List _encodeGb(String text, {required bool fourByte}) {
    final reverse = _gb18030ReverseMap;
    final out = BytesBuilder(copy: false);
    for (final rune in text.runes) {
      if (rune < 0x80) {
        out.addByte(rune);
        continue;
      }
      if (!fourByte && rune == 0x20AC) {
        out.addByte(0x80);
        continue;
      }
      final pair = reverse[rune];
      if (pair != null) {
        out.addByte(pair >> 8);
        out.addByte(pair & 0xFF);
        continue;
      }
      if (fourByte) {
        final pointer = _gb18030CodePointToPointer(rune);
        if (pointer != null) {
          var p = pointer;
          final b4 = (p % 10) + 0x30;
          p ~/= 10;
          final b3 = (p % 126) + 0x81;
          p ~/= 126;
          final b2 = (p % 10) + 0x30;
          p ~/= 10;
          final b1 = p + 0x81;
          out.addByte(b1);
          out.addByte(b2);
          out.addByte(b3);
          out.addByte(b4);
          continue;
        }
      }
      out.addByte(0x3F);
    }
    return out.takeBytes();
  }

  static String _decodeBig5(List<int> bytes, {required bool hkscs}) {
    final table = hkscs ? big5HkscsTable : big5Table;
    final out = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i < len) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
        final b2 = bytes[i + 1];
        int offset = -1;
        if (b2 >= 0x40 && b2 <= 0x7E) {
          offset = b2 - 0x40;
        } else if (b2 >= 0xA1 && b2 <= 0xFE) {
          offset = 63 + (b2 - 0xA1);
        }
        if (offset >= 0) {
          final idx = (b1 - 0x81) * 157 + offset;
          final cp = table[idx];
          if (cp != 0) {
            out.writeCharCode(cp);
            i += 2;
            continue;
          }
          if (hkscs) {
            final multi = big5HkscsMulti[idx];
            if (multi != null) {
              out.write(multi);
              i += 2;
              continue;
            }
          }
        }
      }
      out.writeCharCode(0xFFFD);
      i++;
    }
    return out.toString();
  }

  static Uint8List _encodeBig5(String text, {required bool hkscs}) {
    final reverse = hkscs ? _big5HkscsReverseMap : _big5ReverseMap;
    final multiReverse = hkscs ? _big5HkscsMultiReverseMap : null;
    final out = BytesBuilder(copy: false);
    final runes = text.runes.toList();
    var i = 0;
    while (i < runes.length) {
      final rune = runes[i];
      if (rune < 0x80) {
        out.addByte(rune);
        i++;
        continue;
      }
      if (multiReverse != null && i + 1 < runes.length) {
        final two = String.fromCharCodes([rune, runes[i + 1]]);
        final pair = multiReverse[two];
        if (pair != null) {
          out.addByte(pair >> 8);
          out.addByte(pair & 0xFF);
          i += 2;
          continue;
        }
      }
      final pair = reverse[rune];
      if (pair != null) {
        out.addByte(pair >> 8);
        out.addByte(pair & 0xFF);
      } else {
        out.addByte(0x3F);
      }
      i++;
    }
    return out.takeBytes();
  }

  static String _decodeShiftJis(List<int> bytes) {
    final table = shiftJisTable;
    final out = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i < len) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 >= 0xA1 && b1 <= 0xDF) {
        out.writeCharCode(0xFF61 + (b1 - 0xA1));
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
            out.writeCharCode(cp);
            i += 2;
            continue;
          }
        }
      }
      out.writeCharCode(0xFFFD);
      i++;
    }
    return out.toString();
  }

  static Uint8List _encodeShiftJis(String text) {
    final reverse = _shiftJisReverseMap;
    final out = BytesBuilder(copy: false);
    for (final rune in text.runes) {
      if (rune < 0x80) {
        out.addByte(rune);
      } else if (rune >= 0xFF61 && rune <= 0xFF9F) {
        out.addByte(0xA1 + (rune - 0xFF61));
      } else {
        final pair = reverse[rune];
        if (pair != null) {
          out.addByte(pair >> 8);
          out.addByte(pair & 0xFF);
        } else {
          out.addByte(0x3F);
        }
      }
    }
    return out.takeBytes();
  }

  static String _decodeEucJp(List<int> bytes) {
    final jis0208 = eucJp0208Table;
    final jis0212 = eucJp0212Table;
    final out = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i < len) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 == 0x8E && i + 1 < len) {
        final b2 = bytes[i + 1];
        if (b2 >= 0xA1 && b2 <= 0xDF) {
          out.writeCharCode(0xFF61 + (b2 - 0xA1));
          i += 2;
          continue;
        }
      } else if (b1 == 0x8F && i + 2 < len) {
        final b2 = bytes[i + 1];
        final b3 = bytes[i + 2];
        if (b2 >= 0xA1 && b2 <= 0xFE && b3 >= 0xA1 && b3 <= 0xFE) {
          final cp = jis0212[(b2 - 0xA1) * 94 + (b3 - 0xA1)];
          if (cp != 0) {
            out.writeCharCode(cp);
            i += 3;
            continue;
          }
        }
      } else if (b1 >= 0xA1 && b1 <= 0xFE && i + 1 < len) {
        final b2 = bytes[i + 1];
        if (b2 >= 0xA1 && b2 <= 0xFE) {
          final cp = jis0208[(b1 - 0xA1) * 94 + (b2 - 0xA1)];
          if (cp != 0) {
            out.writeCharCode(cp);
            i += 2;
            continue;
          }
        }
      }
      out.writeCharCode(0xFFFD);
      i++;
    }
    return out.toString();
  }

  static Uint8List _encodeEucJp(String text) {
    final rev0208 = _eucJp0208ReverseMap;
    final rev0212 = _eucJp0212ReverseMap;
    final out = BytesBuilder(copy: false);
    for (final rune in text.runes) {
      if (rune < 0x80) {
        out.addByte(rune);
      } else if (rune >= 0xFF61 && rune <= 0xFF9F) {
        out.addByte(0x8E);
        out.addByte(0xA1 + (rune - 0xFF61));
      } else {
        final p1 = rev0208[rune];
        if (p1 != null) {
          out.addByte(p1 >> 8);
          out.addByte(p1 & 0xFF);
        } else {
          final p2 = rev0212[rune];
          if (p2 != null) {
            out.addByte(0x8F);
            out.addByte(p2 >> 8);
            out.addByte(p2 & 0xFF);
          } else {
            out.addByte(0x3F);
          }
        }
      }
    }
    return out.takeBytes();
  }

  static String _decodeEucKr(List<int> bytes) {
    final table = eucKrTable;
    final out = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i < len) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < len) {
        final b2 = bytes[i + 1];
        int offset = -1;
        if (b2 >= 0x41 && b2 <= 0x5A) {
          offset = b2 - 0x41;
        } else if (b2 >= 0x61 && b2 <= 0x7A) {
          offset = 26 + (b2 - 0x61);
        } else if (b2 >= 0x81 && b2 <= 0xFE) {
          offset = 52 + (b2 - 0x81);
        }
        if (offset >= 0) {
          final cp = table[(b1 - 0x81) * 178 + offset];
          if (cp != 0) {
            out.writeCharCode(cp);
            i += 2;
            continue;
          }
        }
      }
      out.writeCharCode(0xFFFD);
      i++;
    }
    return out.toString();
  }

  static Uint8List _encodeEucKr(String text) {
    final reverse = _eucKrReverseMap;
    final out = BytesBuilder(copy: false);
    for (final rune in text.runes) {
      if (rune < 0x80) {
        out.addByte(rune);
      } else {
        final pair = reverse[rune];
        if (pair != null) {
          out.addByte(pair >> 8);
          out.addByte(pair & 0xFF);
        } else {
          out.addByte(0x3F);
        }
      }
    }
    return out.takeBytes();
  }
}
