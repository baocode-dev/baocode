import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/app_platform.dart';
import '../platform/event_log.dart';
import 'frame_watch.dart';

/// The app's own side's logs: the Windows app's (windows/runner/
/// log_folder.h) and the macOS app's hang watchdog's (macos/Runner/
/// HangWatchdog.swift).
const logsChannel = MethodChannel('baocode/logs');

/// Tells the app's own side where the logs [folder] is (`setFolder`): its
/// own logs go there too (Windows' window.log, the hang reports in
/// hangs/), and the Windows app keeps it for what it writes before Dart
/// runs. On macOS and Windows, host diagnostic events are delivered to
/// [handleHostCall].
Future<void> shareLogsFolder(String folder) async {
  if (!AppPlatform.isWindows && !AppPlatform.isMacOS) return;
  logsChannel.setMethodCallHandler(handleHostCall);
  try {
    await logsChannel.invokeMethod<void>('setFolder', folder);
  } on MissingPluginException {
    // A host without the channel.
  } on PlatformException catch (error) {
    debugPrint('logs.setFolder: $error');
  }
}

/// Tells the Windows host that Flutter submitted scenes while active but
/// received no [FrameTiming] callbacks for [stalled]. The host captures an
/// off-thread stack snapshot (`hangs/present-…`) and requests a SwapChain
/// resync on visible windows. Returns whether a snapshot capture was started.
Future<bool> reportPresentStall({
  required Duration stalled,
  required int submittedFrames,
  List<int> viewIds = const [],
}) async {
  if (!AppPlatform.isWindows) return false;
  try {
    final started = await logsChannel.invokeMethod<bool>('presentStall', {
      'seconds': stalled.inMilliseconds / 1000.0,
      'frames': submittedFrames,
      if (viewIds.isNotEmpty) 'views': viewIds,
    });
    return started ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException catch (error) {
    debugPrint('logs.presentStall: $error');
    return false;
  }
}

/// Tells the Windows host that [FrameTiming] callbacks resumed so any pending
/// present-stall SwapChain resync and retry timer can be cancelled immediately.
Future<void> cancelPresentResync({
  String reason = 'frame timings resumed',
}) async {
  if (!AppPlatform.isWindows) return;
  try {
    await logsChannel.invokeMethod<void>('cancelResync', reason);
  } on MissingPluginException {
    // A host without the channel.
  } on PlatformException catch (error) {
    debugPrint('logs.cancelResync: $error');
  }
}

/// Asks the Windows host to probe its D3D11/DXGI sentinel immediately (for
/// example after a single raster frame approaching the 2 s Windows TDR limit).
/// Returns the sentinel status name, or null when unavailable.
Future<String?> probeGpu({required String reason}) async {
  if (!AppPlatform.isWindows) return null;
  try {
    return await logsChannel.invokeMethod<String>('probeGpu', {
      'reason': reason,
    });
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    debugPrint('logs.probeGpu: $error');
    return null;
  }
}

String? _lastGpuDeviceLostKey;

/// Clears host-event deduplication state between tests.
@visibleForTesting
void resetHostCallStateForTesting() {
  _lastGpuDeviceLostKey = null;
}

/// Handles host-initiated diagnostic callbacks on `baocode/logs`:
/// - `hangEnded` (macOS): main thread recovered after a watchdog hang snapshot.
/// - `gpuTopologyChanged` (Windows): DXGI factory became non-current.
/// - `gpuDeviceLost` (Windows): D3D11 device removed/hung/reset confirmed.
@visibleForTesting
Future<void> handleHostCall(MethodCall call) async {
  final arguments = call.arguments is Map ? call.arguments as Map : const {};
  switch (call.method) {
    case 'hangEnded':
      final seconds = arguments['seconds'];
      final sample = arguments['sample'];
      appEvent(
        'hang',
        [
          'answering again after '
              '${seconds is num ? seconds.toStringAsFixed(1) : '?'} s',
          if (sample is String) 'sample $sample',
          FrameWatch.describeState(),
        ].join('; '),
      );
    case 'gpuTopologyChanged':
      final adapter = arguments['adapter'];
      final reason = arguments['reason'];
      appEvent(
        'gpu',
        [
          'topology changed',
          if (adapter is String && adapter.isNotEmpty) 'adapter $adapter',
          if (reason is String && reason.isNotEmpty) 'trigger $reason',
        ].join('; '),
      );
    case 'gpuDeviceLost':
      final code = arguments['code'];
      final hresult = arguments['hresult'];
      final adapter = arguments['adapter'];
      final reason = arguments['reason'];
      final hex = hresult is int
          ? '0x${hresult.toUnsigned(32).toRadixString(16).toUpperCase().padLeft(8, '0')}'
          : null;
      final dedupKey = '${hex ?? code ?? ''}|${adapter ?? ''}';
      if (_lastGpuDeviceLostKey == dedupKey) return;
      _lastGpuDeviceLostKey = dedupKey;
      appEvent(
        'gpu',
        [
          'device lost'
              '${code is String && code.isNotEmpty ? ' ($code${hex != null ? ' $hex' : ''})' : (hex != null ? ' ($hex)' : '')}',
          if (adapter is String && adapter.isNotEmpty) 'adapter $adapter',
          if (reason is String && reason.isNotEmpty) 'trigger $reason',
        ].join('; '),
      );
      EventLog.current?.flush();
    default:
      throw MissingPluginException();
  }
}
