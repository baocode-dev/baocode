import 'package:baocode/browser/embedded/embedded_browser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an address bar input is opened as an address or searched for', () {
    final of = EmbeddedBrowser.addressOf;
    expect(of('  '), isNull);
    expect(of('https://example.com/a'), 'https://example.com/a');
    expect(of('about:blank'), 'about:blank');
    expect(of('example.com'), 'https://example.com');
    expect(of('docs.flutter.dev/ui?x=1'), 'https://docs.flutter.dev/ui?x=1');
    expect(of('localhost:3000'), 'http://localhost:3000');
    expect(of('localhost:3000/app'), 'http://localhost:3000/app');
    expect(of('127.0.0.1:8080'), 'http://127.0.0.1:8080');
    expect(of('flutter cef'), 'https://www.google.com/search?q=flutter+cef');
    expect(of('cef'), 'https://www.google.com/search?q=cef');
    expect(of('/tmp/a b/index.html'), 'file:///tmp/a%20b/index.html');
  });
}
