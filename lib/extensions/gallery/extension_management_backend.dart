// What the Extensions view and VSIX drops install through (VS Code's
// extension management: `getInstalled`, `install(vsix)`, `uninstall`, and
// the enablement the workbench keeps), behind an interface so the view is
// tested without the disk.

import 'dart:async';

import '../../base/cancellation.dart' show CancellationToken;
import '../vsix/target_platform.dart';
import 'gallery_models.dart';
import 'installed_extension.dart';
import 'open_vsx_client.dart';

export 'installed_extension.dart';

enum ExtensionManagementEventKind { installed, uninstalled, enablement }

/// A change of the installed extensions.
class ExtensionManagementEvent {
  const ExtensionManagementEvent(this.kind, this.id);

  final ExtensionManagementEventKind kind;

  /// The extension's id.
  final String id;

  @override
  String toString() => 'ExtensionManagementEvent(${kind.name}, $id)';
}

/// Installs, uninstalls, enables and disables extensions.
abstract interface class ExtensionManagementBackend {
  /// The installed extensions.
  Future<List<InstalledExtension>> getInstalled();

  /// Installs the .vsix at [vsixPath] (replacing another version).
  Future<InstalledExtension> install(
    String vsixPath, {
    ExtensionInstallOptions options = const ExtensionInstallOptions(),
  });

  /// Installs [id] from Open VSX: [version], else the newest compatible
  /// one ([OpenVsxGalleryInstall] does it through [install]).
  Future<InstalledExtension> installFromGallery(
    String id, {
    String? version,
    bool preRelease = false,
    CancellationToken cancel = CancellationToken.none,
  });

  Future<void> uninstall(String id);

  /// Enables or disables [id].
  Future<void> setEnabled(String id, bool enabled);

  /// Told after each change.
  Stream<ExtensionManagementEvent> get onDidChange;
}

/// [ExtensionManagementBackend.installFromGallery] as resolving the version
/// on Open VSX, downloading its .vsix (checked against its SHA-256) and
/// [ExtensionManagementBackend.install]ing it.
mixin OpenVsxGalleryInstall implements ExtensionManagementBackend {
  OpenVsxClient get gallery;

  @override
  Future<InstalledExtension> installFromGallery(
    String id, {
    String? version,
    bool preRelease = false,
    CancellationToken cancel = CancellationToken.none,
  }) async {
    final extension = version == null
        ? (await gallery.resolveCompatible(
            id,
            includePreRelease: preRelease,
            cancel: cancel,
          )).extension
        : await _versionForPlatform(id, version, cancel);
    final download = await gallery.download(extension, cancel: cancel);
    return install(
      download.path,
      options: ExtensionInstallOptions(
        preRelease: preRelease || extension.preRelease,
        fromGallery: true,
      ),
    );
  }

  /// [version] of [id], for this platform when it has a package of its
  /// own, else the universal one.
  Future<GalleryExtension> _versionForPlatform(
    String id,
    String version,
    CancellationToken cancel,
  ) async =>
      await gallery.findExtension(
        id,
        version: version,
        platform: gallery.targetPlatform,
        cancel: cancel,
      ) ??
      await gallery.getExtension(
        id,
        version: version,
        platform: ExtensionTargetPlatform.universal,
        cancel: cancel,
      );
}
