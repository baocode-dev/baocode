// 曜石靛光（Obsidian Indigo）光学渲染层维护约定与修改风险提示：
// 改动 `lib/theme/optical/` 下的绘制、缓存或重绘边界策略前，请先核对以下约束与显存风险：
// 1. 显存与离屏层红线：保持 `Island`、`StashPanelView`、`OpticalHoverRim.card` 与
//    `OpticalDialogSurface` 使用 `isolateRepaints: false`，并保留 `RenderOpticalBox`
//    的逻辑高度（1600px）与物理像素（4M）安全上限；对长滚动卡片、主岛或弹窗启用动态离屏层
//    会分配大块 Metal 纹理并在滚动时重复光栅化，推高未映射显存与 GPU 占用。
// 2. 静息零开销与资源生命周期：保持静置及光标远离边缘时零帧唤醒，所有缓存的
//    `ui.Shader` / `ui.Image` 统一走延迟 GPU 回收队列，并在切主题、卸载或内存告警时释放。
// 3. 兼容性与验证：保持 `ThemeSurfaceStyle.current == null` 短路、尊重减弱动态与高对比度，
//    修改后运行 `flutter test test/theme/obsidian_indigo_theme_test.dart` 验证回归。
//
// Maintenance invariants for the Obsidian Indigo optical rendering layer:
// Before modifying rendering, caching, or RepaintBoundary behavior under
// `lib/theme/optical/`, review these invariants and confirm impact:
// 1. GPU memory & offscreen layers: keep `isolateRepaints: false` on `Island`,
//    `StashPanelView`, `OpticalHoverRim.card`, and `OpticalDialogSurface`, and
//    retain the `RenderOpticalBox` logical-height (1600px) and physical-pixel
//    (4M) caps. Promoting scrollable islands, cards, or dialogs into dynamic
//    offscreen layers allocates large Metal textures and inflates unmapped
//    graphics memory and scroll GPU cost.
// 2. Idle cost & lifecycle: preserve zero-frame idling when idle or off-rim,
//    route every cached `ui.Shader` / `ui.Image` through the deferred GPU
//    retirement queue, and release caches on theme switch, detach, or memory
//    pressure.
// 3. Compatibility & verification: keep non-optical themes short-circuited
//    when `ThemeSurfaceStyle.current == null`, respect `disableAnimations` and
//    high-contrast mode, and run `flutter test test/theme/obsidian_indigo_theme_test.dart`
//    after edits.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../base/step_clock.dart';
import 'theme_surface_style.dart';
import 'window_blur.dart';
import 'workbench_theme.dart' show WorkbenchThemeService, themeColors;

part 'optical/optical_core.dart';
part 'optical/optical_shadow_atlas.dart';
part 'optical/optical_surfaces.dart';
part 'optical/optical_hover_rim.dart';
part 'optical/optical_running_border.dart';
