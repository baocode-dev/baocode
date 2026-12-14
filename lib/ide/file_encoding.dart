import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../settings/user_settings.dart';
import '../window/app_windows.dart' show WindowDelegate;
import 'file_service.dart' show TextEncodingInfo, TextEncodings;
import 'ide_quick_input.dart';

/// Where per-file encoding picks are kept ([FileEncodingOverrides]): in the
/// app's global storage, path to canonical encoding id.
const fileEncodingsKey = 'editor.fileEncodings';

/// Default file encoding and auto-guessing settings, matching VS Code's
/// `files.encoding` and `files.autoGuessEncoding` in `settings.json`.
abstract final class FileEncodingSettings {
  static const encodingKey = 'files.encoding';
  static const autoGuessKey = 'files.autoGuessEncoding';
  static const commandId = 'workbench.action.editor.changeEncoding';

  /// Default character encoding used when reading/writing files (`utf8` by
  /// default).
  static final ValueNotifier<String> defaultEncoding = ValueNotifier(
    TextEncodings.utf8Id,
  );

  /// Whether to automatically guess legacy encodings when opening non-UTF-8
  /// files (enabled by default so GBK, Shift JIS, Big5, etc. open cleanly).
  static final ValueNotifier<bool> autoGuess = ValueNotifier(true);

  static UserSettings? _settings;

  static String parseEncoding(Object? value) =>
      value is String ? TextEncodings.normalizeId(value) : TextEncodings.utf8Id;

  static bool parseAutoGuess(Object? value) => value != false;

  /// Follows [settings] now and whenever `settings.json` changes.
  static void follow(UserSettings settings) {
    _settings = settings;
    void update() {
      defaultEncoding.value = parseEncoding(settings[encodingKey]);
      autoGuess.value = parseAutoGuess(settings[autoGuessKey]);
    }

    update();
    settings.addListener(update);
  }

  /// Sets `files.encoding` and persists it to `settings.json`.
  static void setDefaultEncoding(String encodingId) {
    final normalized = TextEncodings.normalizeId(encodingId);
    defaultEncoding.value = normalized;
    final settings = _settings;
    if (settings == null) return;
    unawaited(
      settings
          .update(
            encodingKey,
            normalized == TextEncodings.utf8Id ? null : normalized,
          )
          .catchError(
            (Object error) => debugPrint('$encodingKey not kept: $error'),
          ),
    );
  }

  /// Sets `files.autoGuessEncoding` and persists it to `settings.json`.
  static void setAutoGuess(bool enabled) {
    autoGuess.value = enabled;
    final settings = _settings;
    if (settings == null) return;
    unawaited(
      settings
          .update(autoGuessKey, enabled ? null : false)
          .catchError(
            (Object error) => debugPrint('$autoGuessKey not kept: $error'),
          ),
    );
  }
}

/// Per-file encoding overrides picked by the user ("Reopen with Encoding" /
/// "Save with Encoding"), shared across the IDE and chat side panel.
class FileEncodingOverrides extends ChangeNotifier {
  static final FileEncodingOverrides instance = FileEncodingOverrides();

  final Map<String, String> _overrides = {};

  /// The canonical encoding id explicitly chosen for [path], or null for
  /// auto-detection.
  String? of(String path) => _overrides[path];

  /// Sets [path]'s encoding override (null clears it back to auto-detect).
  void set(String path, String? encodingId) {
    final normalized = encodingId == null || encodingId.isEmpty
        ? null
        : TextEncodings.normalizeId(encodingId);
    if (_overrides[path] == normalized) return;
    if (normalized == null) {
      _overrides.remove(path);
    } else {
      _overrides[path] = normalized;
    }
    notifyListeners();
  }

  /// Moves a saved override when a file is renamed or moved.
  void move(String from, String to) {
    final existing = _overrides.remove(from);
    if (existing == null) return;
    _overrides[to] = existing;
    notifyListeners();
  }

  /// Restores persisted overrides from JSON.
  void load(Map<Object?, Object?>? raw) {
    _overrides.clear();
    if (raw != null) {
      for (final MapEntry(:key, :value) in raw.entries) {
        if (key is String && value is String && value.isNotEmpty) {
          final info = TextEncodings.resolve(value);
          if (info != null) _overrides[key] = info.id;
        }
      }
    }
    notifyListeners();
  }

  Map<String, String> toJson() => Map.unmodifiable(_overrides);

  void clear() {
    if (_overrides.isEmpty) return;
    _overrides.clear();
    notifyListeners();
  }
}

