import 'dart:async';

import 'package:baocode/notifications/attention_host.dart';
import 'package:baocode/notifications/background_host_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('protocol enum parity', () {
    test('HostRunState matches baocode.v3.HostRunState values', () {
      expect(HostRunState.onlineInteractive.protoValue, 1);
      expect(HostRunState.onlineHeadless.protoValue, 2);
      expect(HostRunState.sleeping.protoValue, 3);
      expect(HostRunState.offline.protoValue, 4);
    });

    test('GoingOfflineReason matches baocode.v3.OfflineReason values', () {
      expect(GoingOfflineReason.sleep.protoValue, 1);
      expect(GoingOfflineReason.quit.protoValue, 2);
      expect(GoingOfflineReason.restarting.protoValue, 3);
      expect(GoingOfflineReason.networkLost.protoValue, 4);
    });
  });

  group('close-last-window interception and restore', () {
    test('quits when keepAliveInBackground is disabled', () async {
      final renderChanges = <bool>[];
      var ensureCalls = 0;
      final controller = BackgroundHostController(
        keepAliveInBackground: false,
        ensureTray: () async {
          ensureCalls++;
          return true;
        },
        onRenderPaused: renderChanges.add,
      );

      final action = await controller.handleCloseLastWindow();

      expect(action, CloseLastWindowAction.quit);
      expect(controller.runState, HostRunState.onlineInteractive);
      expect(controller.isRenderPaused, isFalse);
      expect(ensureCalls, 0);
      expect(renderChanges, isEmpty);
    });

    test(
      'hides to tray, enters onlineHeadless, pauses render, and restores',
      () async {
        final renderChanges = <bool>[];
        var ensureCalls = 0;
        final controller = BackgroundHostController(
          keepAliveInBackground: true,
          ensureTray: () async {
            ensureCalls++;
            return true;
          },
          onRenderPaused: renderChanges.add,
        );

        expect(controller.runState, HostRunState.onlineInteractive);

        final first = await controller.handleCloseLastWindow();
        expect(first, CloseLastWindowAction.hideToTray);
        expect(controller.runState, HostRunState.onlineHeadless);
        expect(controller.isRenderPaused, isTrue);
        expect(ensureCalls, 1);
        expect(renderChanges, [true]);

        // Duplicate close is idempotent.
        final second = await controller.handleCloseLastWindow();
        expect(second, CloseLastWindowAction.hideToTray);
        expect(ensureCalls, 1);
        expect(renderChanges, [true]);

        // Restoring from tray resumes interactive mode and rendering.
        controller.handleOpenWindow();
        expect(controller.runState, HostRunState.onlineInteractive);
        expect(controller.isRenderPaused, isFalse);
        expect(renderChanges, [true, false]);

        // Duplicate open is idempotent.
        controller.handleOpenWindow();
        expect(renderChanges, [true, false]);
      },
    );

    test('falls back to minimize when tray icon is unavailable', () async {
      final renderChanges = <bool>[];
      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        ensureTray: () async => false,
        onRenderPaused: renderChanges.add,
      );

      final action = await controller.handleCloseLastWindow();

      expect(action, CloseLastWindowAction.minimizeFallback);
      expect(controller.runState, HostRunState.onlineInteractive);
      expect(controller.isRenderPaused, isFalse);
      expect(renderChanges, isEmpty);
    });

    test('falls back to minimize when ensureTray throws', () async {
      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        ensureTray: () async => throw StateError('tray failed'),
      );

      final action = await controller.handleCloseLastWindow();

      expect(action, CloseLastWindowAction.minimizeFallback);
      expect(controller.runState, HostRunState.onlineInteractive);
    });

    test('toggling keepAliveInBackground changes close behavior', () async {
      final controller = BackgroundHostController(keepAliveInBackground: false);

      expect(
        await controller.handleCloseLastWindow(),
        CloseLastWindowAction.quit,
      );

      controller.setKeepAliveInBackground(true);
      expect(
        await controller.handleCloseLastWindow(),
        CloseLastWindowAction.hideToTray,
      );
      expect(controller.runState, HostRunState.onlineHeadless);
    });
  });

  group('system sleep and wake lifecycle', () {
    test('willSleep notifies offline hook then enters sleeping, '
        'didWake restores onlineInteractive', () async {
      final reasons = <GoingOfflineReason>[];
      final renderChanges = <bool>[];
      var wakeCount = 0;

      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        onRenderPaused: renderChanges.add,
        onGoingOffline: (reason) async {
          reasons.add(reason);
        },
        onDidWake: () {
          wakeCount++;
        },
      );

      await controller.notifySystemWillSleep();
      expect(reasons, [GoingOfflineReason.sleep]);
      expect(controller.runState, HostRunState.sleeping);

      await controller.notifySystemDidWake();
      expect(controller.runState, HostRunState.onlineInteractive);
      expect(controller.isRenderPaused, isFalse);
      expect(wakeCount, 1);

      // Duplicate wake (e.g. PBT_APMRESUMEAUTOMATIC + PBT_APMRESUMESUSPEND).
      await controller.notifySystemDidWake();
      expect(wakeCount, 1);
      expect(renderChanges, isEmpty);
    });

    test('didWake restores onlineHeadless when hidden before sleep', () async {
      final reasons = <GoingOfflineReason>[];
      final renderChanges = <bool>[];
      var wakeCount = 0;

      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        onRenderPaused: renderChanges.add,
        onGoingOffline: (reason) async => reasons.add(reason),
        onDidWake: () => wakeCount++,
      );

      await controller.handleCloseLastWindow();
      expect(controller.runState, HostRunState.onlineHeadless);
      expect(controller.isRenderPaused, isTrue);

      await controller.notifySystemWillSleep();
      expect(reasons, [GoingOfflineReason.sleep]);
      expect(controller.runState, HostRunState.sleeping);

      await controller.notifySystemDidWake();
      expect(controller.runState, HostRunState.onlineHeadless);
      expect(controller.isRenderPaused, isTrue);
      expect(wakeCount, 1);
      expect(renderChanges, [true]);
    });

    test('willSleep bounds stalling onGoingOffline by 300ms timeout and ignores '
        'late errors', () async {
      final stalled = Completer<void>();
      final reasons = <GoingOfflineReason>[];
      final controller = BackgroundHostController(
        goingOfflineTimeout: const Duration(milliseconds: 300),
        onGoingOffline: (reason) {
          reasons.add(reason);
          return stalled.future;
        },
      );

      final watch = Stopwatch()..start();
      await controller.notifySystemWillSleep();
      watch.stop();

      expect(reasons, [GoingOfflineReason.sleep]);
      expect(controller.runState, HostRunState.sleeping);
      expect(
        watch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 250)),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));

      // Completing the timed-out future with an error must not leak unhandled.
      stalled.completeError(StateError('late failure after timeout'));
      await Future<void>.delayed(Duration.zero);
    });

    test(
      'willSleep handles synchronous and asynchronous errors gracefully',
      () async {
        final syncController = BackgroundHostController(
          onGoingOffline: (_) => throw StateError('sync error'),
        );
        await syncController.notifySystemWillSleep();
        expect(syncController.runState, HostRunState.sleeping);

        final asyncController = BackgroundHostController(
          onGoingOffline: (_) async => throw StateError('async error'),
        );
        await asyncController.notifySystemWillSleep();
        expect(asyncController.runState, HostRunState.sleeping);
      },
    );

    test(
      'concurrent willSleep calls share one onGoingOffline invocation',
      () async {
        final gate = Completer<void>();
        var calls = 0;
        final controller = BackgroundHostController(
          onGoingOffline: (_) {
            calls++;
            return gate.future;
          },
        );

        final f1 = controller.notifySystemWillSleep();
        final f2 = controller.notifySystemWillSleep();
        gate.complete();
        await Future.wait([f1, f2]);

        expect(calls, 1);
        expect(controller.runState, HostRunState.sleeping);
      },
    );

    test(
      'didWake arriving during in-flight willSleep cancels sleeping',
      () async {
        final gate = Completer<void>();
        var wakeCount = 0;
        final controller = BackgroundHostController(
          keepAliveInBackground: true,
          onGoingOffline: (_) => gate.future,
          onDidWake: () => wakeCount++,
        );

        await controller.handleCloseLastWindow();
        expect(controller.runState, HostRunState.onlineHeadless);

        final sleepFuture = controller.notifySystemWillSleep();
        await controller.notifySystemDidWake();
        gate.complete();
        await sleepFuture;

        expect(controller.runState, HostRunState.onlineHeadless);
        expect(wakeCount, 1);
      },
    );

    test(
      'openWindow during sleep switches wake restore target to interactive',
      () async {
        final renderChanges = <bool>[];
        final controller = BackgroundHostController(
          keepAliveInBackground: true,
          onRenderPaused: renderChanges.add,
        );

        await controller.handleCloseLastWindow();
        expect(controller.runState, HostRunState.onlineHeadless);
        await controller.notifySystemWillSleep();
        expect(controller.runState, HostRunState.sleeping);

        controller.handleOpenWindow();
        expect(controller.runState, HostRunState.sleeping);

        await controller.notifySystemDidWake();
        expect(controller.runState, HostRunState.onlineInteractive);
        expect(controller.isRenderPaused, isFalse);
        expect(renderChanges, [true, false]);
      },
    );

    test('open/close window during in-flight willSleep does not cancel sleep '
        'or drop didWake', () async {
      // Case A: started headless -> sleep in flight -> openWindow -> sleep
      // completes -> didWake restores onlineInteractive and fires onDidWake.
      final gateA = Completer<void>();
      final renderA = <bool>[];
      var wakeA = 0;
      final controllerA = BackgroundHostController(
        keepAliveInBackground: true,
        onRenderPaused: renderA.add,
        onGoingOffline: (_) => gateA.future,
        onDidWake: () => wakeA++,
      );

      await controllerA.handleCloseLastWindow();
      expect(controllerA.runState, HostRunState.onlineHeadless);
      final sleepA = controllerA.notifySystemWillSleep();
      controllerA.handleOpenWindow();
      gateA.complete();
      await sleepA;
      expect(controllerA.runState, HostRunState.sleeping);

      await controllerA.notifySystemDidWake();
      expect(controllerA.runState, HostRunState.onlineInteractive);
      expect(controllerA.isRenderPaused, isFalse);
      expect(wakeA, 1);
      expect(renderA, [true, false]);

      // Case B: started interactive -> sleep in flight -> closeWindow -> sleep
      // completes -> didWake restores onlineHeadless and fires onDidWake.
      final gateB = Completer<void>();
      final renderB = <bool>[];
      var wakeB = 0;
      final controllerB = BackgroundHostController(
        keepAliveInBackground: true,
        onRenderPaused: renderB.add,
        onGoingOffline: (_) => gateB.future,
        onDidWake: () => wakeB++,
      );

      final sleepB = controllerB.notifySystemWillSleep();
      expect(
        await controllerB.handleCloseLastWindow(),
        CloseLastWindowAction.hideToTray,
      );
      gateB.complete();
      await sleepB;
      expect(controllerB.runState, HostRunState.sleeping);

      await controllerB.notifySystemDidWake();
      expect(controllerB.runState, HostRunState.onlineHeadless);
      expect(controllerB.isRenderPaused, isTrue);
      expect(wakeB, 1);
      expect(renderB, [true]);

      // Case C: started headless -> sleep in flight -> openWindow -> close
      // again -> sleep completes -> didWake restores onlineHeadless.
      final gateC = Completer<void>();
      var wakeC = 0;
      final controllerC = BackgroundHostController(
        keepAliveInBackground: true,
        onGoingOffline: (_) => gateC.future,
        onDidWake: () => wakeC++,
      );

      await controllerC.handleCloseLastWindow();
      final sleepC = controllerC.notifySystemWillSleep();
      controllerC.handleOpenWindow();
      expect(
        await controllerC.handleCloseLastWindow(),
        CloseLastWindowAction.hideToTray,
      );
      gateC.complete();
      await sleepC;
      expect(controllerC.runState, HostRunState.sleeping);

      await controllerC.notifySystemDidWake();
      expect(controllerC.runState, HostRunState.onlineHeadless);
      expect(wakeC, 1);
    });
  });

  group('explicit quit lifecycle', () {
    test(
      'notifyAppWillQuit invokes onGoingOffline(quit) and enters offline',
      () async {
        final reasons = <GoingOfflineReason>[];
        var wakeCount = 0;
        final controller = BackgroundHostController(
          keepAliveInBackground: true,
          onGoingOffline: (reason) async => reasons.add(reason),
          onDidWake: () => wakeCount++,
        );

        await controller.handleCloseLastWindow();
        await controller.notifyAppWillQuit();

        expect(reasons, [GoingOfflineReason.quit]);
        expect(controller.runState, HostRunState.offline);

        // Subsequent calls do not resurrect or re-fire offline.
        await controller.notifyAppWillQuit();
        await controller.notifySystemWillSleep();
        await controller.notifySystemDidWake();
        controller.handleOpenWindow();
        expect(
          await controller.handleCloseLastWindow(),
          CloseLastWindowAction.quit,
        );
        expect(reasons, [GoingOfflineReason.quit]);
        expect(wakeCount, 0);
        expect(controller.runState, HostRunState.offline);
      },
    );

    test('quit during in-flight willSleep supersedes sleeping', () async {
      final gate = Completer<void>();
      final reasons = <GoingOfflineReason>[];
      final controller = BackgroundHostController(
        goingOfflineTimeout: const Duration(milliseconds: 50),
        onGoingOffline: (reason) {
          reasons.add(reason);
          return reason == GoingOfflineReason.sleep
              ? gate.future
              : Future<void>.value();
        },
      );

      final sleepFuture = controller.notifySystemWillSleep();
      await controller.notifyAppWillQuit();
      gate.complete();
      await sleepFuture;

      expect(controller.runState, HostRunState.offline);
      expect(reasons, [GoingOfflineReason.sleep, GoingOfflineReason.quit]);
    });

    test('concurrent notifyAppWillQuit shares one offline hook and blocks '
        'in-flight willSleep', () async {
      final quitGate = Completer<void>();
      final reasons = <GoingOfflineReason>[];
      var wakeCount = 0;
      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        onGoingOffline: (reason) {
          reasons.add(reason);
          return quitGate.future;
        },
        onDidWake: () => wakeCount++,
      );

      final q1 = controller.notifyAppWillQuit();
      final q2 = controller.notifyAppWillQuit();
      // Sleep or wake arriving while quit is in flight must be ignored.
      await controller.notifySystemWillSleep();
      await controller.notifySystemDidWake();
      controller.handleOpenWindow();
      expect(
        await controller.handleCloseLastWindow(),
        CloseLastWindowAction.quit,
      );

      quitGate.complete();
      await Future.wait([q1, q2]);

      expect(reasons, [GoingOfflineReason.quit]);
      expect(wakeCount, 0);
      expect(controller.runState, HostRunState.offline);
    });

    test('handleCloseLastWindow re-checks keepAliveInBackground and quit '
        'after ensureTray completes', () async {
      final trayGate = Completer<bool>();
      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        ensureTray: () => trayGate.future,
      );

      final closeWhileToggledOff = controller.handleCloseLastWindow();
      controller.setKeepAliveInBackground(false);
      trayGate.complete(true);
      expect(await closeWhileToggledOff, CloseLastWindowAction.quit);
      expect(controller.runState, HostRunState.onlineInteractive);

      final trayGate2 = Completer<bool>();
      final quitGate = Completer<void>();
      final controller2 = BackgroundHostController(
        keepAliveInBackground: true,
        ensureTray: () => trayGate2.future,
        onGoingOffline: (_) => quitGate.future,
      );

      final closeWhileQuitting = controller2.handleCloseLastWindow();
      final quitFuture = controller2.notifyAppWillQuit();
      trayGate2.complete(true);
      expect(await closeWhileQuitting, CloseLastWindowAction.quit);
      quitGate.complete();
      await quitFuture;
      expect(controller2.runState, HostRunState.offline);
    });
  });

  group('tray status text and menu items', () {
    test(
      'updates connected count, mode status, and pause toggle dynamically',
      () async {
        final snapshots = <BackgroundTraySnapshot>[];
        final pauseChanges = <bool>[];
        final controller = BackgroundHostController(
          keepAliveInBackground: true,
          onBackgroundPausedChanged: pauseChanges.add,
          onTraySnapshotChanged: snapshots.add,
        );

        expect(controller.traySnapshot.statusLabel, 'Online');
        expect(controller.traySnapshot.tooltip, 'BaoCode · Online');

        await controller.handleCloseLastWindow();
        expect(
          controller.traySnapshot.statusLabel,
          'Running in background (0 connected)',
        );

        controller.setConnectedDeviceCount(2);
        expect(
          controller.traySnapshot.statusLabel,
          'Running in background (2 connected)',
        );
        expect(
          controller.traySnapshot.tooltip,
          'BaoCode · Running in background (2 connected)',
        );

        // Negative count clamps to 0.
        controller.setConnectedDeviceCount(-3);
        expect(controller.connectedDeviceCount, 0);
        expect(
          controller.traySnapshot.statusLabel,
          'Running in background (0 connected)',
        );

        final items = controller.traySnapshot.menuItems;
        expect(items.map((item) => item.action), [
          BackgroundTrayMenuAction.status,
          BackgroundTrayMenuAction.openWindow,
          BackgroundTrayMenuAction.toggleBackground,
          BackgroundTrayMenuAction.quit,
        ]);
        expect(items[0].enabled, isFalse);
        expect(items[1].label, 'Open Window');
        expect(items[2].label, 'Pause Background Connections');
        expect(items[3].label, 'Quit BaoCode');

        // Menu action toggles background connections.
        await controller.handleTrayMenuAction(
          BackgroundTrayMenuAction.toggleBackground,
        );
        expect(controller.backgroundPaused, isTrue);
        expect(pauseChanges, [true]);
        expect(
          controller.traySnapshot.statusLabel,
          'Background connections paused',
        );
        expect(
          controller.traySnapshot.toTrayLabels()['toggleBackground'],
          'Resume Background Connections',
        );

        // Open window via menu action.
        await controller.handleTrayMenuAction(
          BackgroundTrayMenuAction.openWindow,
        );
        expect(controller.runState, HostRunState.onlineInteractive);

        // Resume background connections.
        await controller.handleTrayMenuAction(
          BackgroundTrayMenuAction.toggleBackground,
        );
        expect(controller.backgroundPaused, isFalse);
        expect(pauseChanges, [true, false]);

        // Quit via menu action disables interactive menu entries.
        await controller.handleTrayMenuAction(BackgroundTrayMenuAction.quit);
        expect(controller.runState, HostRunState.offline);
        expect(controller.traySnapshot.statusLabel, 'Offline');
        expect(
          controller.traySnapshot.menuItems.every((item) => !item.enabled),
          isTrue,
        );
        expect(snapshots, isNotEmpty);
      },
    );

    test('supports localized BackgroundTrayLabels', () async {
      final controller = BackgroundHostController(
        keepAliveInBackground: true,
        connectedDeviceCount: 3,
        labels: BackgroundTrayLabels(
          openWindow: '打开窗口',
          pauseBackground: '暂停后台连接',
          resumeBackground: '恢复后台连接',
          quit: '退出 BaoCode',
          interactiveStatus: (n) => n > 0 ? '在线（$n 台已连接设备）' : '在线',
          backgroundStatus: (n) => '后台运行中（$n 台已连接设备）',
          pausedStatus: '后台连接已暂停',
          sleepingStatus: '系统休眠中',
          offlineStatus: '已离线',
        ),
      );

      await controller.handleCloseLastWindow();
      expect(controller.traySnapshot.statusLabel, '后台运行中（3 台已连接设备）');
      expect(controller.traySnapshot.toTrayLabels(), {
        'status': '后台运行中（3 台已连接设备）',
        'openWindow': '打开窗口',
        'toggleBackground': '暂停后台连接',
        'quit': '退出 BaoCode',
      });
    });
  });

  group('ChannelAttentionHost power channel bridge', () {
    test('routes willSleep and didWake without disturbing open', () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
      });

      final host = ChannelAttentionHost.instance;
      final events = <String>[];
      host.onOpen = (id) => events.add('open:$id');
      host.onWillSleep = () => events.add('willSleep');
      host.onDidWake = () => events.add('didWake');
      addTearDown(() {
        host.onOpen = null;
        host.onWillSleep = null;
        host.onDidWake = null;
      });

      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      Future<void> send(String method, [Object? args]) async {
        final completer = Completer<void>();
        messenger.handlePlatformMessage(
          'baocode/attention',
          codec.encodeMethodCall(MethodCall(method, args)),
          (_) => completer.complete(),
        );
        await completer.future;
      }

      await send('open', 'agent-1');
      await send('willSleep');
      await send('didWake');

      expect(events, ['open:agent-1', 'willSleep', 'didWake']);
    });
  });
}
