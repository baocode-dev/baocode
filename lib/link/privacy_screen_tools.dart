import 'dart:convert';
import 'dart:io';

import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../chat/chat_models.dart' show ToolKind;
import '../images/image_tools.dart' show imagePreview;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../models/model_provider.dart' show modelRef;
import '../models/model_providers.dart';
import '../platform/native_path.dart';
import '../remote/remote_location.dart';
import 'link_host.dart';
import 'privacy_screen_store.dart';

/// Built-in BaoCode MCP tool (`mcp__baocode__privacy_screen`) letting any agent
/// inspect, toggle, customize, or AI-generate the desktop's remote privacy
/// screen (image, self-contained HTML/CSS/SVG, or built-in curtain).
abstract final class PrivacyScreenTools {
  static const name = 'privacy_screen';

  static void start({LinkHost? host, PrivacyScreenStore? store}) {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    if (host == null) {
      ClaudeSdkTools.unregister(name);
      return;
    }
    ClaudeSdkTools.register(
      tool(host: host, store: store ?? PrivacyScreenStore.instance),
    );
  }

  @visibleForTesting
  static ClaudeSdkTool tool({
    required LinkHost host,
    PrivacyScreenStore? store,
    ModelProviders? providers,
  }) {
    final resolvedStore = store ?? PrivacyScreenStore.instance;
    return ClaudeSdkTool(
      name: name,
      description: _description,
      inputSchema: _schema,
      kind: ToolKind.image,
      alwaysLoad: true,
      summary: (input, _) => _summary(input),
      run: (input, call) => runAction(
        input,
        call: call,
        host: host,
        store: resolvedStore,
        providers: providers,
      ),
    );
  }

  static String _summary(Map<String, Object?> input) {
    final action = _string(input['action']) ?? 'get';
    if (action == 'generate') {
      final prompt = _string(input['prompt']);
      if (prompt != null) {
        final line = prompt.split('\n').first;
        return line.length > 60 ? '${line.substring(0, 60)}…' : line;
      }
      return 'generate privacy screen';
    }
    if (action == 'set') {
      if (_string(input['html']) != null || _string(input['html_path']) != null) {
        return 'set custom HTML privacy screen';
      }
      if (_string(input['image_path']) != null) {
        return 'set custom image privacy screen';
      }
      if (input['enabled'] case final bool on) {
        return on ? 'enable privacy screen' : 'disable privacy screen';
      }
    }
    return 'privacy screen ($action)';
  }

  static const _description =
      'Inspects, toggles, customizes, or generates the desktop remote privacy '
      'screen shown on the physical monitor(s) while a paired phone is viewing '
      'or controlling this computer (excluded from remote capture so the phone '
      'still sees the real desktop underneath).\n\n'
      'Actions:\n'
      '- `get`: inspect current enabled/active/supported state, active visual, '
      'and enabled image models.\n'
      '- `generate`: generate a widescreen wallpaper with an enabled image '
      'model from `prompt` and apply it immediately as the privacy screen.\n'
      '- `set`: enable/disable the privacy screen or set a custom visual: pass '
      '`image_path` (local PNG/JPEG/WebP/GIF/BMP), OR `html` (self-contained '
      'HTML/CSS/SVG/JS document — great for live clocks, fake OS update '
      'screens, ambient animations, or custom designs on macOS even when no '
      'image model is configured), OR `html_path`, OR `title`/`subtitle` for '
      'the built-in curtain.\n'
      '- `reset`: restore the built-in BaoCode privacy screen.\n'
      '- `preview`: briefly preview the privacy screen locally on the desktop '
      'monitor (click or press Esc to close).';

