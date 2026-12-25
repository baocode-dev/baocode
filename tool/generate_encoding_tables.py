#!/usr/bin/env python3
"""Generates packages/bao_agent/lib/src/encoding/encoding_tables.g.dart.

Uses Python 3's standard library codecs (exact Unicode/IANA/Microsoft/WHATWG
tables) to emit compact pure-Dart lookup tables for all 48 VS Code text
encodings (single-byte code pages + GBK/GB18030, Big5, Big5-HKSCS, Shift JIS,
EUC-JP, EUC-KR).
"""

import base64
import codecs
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "packages/bao_agent/lib/src/encoding/encoding_tables.g.dart"

# Single-byte encodings (0x80..0xFF -> 128 BMP code units, 0 for unassigned).
SINGLE_BYTE = [
    ("windows1252", "cp1252"),
    ("iso88591", "iso8859_1"),
    ("iso88593", "iso8859_3"),
    ("iso885915", "iso8859_15"),
    ("macroman", "mac_roman"),
    ("cp437", "cp437"),
    ("windows1256", "cp1256"),
    ("iso88596", "iso8859_6"),
    ("windows1257", "cp1257"),
    ("iso88594", "iso8859_4"),
    ("iso885914", "iso8859_14"),
    ("windows1250", "cp1250"),
    ("iso88592", "iso8859_2"),
    ("cp852", "cp852"),
    ("windows1251", "cp1251"),
    ("cp866", "cp866"),
    ("cp1125", "cp1125"),
    ("iso88595", "iso8859_5"),
    ("koi8r", "koi8_r"),
    ("koi8u", "koi8_u"),
    ("koi8ru", "koi8_u"),  # patched below for 0xAE / 0xBE (Belarusian)
    ("koi8t", "koi8_t"),
    ("iso885913", "iso8859_13"),
    ("windows1253", "cp1253"),
    ("iso88597", "iso8859_7"),
    ("windows1255", "cp1255"),
    ("iso88598", "iso8859_8"),
    ("iso885910", "iso8859_10"),
    ("iso885916", "iso8859_16"),
    ("windows1254", "cp1254"),
    ("iso88599", "iso8859_9"),
    ("windows1258", "cp1258"),
    ("windows874", "cp874"),
    ("iso885911", "iso8859_11"),
    ("cp865", "cp865"),
    ("cp850", "cp850"),
]


def put_varint(out: bytearray, n: int) -> None:
    assert n >= 0
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)


def zigzag(d: int) -> int:
    return (d << 1) if d >= 0 else ((-d << 1) - 1)


def pack_table(values: list[int]) -> bytes:
    """Packs a list of non-negative code points (0 = unassigned) with RLE + delta-varint.

    Stream of unsigned LEB128 varints:
      0, count -> `count` consecutive 0 entries
      1, count -> `count` consecutive `prev + 1` entries
      k >= 2   -> `prev += unzigzag(k - 2)`
    """
    out = bytearray()
    n = len(values)
    i = 0
    prev = 0
    while i < n:
        if values[i] == 0:
            j = i
            while j < n and values[j] == 0:
                j += 1
            put_varint(out, 0)
            put_varint(out, j - i)
            i = j
            continue
        if prev != 0 and values[i] == prev + 1:
            j = i
            p = prev
            while j < n and values[j] == p + 1:
                p += 1
                j += 1
            if j - i >= 2:
                put_varint(out, 1)
                put_varint(out, j - i)
                prev = p
                i = j
                continue
        d = values[i] - prev
        put_varint(out, zigzag(d) + 2)
        prev = values[i]
        i += 1
    return bytes(out)


def single_byte_table(enc_id: str, py_name: str) -> list[int]:
    table = []
    for b in range(0x80, 0x100):
        try:
            s = bytes([b]).decode(py_name)
            assert len(s) == 1 and ord(s) <= 0xFFFF
            table.append(ord(s))
        except UnicodeDecodeError:
            table.append(0)
    if enc_id == "koi8ru":
        # KOI8-RU differs from KOI8-U at 0xAE (ў) and 0xBE (Ў).
        table[0xAE - 0x80] = 0x045E
        table[0xBE - 0x80] = 0x040E
    return table


def extract_gb18030_2byte() -> list[int]:
    # Lead 0x81..0xFE (126), trail 0x40..0xFE excluding 0x7F (190) -> 23,940 entries.
    # Superset of GBK & GB2312 (0 conflicts with Python's gbk codec).
    table = []
    for b1 in range(0x81, 0xFF):
        for b2 in range(0x40, 0xFF):
            if b2 == 0x7F:
                continue
            try:
                s = bytes([b1, b2]).decode("gb18030")
                assert len(s) == 1 and ord(s) <= 0xFFFF
                table.append(ord(s))
            except UnicodeDecodeError:
                table.append(0)
    return table


