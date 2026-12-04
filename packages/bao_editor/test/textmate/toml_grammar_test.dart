// The bundled TOML grammar highlights what TOML has: comments, table headers,
// keys and values.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/textmate/vscode_textmate/main.dart';

import 'vscode_textmate/support/onig.dart';

void main() {
  late IGrammar grammar;
  setUpAll(() async {
    final raw = parseRawGrammar(
      File(
        'assets/textmate/grammars/toml/syntaxes/toml.tmLanguage.json',
      ).readAsStringSync(),
      'toml.tmLanguage.json',
    );
    final registry = Registry(
      RegistryOptions(
        onigLib: testOnigLib(),
        loadGrammar: (scopeName) async =>
            scopeName == raw.scopeName ? raw : null,
      ),
    );
    grammar = (await registry.loadGrammar('source.toml'))!;
  });

  /// Every token of [line], as text to its innermost scope.
  List<(String, String)> tokenize(String line) => [
    for (final token in grammar.tokenizeLine(line, null).tokens)
      (
        line.substring(token.startIndex, token.endIndex),
        token.scopes.isEmpty ? '' : token.scopes.last,
      ),
  ];

  test('comments, table headers, keys and strings', () {
    expect(
      tokenize('# a comment'),
      contains(('# a comment', 'comment.line.number-sign.toml')),
    );
    expect(
      tokenize('[servers.alpha]'),
      contains(('servers', 'entity.name.section.toml')),
    );
    expect(
      tokenize('title = "TOML Example"'),
      contains(('title', 'support.type.property-name.toml')),
    );
    expect(
      tokenize('title = "TOML Example"'),
      contains(('TOML Example', 'string.quoted.double.toml')),
    );
    expect(
      tokenize('title = "TOML Example" # note'),
      contains(('# note', 'comment.line.number-sign.toml')),
    );
  });

  test('numbers, booleans, dates and arrays', () {
    expect(
      tokenize('ports = [ 8000, 8001 ]'),
      containsAll([
        ('8000', 'constant.numeric.toml'),
        ('8001', 'constant.numeric.toml'),
      ]),
    );
    expect(
      tokenize('enabled = true'),
      contains(('true', 'constant.language.boolean.toml')),
    );
    expect(
      tokenize('dob = 1979-05-27T07:32:00Z'),
      contains(('1979-05-27T07:32:00Z', 'constant.other.date.toml')),
    );
    expect(
      tokenize('ratio = 3.14'),
      contains(('3.14', 'constant.numeric.toml')),
    );
  });
}
