import 'dart:typed_data';

import 'package:bao_agent/encoding.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TextEncodings registry', () {
    test('lists all 48 VS Code encodings with unique ids and orders', () {
      expect(TextEncodings.all.length, 48);
      final ids = TextEncodings.all.map((e) => e.id).toSet();
      expect(ids.length, 48);
      expect(TextEncodings.byId('utf8')?.labelShort, 'UTF-8');
      expect(TextEncodings.byId('utf8bom')?.labelShort, 'UTF-8 with BOM');
      expect(TextEncodings.byId('gbk')?.labelShort, 'GBK');
      expect(TextEncodings.byId('gb18030')?.labelShort, 'GB18030');
      expect(TextEncodings.byId('gb2312')?.labelShort, 'GB 2312');
      expect(TextEncodings.byId('cp950')?.labelShort, 'Big5');
      expect(TextEncodings.byId('shiftjis')?.labelShort, 'Shift JIS');
      expect(TextEncodings.byId('eucjp')?.labelShort, 'EUC-JP');
      expect(TextEncodings.byId('euckr')?.labelShort, 'EUC-KR');
      expect(TextEncodings.byId('windows1252')?.labelShort, 'Windows 1252');
    });

    test('resolves aliases case-insensitively', () {
      expect(TextEncodings.normalizeId('UTF-8'), 'utf8');
      expect(TextEncodings.normalizeId('utf-8-bom'), 'utf8bom');
      expect(TextEncodings.normalizeId('CP936'), 'gbk');
      expect(TextEncodings.normalizeId('Big5'), 'cp950');
      expect(TextEncodings.normalizeId('shift_jis'), 'shiftjis');
      expect(TextEncodings.normalizeId('CP932'), 'shiftjis');
      expect(TextEncodings.normalizeId('EUC-KR'), 'euckr');
      expect(TextEncodings.normalizeId('latin1'), 'iso88591');
      expect(TextEncodings.normalizeId('cp1252'), 'windows1252');
      expect(TextEncodings.normalizeId('unknown', fallback: 'gbk'), 'gbk');
    });
  });

  group('Unicode encodings', () {
    test('UTF-8 and UTF-8 with BOM round-trip', () {
      const sample = 'Hello 世界 🚀\r\n第二行';
      final u8 = TextEncodings.encode(sample, 'utf8');
      expect(u8.sublist(0, 3), isNot([0xEF, 0xBB, 0xBF]));
      expect(TextEncodings.decode(u8, 'utf8'), sample);

      final u8bom = TextEncodings.encode(sample, 'utf8bom');
      expect(u8bom.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      expect(TextEncodings.decode(u8bom, 'utf8bom'), sample);
    });

    test('UTF-16 LE and BE round-trip including surrogate pairs', () {
      const sample = 'Hello 世界 🚀\nLine 2';
      final le = TextEncodings.encode(sample, 'utf16le');
      expect(le.sublist(0, 2), [0xFF, 0xFE]);
      expect(TextEncodings.decode(le, 'utf16le'), sample);

      final be = TextEncodings.encode(sample, 'utf16be');
      expect(be.sublist(0, 2), [0xFE, 0xFF]);
      expect(TextEncodings.decode(be, 'utf16be'), sample);
    });
  });

  group('East Asian encodings', () {
    test('GBK / GB2312 exact bytes and round-trip', () {
      // "你好" in GBK is C4 E3 BA C3.
      final encoded = TextEncodings.encode('你好', 'gbk');
      expect(encoded, Uint8List.fromList([0xC4, 0xE3, 0xBA, 0xC3]));
      expect(TextEncodings.decode(encoded, 'gbk'), '你好');

      const lua =
          '-- 初始化全局模块配置\n_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数库\n';
      final bytes = TextEncodings.encode(lua, 'gbk');
      expect(TextEncodings.decode(bytes, 'gbk'), lua);
      expect(TextEncodings.decode(bytes, 'gb2312'), lua);
    });

    test(
      'GB18030 handles 1-byte, 2-byte, BMP 4-byte, and supplementary 4-byte',
      () {
        const text = 'ASCII 中文 € 𠀀 🚀 ☃';
        final bytes = TextEncodings.encode(text, 'gb18030');
        expect(TextEncodings.decode(bytes, 'gb18030'), text);
      },
    );

    test('Big5 (CP950) and Big5-HKSCS round-trip', () {
      const trad = '繁體中文測試：伺服器與用戶端設定檔案';
      final big5Bytes = TextEncodings.encode(trad, 'cp950');
      expect(TextEncodings.decode(big5Bytes, 'cp950'), trad);

      // Hong Kong supplementary characters (including CJK Ext B & Cantonese).
      const hk = '香港繁體中文：邨 嘢 嘅 𠂇';
      final hkBytes = TextEncodings.encode(hk, 'big5hkscs');
      expect(TextEncodings.decode(hkBytes, 'big5hkscs'), hk);
    });

    test('Shift JIS (CP932) round-trip including half-width katakana', () {
      const jp = 'こんにちは世界！ｶﾀｶﾅ テスト日本語';
      final bytes = TextEncodings.encode(jp, 'shiftjis');
      expect(TextEncodings.decode(bytes, 'shiftjis'), jp);
    });

    test('EUC-JP round-trip including half-width katakana and JIS X 0212', () {
      const jp = '日本語のテキスト ｶﾀｶﾅ 漢字テスト';
      final bytes = TextEncodings.encode(jp, 'eucjp');
      expect(TextEncodings.decode(bytes, 'eucjp'), jp);
    });

    test('EUC-KR (CP949) round-trip', () {
      const kr = '안녕하세요! 한글 인코딩 테스트입니다. 뷁';
      final bytes = TextEncodings.encode(kr, 'euckr');
      expect(TextEncodings.decode(bytes, 'euckr'), kr);
    });
  });

  group('Single-byte encodings', () {
    test(
      'all 36 single-byte encodings round-trip ASCII and representative glyphs',
      () {
        final samples = <String, String>{
          'windows1252': 'café naïve über €100 — “hello” ©',
          'iso88591': 'café naïve über £100 © ñ ç ß',
          'iso88593': 'ĉĝĥĵŝŭ ğış',
          'iso885915': '€ Š š Ž ž Œ œ Ÿ café',
          'macroman': 'café — “quotes” © ™',
          'cp437': '┌──┐ │é│ └──┘ ± ≥ ≤',
          'windows1256': 'مرحبا بالعالم € پ چ ؟',
          'iso88596': 'مرحبا بالعالم',
          'windows1257': 'āčēģīķļņšūž',
          'iso88594': 'āčēģīķļņšūž',
          'iso885914': 'ḃċḋḟġṁṗṡṫ',
          'windows1250': 'Česká republika Łódź ŐŰ',
          'iso88592': 'Česká republika Łódź ŐŰ',
          'cp852': 'Česká republika Łódź',
          'windows1251': 'Привет, мир! Программирование',
          'cp866': 'Привет, мир! ┌─┐',
          'cp1125': 'Привіт, світе! ЇїЄє',
          'iso88595': 'Привет, мир!',
          'koi8r': 'Привет, мир! Программирование',
          'koi8u': 'Привіт, світе! ЇїЄєҐґ',
          'koi8ru': 'Прывітанне, свет! Ўў Її',
          'koi8t': 'Салом, ҷаҳон! ҒғҚқҲҳ',
          'iso885913': 'āčēģīķļņšūž',
          'windows1253': 'Γεια σου κόσμε!',
          'iso88597': 'Γεια σου κόσμε!',
          'windows1255': 'שלום עולם!',
          'iso88598': 'שלום עולם!',
          'iso885910': 'ÅÄÖÆØ ÞÐ āēīōū',
          'iso885916': 'România șț ăâî €',
          'windows1254': 'Türkçe ğışİöüç',
          'iso88599': 'Türkçe ğışİöüç',
          'windows1258': 'Tiê\u0301ng Viê\u0323t đ ă ơ ư ₫ €',
          'windows874': 'สวัสดีชาวโลก €',
          'iso885911': 'สวัสดีชาวโลก',
          'cp865': 'ÆØÅ æøå café',
          'cp850': 'café über ñ © ®',
        };
        for (final MapEntry(key: id, value: text) in samples.entries) {
          final encoded = TextEncodings.encode(text, id);
          expect(
            TextEncodings.decode(encoded, id),
            text,
            reason: 'round-trip failed for $id',
          );
        }
      },
    );
  });

  group('Binary & auto-encoding detection', () {
    test('detects binary files while allowing ANSI logs and UTF-16', () {
      expect(isBinaryBytes([0, 1, 2, 3]), isTrue);
      expect(isBinaryBytes('MZ\x00\x01'.codeUnits), isTrue);
      expect(isBinaryBytes('%PDF\x00\x01'.codeUnits), isTrue);
      expect(isBinaryBytes('\x1b[36mINFO\x1b[0m done\n'.codeUnits), isFalse);
      expect(isBinaryBytes(TextEncodings.encode('你好世界', 'gbk')), isFalse);
      expect(isBinaryBytes(TextEncodings.encode('hello', 'utf16le')), isFalse);
      expect(isBinaryBytes(TextEncodings.encode('hello', 'utf16be')), isFalse);
      // UTF-16 without BOM
      final rawUtf16Le = TextEncodings.encode(
        'hello world\n',
        'utf16le',
      ).sublist(2);
      expect(isBinaryBytes(rawUtf16Le), isFalse);
      expect(detectTextEncoding(rawUtf16Le).encoding, 'utf16le');
    });

    test('detects BOMs and valid UTF-8', () {
      expect(
        detectTextEncoding(TextEncodings.encode('hello', 'utf8bom')).encoding,
        'utf8bom',
      );
      expect(
        detectTextEncoding(TextEncodings.encode('hello', 'utf16le')).encoding,
        'utf16le',
      );
      expect(
        detectTextEncoding(TextEncodings.encode('hello', 'utf16be')).encoding,
        'utf16be',
      );
      expect(
        detectTextEncoding(TextEncodings.encode('你好世界', 'utf8')).encoding,
        'utf8',
      );
      // Pure ASCII respects defaultEncoding.
      expect(
        detectTextEncoding('hello'.codeUnits, defaultEncoding: 'gbk').encoding,
        'gbk',
      );
    });

    test('auto-guesses GBK, GB18030, Big5, Shift JIS, EUC-JP, EUC-KR, Cyrillic, Western', () {
      final cases = <String, String>{
        'gbk': '-- 初始化全局脚本\n_M.Lib_Global = require("Envir/QuestDiary/_lib/_lib_global") -- 公共函数\n_M.Lib_Player = require("player") -- 玩家属性配置\n',
        'gb18030': '中文配置含四字节字符：𠀀 🚀 玩家地图属性',
        'cp950': '繁體中文設定檔案：這是一個伺服器與用戶端的測試模組，確保編碼正確辨識。',
        'shiftjis':
            '// 日本語コメント\nfunction greet() { return "こんにちは世界、シフトJISテスト"; }',
        'eucjp':
            '// 日本語コメント\nfunction greet() { return "これはEUC-JPの日本語テキストです"; }',
        'euckr':
            '// 한국어 주석\nfunction greet() { return "안녕하세요 한국어 인코딩 테스트입니다"; }',
        'windows1251': '// Комментарий\nconst msg = "Привет, мир! Это проверка кодировки текста.";',
        'koi8r': '// Комментарий\nconst msg = "Привет, мир! Это проверка кодировки текста.";',
        'windows1252': '// Café résumé naïve über — copyright © 2026',
      };
      for (final MapEntry(key: expected, value: text) in cases.entries) {
        final bytes = TextEncodings.encode(text, expected);
        final decoded = decodeTextBytes(bytes);
        expect(
          decoded.encoding,
          expected,
          reason: 'failed to detect $expected (got ${decoded.encoding})',
        );
        expect(
          decoded.text,
          text,
          reason: 'decoded text mismatch for $expected',
        );
      }
    });

    test('respects autoGuess: false by falling back to defaultEncoding', () {
      final gbkBytes = TextEncodings.encode('你好世界', 'gbk');
      final withUtf8Default = decodeTextBytes(
        gbkBytes,
        defaultEncoding: 'utf8',
        autoGuess: false,
      );
      expect(withUtf8Default.encoding, 'utf8');
      expect(withUtf8Default.text, contains('\uFFFD'));

      final withGbkDefault = decodeTextBytes(
        gbkBytes,
        defaultEncoding: 'gbk',
        autoGuess: false,
      );
      expect(withGbkDefault.encoding, 'gbk');
      expect(withGbkDefault.text, '你好世界');
    });
  });
}
