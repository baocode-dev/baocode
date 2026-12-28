import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_icon_io.dart'
    show isMonochromeSvg;
import 'package:baocode/kernel/plugins/plugin_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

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

    test('catalog tools can only use plugin ids, never directory paths', () {
      final tools = CatalogEntry.parseList([
        for (final id in ['../outside', 'a/b', r'a\b', '/root', '.', 'good-id'])
          {'type': 'tool', 'id': id, 'label': 'Tool'},
      ]);
      expect(tools.map((entry) => entry.id), ['good-id']);
    });

    test('a catalog entry is a kernel unless it says what else it is; only '
        'a kernel has a source, and one of an unknown type is not listed', () {
      final entries = CatalogEntry.parseList([
        {'id': 'codex', 'label': 'Codex', 'source': 'github:o/r/codex'},
        {
          'id': 'schedule',
          'type': 'feature',
          'label': {'en': 'Scheduled tasks', 'zh': '定时任务'},
        },
        {
          'id': 'rtk',
          'type': 'tool',
          'label': 'RTK',
          'tool': {'binary': 'rtk'},
        },
        {
          'id': 'swift',
          'type': 'addon',
          'label': 'Swift',
          'addon': {'kernel': 'orbit'},
        },
        // Its id is a folder's name on disk.
        {'id': '../swift', 'type': 'addon', 'label': 'Swift', 'addon': {}},
        // A kernel is installed from somewhere.
        {'id': 'nowhere', 'label': 'Nowhere'},
        {'id': 'nowhere-too', 'type': 'kernel', 'label': 'Nowhere'},
        // What a later version may list: not an agent to this one.
        {'id': 'theme', 'type': 'theme', 'label': 'A theme', 'source': 'x'},
        {'id': 'odd', 'type': 7, 'label': 'Odd', 'source': 'x'},
      ]);

      expect(entries.map((entry) => (entry.id, entry.type)), [
        ('codex', CatalogEntryType.kernel),
        ('schedule', CatalogEntryType.feature),
        ('rtk', CatalogEntryType.tool),
        ('swift', CatalogEntryType.addon),
      ]);
      expect(entries[1].source, isEmpty);
      expect(entries[1].labelFor('zh'), '定时任务');
      expect(entries[2].tool, {'binary': 'rtk'});
      // Its own part is a tool's alone.
      expect(entries[0].tool, isNull);

      // Kept as they were read (the catalog's cache).
      final again = CatalogEntry.parseList([
        for (final entry in entries) entry.toJson(),
      ]);
      expect(again.map((entry) => (entry.id, entry.type)), [
        for (final entry in entries) (entry.id, entry.type),
      ]);
      expect(again[2].tool, entries[2].tool);
      expect(again[3].addon, {'kernel': 'orbit'});
      expect(entries[0].toJson().containsKey('type'), isFalse);
      expect(entries[1].toJson().containsKey('source'), isFalse);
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
}
