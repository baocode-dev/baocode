import 'package:flutter/foundation.dart';

/// Describes a physical or virtual monitor available on the host desktop.
@immutable
class ScreenDisplay {
  const ScreenDisplay({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    this.scale = 1.0,
    this.x = 0,
    this.y = 0,
    this.primary = false,
    this.active = false,
  });

  /// Platform display identifier (non-negative integer; encoded as u16 on wire).
  final int id;

  /// Human-readable monitor name (e.g. "Built-in Retina Display").
  final String name;

  /// Logical width in points / pixels (positive).
  final int width;

  /// Logical height in points / pixels (positive).
  final int height;

  /// Backing display scale factor (e.g. 2.0 on Retina / 1.5 at 150% DPI).
  final double scale;

  /// Horizontal origin in the virtual desktop coordinate space.
  final int x;

  /// Vertical origin in the virtual desktop coordinate space.
  final int y;

  /// Whether this is the OS primary display.
  final bool primary;

  /// Whether this display currently hosts the active BaoCode window.
  final bool active;

  double get aspectRatio => height > 0 ? width / height : 16 / 9;

  factory ScreenDisplay.fromMap(Map<Object?, Object?> map) {
    return ScreenDisplay(
      id: (map['id'] as num?)?.toInt() ?? 0,
      name: map['name'] as String? ?? '',
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      scale: (map['scale'] as num?)?.toDouble() ?? 1.0,
      x: (map['x'] as num?)?.toInt() ?? 0,
      y: (map['y'] as num?)?.toInt() ?? 0,
      primary: map['primary'] as bool? ?? false,
      active: map['active'] as bool? ?? false,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'width': width,
    'height': height,
    'scale': scale,
    'x': x,
    'y': y,
    'primary': primary,
    'active': active,
  };

  ScreenDisplay copyWith({
    int? id,
    String? name,
    int? width,
    int? height,
    double? scale,
    int? x,
    int? y,
    bool? primary,
    bool? active,
  }) {
    return ScreenDisplay(
      id: id ?? this.id,
      name: name ?? this.name,
      width: width ?? this.width,
      height: height ?? this.height,
      scale: scale ?? this.scale,
      x: x ?? this.x,
      y: y ?? this.y,
      primary: primary ?? this.primary,
      active: active ?? this.active,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenDisplay &&
      other.id == id &&
      other.name == name &&
      other.width == width &&
      other.height == height &&
      other.scale == scale &&
      other.x == x &&
      other.y == y &&
      other.primary == primary &&
      other.active == active;

  @override
  int get hashCode =>
      Object.hash(id, name, width, height, scale, x, y, primary, active);

  @override
  String toString() =>
      'ScreenDisplay(id: $id, name: $name, ${width}x$height@${scale}x, '
      'origin: ($x,$y), primary: $primary, active: $active)';
}

/// A supported OS display resolution mode for a desktop monitor.
@immutable
class ScreenDisplayMode {
  const ScreenDisplayMode({
    required this.width,
    required this.height,
    this.scale = 1.0,
    this.refreshHz = 0,
    this.current = false,
  });

  final int width;
  final int height;
  final double scale;
  final int refreshHz;
  final bool current;

  String get label => '$width×$height';

  factory ScreenDisplayMode.fromMap(Map<Object?, Object?> map) {
    return ScreenDisplayMode(
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      scale: (map['scale'] as num?)?.toDouble() ?? 1.0,
      refreshHz: (map['refreshHz'] as num?)?.toInt() ?? 0,
      current: map['current'] as bool? ?? false,
    );
  }

  Map<String, Object?> toJson() => {
    'width': width,
    'height': height,
    'scale': scale,
    'refreshHz': refreshHz,
    'current': current,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenDisplayMode &&
      other.width == width &&
      other.height == height &&
      other.scale == scale &&
      other.refreshHz == refreshHz &&
      other.current == current;

  @override
  int get hashCode => Object.hash(width, height, scale, refreshHz, current);

  @override
  String toString() =>
      'ScreenDisplayMode(${width}x$height@${refreshHz}Hz, scale: $scale, current: $current)';
}

/// OS-level permissions needed by the desktop host for screen capture and input.
@immutable
class ScreenPermissions {
  const ScreenPermissions({
    required this.screen,
    required this.input,
    required this.platform,
  });

  static const unsupported = ScreenPermissions(
    screen: false,
    input: false,
    platform: 'unknown',
  );

  /// Whether screen capture permission is granted.
  final bool screen;

  /// Whether input injection / accessibility permission is granted.
  final bool input;

  /// Platform identifier reported by native code (`macos`, `windows`, `linux`,
  /// `ios`, `android`).
  final String platform;

  bool get canView => screen;
  bool get canControl => screen && input;

  factory ScreenPermissions.fromMap(Map<Object?, Object?> map) {
    return ScreenPermissions(
      screen: map['screen'] as bool? ?? false,
      input: map['input'] as bool? ?? false,
      platform: map['platform'] as String? ?? 'unknown',
    );
  }

  Map<String, Object?> toJson() => {
    'screen': screen,
    'input': input,
    'platform': platform,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenPermissions &&
      other.screen == screen &&
      other.input == input &&
      other.platform == platform;

  @override
  int get hashCode => Object.hash(screen, input, platform);

  @override
  String toString() =>
      'ScreenPermissions(screen: $screen, input: $input, platform: $platform)';
}

/// Status of the optional headless virtual display driver on the host OS
/// (Windows MttVDD + BaoCodeVdd auto-toggle service).
@immutable
class VirtualDisplayStatus {
  const VirtualDisplayStatus({
    required this.supported,
    required this.installed,
    required this.serviceRunning,
    required this.enabled,
  });

  static const unsupported = VirtualDisplayStatus(
    supported: false,
    installed: false,
    serviceRunning: false,
    enabled: false,
  );

  /// Whether this host platform supports managed virtual displays.
  final bool supported;

  /// Whether the virtual display driver device node is installed.
  final bool installed;

  /// Whether the privileged auto-toggle service is running and reachable.
  final bool serviceRunning;

  /// Whether the virtual display device node is currently enabled.
  final bool enabled;

  /// Whether BaoCode can automatically enable/disable the virtual display
  /// without UAC prompts.
  bool get readyForAutoToggle => supported && installed && serviceRunning;

  factory VirtualDisplayStatus.fromMap(Map<Object?, Object?> map) {
    return VirtualDisplayStatus(
      supported: map['supported'] as bool? ?? false,
      installed: map['installed'] as bool? ?? false,
      serviceRunning: map['serviceRunning'] as bool? ?? false,
      enabled: map['enabled'] as bool? ?? false,
    );
  }

  Map<String, Object?> toJson() => {
    'supported': supported,
    'installed': installed,
    'serviceRunning': serviceRunning,
    'enabled': enabled,
  };

  @override
  bool operator ==(Object other) =>
      other is VirtualDisplayStatus &&
      other.supported == supported &&
      other.installed == installed &&
      other.serviceRunning == serviceRunning &&
      other.enabled == enabled;

  @override
  int get hashCode =>
      Object.hash(supported, installed, serviceRunning, enabled);

  @override
  String toString() =>
      'VirtualDisplayStatus(supported: $supported, installed: $installed, '
      'serviceRunning: $serviceRunning, enabled: $enabled)';
}

/// Result of an install / uninstall / enable / disable virtual display action.
@immutable
class VirtualDisplayActionResult {
  const VirtualDisplayActionResult({required this.ok, this.error});

  static const unsupported = VirtualDisplayActionResult(
    ok: false,
    error: 'unsupported',
  );

  final bool ok;
  final String? error;

  factory VirtualDisplayActionResult.fromMap(Map<Object?, Object?> map) {
    return VirtualDisplayActionResult(
      ok: map['ok'] as bool? ?? false,
      error: map['error'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is VirtualDisplayActionResult &&
      other.ok == ok &&
      other.error == error;

  @override
  int get hashCode => Object.hash(ok, error);

  @override
  String toString() => 'VirtualDisplayActionResult(ok: $ok, error: $error)';
}

/// Operating mode of a remote screen stream.
enum ScreenMode {
  /// Low-bandwidth preview card embedded in chat.
  preview,

  /// High-definition, low-latency interactive remote desktop control.
  control;

  static ScreenMode fromName(String? name) {
    if (name == 'control') return ScreenMode.control;
    return ScreenMode.preview;
  }
}

/// Network path classification used to select bandwidth-appropriate defaults.
enum ScreenLinkPath {
  /// Direct local-network connection.
  lan,

  /// Direct internet connection (NAT hole-punched or publicly reachable).
  direct,

  /// Encrypted relay fallback.
  relay;

  static ScreenLinkPath fromName(String? name) {
    switch (name) {
      case 'lan':
        return ScreenLinkPath.lan;
      case 'direct':
        return ScreenLinkPath.direct;
      case 'relay':
      default:
        return ScreenLinkPath.relay;
    }
  }
}

/// Encoder target parameters for a screen stream.
@immutable
class ScreenStreamProfile {
  const ScreenStreamProfile({
    required this.maxWidth,
    required this.maxHeight,
    required this.fps,
    required this.bitrateKbps,
  });

  // Preview presets (longest edge, fps, kbps) matching the design table.
  static const previewLan = ScreenStreamProfile(
    maxWidth: 720,
    maxHeight: 720,
    fps: 10,
    bitrateKbps: 600,
  );
  static const previewDirect = ScreenStreamProfile(
    maxWidth: 720,
    maxHeight: 720,
    fps: 8,
    bitrateKbps: 450,
  );
  static const previewRelay = ScreenStreamProfile(
    maxWidth: 640,
    maxHeight: 640,
    fps: 5,
    bitrateKbps: 300,
  );

  // Control presets (longest edge, fps, kbps) matching the design table.
  static const controlLan = ScreenStreamProfile(
    maxWidth: 1920,
    maxHeight: 1920,
    fps: 60,
    bitrateKbps: 6000,
  );
  static const controlDirect = ScreenStreamProfile(
    maxWidth: 1600,
    maxHeight: 1600,
    fps: 30,
    bitrateKbps: 3000,
  );
  static const controlRelay = ScreenStreamProfile(
    maxWidth: 1280,
    maxHeight: 1280,
    fps: 24,
    bitrateKbps: 1500,
  );

  /// Returns the default stream profile for the given [mode] and [path].
  static ScreenStreamProfile preset(ScreenMode mode, ScreenLinkPath path) {
    return switch ((mode, path)) {
      (ScreenMode.preview, ScreenLinkPath.lan) => previewLan,
      (ScreenMode.preview, ScreenLinkPath.direct) => previewDirect,
      (ScreenMode.preview, ScreenLinkPath.relay) => previewRelay,
      (ScreenMode.control, ScreenLinkPath.lan) => controlLan,
      (ScreenMode.control, ScreenLinkPath.direct) => controlDirect,
      (ScreenMode.control, ScreenLinkPath.relay) => controlRelay,
    };
  }

  final int maxWidth;
  final int maxHeight;
  final int fps;
  final int bitrateKbps;

  factory ScreenStreamProfile.fromJson(Map<Object?, Object?> map) {
    return ScreenStreamProfile(
      maxWidth: (map['maxWidth'] as num?)?.toInt() ?? 1280,
      maxHeight: (map['maxHeight'] as num?)?.toInt() ?? 720,
      fps: (map['fps'] as num?)?.toInt() ?? 15,
      bitrateKbps: (map['bitrateKbps'] as num?)?.toInt() ?? 1000,
    );
  }

  Map<String, Object?> toJson() => {
    'maxWidth': maxWidth,
    'maxHeight': maxHeight,
    'fps': fps,
    'bitrateKbps': bitrateKbps,
  };

  ScreenStreamProfile copyWith({
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
  }) {
    return ScreenStreamProfile(
      maxWidth: maxWidth ?? this.maxWidth,
      maxHeight: maxHeight ?? this.maxHeight,
      fps: fps ?? this.fps,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenStreamProfile &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight &&
      other.fps == fps &&
      other.bitrateKbps == bitrateKbps;

  @override
  int get hashCode => Object.hash(maxWidth, maxHeight, fps, bitrateKbps);

  @override
  String toString() =>
      'ScreenStreamProfile(${maxWidth}x$maxHeight @ ${fps}fps, ${bitrateKbps}kbps)';
}

/// Optional runtime statistics attached to [ScreenHostStatus].
@immutable
class ScreenStreamStats {
  const ScreenStreamStats({
    this.fps = 0,
    this.bitrateKbps = 0,
    this.rttMs,
    this.droppedFrames = 0,
    this.sentFrames = 0,
    this.width = 0,
    this.height = 0,
  });

  final double fps;
  final int bitrateKbps;
  final int? rttMs;
  final int droppedFrames;
  final int sentFrames;
  final int width;
  final int height;

  factory ScreenStreamStats.fromJson(Map<Object?, Object?> map) {
    return ScreenStreamStats(
      fps: (map['fps'] as num?)?.toDouble() ?? 0,
      bitrateKbps: (map['bitrateKbps'] as num?)?.toInt() ?? 0,
      rttMs: (map['rttMs'] as num?)?.toInt(),
      droppedFrames: (map['droppedFrames'] as num?)?.toInt() ?? 0,
      sentFrames: (map['sentFrames'] as num?)?.toInt() ?? 0,
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toJson() => {
    'fps': fps,
    'bitrateKbps': bitrateKbps,
    if (rttMs != null) 'rttMs': rttMs,
    'droppedFrames': droppedFrames,
    'sentFrames': sentFrames,
    'width': width,
    'height': height,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenStreamStats &&
      other.fps == fps &&
      other.bitrateKbps == bitrateKbps &&
      other.rttMs == rttMs &&
      other.droppedFrames == droppedFrames &&
      other.sentFrames == sentFrames &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(
    fps,
    bitrateKbps,
    rttMs,
    droppedFrames,
    sentFrames,
    width,
    height,
  );
}

/// Optional cursor metadata reported in [ScreenHostStatus].
@immutable
class ScreenCursorState {
  const ScreenCursorState({required this.visible, this.x, this.y});

  final bool visible;
  final double? x;
  final double? y;

  factory ScreenCursorState.fromJson(Map<Object?, Object?> map) {
    return ScreenCursorState(
      visible: map['visible'] as bool? ?? true,
      x: (map['x'] as num?)?.toDouble(),
      y: (map['y'] as num?)?.toDouble(),
    );
  }

  Map<String, Object?> toJson() => {
    'visible': visible,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenCursorState &&
      other.visible == visible &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(visible, x, y);
}

/// Visual source shown on the desktop physical monitor(s) while a remote
/// privacy screen is active.
enum PrivacyScreenMode {
  /// Built-in dark BaoCode privacy curtain with status text.
  builtin,

  /// User-selected or AI-generated raster image (PNG, JPEG, WebP, GIF, BMP).
  image,

  /// Self-contained custom or agent-generated HTML/CSS/SVG page (macOS;
  /// falls back to [image] or [builtin] on platforms without native web overlay).
  html;

  static PrivacyScreenMode fromName(String? name) => switch (name) {
    'image' => PrivacyScreenMode.image,
    'html' => PrivacyScreenMode.html,
    _ => PrivacyScreenMode.builtin,
  };
}

/// How a custom privacy screen image is fitted onto each physical monitor.
enum PrivacyScreenFit {
  /// Aspect-fill covering the entire monitor with no letterbox bars.
  cover,

  /// Aspect-fit preserving the entire image over a black background.
  contain;

  static PrivacyScreenFit fromName(String? name) => switch (name) {
    'contain' => PrivacyScreenFit.contain,
    _ => PrivacyScreenFit.cover,
  };
}

/// User-customizable appearance configuration for the remote privacy screen.
@immutable
class PrivacyScreenConfig {
  const PrivacyScreenConfig({
    this.mode = PrivacyScreenMode.builtin,
    this.imagePath,
    this.htmlPath,
    this.fit = PrivacyScreenFit.cover,
    this.title,
    this.subtitle,
    this.prompt,
  });

  static const defaults = PrivacyScreenConfig();

  final PrivacyScreenMode mode;
  final String? imagePath;
  final String? htmlPath;
  final PrivacyScreenFit fit;
  final String? title;
  final String? subtitle;
  final String? prompt;

  bool get isCustom =>
      mode != PrivacyScreenMode.builtin ||
      (title != null && title!.trim().isNotEmpty) ||
      (subtitle != null && subtitle!.trim().isNotEmpty);

  factory PrivacyScreenConfig.fromJson(Map<Object?, Object?> map) {
    String? nonEmpty(Object? raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    return PrivacyScreenConfig(
      mode: PrivacyScreenMode.fromName(map['mode'] as String?),
      imagePath: nonEmpty(map['imagePath']),
      htmlPath: nonEmpty(map['htmlPath']),
      fit: PrivacyScreenFit.fromName(map['fit'] as String?),
      title: nonEmpty(map['title']),
      subtitle: nonEmpty(map['subtitle']),
      prompt: nonEmpty(map['prompt']),
    );
  }

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    if (imagePath != null && imagePath!.isNotEmpty) 'imagePath': imagePath,
    if (htmlPath != null && htmlPath!.isNotEmpty) 'htmlPath': htmlPath,
    'fit': fit.name,
    if (title != null && title!.isNotEmpty) 'title': title,
    if (subtitle != null && subtitle!.isNotEmpty) 'subtitle': subtitle,
    if (prompt != null && prompt!.isNotEmpty) 'prompt': prompt,
  };

  PrivacyScreenConfig copyWith({
    PrivacyScreenMode? mode,
    String? imagePath,
    bool clearImagePath = false,
    String? htmlPath,
    bool clearHtmlPath = false,
    PrivacyScreenFit? fit,
    String? title,
    bool clearTitle = false,
    String? subtitle,
    bool clearSubtitle = false,
    String? prompt,
    bool clearPrompt = false,
  }) {
    return PrivacyScreenConfig(
      mode: mode ?? this.mode,
      imagePath: clearImagePath ? null : (imagePath ?? this.imagePath),
      htmlPath: clearHtmlPath ? null : (htmlPath ?? this.htmlPath),
      fit: fit ?? this.fit,
      title: clearTitle ? null : (title ?? this.title),
      subtitle: clearSubtitle ? null : (subtitle ?? this.subtitle),
      prompt: clearPrompt ? null : (prompt ?? this.prompt),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PrivacyScreenConfig &&
      other.mode == mode &&
      other.imagePath == imagePath &&
      other.htmlPath == htmlPath &&
      other.fit == fit &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.prompt == prompt;

  @override
  int get hashCode =>
      Object.hash(mode, imagePath, htmlPath, fit, title, subtitle, prompt);

  @override
  String toString() =>
      'PrivacyScreenConfig(mode: ${mode.name}, fit: ${fit.name}, '
      'imagePath: $imagePath, htmlPath: $htmlPath)';
}

/// Status snapshot sent from the host to the client via `0x02 StatusJson`.
@immutable
class ScreenHostStatus {
  const ScreenHostStatus({
    required this.displays,
    required this.activeDisplay,
    this.locked = false,
    this.canControl = false,
    this.localInputActive = false,
    this.privacyScreen,
    this.stats,
    this.cursor,
    this.mode,
  });

  final List<ScreenDisplay> displays;
  final int activeDisplay;
  final bool locked;
  final bool canControl;

  /// Whether the local desktop user recently moved the mouse or pressed a key,
  /// causing remote input injection to yield temporarily.
  final bool localInputActive;

  /// Whether the desktop physical monitor privacy screen is currently active
  /// during this session (null if omitted by an older host).
  final bool? privacyScreen;

  final ScreenStreamStats? stats;
  final ScreenCursorState? cursor;
  final ScreenMode? mode;

  factory ScreenHostStatus.fromJson(Map<Object?, Object?> map) {
    final rawDisplays = map['displays'];
    final displays = <ScreenDisplay>[
      if (rawDisplays is List)
        for (final item in rawDisplays)
          if (item is Map) ScreenDisplay.fromMap(item),
    ];
    final rawStats = map['stats'];
    final rawCursor = map['cursor'];
    final rawMode = map['mode'] as String?;
    return ScreenHostStatus(
      displays: List.unmodifiable(displays),
      activeDisplay: (map['activeDisplay'] as num?)?.toInt() ?? 0,
      locked: map['locked'] as bool? ?? false,
      canControl: map['canControl'] as bool? ?? false,
      localInputActive: map['localInputActive'] as bool? ?? false,
      privacyScreen: map['privacyScreen'] as bool?,
      stats: rawStats is Map ? ScreenStreamStats.fromJson(rawStats) : null,
      cursor: rawCursor is Map ? ScreenCursorState.fromJson(rawCursor) : null,
      mode: rawMode == null ? null : ScreenMode.fromName(rawMode),
    );
  }

  Map<String, Object?> toJson() => {
    'displays': [for (final d in displays) d.toJson()],
    'activeDisplay': activeDisplay,
    'locked': locked,
    'canControl': canControl,
    if (localInputActive) 'localInputActive': true,
    if (privacyScreen != null) 'privacyScreen': privacyScreen,
    if (stats != null) 'stats': stats!.toJson(),
    if (cursor != null) 'cursor': cursor!.toJson(),
    if (mode != null) 'mode': mode!.name,
  };

  ScreenHostStatus copyWith({
    List<ScreenDisplay>? displays,
    int? activeDisplay,
    bool? locked,
    bool? canControl,
    bool? localInputActive,
    bool? privacyScreen,
    ScreenStreamStats? stats,
    ScreenCursorState? cursor,
    ScreenMode? mode,
  }) {
    return ScreenHostStatus(
      displays: displays ?? this.displays,
      activeDisplay: activeDisplay ?? this.activeDisplay,
      locked: locked ?? this.locked,
      canControl: canControl ?? this.canControl,
      localInputActive: localInputActive ?? this.localInputActive,
      privacyScreen: privacyScreen ?? this.privacyScreen,
      stats: stats ?? this.stats,
      cursor: cursor ?? this.cursor,
      mode: mode ?? this.mode,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenHostStatus &&
      listEquals(other.displays, displays) &&
      other.activeDisplay == activeDisplay &&
      other.locked == locked &&
      other.canControl == canControl &&
      other.localInputActive == localInputActive &&
      other.privacyScreen == privacyScreen &&
      other.stats == stats &&
      other.cursor == cursor &&
      other.mode == mode;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(displays),
    activeDisplay,
    locked,
    canControl,
    localInputActive,
    privacyScreen,
    stats,
    cursor,
    mode,
  );
}

/// Stream configuration request sent from client to host via `0x11 StreamConfigJson`.
@immutable
class ScreenStreamConfig {
  const ScreenStreamConfig({
    this.mode,
    this.displayId,
    this.maxWidth,
    this.maxHeight,
    this.fps,
    this.bitrateKbps,
    this.forceIdr = false,
    this.privacyScreen,
  });

  factory ScreenStreamConfig.fromProfile({
    required ScreenMode mode,
    required ScreenStreamProfile profile,
    int? displayId,
    bool forceIdr = false,
    bool? privacyScreen,
  }) {
    return ScreenStreamConfig(
      mode: mode,
      displayId: displayId,
      maxWidth: profile.maxWidth,
      maxHeight: profile.maxHeight,
      fps: profile.fps,
      bitrateKbps: profile.bitrateKbps,
      forceIdr: forceIdr,
      privacyScreen: privacyScreen,
    );
  }

  final ScreenMode? mode;
  final int? displayId;
  final int? maxWidth;
  final int? maxHeight;
  final int? fps;
  final int? bitrateKbps;
  final bool forceIdr;
  final bool? privacyScreen;

  /// Whether this config specifies any encoder profile override field.
  bool get hasProfileOverride =>
      maxWidth != null ||
      maxHeight != null ||
      fps != null ||
      bitrateKbps != null;

  factory ScreenStreamConfig.fromJson(Map<Object?, Object?> map) {
    final rawMode = map['mode'] as String?;
    return ScreenStreamConfig(
      mode: rawMode == null ? null : ScreenMode.fromName(rawMode),
      displayId: (map['displayId'] as num?)?.toInt(),
      maxWidth: (map['maxWidth'] as num?)?.toInt(),
      maxHeight: (map['maxHeight'] as num?)?.toInt(),
      fps: (map['fps'] as num?)?.toInt(),
      bitrateKbps: (map['bitrateKbps'] as num?)?.toInt(),
      forceIdr: map['forceIdr'] as bool? ?? false,
      privacyScreen: map['privacyScreen'] as bool?,
    );
  }

  Map<String, Object?> toJson() => {
    if (mode != null) 'mode': mode!.name,
    if (displayId != null) 'displayId': displayId,
    if (maxWidth != null) 'maxWidth': maxWidth,
    if (maxHeight != null) 'maxHeight': maxHeight,
    if (fps != null) 'fps': fps,
    if (bitrateKbps != null) 'bitrateKbps': bitrateKbps,
    if (forceIdr) 'forceIdr': true,
    if (privacyScreen != null) 'privacyScreen': privacyScreen,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenStreamConfig &&
      other.mode == mode &&
      other.displayId == displayId &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight &&
      other.fps == fps &&
      other.bitrateKbps == bitrateKbps &&
      other.forceIdr == forceIdr &&
      other.privacyScreen == privacyScreen;

  @override
  int get hashCode => Object.hash(
    mode,
    displayId,
    maxWidth,
    maxHeight,
    fps,
    bitrateKbps,
    forceIdr,
    privacyScreen,
  );
}

/// Result returned by native `startCapture`.
@immutable
class ScreenCaptureResult {
  const ScreenCaptureResult({
    required this.ok,
    this.width = 0,
    this.height = 0,
    this.error,
  });

  final bool ok;
  final int width;
  final int height;
  final String? error;

  factory ScreenCaptureResult.fromMap(Map<Object?, Object?> map) {
    return ScreenCaptureResult(
      ok: map['ok'] as bool? ?? false,
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      error: map['error'] as String?,
    );
  }

  Map<String, Object?> toMap() => {
    'ok': ok,
    'width': width,
    'height': height,
    if (error != null) 'error': error,
  };

  @override
  bool operator ==(Object other) =>
      other is ScreenCaptureResult &&
      other.ok == ok &&
      other.width == width &&
      other.height == height &&
      other.error == error;

  @override
  int get hashCode => Object.hash(ok, width, height, error);
}

/// Handle returned by native `createViewer` identifying a decoder and its
/// Flutter texture.
@immutable
class ScreenViewerHandle {
  const ScreenViewerHandle({required this.viewerId, required this.textureId});

  final int viewerId;
  final int textureId;

  factory ScreenViewerHandle.fromMap(Map<Object?, Object?> map) {
    return ScreenViewerHandle(
      viewerId: (map['viewerId'] as num?)?.toInt() ?? 0,
      textureId: (map['textureId'] as num?)?.toInt() ?? -1,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenViewerHandle &&
      other.viewerId == viewerId &&
      other.textureId == textureId;

  @override
  int get hashCode => Object.hash(viewerId, textureId);
}

/// An encoded Annex-B H.264 access unit emitted by the native host encoder or
/// fed into the native viewer decoder.
@immutable
class EncodedVideoFrame {
  const EncodedVideoFrame({
    required this.flags,
    required this.width,
    required this.height,
    required this.tsMs,
    required this.nalBytes,
  });

  /// Bit 0: frame is an IDR keyframe.
  static const int flagIdr = 0x01;

  /// Bit 1: payload contains SPS/PPS parameter sets.
  static const int flagHasSpsPps = 0x02;

  /// Bit 2: frame was captured in interactive control mode (0 = preview).
  static const int flagControlMode = 0x04;

  final int flags;
  final int width;
  final int height;
  final int tsMs;
  final Uint8List nalBytes;

  bool get isIdr => (flags & flagIdr) != 0;
  bool get hasSpsPps => (flags & flagHasSpsPps) != 0;
  bool get isControlMode => (flags & flagControlMode) != 0;

  @override
  bool operator ==(Object other) =>
      other is EncodedVideoFrame &&
      other.flags == flags &&
      other.width == width &&
      other.height == height &&
      other.tsMs == tsMs &&
      _bytesEqual(other.nalBytes, nalBytes);

  @override
  int get hashCode =>
      Object.hash(flags, width, height, tsMs, Object.hashAll(nalBytes));

  @override
  String toString() =>
      'EncodedVideoFrame(${width}x$height, flags: 0x${flags.toRadixString(16)}, '
      'tsMs: $tsMs, bytes: ${nalBytes.length})';
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
