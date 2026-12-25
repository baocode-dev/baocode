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
      // Unwraps nested matching wrappers cleanly.
      expect(
        parseSelectedLink('(https://en.wikipedia.org/wiki/Foo_(bar))'),
        Uri.parse('https://en.wikipedia.org/wiki/Foo_(bar)'),
      );
      expect(
        parseSelectedLink('[(https://models.dev/logos)]'),
        Uri.parse('https://models.dev/logos'),
      );
      expect(
        parseSelectedLink('"\'https://models.dev/logos\'"'),
        Uri.parse('https://models.dev/logos'),
      );
      // Allows %20 in path/query when host is valid.
      expect(
        parseSelectedLink('https://example.com/hello%20world?q=a%20b'),
        Uri.parse('https://example.com/hello%20world?q=a%20b'),
      );
    });

    test('recognizes bare www links and mailto links', () {
      expect(
        parseSelectedLink('www.github.com/baocode-dev/baocode'),
        Uri.parse('https://www.github.com/baocode-dev/baocode'),
      );
      expect(
        parseSelectedLink('WWW.EXAMPLE.COM'),
        Uri.parse('https://WWW.EXAMPLE.COM'),
      );
      expect(
        parseSelectedLink('mailto:hello@example.com'),
        Uri.parse('mailto:hello@example.com'),
      );
      expect(
        parseSelectedLink('mailto:hello@example.com?subject=Hi'),
        Uri.parse('mailto:hello@example.com?subject=Hi'),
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
        expect(parseSelectedLink('mailto://hello@example.com'), isNull);
        expect(
          parseSelectedLink('mailto://evil.com/hello@example.com'),
          isNull,
        );
        expect(parseSelectedLink('mailto:hello@example.com/extra'), isNull);
        expect(parseSelectedLink('mailto:a/b@example.com'), isNull);
        expect(parseSelectedLink('mailto:hello@example.com.'), isNull);
        expect(parseSelectedLink('mailto:hello@example..com'), isNull);
        expect(parseSelectedLink('mailto:hello@.example.com'), isNull);
        expect(parseSelectedLink('mailto:hello@example-.com'), isNull);
        expect(parseSelectedLink('mailto:hello@exa%20mple.com'), isNull);
        expect(parseSelectedLink('file:///etc/passwd'), isNull);
        expect(parseSelectedLink('javascript:alert(1)'), isNull);
        expect(
          parseSelectedLink('command:workbench.action.openSettings'),
          isNull,
        );
      },
    );

    test('rejects bare www spoofing, mispaired wrappers, control chars, and encoded ASCII hosts', () {
      // Bare www. userinfo / host spoofing.
      expect(parseSelectedLink('www.google.com@evil.com'), isNull);
      expect(parseSelectedLink('www.google.com@phish.evil.com'), isNull);
      expect(parseSelectedLink('www.user:pass@evil.example.com'), isNull);

      // Mispaired or concatenated wrappers.
      expect(parseSelectedLink('(https://a.com)(https://b.com)'), isNull);
      expect(parseSelectedLink('[https://a.com][https://b.com]'), isNull);
      expect(parseSelectedLink('<https://a.com><https://b.com>'), isNull);
      expect(parseSelectedLink("'https://a.com','https://b.com'"), isNull);
      expect(parseSelectedLink('"https://a.com","https://b.com"'), isNull);
      expect(parseSelectedLink('`https://a.com`+`https://b.com`'), isNull);
      expect(
        parseSelectedLink('(https://en.wikipedia.org/wiki/Foo_(bar)'),
        isNull,
      );
      expect(parseSelectedLink('((https://example.com)'), isNull);

      // Control characters.
      expect(parseSelectedLink('https://example.com/\x00'), isNull);
      expect(parseSelectedLink('https://example.com/\x07'), isNull);
      expect(parseSelectedLink('https://example.com/\x1b[31m'), isNull);
      expect(parseSelectedLink('https://example.com/\x7f'), isNull);

      // Abnormal %20 and percent-encoded ASCII in hosts.
      expect(parseSelectedLink('https://exa%20mple.com'), isNull);
      expect(parseSelectedLink('https://example.com%20'), isNull);
      expect(parseSelectedLink('https://foo%0Abar.com'), isNull);
      expect(parseSelectedLink('https://foo%00bar.com'), isNull);
      expect(parseSelectedLink('https://foo%7Fbar.com'), isNull);
      expect(parseSelectedLink('https://foo%2Fbar.com'), isNull);
      expect(parseSelectedLink('www.exa%20mple.com'), isNull);
    });
  });
}