  static const _schema = <String, Object?>{
    'type': 'object',
    'properties': {
      'action': {
        'type': 'string',
        'enum': ['get', 'set', 'generate', 'reset', 'preview'],
        'description':
            'Operation to perform. Defaults to "get" when omitted.',
      },
      'enabled': {
        'type': 'boolean',
        'description':
            'For "set": whether privacy screen is enabled by default during '
            'remote sessions (also toggles live if a session is active).',
      },
      'mode': {
        'type': 'string',
        'enum': ['builtin', 'image', 'html'],
        'description':
            'For "set": explicit visual mode ("builtin", "image", or "html").',
      },
      'image_path': {
        'type': 'string',
        'description':
            'For "set": path (absolute or relative to working directory) to a '
            'local image file (PNG, JPEG, WebP, GIF, BMP).',
      },
      'html': {
        'type': 'string',
        'description':
            'For "set": complete self-contained HTML/CSS/SVG/JS document to '
            'render fullscreen on macOS (e.g. minimalist clock, fake update '
            'screen, ambient scene, custom message).',
      },
      'html_path': {
        'type': 'string',
        'description':
            'For "set": path (absolute or relative to working directory) to a '
            'local HTML file.',
      },
      'fit': {
        'type': 'string',
        'enum': ['cover', 'contain'],
        'description':
            'For "set" / "generate": how custom images fit the monitor '
            '("cover" fills screen, "contain" shows full image).',
      },
      'title': {
        'type': 'string',
        'description':
            'For "set": custom heading for built-in mode (or fallback text).',
      },
      'subtitle': {
        'type': 'string',
        'description':
            'For "set": custom subtitle for built-in mode (or fallback text).',
      },
      'prompt': {
        'type': 'string',
        'description':
            'For "generate": detailed description of the privacy screen image '
            'to generate (subject, style, palette, lighting).',
      },
      'aspect_ratio': {
        'type': 'string',
        'enum': ['16:9', '16:10', '21:9', '3:2', '4:3', '1:1'],
        'description':
            'For "generate": aspect ratio of the generated screen; defaults '
            'to "16:9".',
      },
      'model': {
        'type': 'string',
        'description':
            'For "generate": optional image model reference (provider/model).',
      },
    },
  };

