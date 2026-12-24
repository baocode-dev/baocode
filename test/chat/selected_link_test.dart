import 'package:baocode/chat/selection/selected_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseSelectedLink', () {
    test('recognizes standard http and https links', () {
      expect(
        parseSelectedLink('https://models.dev/logos'),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink('https://models.dev/logos/'),
        Uri.parse('https://models.dev/logos/'),
      );
      expect(
        parseSelectedLink('http://localhost:3000/api?foo=bar#top'),
        Uri.parse('http://localhost:3000/api?foo=bar#top'),
      );
      expect(
        parseSelectedLink('http://127.0.0.1:8080/health'),
        Uri.parse('http://127.0.0.1:8080/health'),
      );
      expect(
        parseSelectedLink('http://[::1]:8080/test'),
        Uri.parse('http://[::1]:8080/test'),
      );
      expect(
        parseSelectedLink('HTTPS://EXAMPLE.COM/Path'),
        Uri.parse('HTTPS://EXAMPLE.COM/Path'),
      );
    });

    test('trims whitespace and unwraps matching quotes or brackets', () {
      expect(
        parseSelectedLink('  https://models.dev/logos  '),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink("'https://models.dev/logos/'"),
        Uri.parse('https://models.dev/logos/'),
      );
      expect(
        parseSelectedLink('"https://models.dev/logos"'),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink('<https://models.dev/logos>'),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink('(https://models.dev/logos)'),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink('`https://models.dev/logos`'),
        Uri.parse('https://models.dev/logos'),
      );
      // Preserves balanced parens inside URLs when not wrapped on both sides.
      expect(
        parseSelectedLink('https://en.wikipedia.org/wiki/Foo_(bar)'),
        Uri.parse('https://en.wikipedia.org/wiki/Foo_(bar)'),
      );
    });

    test('recognizes bare www links and mailto links', () {
      expect(
        parseSelectedLink('www.github.com/baocode-dev/baocode'),
        Uri.parse('https://www.github.com/baocode-dev/baocode'),
      );
      expect(
        parseSelectedLink('mailto:hello@example.com'),
        Uri.parse('mailto:hello@example.com'),
      );
    });

    test(
      'rejects non-links, code identifiers, whitespace, and unsafe schemes',
      () {
        expect(parseSelectedLink(null), isNull);
        expect(parseSelectedLink(''), isNull);
        expect(parseSelectedLink('   '), isNull);
        expect(parseSelectedLink('https://'), isNull);
        expect(parseSelectedLink('http:foo'), isNull);
        expect(parseSelectedLink('https://...'), isNull);
        expect(parseSelectedLink('https://models.dev/logos and more'), isNull);
        expect(
          parseSelectedLink('https://models.dev/logos\nsecond line'),
          isNull,
        );
        expect(parseSelectedLink('console.log'), isNull);
        expect(parseSelectedLink('models.dev/logos'), isNull);
        expect(parseSelectedLink('lib/chat/chat_history_view.dart'), isNull);
        expect(parseSelectedLink('www.foo'), isNull);
        expect(parseSelectedLink('www.123.456'), isNull);
        expect(parseSelectedLink('mailto:'), isNull);
        expect(parseSelectedLink('mailto:not-an-email'), isNull);
        expect(parseSelectedLink('file:///etc/passwd'), isNull);
        expect(parseSelectedLink('javascript:alert(1)'), isNull);
        expect(
          parseSelectedLink('command:workbench.action.openSettings'),
          isNull,
        );
      },
    );
  });
}
