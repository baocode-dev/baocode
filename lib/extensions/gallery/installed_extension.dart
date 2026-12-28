import '../vsix/extension_manifest.dart';

/// An installed extension, as the backend reports it.
class InstalledExtension {
  const InstalledExtension({
    required this.manifest,
    required this.location,
    this.enabled = true,
    this.preRelease = false,
    this.fromGallery = true,
    this.installedAt,
  });

  final ExtensionManifestInfo manifest;

  /// Its folder.
  final String location;
  final bool enabled;

  /// Whether it tracks pre-releases (installed as one).
  final bool preRelease;

  /// Whether it came from the gallery (so updates are looked for).
  final bool fromGallery;
  final DateTime? installedAt;

  String get id => manifest.id;
  String get key => manifest.key;
  String get version => manifest.version;

  InstalledExtension copyWith({bool? enabled}) => InstalledExtension(
    manifest: manifest,
    location: location,
    enabled: enabled ?? this.enabled,
    preRelease: preRelease,
    fromGallery: fromGallery,
    installedAt: installedAt,
  );

  @override
  String toString() => 'InstalledExtension($id@$version)';
}

/// How to install (`InstallOptions`).
class ExtensionInstallOptions {
  const ExtensionInstallOptions({
    this.preRelease = false,
    this.fromGallery = false,
    this.installGivenVersion = false,
  });

  /// Installed as a pre-release: updates follow pre-releases.
  final bool preRelease;

  /// The .vsix came from the gallery (its metadata says `source: gallery`),
  /// not from the user.
  final bool fromGallery;

  /// This version, kept (pinned: not updated automatically), as Install
  /// Extension VSIX asks.
  final bool installGivenVersion;
}
