import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_icon_io.dart'
    show isMonochromeSvg;
import 'package:baocode/kernel/plugins/plugin_manifest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

void main() {
  Map<String, Object?> validPkg({
    Map<String, Object?>? baocodeOverrides,
    Map<String, Object?>? topOverrides,
  }) => {
    'name': '@baocode/kernel-demo',
    'version': '0.2.0',
    'type': 'module',
    'peerDependencies': {'@baocode/kernel-sdk': '^0.1.0'},
    ...?topOverrides,
    'baocode': {
      'type': 'kernel',
      'apiVersion': 1,
      'id': 'demo-agent',
      'label': 'Demo Agent',
      'description': 'A demo kernel plugin',
      'icon': {'brand': 'openai'},
      'entry': './src/index.ts',
      'capabilities': ['model', 'mode', 'futureUnknownCap'],
      'platforms': ['macos', 'linux'],
      'cli': {
        'binary': 'demo',
        'installCommand': 'bun add -g demo',
        'homepage': 'https://example.com',
      },
      'configSchema': {
        'binaryPath': {
          'type': 'string',
          'title': 'CLI path',
          'pathKind': 'file',
        },
        'apiKey': {'type': 'string', 'title': 'API key', 'secret': true},
        'verbose': {'type': 'boolean', 'title': 'Verbose', 'default': false},
        'tier': {
          'type': 'enum',
          'title': 'Tier',
          'enum': ['fast', 'accurate'],
          'default': 'fast',
        },
      },
      ...?baocodeOverrides,
    },
  };

  group('KernelPluginManifest.parse', () {
    test('parses valid manifest and ignores unknown capabilities', () {
      final manifest = KernelPluginManifest.parse(validPkg());
      expect(manifest.id, 'demo-agent');
      expect(manifest.name, '@baocode/kernel-demo');
      expect(manifest.version, '0.2.0');
      expect(manifest.label, 'Demo Agent');
      expect(manifest.entry, 'src/index.ts');
      expect(manifest.icon, const BrandPluginIcon('openai'));
      expect(manifest.capabilities, const {
        KernelCapability.model,
        KernelCapability.mode,
      });
      expect(manifest.supportsPlatform('macos'), isTrue);
      expect(manifest.supportsPlatform('windows'), isFalse);
      expect(manifest.cli?.binary, 'demo');
      expect(manifest.configSchema, hasLength(4));
      expect(manifest.secretKeys, const {'apiKey'});
      expect(manifest.hasRuntimeDependencies, isFalse);

      // Round-trip via JSON cache.
      final restored = KernelPluginManifest.fromJson(manifest.toJson());
      expect(restored.id, manifest.id);
      expect(restored.entry, manifest.entry);
      expect(restored.capabilities, manifest.capabilities);
      expect(restored.secretKeys, manifest.secretKeys);
      expect(restored.configSchema.last.enumValues, const ['fast', 'accurate']);
    });

    test('resolves entrypoints in documented precedence order', () {
      // 1. exports['.'] string
      final m1 = KernelPluginManifest.parse(
        validPkg(
          baocodeOverrides: {'entry': null},
          topOverrides: {
            'exports': {'.': './dist/from-exports.js'},
            'main': './dist/from-main.js',
          },
        ),
      );
      expect(m1.entry, 'dist/from-exports.js');

      // 2. exports['.'] conditional bun > import > default
      final m2 = KernelPluginManifest.parse(
        validPkg(
          baocodeOverrides: {'entry': null},
          topOverrides: {
            'exports': {
              '.': {
                'default': './default.js',
                'import': './import.mjs',
                'bun': './bun.ts',
              },
            },
          },
        ),
      );
      expect(m2.entry, 'bun.ts');

      final m3 = KernelPluginManifest.parse(
        validPkg(
          baocodeOverrides: {'entry': null},
          topOverrides: {
            'exports': {
              '.': {'default': './default.js', 'import': './import.mjs'},
            },
          },
        ),
      );
      expect(m3.entry, 'import.mjs');

      // 3. main
      final m4 = KernelPluginManifest.parse(
        validPkg(
          baocodeOverrides: {'entry': null},
          topOverrides: {'main': './lib/entry.cjs'},
        ),
      );
      expect(m4.entry, 'lib/entry.cjs');

      // 4. fallback ./index.ts -> ./index.js using fileExists
      final m5 = KernelPluginManifest.parse(
        validPkg(baocodeOverrides: {'entry': null}),
        packageDir: '/pkg',
        fileExists: (path) => path.endsWith('/index.js'),
      );
      expect(m5.entry, 'index.js');

      final m6 = KernelPluginManifest.parse(
        validPkg(baocodeOverrides: {'entry': null}),
        packageDir: '/pkg',
        fileExists: (path) => path.endsWith('/index.ts'),
      );
      expect(m6.entry, 'index.ts');
    });

    test('detects runtime dependencies excluding host-provided packages', () {
      final hostOnly = KernelPluginManifest.parse(
        validPkg(
          topOverrides: {
            'dependencies': {
              '@baocode/kernel-sdk': '^0.1.0',
              '@baocode/kernel-acp': '^0.1.0',
            },
          },
        ),
      );
      expect(hostOnly.hasRuntimeDependencies, isFalse);

      final withDep = KernelPluginManifest.parse(
        validPkg(
          topOverrides: {
            'dependencies': {'zod': '^3.0.0'},
          },
        ),
      );
      expect(withDep.hasRuntimeDependencies, isTrue);

      final withOptDep = KernelPluginManifest.parse(
        validPkg(
          topOverrides: {
            'optionalDependencies': {'chalk': '^5.0.0'},
          },
        ),
      );
      expect(withOptDep.hasRuntimeDependencies, isTrue);
    });

    test('rejects invalid type, apiVersion, id, and reserved id', () {
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'type': 'theme'}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'apiVersion': 3}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'apiVersion': 0}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'id': 'claude-code'}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'id': 'Bad_Id'}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'id': '-leading'}),
        ),
        throwsFormatException,
      );
      expect(
        () =>
            KernelPluginManifest.parse(validPkg(baocodeOverrides: {'id': ''})),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse(
          validPkg(baocodeOverrides: {'id': 'a' * 64}),
        ),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse({'name': 'x', 'version': '1.0.0'}),
        throwsFormatException,
      );
    });

    test('rejects escaping or absolute entry and icon paths', () {
      for (final badPath in const [
        '../outside.ts',
        'src/../../outside.ts',
        '/etc/passwd',
        r'C:\Windows\system32\evil.js',
        r'..\..\evil.js',
        '~/secret.ts',
        'file\x00.ts',
        '.',
      ]) {
        expect(
          () => KernelPluginManifest.parse(
            validPkg(baocodeOverrides: {'entry': badPath}),
            packageDir: '/tmp/pkg',
          ),
          throwsFormatException,
          reason: 'Entry "$badPath" should be rejected',
        );
        expect(
          () => KernelPluginManifest.parse(
            validPkg(
              baocodeOverrides: {
                'icon': {'svg': badPath},
              },
            ),
            packageDir: '/tmp/pkg',
          ),
          throwsFormatException,
          reason: 'Icon "$badPath" should be rejected',
        );
      }

      // Safe relative SVG icon passes.
      final ok = KernelPluginManifest.parse(
        validPkg(
          baocodeOverrides: {
            'icon': {
              'svg': './assets/icon.svg',
              'svgDark': './assets/icon-dark.svg',
              'monochrome': false,
            },
          },
        ),
        packageDir: '/tmp/pkg',
      );
      expect(
        ok.icon,
        const FilePluginIcon(
          'assets/icon.svg',
          isSvg: true,
          darkRelativePath: 'assets/icon-dark.svg',
          monochrome: false,
        ),
      );
      expect(ok.icon!.toJson(), const {
        'svg': 'assets/icon.svg',
        'svgDark': 'assets/icon-dark.svg',
        'monochrome': false,
      });
      final roundTripped = KernelPluginManifest.fromJson(ok.toJson());
      expect(roundTripped.icon, ok.icon);
      expect(roundTripped.icon.hashCode, ok.icon.hashCode);

      // Escaping svgDark / imageDark are rejected in parse and fromJson.
      for (final badPath in const ['../dark.svg', '/etc/passwd', 'a\x00.svg']) {
        expect(
          () => KernelPluginManifest.parse(
            validPkg(
              baocodeOverrides: {
                'icon': {'svg': './icon.svg', 'svgDark': badPath},
              },
            ),
            packageDir: '/tmp/pkg',
          ),
          throwsFormatException,
          reason: 'svgDark "$badPath" should be rejected',
        );
        expect(
          () => KernelPluginManifest.fromJson({
            ...ok.toJson(),
            'icon': {'image': 'icon.png', 'imageDark': badPath},
          }),
          throwsFormatException,
          reason: 'cached imageDark "$badPath" should be rejected',
        );
      }

      // Image icon supports imageDark and monochrome; equality distinguishes.
      final img = PluginIconSpec.fromJson({
        'image': './icon.png',
        'imageDark': './icon-dark.png',
        'monochrome': true,
      });
      expect(
        img,
        const FilePluginIcon(
          './icon.png',
          isSvg: false,
          darkRelativePath: './icon-dark.png',
          monochrome: true,
        ),
      );
      expect(img!.toJson(), const {
        'image': './icon.png',
        'imageDark': './icon-dark.png',
        'monochrome': true,
      });
      expect(img, isNot(const FilePluginIcon('./icon.png', isSvg: false)));
    });

    test('parses CatalogEntry and InstalledPluginRecord round-trip', () {
      final entries = CatalogEntry.parseList({
        'plugins': [
          {
            'id': 'codex',
            'label': 'Codex',
            'description': 'OpenAI Codex',
            'icon': {'brand': 'openai'},
            'source': 'github:baocode-dev/baocode/kernels/plugins/codex',
            'bundled': true,
            'tier': 1,
            'protocol': 'native',
            'capabilities': ['model', 'catalog'],
          },
          {'broken': true},
        ],
      });
      expect(entries, hasLength(1));
      expect(entries.first.id, 'codex');
      expect(entries.first.bundled, isTrue);
      expect(entries.first.name, '@baocode/kernel-codex');
      expect(entries.first.tier, '1');

      final manifest = KernelPluginManifest.parse(validPkg());
      final record = InstalledPluginRecord(
        id: manifest.id,
        name: manifest.name,
        version: manifest.version,
        source: 'bundled:demo-agent',
        resolvedRef: 'bundled',
        enabled: true,
        installedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
        manifest: manifest,
      );
      final decoded = InstalledPluginRecord.fromJson(record.toJson());
      expect(decoded.id, record.id);
      expect(decoded.enabled, isTrue);
      expect(decoded.resolvedRef, 'bundled');
      expect(decoded.installedAt, DateTime.utc(2026, 1, 2, 3, 4, 5));
      expect(decoded.manifest.label, 'Demo Agent');

      // CatalogEntry preserves svgDark and monochrome on round-trip.
      final darkEntry = CatalogEntry.fromJson({
        'id': 'copilot',
        'label': 'GitHub Copilot',
        'icon': {
          'svg': './icon.svg',
          'svgDark': './icon-dark.svg',
          'monochrome': false,
        },
        'source': 'bundled:copilot',
        'bundled': true,
      });
      expect(
        CatalogEntry.fromJson(darkEntry.toJson()).icon,
        const FilePluginIcon(
          './icon.svg',
          isSvg: true,
          darkRelativePath: './icon-dark.svg',
          monochrome: false,
        ),
      );
    });
  });

  group('isMonochromeSvg', () {
    test('detects currentColor-only SVGs and honors overrides', () {
      const pureFill =
          '<svg viewBox="0 0 24 24"><path fill="currentColor" d="M0 0h1"/></svg>';
      const pureStroke =
          '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor">'
          '<path stroke-width="2" fill-rule="evenodd" d="M0 0h1"/></svg>';
      const explicitHex =
          '<svg viewBox="0 0 24 24"><path fill="#F34E3F" d="M0 0h1"/></svg>';
      const implicitBlack = '<svg viewBox="0 0 24 24"><path d="M0 0h1"/></svg>';
      const mixed =
          '<svg viewBox="0 0 24 24"><path fill="#1783FF" d="M0 0h1"/>'
          '<path fill="currentColor" d="M1 1h1"/></svg>';
      const gradient =
          '<svg viewBox="0 0 24 24"><defs><linearGradient id="g">'
          '<stop stop-color="#fff"/></linearGradient></defs>'
          '<path fill="url(#g)" d="M0 0h1"/></svg>';
      const commentTrick =
          '<!-- fill="currentColor" -->'
          '<svg viewBox="0 0 24 24"><path fill="#111" d="M0 0h1"/></svg>';
      const inlineStyle =
          '<svg viewBox="0 0 24 24"><path style="fill: #123456 !important"/></svg>';
      const styleBlock =
          '<svg viewBox="0 0 24 24"><style>.a{fill:#abcdef}</style>'
          '<path class="a" d="M0 0h1"/></svg>';

      expect(isMonochromeSvg(pureFill), isTrue);
      expect(isMonochromeSvg(pureStroke), isTrue);
      expect(isMonochromeSvg(explicitHex), isFalse);
      expect(isMonochromeSvg(implicitBlack), isFalse);
      expect(isMonochromeSvg(mixed), isFalse);
      expect(isMonochromeSvg(gradient), isFalse);
      expect(isMonochromeSvg(commentTrick), isFalse);
      expect(isMonochromeSvg(inlineStyle), isFalse);
      expect(isMonochromeSvg(styleBlock), isFalse);

      expect(isMonochromeSvg(pureFill, override: false), isFalse);
      expect(isMonochromeSvg(explicitHex, override: true), isTrue);
      expect(isMonochromeSvg(explicitHex, forceMonochrome: true), isTrue);
      expect(
        isMonochromeSvg(explicitHex, override: false, forceMonochrome: true),
        isFalse,
      );
    });
  });

  test('every official plugin in catalog.json ships valid icons', () {
    const maxOfficialIconBytes = 64 * 1024;
    final pluginsDir = Directory(
      p.join(Directory.current.path, 'kernels', 'plugins'),
    );
    expect(pluginsDir.existsSync(), isTrue);

    final catalogRaw = jsonDecode(
      File(p.join(Directory.current.path, 'kernels', 'catalog.json'))
          .readAsStringSync(),
    );
    final catalogById = {
      for (final entry in CatalogEntry.parseList(catalogRaw)) entry.id: entry,
    };
    expect(catalogById.keys, unorderedEquals(['antigravity', 'codex']));

    final sortedIds = catalogById.keys.toList()..sort();
    for (final id in sortedIds) {
      final dir = Directory(p.join(pluginsDir.path, id));
      expect(dir.existsSync(), isTrue, reason: 'Missing plugin dir $id');
      final pkgFile = File(p.join(dir.path, 'package.json'));
      final pkg = jsonDecode(pkgFile.readAsStringSync()) as Map;
      final manifest = KernelPluginManifest.parse(pkg, packageDir: dir.path);
      expect(manifest.id, id);
      expect(
        manifest.supportsRemote,
        isTrue,
        reason: '$id must declare supportsRemote: true',
      );
      expect(
        catalogById[id]!.supportsRemote,
        isTrue,
        reason: 'catalog.json entry for $id must declare supportsRemote: true',
      );

      final rawFiles = (pkg['files'] as List?)?.cast<String>() ?? const [];
      final normalizedFiles = {
        for (final item in rawFiles) p.posix.normalize(item),
      };

      final icon = manifest.icon;
      expect(
        icon,
        isA<FilePluginIcon>(),
        reason: '$id must declare a file icon',
      );
      final fileIcon = icon! as FilePluginIcon;
      final rawCatalogIcon = catalogById[id]?.icon;
      expect(
        rawCatalogIcon,
        isA<FilePluginIcon>(),
        reason: 'catalog.json entry for $id must declare a file icon',
      );
      final catalogIcon = rawCatalogIcon! as FilePluginIcon;
      expect(
        catalogIcon.isSvg,
        fileIcon.isSvg,
        reason: 'catalog.json icon kind mismatch for $id',
      );
      expect(
        KernelPluginManifest.normalizeContainedRelativePath(catalogIcon.path),
        fileIcon.path,
        reason: 'catalog.json icon path mismatch for $id',
      );
      expect(
        catalogIcon.darkRelativePath == null
            ? null
            : KernelPluginManifest.normalizeContainedRelativePath(
                catalogIcon.darkRelativePath!,
              ),
        fileIcon.darkRelativePath,
        reason: 'catalog.json dark icon path mismatch for $id',
      );

      final relPaths = [fileIcon.path, ?fileIcon.darkRelativePath];
      for (final rel in relPaths) {
        expect(
          normalizedFiles,
          contains(rel),
          reason: '$id/package.json files must include "$rel"',
        );
        final iconFile = File(p.join(dir.path, rel));
        expect(iconFile.existsSync(), isTrue, reason: 'Missing $id/$rel');
        expect(
          FileSystemEntity.isLinkSync(iconFile.path),
          isFalse,
          reason: '$id/$rel must not be a symlink',
        );
        final bytes = iconFile.readAsBytesSync();
        expect(
          bytes.length,
          inInclusiveRange(1, maxOfficialIconBytes),
          reason: '$id/$rel exceeds 64 KB (${bytes.length} B)',
        );
        if (!fileIcon.isSvg) continue;
        final xml = utf8.decode(bytes);
        expect(
          RegExp(r'\bviewBox="[^"]+"').hasMatch(xml),
          isTrue,
          reason: '$id/$rel must declare an explicit viewBox',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<foreignObject\b', caseSensitive: false))),
          reason: '$id/$rel must not contain <foreignObject>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<script\b', caseSensitive: false))),
          reason: '$id/$rel must not contain <script>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<style\b', caseSensitive: false))),
          reason: '$id/$rel should inline styles instead of <style>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'<filter\b', caseSensitive: false))),
          reason: '$id/$rel must not contain <filter>',
        );
        expect(
          xml,
          isNot(matches(RegExp(r'data:image/', caseSensitive: false))),
          reason: '$id/$rel must not embed raster data URLs',
        );
        expect(
          isMonochromeSvg(xml),
          isFalse,
          reason: '$id/$rel must use explicit colors (not currentColor-only)',
        );

        final instructions = vgc.parseWithoutOptimizers(
          xml,
          key: '$id/$rel',
          warningsAsErrors: true,
        );
        expect(
          instructions.width > 0 && instructions.height > 0,
          isTrue,
          reason: '$id/$rel compiled with non-positive dimensions',
        );
        expect(
          instructions.paths.length + instructions.vertices.length,
          greaterThan(0),
          reason: '$id/$rel compiled with empty vector output',
        );
        expect(
          instructions.images,
          isEmpty,
          reason: '$id/$rel must not compile raster images',
        );
        final encoded = vgc.encodeSvg(
          xml: xml,
          debugName: '$id/$rel',
          enableClippingOptimizer: false,
          enableMaskingOptimizer: false,
          enableOverdrawOptimizer: false,
          warningsAsErrors: true,
        );
        expect(encoded, isNotEmpty, reason: '$id/$rel encoded empty bytes');
      }
    }
  });
}