def extract_gb18030_ranges() -> list[tuple[int, int]]:
    ranges = []
    prev_p = None
    prev_cp = None
    for cp in range(0x0080, 0x10000):
        if 0xD800 <= cp <= 0xDFFF:
            continue
        b = chr(cp).encode("gb18030")
        if len(b) == 4:
            p = ((b[0] - 0x81) * 10 + (b[1] - 0x30)) * 1260 + (b[2] - 0x81) * 10 + (b[3] - 0x30)
            if prev_p is None or p != prev_p + 1 or cp != prev_cp + 1:
                ranges.append((p, cp))
            prev_p = p
            prev_cp = cp
    return ranges


def extract_big5(py_name: str) -> tuple[list[int], dict[int, list[int]]]:
    # Lead 0x81..0xFE (126), trail 0x40..0x7E (63) + 0xA1..0xFE (94) = 157 -> 19,782 entries.
    table = []
    multi: dict[int, list[int]] = {}
    trails = list(range(0x40, 0x7F)) + list(range(0xA1, 0xFF))
    idx = 0
    for b1 in range(0x81, 0xFF):
        for b2 in trails:
            try:
                s = bytes([b1, b2]).decode(py_name)
                if len(s) == 1:
                    table.append(ord(s))
                else:
                    table.append(0)
                    multi[idx] = [ord(c) for c in s]
            except UnicodeDecodeError:
                table.append(0)
            idx += 1
    return table, multi


def extract_shiftjis() -> list[int]:
    # Lead 0x81..0x9F (31) + 0xE0..0xFC (29) = 60, trail 0x40..0x7E + 0x80..0xFC = 188 -> 11,280 entries.
    leads = list(range(0x81, 0xA0)) + list(range(0xE0, 0xFD))
    trails = list(range(0x40, 0x7F)) + list(range(0x80, 0xFD))
    table = []
    for b1 in leads:
        for b2 in trails:
            try:
                s = bytes([b1, b2]).decode("cp932")
                assert len(s) == 1 and ord(s) <= 0xFFFF
                table.append(ord(s))
            except UnicodeDecodeError:
                table.append(0)
    return table


def extract_eucjp() -> tuple[list[int], list[int]]:
    # JIS X 0208: 0xA1..0xFE x 0xA1..0xFE = 8,836 entries.
    # JIS X 0212: 0x8F + 0xA1..0xFE x 0xA1..0xFE = 8,836 entries.
    jis0208 = []
    jis0212 = []
    for b1 in range(0xA1, 0xFF):
        for b2 in range(0xA1, 0xFF):
            try:
                s = bytes([b1, b2]).decode("euc_jp")
                assert len(s) == 1 and ord(s) <= 0xFFFF
                jis0208.append(ord(s))
            except UnicodeDecodeError:
                jis0208.append(0)
            try:
                s2 = bytes([0x8F, b1, b2]).decode("euc_jp")
                assert len(s2) == 1 and ord(s2) <= 0xFFFF
                jis0212.append(ord(s2))
            except UnicodeDecodeError:
                jis0212.append(0)
    return jis0208, jis0212


def extract_euckr() -> list[int]:
    # CP949 (superset of EUC-KR): lead 0x81..0xFE (126), trail 0x41..0x5A + 0x61..0x7A + 0x81..0xFE (178) = 22,428.
    trails = list(range(0x41, 0x5B)) + list(range(0x61, 0x7B)) + list(range(0x81, 0xFF))
    table = []
    for b1 in range(0x81, 0xFF):
        for b2 in trails:
            try:
                s = bytes([b1, b2]).decode("cp949")
                assert len(s) == 1 and ord(s) <= 0xFFFF
                table.append(ord(s))
            except UnicodeDecodeError:
                table.append(0)
    return table


def dart_b64_literal(raw: bytes, indent: str = "  ") -> str:
    b64 = base64.b64encode(raw).decode("ascii")
    chunks = [b64[i : i + 72] for i in range(0, len(b64), 72)]
    return "\n".join(f"{indent}'{c}'" for c in chunks)


