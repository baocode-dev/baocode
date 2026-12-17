import 'package:baocode/kernel/plugins/plugin_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PluginSource.parse', () {
    test('parses GitHub HTTPS URLs', () {
      expect(
        PluginSource.parse('https://github.com/acme/my-plugin'),
        const GitHubPluginSource('acme', 'my-plugin'),
      );
      expect(
        PluginSource.parse('https://github.com/acme/my-plugin.git'),
        const GitHubPluginSource('acme', 'my-plugin'),
      );
      expect(
        PluginSource.parse('https://github.com/acme/my-plugin/'),
        const GitHubPluginSource('acme', 'my-plugin'),
      );
      expect(
        PluginSource.parse('https://github.com/acme/repo/tree/v1.2.3'),
        const GitHubPluginSource('acme', 'repo', ref: 'v1.2.3'),
      );
      expect(
        PluginSource.parse(
          'https://github.com/baocode-dev/baocode/tree/main/kernels/plugins/codex',
        ),
        const GitHubPluginSource(
          'baocode-dev',
          'baocode',
          ref: 'main',
          subdir: 'kernels/plugins/codex',
        ),
      );
    });

    test('parses GitHub shorthand forms', () {
      expect(
        PluginSource.parse('github:acme/plugin'),
        const GitHubPluginSource('acme', 'plugin'),
      );
      expect(
        PluginSource.parse(
          'github:baocode-dev/baocode/kernels/plugins/opencode#main',
        ),
        const GitHubPluginSource(
          'baocode-dev',
          'baocode',
          ref: 'main',
          subdir: 'kernels/plugins/opencode',
        ),
      );
      expect(
        PluginSource.parse('acme/plugin#v2'),
        const GitHubPluginSource('acme', 'plugin', ref: 'v2'),
      );
      expect(
        PluginSource.parse('acme/mono/packages/p1'),
        const GitHubPluginSource('acme', 'mono', subdir: 'packages/p1'),
      );
    });

    test('parses npm specs', () {
      expect(
        PluginSource.parse('npm:baocode-kernel-foo'),
        const NpmPluginSource('baocode-kernel-foo'),
      );
      expect(
        PluginSource.parse('npm:baocode-kernel-foo@1.2.3'),
        const NpmPluginSource('baocode-kernel-foo@1.2.3'),
      );
      expect(
        PluginSource.parse('npm:@acme/kernel-bar@^0.1.0'),
        const NpmPluginSource('@acme/kernel-bar@^0.1.0'),
      );
      expect(
        PluginSource.parse('@acme/kernel-bar@latest'),
        const NpmPluginSource('@acme/kernel-bar@latest'),
      );
    });

    test('parses bundled and local sources', () {
      expect(
        PluginSource.parse('bundled:codex'),
        const BundledPluginSource('codex'),
      );
      expect(
        PluginSource.parse('file:/Users/me/plugins/foo'),
        const LocalPluginSource('/Users/me/plugins/foo'),
      );
      expect(
        PluginSource.parse('file:///Users/me/plugins/foo'),
        const LocalPluginSource('/Users/me/plugins/foo'),
      );
      expect(
        PluginSource.parse('/Users/me/My Plugins/foo'),
        const LocalPluginSource('/Users/me/My Plugins/foo'),
      );
      expect(
        PluginSource.parse('~/dev/plugin'),
        const LocalPluginSource('~/dev/plugin'),
      );
      expect(
        PluginSource.parse('./local-plugin'),
        const LocalPluginSource('./local-plugin'),
      );
      expect(
        PluginSource.parse('../sibling-plugin'),
        const LocalPluginSource('../sibling-plugin'),
      );
      expect(
        PluginSource.parse(r'C:\Users\me\plugin'),
        const LocalPluginSource(r'C:\Users\me\plugin'),
      );
      expect(
        PluginSource.parse('C:/Users/me/plugin'),
        const LocalPluginSource('C:/Users/me/plugin'),
      );
    });

    test('computes isOfficial, canonical, and displayLabel', () {
      const bundled = BundledPluginSource('codex');
      expect(bundled.isOfficial, isTrue);
      expect(bundled.canonical, 'bundled:codex');
      expect(PluginSource.parse(bundled.canonical), bundled);

      const officialGh = GitHubPluginSource(
        'baocode-dev',
        'baocode',
        ref: 'main',
        subdir: 'kernels/plugins/codex',
      );
      expect(officialGh.isOfficial, isTrue);
      expect(
        officialGh.canonical,
        'github:baocode-dev/baocode/kernels/plugins/codex#main',
      );
      expect(PluginSource.parse(officialGh.canonical), officialGh);
      expect(
        officialGh.displayLabel,
        'baocode-dev/baocode/kernels/plugins/codex',
      );

      const thirdParty = GitHubPluginSource('someone', 'plugin');
      expect(thirdParty.isOfficial, isFalse);

      const npm = NpmPluginSource('@acme/foo');
      expect(npm.isOfficial, isFalse);
      expect(npm.canonical, 'npm:@acme/foo');
      expect(npm.displayLabel, '@acme/foo');

      const local = LocalPluginSource('/tmp/p');
      expect(local.isOfficial, isFalse);
      expect(local.canonical, 'file:/tmp/p');
    });

    test('rejects malformed and unsafe inputs', () {
      const bad = [
        '',
        '   ',
        'foo',
        'bundled:',
        'bundled:Bad_Id',
        'bundled:../etc',
        'http://github.com/acme/repo',
        'https://evil.com/acme/repo',
        'https://github.com/acme',
        'https://github.com/acme/repo/blob/main/index.ts',
        'https://github.com/acme/repo?foo=bar',
        'https://user:pass@github.com/acme/repo',
        'https://github.com/acme/-evil',
        'https://github.com/-owner/repo',
        'https://github.com/acme/repo/tree/--upload-pack=sh',
        'github:acme/repo/../../etc',
        'github:acme/repo#main..evil',
        'github:acme/repo#-bad-ref',
        'github:acme/repo with space',
        'acme/-repo',
        '-acme/repo',
        'npm:',
        'npm:--scripts-prepend-node-path=true',
        'npm:@scope/pkg/../other',
        'npm:pkg with space',
        'npm:foo@file:/etc/passwd',
        'npm:foo@https://evil.example/pkg.tgz',
        'npm:foo@github:acme/repo',
        'npm:foo@',
        '@onlyscope',
        'file:',
        'github:acme/repo\x00evil',
      ];
      for (final input in bad) {
        expect(
          () => PluginSource.parse(input),
          throwsFormatException,
          reason: 'Expected "$input" to be rejected',
        );
      }
    });
  });
}
