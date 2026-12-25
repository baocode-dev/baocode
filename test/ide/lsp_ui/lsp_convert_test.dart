import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:baocode/ide/lsp/lsp_client.dart';
import 'package:baocode/ide/lsp/lsp_protocol.dart';
import 'package:baocode/ide/lsp_ui/lsp_convert.dart';

void main() {
  test('a remote host spells file URIs its own way', () {
    const uri = 'file:///Users/me/app/src/site-structure.ts';
    expect(
      lspPathOfUri(uri, paths: p.posix),
      '/Users/me/app/src/site-structure.ts',
    );
    expect(
      lspPathOfUri('file:///C:/app/main.ts', paths: p.windows),
      r'C:\app\main.ts',
    );
    // typescript-language-server's: the drive in small letters, escaped.
    expect(
      lspPathOfUri('file:///c%3A/app/main.ts', paths: p.windows),
      r'C:\app\main.ts',
    );
    expect(lspPathOfUri('untitled:Untitled-1', paths: p.posix), isNull);
  });

  test('locations keep the host spelling', () {
    const range = LspRange(LspPosition(1, 2), LspPosition(1, 5));
    final location = IdeLocation.of(
      const LspLocation('file:///Users/me/a.ts', range),
      paths: p.posix,
    );
    expect(location, const IdeLocation('/Users/me/a.ts', range));
  });

  group('lspOffsetEdits line-ending normalization', () {
    test('normalizes LF edits to CRLF in a CRLF document', () {
      final snapshot = DocumentSnapshot('package main\r\nfunc main(){}\r\n');
      final edits = lspOffsetEdits(snapshot, const [
        LspTextEdit(
          LspRange(LspPosition(0, 0), LspPosition(2, 0)),
          'package main\n\nfunc main() {}\n',
        ),
      ])!;
      expect(edits, hasLength(1));
      expect(edits.single.text, 'package main\r\n\r\nfunc main() {}\r\n');
    });

    test('normalizes CRLF edits to LF in an LF document', () {
      final snapshot = DocumentSnapshot('one\ntwo\n');
      final edits = lspOffsetEdits(snapshot, const [
        LspTextEdit(LspRange(LspPosition(0, 0), LspPosition(0, 0)), 'zero\r\n'),
      ])!;
      expect(edits.single.text, 'zero\n');
    });

    test('uses the dominant line ending for mixed documents and leaves '
        'single-line documents as given', () {
      final mostlyCrlf = DocumentSnapshot('a\r\nb\r\nc\n');
      final crlfEdits = lspOffsetEdits(mostlyCrlf, const [
        LspTextEdit(LspRange(LspPosition(0, 0), LspPosition(0, 0)), 'x\n'),
      ])!;
      expect(crlfEdits.single.text, 'x\r\n');

      final singleLine = DocumentSnapshot('let a = 1;');
      final singleLineEdits = lspOffsetEdits(singleLine, const [
        LspTextEdit(
          LspRange(LspPosition(0, 0), LspPosition(0, 0)),
          'header\r\n',
        ),
      ])!;
      expect(singleLineEdits.single.text, 'header\r\n');
    });

    test('clientCapabilities advertises normalizesLineEndings', () {
      final caps = LspClient.clientCapabilities();
      final workspace = caps['workspace'] as Map<String, Object?>;
      final workspaceEdit = workspace['workspaceEdit'] as Map<String, Object?>;
      expect(workspaceEdit['normalizesLineEndings'], isTrue);
    });
  });
}
