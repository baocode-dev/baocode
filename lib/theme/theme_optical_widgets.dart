import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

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
