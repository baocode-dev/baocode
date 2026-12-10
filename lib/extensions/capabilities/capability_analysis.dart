// 声明式主题和 Agent 模式可安装；其他贡献点仍逐项报告，不运行扩展代码。

import '../adapters/theme_extension_adapter.dart';
import '../vsix/agent_mode_manifest.dart';
import '../vsix/extension_manifest.dart';
import '../vsix/vsix_reader.dart';

/// The verdict.
enum ExtensionCapabilityLevel { full, partial, unsupported }

/// What will not run.
enum CapabilityFindingKind {
  /// Its `main` or `browser` code.
  code,

  /// A `contributes` key ([CapabilityFinding.detail]) other than themes.
  contribution,
}

/// One reason for the verdict: its [kind] and what it is about ([detail]:
/// a contribution's key).
class CapabilityFinding {
  const CapabilityFinding(this.kind, [this.detail]);

  final CapabilityFindingKind kind;
  final String? detail;

  @override
  bool operator ==(Object other) =>
      other is CapabilityFinding &&
      other.kind == kind &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(kind, detail);

  @override
  String toString() =>
      'CapabilityFinding(${kind.name}${detail == null ? '' : ', $detail'})';
}

/// The verdict and its reasons.
class CapabilityReport {
  const CapabilityReport({required this.level, this.findings = const []});

  static const fullyUsable = CapabilityReport(
    level: ExtensionCapabilityLevel.full,
  );

  final ExtensionCapabilityLevel level;
  final List<CapabilityFinding> findings;

  /// Whether it may be installed: it has a theme or declarative agent modes.
  bool get installable => level != ExtensionCapabilityLevel.unsupported;

  @override
  String toString() => 'CapabilityReport(${level.name}, $findings)';
}

/// The contributions BaoCode applies.
const themeContributions = {'themes', 'iconThemes'};

/// What goes with them: the colors and icons themes refer to, and what
/// only describes the extension.
const _usedContributions = {
  ...themeContributions,
  'colors',
  'icons',
  'baoAgentModes',
};

/// Whether [manifest] contributes a color or file icon theme.
bool hasThemes(ExtensionManifestInfo manifest) =>
    switch (manifest.manifest['contributes']) {
      final Map<Object?, Object?> contributes => themeContributions.any(
        (key) => _present(contributes[key]),
      ),
      _ => false,
    };

/// A valid declarative mode contribution; its prompt is read at activation.
bool hasAgentModes(ExtensionManifestInfo manifest) =>
    agentModeDeclarations(manifest.manifest).isNotEmpty;

/// Classifies the extension whose manifest is [manifest].
CapabilityReport analyzeExtensionCapabilities(
  ExtensionManifestInfo manifest, {
  ThemeExtensionAdapterRegistry? adapters,
}) {
  final adapter = (adapters ?? ThemeExtensionAdapterRegistry.instance)
      .adapterFor(manifest.id);
  final handledContributions = adapter?.handledContributions ?? const {};
  final handlesCode = adapter?.handlesCode ?? false;
  final findings = <CapabilityFinding>[
    if (manifest.hasCode && !handlesCode)
      const CapabilityFinding(CapabilityFindingKind.code),
    if (manifest.manifest['contributes'] case final Map<Object?, Object?> c)
      for (final MapEntry(:key, :value) in c.entries)
        if (key is String &&
            !_usedContributions.contains(key) &&
            !handledContributions.contains(key) &&
            _present(value))
          if (key == 'bao' && value is Map) ...[
            for (final MapEntry(key: nested, value: data) in value.entries)
              if (nested != 'agentModes' && _present(data))
                CapabilityFinding(
                  CapabilityFindingKind.contribution,
                  'bao.$nested',
                ),
          ] else
            CapabilityFinding(CapabilityFindingKind.contribution, key),
  ];
  return CapabilityReport(
    level: !hasThemes(manifest) && !hasAgentModes(manifest)
        ? ExtensionCapabilityLevel.unsupported
        : findings.isEmpty
        ? ExtensionCapabilityLevel.full
        : ExtensionCapabilityLevel.partial,
    findings: List.unmodifiable(findings),
  );
}

/// [analyzeExtensionCapabilities] of an open package.
CapabilityReport analyzeExtensionPackage(
  ExtensionPackage package, {
  ThemeExtensionAdapterRegistry? adapters,
}) => analyzeExtensionCapabilities(package.manifest, adapters: adapters);

bool _present(Object? value) => switch (value) {
  null => false,
  final List list => list.isNotEmpty,
  final Map map => map.isNotEmpty,
  _ => true,
};