  @visibleForTesting
  static Future<Object> runAction(
    Map<String, Object?> input, {
    required ClaudeSdkCall call,
    required LinkHost host,
    required PrivacyScreenStore store,
    ModelProviders? providers,
  }) async {
    final action = _string(input['action']) ?? 'get';
    final screenHost = host.screenHost;
    final activeProviders = providers ?? ModelProviders.current;

    switch (action) {
      case 'get':
        await screenHost.refreshPrivacyScreenSupport();
        return jsonEncode(_statusPayload(host, activeProviders));

      case 'generate':
        final prompt = _string(input['prompt']);
        if (prompt == null) {
          throw const PrivacyScreenStoreError(
            'Provide a `prompt` describing the privacy screen image to generate.',
          );
        }
        final models = activeProviders.imageModels;
        if (models.isEmpty) {
          throw const PrivacyScreenStoreError(
            'No image generation model is enabled in Settings → Models. '
            'You can either ask the user to enable an image model there, or '
            'call `privacy_screen` with `action: "set"` and a self-contained '
            '`html` document (on macOS) / local `image_path`.',
          );
        }
        final generated = await store.generateWithImageModel(
          prompt: prompt,
          modelName: _string(input['model']),
          aspectRatio: _string(input['aspect_ratio']) ?? '16:9',
          sessionId: call.sessionId,
          cancelled: call.cancelled,
          providers: activeProviders,
        );
        final fit = _string(input['fit']) != null
            ? PrivacyScreenFit.fromName(_string(input['fit']))
            : host.privacyScreenConfig.fit;
        final nextConfig = host.privacyScreenConfig.copyWith(
          mode: PrivacyScreenMode.image,
          imagePath: generated.path,
          fit: fit,
          prompt: prompt,
        );
        host.setPrivacyScreenConfig(nextConfig);
        if (input['enabled'] != false) {
          host.setPrivacyScreenEnabled(true);
        }
        final preview = await imagePreview(
          generated.bytes,
          generated.mediaType,
        );
        final payload = {
          ..._statusPayload(host, activeProviders),
          'generatedPath': generated.path,
          'model': '${generated.modelLabel} (${generated.modelRef})',
          if (generated.revisedPrompt != null)
            'revisedPrompt': generated.revisedPrompt,
        };
        return [
          claudeSdkText(
            'Generated and applied the privacy screen image with '
            '${generated.modelLabel}.\n${jsonEncode(payload)}',
          ),
          claudeSdkImage(preview.base64, preview.type),
        ];

      case 'set':
        var config = host.privacyScreenConfig;
        var visualUpdated = false;

        final htmlContent = _string(input['html']);
        final htmlPathInput = _string(input['html_path']);
        final imagePathInput = _string(input['image_path']);
        final modeInput = _string(input['mode']);
        final fitInput = _string(input['fit']);
        final titleInput = input.containsKey('title')
            ? _string(input['title'])
            : null;
        final subtitleInput = input.containsKey('subtitle')
            ? _string(input['subtitle'])
            : null;
        final promptInput = _string(input['prompt']);

        if (htmlContent != null) {
          final savedPath = await store.saveGeneratedHtml(htmlContent);
          config = config.copyWith(
            mode: PrivacyScreenMode.html,
            htmlPath: savedPath,
            prompt: promptInput ?? config.prompt,
          );
          visualUpdated = true;
        } else if (htmlPathInput != null) {
          final resolved = _resolveLocalPath(htmlPathInput, call.cwd);
          final savedPath = await store.importHtmlFile(resolved);
          config = config.copyWith(
            mode: PrivacyScreenMode.html,
            htmlPath: savedPath,
            prompt: promptInput ?? config.prompt,
          );
          visualUpdated = true;
        } else if (imagePathInput != null) {
          final resolved = _resolveLocalPath(imagePathInput, call.cwd);
          final savedPath = await store.importImageFile(resolved);
          config = config.copyWith(
            mode: PrivacyScreenMode.image,
            imagePath: savedPath,
            prompt: promptInput ?? config.prompt,
          );
          visualUpdated = true;
        }

        if (modeInput != null && !visualUpdated) {
          config = config.copyWith(mode: PrivacyScreenMode.fromName(modeInput));
        }
        if (fitInput != null) {
          config = config.copyWith(fit: PrivacyScreenFit.fromName(fitInput));
        }
        if (input.containsKey('title')) {
          config = config.copyWith(
            title: titleInput,
            clearTitle: titleInput == null,
          );
        }
        if (input.containsKey('subtitle')) {
          config = config.copyWith(
            subtitle: subtitleInput,
            clearSubtitle: subtitleInput == null,
          );
        }

        host.setPrivacyScreenConfig(config);
        if (input['enabled'] case final bool enabled) {
          host.setPrivacyScreenEnabled(enabled);
        } else if (visualUpdated) {
          host.setPrivacyScreenEnabled(true);
        }
        await screenHost.refreshPrivacyScreenSupport();
        return jsonEncode(_statusPayload(host, activeProviders));

      case 'reset':
        host.setPrivacyScreenConfig(PrivacyScreenConfig.defaults);
        if (input['enabled'] case final bool enabled) {
          host.setPrivacyScreenEnabled(enabled);
        }
        await screenHost.refreshPrivacyScreenSupport();
        return jsonEncode(_statusPayload(host, activeProviders));

      case 'preview':
        final shown = await screenHost.previewPrivacyScreen();
        return jsonEncode({
          'previewing': shown,
          ..._statusPayload(host, activeProviders),
        });

      default:
        throw PrivacyScreenStoreError(
          'Unknown action "$action". Use get, set, generate, reset, or preview.',
        );
    }
  }

  static Map<String, Object?> _statusPayload(
    LinkHost host,
    ModelProviders providers,
  ) {
    final screenHost = host.screenHost;
    return {
      'enabled': host.privacyScreenEnabled,
      'active': screenHost.privacyScreenActive,
      'supported': screenHost.privacyScreenSupported,
      'sessionActive': screenHost.isActive,
      'config': host.privacyScreenConfig.toJson(),
      'availableImageModels': [
        for (final (:provider, :model) in providers.imageModels)
          {
            'ref': modelRef(provider.id, model.id),
            'name': model.displayName,
            'provider': provider.name,
          },
      ],
    };
  }

  static String _resolveLocalPath(String rawPath, String cwd) {
    final cleaned = nativePath(rawPath, p.context);
    if (p.isAbsolute(cleaned)) return p.normalize(cleaned);
    final base = RemoteLocation.isRemote(cwd) ? Directory.current.path : cwd;
    return p.normalize(p.join(base, cleaned));
  }

  static String? _string(Object? value) => switch (value) {
    final String text when text.trim().isNotEmpty => text.trim(),
    _ => null,
  };
}