def main() -> None:
    lines: list[str] = [
        "// GENERATED CODE - DO NOT MODIFY BY HAND.",
        "// Run `python3 tool/generate_encoding_tables.py` to regenerate.",
        "",
        "import 'dart:convert';",
        "import 'dart:typed_data';",
        "",
        "/// Unpacks a delta+varint+RLE code-point table produced by",
        "/// `tool/generate_encoding_tables.py`.",
        "Uint32List unpackEncodingTable(String base64Data, int length) {",
        "  final data = base64Decode(base64Data);",
        "  final out = Uint32List(length);",
        "  var pos = 0;",
        "  var outIdx = 0;",
        "  var prev = 0;",
        "  int readVarint() {",
        "    var result = 0;",
        "    var shift = 0;",
        "    while (true) {",
        "      final b = data[pos++];",
        "      result |= (b & 0x7F) << shift;",
        "      if ((b & 0x80) == 0) return result;",
        "      shift += 7;",
        "    }",
        "  }",
        "",
        "  while (pos < data.length) {",
        "    final tok = readVarint();",
        "    if (tok == 0) {",
        "      outIdx += readVarint();",
        "    } else if (tok == 1) {",
        "      final count = readVarint();",
        "      for (var i = 0; i < count; i++) {",
        "        prev += 1;",
        "        out[outIdx++] = prev;",
        "      }",
        "    } else {",
        "      final zz = tok - 2;",
        "      final delta = (zz & 1) == 0 ? (zz >> 1) : -((zz >> 1) + 1);",
        "      prev += delta;",
        "      out[outIdx++] = prev;",
        "    }",
        "  }",
        "  return out;",
        "}",
        "",
        "/// Single-byte encoding high-half tables (0x80..0xFF -> 128 code points).",
        "const singleByteTableData = <String, String>{",
    ]

    for enc_id, py_name in SINGLE_BYTE:
        packed = pack_table(single_byte_table(enc_id, py_name))
        b64 = base64.b64encode(packed).decode("ascii")
        lines.append(f"  '{enc_id}': '{b64}',")
    lines.append("};")
    lines.append("")

    # Multi-byte tables
    gb = extract_gb18030_2byte()
    gb_packed = pack_table(gb)
    lines.append(f"const gb18030TwoByteLength = {len(gb)};")
    lines.append("const gb18030TwoByteData =")
    lines.append(dart_b64_literal(gb_packed) + ";")
    lines.append("")

    gb_ranges = extract_gb18030_ranges()
    lines.append("/// Paired (pointer, codePoint) start entries for GB18030 BMP 4-byte ranges.")
    lines.append("const gb18030Ranges = <int>[")
    for i in range(0, len(gb_ranges), 4):
        chunk = gb_ranges[i : i + 4]
        items = ", ".join(f"{p}, 0x{cp:04X}" for p, cp in chunk)
        lines.append(f"  {items},")
    lines.append("];")
    lines.append("")

    cp950, _ = extract_big5("cp950")
    cp950_packed = pack_table(cp950)
    lines.append(f"const big5TableLength = {len(cp950)};")
    lines.append("const big5TableData =")
    lines.append(dart_b64_literal(cp950_packed) + ";")
    lines.append("")

    hk, hk_multi = extract_big5("big5hkscs")
    hk_packed = pack_table(hk)
    lines.append(f"const big5HkscsTableLength = {len(hk)};")
    lines.append("const big5HkscsTableData =")
    lines.append(dart_b64_literal(hk_packed) + ";")
    lines.append("const big5HkscsMulti = <int, String>{")
    for idx, cps in sorted(hk_multi.items()):
        escaped = "".join(f"\\u{{{c:04X}}}" for c in cps)
        lines.append(f"  {idx}: '{escaped}',")
    lines.append("};")
    lines.append("")

    sjis = extract_shiftjis()
    sjis_packed = pack_table(sjis)
    lines.append(f"const shiftJisTableLength = {len(sjis)};")
    lines.append("const shiftJisTableData =")
    lines.append(dart_b64_literal(sjis_packed) + ";")
    lines.append("")

    jis0208, jis0212 = extract_eucjp()
    lines.append(f"const eucJp0208Length = {len(jis0208)};")
    lines.append("const eucJp0208Data =")
    lines.append(dart_b64_literal(pack_table(jis0208)) + ";")
    lines.append("")
    lines.append(f"const eucJp0212Length = {len(jis0212)};")
    lines.append("const eucJp0212Data =")
    lines.append(dart_b64_literal(pack_table(jis0212)) + ";")
    lines.append("")

    euckr = extract_euckr()
    lines.append(f"const eucKrTableLength = {len(euckr)};")
    lines.append("const eucKrTableData =")
    lines.append(dart_b64_literal(pack_table(euckr)) + ";")
    lines.append("")

    OUT.parent.mkdir(parents=True, exist_ok=True)
    content = "\n".join(lines)
    OUT.write_text(content, encoding="utf-8")
    print(f"Wrote {OUT} ({len(content):,} bytes)")
    print(f"  gb18030 2-byte packed: {len(gb_packed):,} B")
    print(f"  big5 packed:           {len(cp950_packed):,} B")
    print(f"  big5hkscs packed:      {len(hk_packed):,} B")
    print(f"  shiftjis packed:       {len(sjis_packed):,} B")
    print(f"  eucjp 0208 packed:     {len(pack_table(jis0208)):,} B")
    print(f"  eucjp 0212 packed:     {len(pack_table(jis0212)):,} B")
    print(f"  euckr packed:          {len(pack_table(euckr)):,} B")


if __name__ == "__main__":
    main()