/// Loads persisted per-file encoding picks from [storage] and keeps them saved
/// as they change, matching [keepLanguageModes].
void keepFileEncodings(GlobalStorage storage) {
  final overrides = FileEncodingOverrides.instance;
  overrides.load(storage.get<Map<Object?, Object?>>(fileEncodingsKey));
  overrides.addListener(() {
    final picks = overrides.toJson();
    unawaited(
      storage
          .set(fileEncodingsKey, picks.isEmpty ? null : picks)
          .catchError(
            (Object error) => debugPrint('$fileEncodingsKey not kept: $error'),
          ),
    );
  });
}

/// Step 1 of VS Code's Change File Encoding picker: "Reopen with Encoding" vs
/// "Save with Encoding".
IdeQuickPick changeEncodingActionPick(
  AppLocalizations l10n, {
  required bool canReopen,
  required bool canSave,
  required VoidCallback onReopen,
  required VoidCallback onSave,
}) {
  final items = <IdeQuickPickItem>[
    if (canReopen)
      IdeQuickPickItem(
        label: l10n.encodingReopenWith,
        description: l10n.encodingReopenWithDescription,
        onAccept: onReopen,
      ),
    if (canSave)
      IdeQuickPickItem(
        label: l10n.encodingSaveWith,
        description: l10n.encodingSaveWithDescription,
        onAccept: onSave,
      ),
  ];
  return IdeQuickPick(
    items: items,
    placeholder: l10n.encodingSelectAction,
    sortByLabel: false,
    onDidAccept: (item) => item?.onAccept?.call(),
  );
}

/// Step 2 of VS Code's Change File Encoding picker: lists all supported
/// encodings in VS Code's order, with optional Auto Detect for reopening.
IdeQuickPick selectEncodingPick(
  AppLocalizations l10n, {
  required bool reopen,
  required String currentEncoding,
  required ValueChanged<String?> onSelect,
  String? guessedEncoding,
}) {
  final normalizedCurrent = TextEncodings.normalizeId(currentEncoding);
  final items = <IdeQuickPickEntry>[];
  IdeQuickPickItem? active;

  if (reopen) {
    final autoDescription = guessedEncoding != null
        ? '${TextEncodings.labelLongOf(guessedEncoding)} · ${l10n.encodingGuessed}'
        : null;
    items.add(
      IdeQuickPickItem(
        label: l10n.encodingAutoDetect,
        description: autoDescription,
        onAccept: () => onSelect(null),
      ),
    );
    items.add(const IdeQuickPickSeparator());
  }

  for (final TextEncodingInfo info in TextEncodings.all) {
    if (reopen && info.encodeOnly) continue;
    final desc = guessedEncoding == info.id && reopen
        ? '${info.id} · ${l10n.encodingGuessed}'
        : info.id;
    final item = IdeQuickPickItem(
      label: info.labelLong,
      description: desc,
      onAccept: () => onSelect(info.id),
    );
    if (info.id == normalizedCurrent) active = item;
    items.add(item);
  }

  return IdeQuickPick(
    items: items,
    placeholder: reopen
        ? l10n.encodingSelectToReopen
        : l10n.encodingSelectToSave,
    sortByLabel: false,
    matchOnDescription: true,
    activeItems: [?active],
    onDidAccept: (item) => item?.onAccept?.call(),
  );
}

/// Shows the 2-step Change File Encoding picker over the window [context] is
/// in (used by the chat side panel's file preview, mirroring
/// `changeLanguageMode`).
void changeFileEncoding(
  BuildContext context, {
  required String currentEncoding,
  required bool canReopen,
  required bool canSave,
  required ValueChanged<String?> onReopen,
  required ValueChanged<String> onSave,
  String? guessedEncoding,
}) {
  WindowDelegate? window;
  context.visitAncestorElements((element) {
    if (element is StatefulElement && element.state is WindowDelegate) {
      window = element.state as WindowDelegate;
      return false;
    }
    return true;
  });
  if (window == null) return;
  final l10n = context.l10n;

  void showList({required bool reopen}) {
    window?.showQuickPick(
      selectEncodingPick(
        l10n,
        reopen: reopen,
        currentEncoding: currentEncoding,
        guessedEncoding: guessedEncoding,
        onSelect: (id) {
          if (reopen) {
            onReopen(id);
          } else if (id != null) {
            onSave(id);
          }
        },
      ),
    );
  }

  if (canReopen && !canSave) {
    showList(reopen: true);
    return;
  }
  if (!canReopen && canSave) {
    showList(reopen: false);
    return;
  }
  if (!canReopen && !canSave) return;

  window!.showQuickPick(
    changeEncodingActionPick(
      l10n,
      canReopen: canReopen,
      canSave: canSave,
      onReopen: () => scheduleMicrotask(() => showList(reopen: true)),
      onSave: () => scheduleMicrotask(() => showList(reopen: false)),
    ),
  );
}
