// The user's theme extensions: color themes and file icon themes installed
// from Open VSX or a .vsix into `<data>/extensions/`, in VS Code's layout
// (`publisher.name-version/` folders listed in `extensions.json`), so the
// folder is VS Code's as much as BaoCode's. No extension code runs: their
// `contributes.themes`, `iconThemes`, `colors` and `icons` apply to the
// workbench ([apply]).

import 'dart:async';

import 'package:path/path.dart' as p;

import '../settings/user_settings.dart';
import '../theme/file_icon_theme.dart';
import '../theme/icon_registry.dart';
import '../theme/workbench_theme.dart';
import 'adapters/theme_extension_adapter.dart';
import 'gallery/extension_management_backend.dart';
import 'gallery/open_vsx_client.dart';
import 'theme_extension_store.dart';
import 'ui/extensions_model.dart';
import 'window/json_state_store.dart';

export 'theme_extension_store.dart' show ThemeExtensionException;

/// Installs, lists and applies the theme extensions.
class ThemeExtensions
    with OpenVsxGalleryInstall
    implements ExtensionManagementBackend {
  ThemeExtensions({
    required this.directory,
    required this.gallery,
    required this.enablement,
    this.locale,
    ThemeExtensionAdapterRegistry? adapters,
  }) : adapters = adapters ?? ThemeExtensionAdapterRegistry.instance;

  /// Those of the data folder [dataDirectory]: `extensions/`, the Open VSX
  /// cache in `cache/open-vsx/` and what is disabled in
  /// `User/globalStorage/extension-enablement.json` (VS Code's key).
  factory ThemeExtensions.inDataDirectory(
    String dataDirectory, {
    String? locale,
  }) => ThemeExtensions(
    directory: p.join(dataDirectory, 'extensions'),
    gallery: OpenVsxClient(
      cacheDir: p.join(dataDirectory, 'cache', 'open-vsx'),
    ),
    enablement: JsonStateStore(
      p.join(
        dataDirectory,
        'User',
        'globalStorage',
        'extension-enablement.json',
      ),
    ),
    locale: locale,
  );

  /// `<data>/extensions/`.
  final String directory;

  @override
  final OpenVsxClient gallery;

  /// The disabled ones' ids, under [_disabledKey].
  final JsonStateStore enablement;

  /// For localized manifests (`zh-cn`): the themes' labels.
  final String? locale;

  /// Pluggable adapters translating extension settings into theme overrides.
  final ThemeExtensionAdapterRegistry adapters;

  static const _disabledKey = 'extensionsIdentifiers/disabled';

  /// The Extensions view's state, kept while the app runs.
  late final ExtensionsModel model = ExtensionsModel(
    backend: this,
    gallery: gallery,
    locale: locale,
  );

  final _changes = StreamController<ExtensionManagementEvent>.broadcast();

  @override
  Stream<ExtensionManagementEvent> get onDidChange => _changes.stream;

  /// One change of the folder at a time.
  Future<void> _queue = Future.value();

  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  late final _store = ThemeExtensionStore(directory, locale: locale);

  Set<String> get _disabled => {
    for (final id in switch (enablement.getJson(_disabledKey)) {
      final List<Object?> list => list,
      _ => const <Object?>[],
    })
      if (id is String) id.toLowerCase(),
  };

  @override
  Future<List<InstalledExtension>> getInstalled() async {
    await enablement.load();
    return _store.getInstalled(_disabled);
  }

  @override
  Future<InstalledExtension> install(
    String vsixPath, {
    ExtensionInstallOptions options = const ExtensionInstallOptions(),
  }) => _locked(() async {
    final installed = await _store.install(vsixPath, options: options);
    _changes.add(
      ExtensionManagementEvent(
        ExtensionManagementEventKind.installed,
        installed.id,
      ),
    );
    unawaited(apply());
    return installed.copyWith(enabled: !_disabled.contains(installed.key));
  });

  @override
  Future<void> uninstall(String id) => _locked(() async {
    if (!await _store.uninstall(id)) return;
    _changes.add(
      ExtensionManagementEvent(ExtensionManagementEventKind.uninstalled, id),
    );
    await apply();
  });

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    await enablement.load();
    final disabled = _disabled;
    final changed = enabled
        ? disabled.remove(id.toLowerCase())
        : disabled.add(id.toLowerCase());
    if (!changed) return;
    if (disabled.isEmpty) {
      enablement.remove(_disabledKey);
    } else {
      enablement.setJson(_disabledKey, disabled.toList()..sort());
    }
    _changes.add(
      ExtensionManagementEvent(ExtensionManagementEventKind.enablement, id),
    );
    await apply();
  }

  /// Gives the workbench the enabled extensions' themes, colors and icons.
  Future<void> apply() async {
    final manifests = [
      for (final extension in await getInstalled())
        if (extension.enabled)
          (
            id: extension.id,
            location: extension.location,
            contributes: switch (extension.manifest.manifest['contributes']) {
              final Map<Object?, Object?> map => map,
              _ => const <Object?, Object?>{},
            },
          ),
    ];
    List<({String extensionId, String location, Map<String, Object?> theme})>
    contributions(String point) => [
      for (final (:id, :location, :contributes) in manifests)
        if (contributes[point] case final List<Object?> entries)
          for (final entry in entries)
            if (entry case final Map<Object?, Object?> theme)
              (
                extensionId: id,
                location: location,
                theme: theme.cast<String, Object?>(),
              ),
    ];
    WorkbenchThemeService.instance.setExtensionColors([
      for (final (:contributes, id: _, location: _) in manifests)
        if (contributes['colors'] case final List<Object?> colors)
          [
            for (final color in colors)
              if (color is Map) color.cast<String, Object?>(),
          ],
    ]);
    IconRegistry.instance.setExtensionIcons([
      for (final (:id, :location, :contributes) in manifests)
        if (contributes['icons'] case final Map<Object?, Object?> icons)
          (
            extensionId: id,
            location: location,
            icons: icons.cast<String, Object?>(),
          ),
    ]);
    await Future.wait([
      WorkbenchThemeService.instance.setExtensionThemes(
        contributions('themes'),
      ),
      FileIconThemeService.instance.setExtensionThemes(
        contributions('iconThemes'),
      ),
    ]);
  }

  UserSettings? _settings;
  UserSettings? _themeSettings;
  WorkbenchThemeService? _themes;

  /// Follows [settings]' `workbench.iconTheme` with the file icon theme in
  /// use.
  void followIconThemeSetting(UserSettings settings) {
    if (_settings != null) return;
    _settings = settings..addListener(_followIconTheme);
    _followIconTheme();
  }

  /// Follows [settings] (`workbench.colorCustomizations`,
  /// `editor.tokenColorCustomizations`, and adapter-specific keys such as
  /// `catppuccin.*`) and applies them as overrides on [themes].
  void followThemeSettings(
    UserSettings settings,
    WorkbenchThemeService themes,
  ) {
    if (_themeSettings != null) return;
    _themeSettings = settings..addListener(_refreshThemeCustomizations);
    _themes = themes
      ..customizationsResolver = (theme) {
        final values = settings.values;
        final adapterOverrides = adapters.resolve(
          extensionId: theme.extensionId,
          themeId: theme.settingsId,
          themeLabel: theme.label,
          settings: values,
        );
        final userOverrides = ThemeCustomizations.fromUserSettings(
          values,
          themeId: theme.settingsId,
          themeLabel: theme.label,
        );
        return adapterOverrides.merge(userOverrides);
      };
    themes.refreshCustomizations();
  }

  void _refreshThemeCustomizations() => _themes?.refreshCustomizations();

  void _followIconTheme() => unawaited(
    FileIconThemeService.instance.select(
      switch (_settings?.values['workbench.iconTheme']) {
        final String id when id != FileIconThemeService.bundledId => id,
        _ => null,
      },
    ),
  );

  Future<void> dispose() async {
    _settings?.removeListener(_followIconTheme);
    _settings = null;
    _themeSettings?.removeListener(_refreshThemeCustomizations);
    _themeSettings = null;
    _themes?.customizationsResolver = null;
    _themes = null;
    model.dispose();
    gallery.dispose();
    await _changes.close();
    await enablement.dispose();
  }
}
