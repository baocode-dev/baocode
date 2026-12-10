import 'dart:io';

import 'package:baocode/extensions/agent_mode_extensions.dart';
import 'package:baocode/extensions/capabilities/capability_analysis.dart';
import 'package:baocode/extensions/gallery/open_vsx_client.dart';
import 'package:baocode/extensions/theme_extensions.dart';
import 'package:baocode/extensions/vsix/vsix_reader.dart';
import 'package:baocode/extensions/window/json_state_store.dart';
import 'package:baocode/kernel/agent_mode_contributions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'gallery/fixture_http.dart';
import 'vsix/zip_writer.dart';

void main() {
  const example = 'examples/extensions/ctf-agent';

  test(
    'the real example installs two modes without contributing a theme',
    () async {
      final scratch = Directory('.tmp')..createSync(recursive: true);
      final ignore = File(p.join(scratch.path, '.gitignore'));
      if (!ignore.existsSync()) ignore.writeAsStringSync('*\n');
      final dir = scratch.createTempSync('agent-mode-example-');
      final extensions = ThemeExtensions(
        directory: p.join(dir.path, 'extensions'),
        gallery: OpenVsxClient(http: FixtureHttp(recorded: false)),
        enablement: JsonStateStore(
          p.join(dir.path, 'enabled.json'),
          writeDelay: Duration.zero,
        ),
        locale: 'zh-cn',
      );
      addTearDown(() async {
        await extensions.dispose();
        AgentModeContributions.reset();
        dir.deleteSync(recursive: true);
      });
      final vsix = File(p.join(dir.path, 'ctf.vsix'));
      vsix.writeAsBytesSync(
        buildVsix({
          for (final file in Directory(
            example,
          ).listSync(recursive: true).whereType<File>())
            if (file.path.endsWith('.json') || file.path.endsWith('.md'))
              p.relative(file.path, from: example).replaceAll('\\', '/'): file
                  .readAsBytesSync(),
        }),
      );
      final package = await ExtensionPackage.openVsix(
        vsix.path,
        locale: 'zh-cn',
      );
      expect(hasThemes(package.manifest), isFalse);
      expect(
        analyzeExtensionPackage(package).level,
        ExtensionCapabilityLevel.full,
      );
      await package.close();
      final installed = await extensions.install(vsix.path);
      Future<void> scan() async {
        await AgentModeExtensions.scan(await extensions.getInstalled());
      }

      await scan();
      final modes = AgentModeContributions.all;
      expect(modes.map((mode) => mode.id), [
        'plugin:baocode-examples.ctf-agent/ctf',
        'plugin:baocode-examples.ctf-agent/reverse',
      ]);
      expect(modes.map((mode) => mode.label), ['CTF 助手', '逆向分析']);
      expect(modes.map((mode) => mode.promptMode), [
        AgentPromptMode.append,
        AgentPromptMode.replace,
      ]);
      expect(modes.every((mode) => mode.permissionMode == null), isTrue);
      expect(modes.first.prompt, contains('不编造 flag'));
      expect(modes.last.prompt, contains('逆向分析助手'));

      await extensions.setEnabled(installed.id, false);
      await scan();
      expect(AgentModeContributions.all, isEmpty);
      await extensions.setEnabled(installed.id, true);
      await scan();
      expect(AgentModeContributions.all, hasLength(2));
      await extensions.uninstall(installed.id);
      await scan();
      expect(AgentModeContributions.all, isEmpty);
    },
  );
}
