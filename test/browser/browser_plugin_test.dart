@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';

import 'package:baocode/browser/embedded/browser_plugin.dart';
import 'package:baocode/browser/embedded/embedded_browser.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the version is the one macos/BaoCef/cef.sh pins', () {
    final pinned = RegExp(
      r'^CEF_VERSION="([^+"]+)\+',
      multiLine: true,
    ).firstMatch(File('macos/BaoCef/cef.sh').readAsStringSync())!.group(1);
    expect(BrowserPlugin.version, pinned);
  });

  test('the manifest names a download for each machine', () {
    final manifest = {
      'version': BrowserPlugin.version,
      'files': {
        'arm64': {
          'url': 'https://dl.baocode.dev/a.zip',
          'size': 3,
          'sha256': 'ABC',
        },
      },
    };
    expect(BrowserPlugin.parse(manifest, 'arm64'), (
      url: Uri.parse('https://dl.baocode.dev/a.zip'),
      size: 3,
      sha256: 'abc',
    ));
    expect(BrowserPlugin.parse(manifest, 'x64'), isNull);
    expect(
      BrowserPlugin.parse({...manifest, 'version': '1.0'}, 'arm64'),
      isNull,
    );
  });

  test('it downloads, checks, unzips, turns on and off, and deletes', () async {
    // The real network, not the test binding's.
    HttpOverrides.global = null;
    final temp = await Directory.systemTemp.createTemp('browser-plugin');
    addTearDown(() => temp.delete(recursive: true));

    // A framework, zipped as package.sh zips it.
    final made = Directory(
      p.join(temp.path, 'made', 'Chromium Embedded Framework.framework'),
    )..createSync(recursive: true);
    File(p.join(made.path, 'Chromium Embedded Framework'))
        .writeAsStringSync('x');
    final zip = p.join(temp.path, 'cef.zip');
    final ditto = await Process.run('ditto', [
      '-c',
      '-k',
      '--keepParent',
      made.path,
      zip,
    ]);
    expect(ditto.exitCode, 0);
    final bytes = File(zip).readAsBytesSync();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) {
      final response = request.response;
      if (request.uri.path == '/manifest.json') {
        response.write(
          jsonEncode({
            'version': BrowserPlugin.version,
            'files': {
              'arm64': {
                'url': '$base/cef.zip',
                'size': bytes.length,
                'sha256': '${crypto.sha256.convert(bytes)}',
              },
            },
          }),
        );
      } else {
        response.add(bytes);
      }
      response.close();
    });

    // The window's side.
    final frameworks = <String?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('baocode/cef'), (
          call,
        ) async {
          switch (call.method) {
            case 'available':
              return true;
            case 'framework':
              final path = (call.arguments as Map)['path'] as String?;
              frameworks.add(path);
              return {
                'ready': path != null && Directory(path).existsSync(),
                'running': false,
              };
          }
          return null;
        });

    final root = p.join(temp.path, 'cef');
    final plugin = BrowserPlugin(
      root: root,
      browser: EmbeddedBrowser.instance,
      manifest: Uri.parse('$base/manifest.json'),
      arch: 'arm64',
    );
    await plugin.init();
    expect(plugin.supported, isTrue);
    expect(plugin.installed, isFalse);
    expect(EmbeddedBrowser.instance.available, isFalse);

    final progress = <double>[];
    plugin.addListener(() {
      if (plugin.progress case final done?) progress.add(done);
    });
    await plugin.install();
    expect(plugin.error, isNull);
    expect(plugin.installed && plugin.enabled, isTrue);
    expect(progress.last, 1);
    expect(
      File(p.join(plugin.framework, 'Chromium Embedded Framework'))
          .existsSync(),
      isTrue,
    );
    expect(frameworks.last, plugin.framework);
    expect(EmbeddedBrowser.instance.available, isTrue);
    // Only the version and its record are left.
    expect(
      Directory(root).listSync().map((entry) => p.basename(entry.path)).toSet(),
      {BrowserPlugin.version, 'installed.json'},
    );

    // As the app starts again.
    final again = BrowserPlugin(
      root: root,
      browser: EmbeddedBrowser.instance,
      arch: 'arm64',
    );
    await again.init();
    expect(again.installed && again.enabled, isTrue);

    await plugin.setEnabled(false);
    expect(EmbeddedBrowser.instance.available, isFalse);
    expect(frameworks.last, isNull);
    expect(
      jsonDecode(File(p.join(root, 'installed.json')).readAsStringSync()),
      {'version': BrowserPlugin.version, 'enabled': false},
    );

    await plugin.uninstall();
    expect(plugin.installed, isFalse);
    expect(Directory(root).listSync(), isEmpty);
  });

  test('a download that is not the one named is not kept', () async {
    HttpOverrides.global = null;
    final temp = await Directory.systemTemp.createTemp('browser-plugin');
    addTearDown(() => temp.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) {
      final response = request.response;
      if (request.uri.path == '/manifest.json') {
        response.write(
          jsonEncode({
            'version': BrowserPlugin.version,
            'files': {
              'arm64': {'url': '$base/cef.zip', 'size': 3, 'sha256': '00'},
            },
          }),
        );
      } else {
        response.add([1, 2, 3]);
      }
      response.close();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('baocode/cef'),
          (call) async => call.method == 'available' ? true : null,
        );
    final plugin = BrowserPlugin(
      root: p.join(temp.path, 'cef'),
      browser: EmbeddedBrowser.instance,
      manifest: Uri.parse('$base/manifest.json'),
      arch: 'arm64',
    );
    await plugin.init();
    await plugin.install();
    expect(plugin.error, contains('not the one named'));
    expect(plugin.installed, isFalse);
    expect(Directory(p.join(temp.path, 'cef')).listSync(), isEmpty);
  });
}
