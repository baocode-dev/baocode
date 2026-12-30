import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/notifications/attention_host.dart';
import 'package:baocode/notifications/attention_settings.dart';
import 'package:baocode/notifications/webhook_settings.dart';
import 'package:baocode/notifications/webhook_transport.dart';
import 'package:baocode/settings/pages/notifications_page.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:path/path.dart' as p;

class _FakeWebhookTransport implements WebhookTransport {
  final List<WebhookRequest> requests = [];
  WebhookResponse response = const WebhookResponse(statusCode: 200);

  @override
  Future<WebhookResponse> post(WebhookRequest request) async {
    requests.add(request);
    return response;
  }
}

class _FailingSecretStore implements SecretStore {
  int readAttempts = 0;

  @override
  Future<String?> read(String id) {
    readAttempts++;
    return Future.error(const SecretStoreException('keychain unavailable'));
  }

  @override
  Future<void> write(String id, String value) =>
      Future.error(const SecretStoreException('keychain unavailable'));

  @override
  Future<void> delete(String id) async {}
}

class _DelayedSecretStore implements SecretStore {
  _DelayedSecretStore(this.gate, this._values);

  final Future<void> gate;
  final Map<String, String> _values;

  @override
  Future<String?> read(String id) async {
    await gate;
    return _values[id];
  }

  @override
  Future<void> write(String id, String value) async => _values[id] = value;

  @override
  Future<void> delete(String id) async => _values.remove(id);
}

class _FakeHost implements AttentionHost {
  final List<Object> sounds = [];
  String? picked;

  @override
  Future<void> playSound({String? path, Uint8List? bytes}) async =>
      sounds.add(path ?? bytes!);

  @override
  Future<void> quit() async {}

  @override
  Future<String?> pickSound() async => picked;

  @override
  Future<void> notify({
    required String id,
    required String title,
    required String body,
  }) async {}

  @override
  Future<void> requestAttention() async {}

  @override
  Future<void> setBadge(int count) async {}

  @override
  Future<bool> setTray(TrayState? state) async => true;

  @override
  Future<bool> ensureTray() async => true;

  @override
  set onOpen(void Function(String? id)? handler) {}
}

void main() {
  late Directory data;
  late UserSettings settings;
  late _FakeHost host;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('baocode-notifications');
    settings = UserSettings(p.join(data.path, 'settings.json'));
    await settings.load();
    host = _FakeHost();
  });

  tearDown(() async {
    settings.dispose();
    await data.delete(recursive: true);
  });

  /// Lets the disk catch up until [done], and the page show it: a tap
  /// before it is rebuilt would act on what it showed before.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100; i++) {
      if (done()) {
        await tester.pump();
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('timed out');
  }

  testWidgets('choices are kept in settings.json, defaults unwritten', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(settings: settings, host: host),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Notify me when an agent needs me'), findsOneWidget);
    expect(find.text('Show the icon in the menu bar'), findsOneWidget);

    // A turn's end is not notified.
    await tester.tap(find.text('Finishes a turn'));
    await settle(tester, () => settings[AttentionSettings.eventsKey] is List);
    expect(settings[AttentionSettings.eventsKey], ['needsInput']);
    await tester.tap(find.text('Finishes a turn'));
    await settle(
      tester,
      () => !settings.values.containsKey(AttentionSettings.eventsKey),
    );

    Future<void> choose(Finder dropdown, String label) async {
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    final when = find.byType(SettingsDropdown).first;
    await choose(when, 'Always');
    await settle(tester, () => settings[AttentionSettings.whenKey] == 'always');

    // A sound picked is heard; the default is not written.
    final sound = find.byType(SettingsDropdown).last;
    expect(tester.widget<SettingsDropdown>(sound).current, 'Microwave Ding');
    await choose(sound, 'None');
    await settle(tester, () => settings[AttentionSettings.soundKey] == 'none');
    expect(host.sounds, isEmpty);
    await tester.pump();
    expect(tester.widget<SettingsDropdown>(sound).current, 'None');

    host.picked = p.join(data.path, 'bell.wav');
    await choose(sound, 'Choose a File…');
    await settle(
      tester,
      () => settings[AttentionSettings.soundKey] == host.picked,
    );
    expect(host.sounds, [host.picked]);
    await tester.pump();
    expect(tester.widget<SettingsDropdown>(sound).current, 'bell');

    await choose(sound, 'Microwave Ding');
    await settle(
      tester,
      () => !settings.values.containsKey(AttentionSettings.soundKey),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(host.sounds.last, isA<Uint8List>());

    await tester.tap(find.text('Play'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(host.sounds, hasLength(3));

    await choose(sound, 'man-oh-yeah');
    await settle(
      tester,
      () =>
          settings[AttentionSettings.soundKey] ==
          NotificationSoundValue.manOhYeah,
    );
    await tester.pump();
    expect(tester.widget<SettingsDropdown>(sound).current, 'man-oh-yeah');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(host.sounds.last, isA<Uint8List>());
    expect((host.sounds.last as Uint8List).take(4), [82, 73, 70, 70]);

    await tester.tap(find.text('Play'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(host.sounds, hasLength(5));

    await choose(sound, 'Gulp Gulp Gulp Gulp');
    await settle(
      tester,
      () =>
          settings[AttentionSettings.soundKey] ==
          NotificationSoundValue.gulpGulpGulpGulp,
    );
    await tester.pump();
    expect(
      tester.widget<SettingsDropdown>(sound).current,
      'Gulp Gulp Gulp Gulp',
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    final gulpBytes = File('assets/sounds/gulp-gulp-gulp-gulp.wav')
        .readAsBytesSync();
    expect(host.sounds.last, gulpBytes);

    await tester.tap(find.text('Play'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(host.sounds, hasLength(7));
    expect(host.sounds.last, gulpBytes);

    await tester.tap(find.text('Show the icon in the menu bar'));
    await settle(tester, () => settings[AttentionSettings.trayKey] == false);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('webhook section collapses when off, stores credentials in '
      'SecretStore only, validates URLs, and sends test notifications', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final secrets = MemorySecretStore();
    final transport = _FakeWebhookTransport();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            settings: settings,
            host: host,
            secrets: secrets,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pump();

    // Collapsed by default: no URL/Token/Test controls shown.
    expect(find.text('Webhook / Push Notifications'), findsOneWidget);
    expect(find.text('Endpoint URL'), findsNothing);
    expect(find.text('Auth Token'), findsNothing);
    expect(find.text('Send test notification'), findsNothing);

    // Enable webhook -> expands controls.
    await tester.tap(find.text('Webhook / Push Notifications'));
    await settle(tester, () => settings[WebhookSettings.enabledKey] == true);
    await tester.pumpAndSettle();
    expect(find.text('Endpoint URL'), findsOneWidget);
    expect(find.text('Auth Token'), findsOneWidget);
    expect(find.text('Send test notification'), findsOneWidget);

    final inputs = find.byType(IdeInputBox);
    expect(inputs, findsNWidgets(2));

    // Invalid loopback URL rejected with clear message and NOT persisted.
    final urlField = find.descendant(
      of: inputs.first,
      matching: find.byType(TextField),
    );
    await tester.enterText(urlField, 'http://127.0.0.1:8080/hook');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Loopback addresses (localhost, 127.0.0.0/8, ::1) are always blocked.',
      ),
      findsOneWidget,
    );
    expect(await secrets.read(WebhookSettings.urlSecretKey), isNull);

    // Valid HTTPS URL & token stored in SecretStore ONLY (never settings.json).
    const secretUrl = 'https://hooks.example.com/secret-path-123';
    const secretToken = 'tok_keep_out_of_json';
    await tester.enterText(urlField, secretUrl);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final tokenField = find.descendant(
      of: inputs.last,
      matching: find.byType(TextField),
    );
    await tester.enterText(tokenField, secretToken);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(await secrets.read(WebhookSettings.urlSecretKey), secretUrl);
    expect(await secrets.read(WebhookSettings.tokenSecretKey), secretToken);

    final rawSettingsJson = File(p.join(data.path, 'settings.json'))
        .readAsStringSync();
    expect(rawSettingsJson, isNot(contains(secretUrl)));
    expect(rawSettingsJson, isNot(contains(secretToken)));
    expect(rawSettingsJson, isNot(contains(WebhookSettings.urlSecretKey)));
    expect(rawSettingsJson, isNot(contains(WebhookSettings.tokenSecretKey)));

    // Send test notification -> delivers and reports sanitized status.
    await tester.tap(find.text('Send test notification'));
    await tester.pumpAndSettle();
    expect(transport.requests, hasLength(1));
    expect(find.text('Sent (HTTP 200).'), findsOneWidget);
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      final content = text.data ?? text.textSpan?.toPlainText() ?? '';
      expect(content, isNot(contains('secret-path-123')));
      expect(content, isNot(contains(secretToken)));
    }

    // SecretStore failure surfaces explicit error and never degrades to JSON.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('failing-store'),
            settings: settings,
            host: host,
            secrets: _FailingSecretStore(),
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final urlField2 = find.descendant(
      of: find.byType(IdeInputBox).first,
      matching: find.byType(TextField),
    );
    await tester.enterText(urlField2, 'https://hooks.example.com/other');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'System keychain is unavailable. Credentials were not saved to settings.json.',
      ),
      findsOneWidget,
    );
    final rawAfterError = File(p.join(data.path, 'settings.json'))
        .readAsStringSync();
    expect(rawAfterError, isNot(contains('hooks.example.com/other')));
  });

  testWidgets('late SecretStore.read does not overwrite edits; clearing token '
      'deletes it and test omits stale Authorization; LAN switch auto-commits '
      'valid URL; failed read retries', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(
      () => settings.update(WebhookSettings.enabledKey, true),
    );
    final loadGate = Completer<void>();
    final delayed = _DelayedSecretStore(loadGate.future, {
      WebhookSettings.urlSecretKey: 'https://old.example.com/hook',
      WebhookSettings.tokenSecretKey: 'old_token_123',
    });
    final transport = _FakeWebhookTransport();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            settings: settings,
            host: host,
            secrets: delayed,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pump();

    // User enters a new LAN URL before initial SecretStore.read resolves.
    final inputs = find.byType(IdeInputBox);
    final urlField = find.descendant(
      of: inputs.first,
      matching: find.byType(TextField),
    );
    await tester.enterText(urlField, 'http://192.168.1.50:8080/topic');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    // Late read completes: must NOT overwrite the user's edited LAN URL.
    loadGate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(urlField).controller!.text,
      'http://192.168.1.50:8080/topic',
    );

    // Enabling LAN auto-commits the now-valid URL directly to SecretStore.
    await tester.tap(find.text('Allow LAN self-hosted endpoints'));
    await settle(
      tester,
      () => settings[WebhookSettings.allowPrivateNetworkKey] == true,
    );
    await tester.pumpAndSettle();
    expect(
      await delayed.read(WebhookSettings.urlSecretKey),
      'http://192.168.1.50:8080/topic',
    );

    // Clearing token and clicking Send test deletes old token and sends NO
    // Authorization header.
    final tokenField = find.descendant(
      of: inputs.last,
      matching: find.byType(TextField),
    );
    await tester.enterText(tokenField, '');
    await tester.tap(find.text('Send test notification'));
    await tester.pumpAndSettle();
    expect(await delayed.read(WebhookSettings.tokenSecretKey), isNull);
    expect(transport.requests, hasLength(1));
    expect(
      transport.requests.single.headers.containsKey('Authorization'),
      isFalse,
    );

    // Failed initial read does not lock out retries when LAN toggles on.
    await tester.runAsync(
      () => settings.update(WebhookSettings.allowPrivateNetworkKey, null),
    );
    final failing = _FailingSecretStore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('retry-store'),
            settings: settings,
            host: host,
            secrets: failing,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final attemptsBefore = failing.readAttempts;
    expect(attemptsBefore, greaterThanOrEqualTo(1));
    await tester.tap(find.text('Allow LAN self-hosted endpoints'));
    await tester.pumpAndSettle();
    expect(failing.readAttempts, greaterThan(attemptsBefore));
  });

  testWidgets('focus without typing before load completes backfills and does '
      'not delete; explicit clear before load deletes; typing during async '
      'write keeps dirty edit', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(
      () => settings.update(WebhookSettings.enabledKey, true),
    );
    final loadGate = Completer<void>();
    final delayed = _DelayedSecretStore(loadGate.future, {
      WebhookSettings.urlSecretKey: 'https://keep.example.com/hook',
      WebhookSettings.tokenSecretKey: 'keep_tok',
    });
    final transport = _FakeWebhookTransport();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('focus-before-load'),
            settings: settings,
            host: host,
            secrets: delayed,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pump();

    // 1. Focus URL field before load resolves, do NOT type, then blur.
    final inputs = find.byType(IdeInputBox);
    final urlField = find.descendant(
      of: inputs.first,
      matching: find.byType(TextField),
    );
    final tokenField = find.descendant(
      of: inputs.last,
      matching: find.byType(TextField),
    );
    await tester.tap(urlField);
    await tester.pump();
    await tester.tap(tokenField);
    await tester.pump();

    // Secret must NOT have been deleted!
    loadGate.complete();
    await tester.pumpAndSettle();
    expect(
      await delayed.read(WebhookSettings.urlSecretKey),
      'https://keep.example.com/hook',
    );
    // Focused empty token field also gets backfilled on load completion.
    expect(tester.widget<TextField>(tokenField).controller!.text, 'keep_tok');

    // 2. Explicit clear before load completes MUST call delete().
    final loadGate2 = Completer<void>();
    final clearStore = _TrackingSecretStore(loadGate2.future, {
      WebhookSettings.urlSecretKey: 'https://stale.example.com/hook',
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('clear-before-load'),
            settings: settings,
            host: host,
            secrets: clearStore,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pump();
    final urlField2 = find.descendant(
      of: find.byType(IdeInputBox).first,
      matching: find.byType(TextField),
    );
    await tester.enterText(urlField2, 'x');
    await tester.enterText(urlField2, '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(clearStore.deletedKeys, contains(WebhookSettings.urlSecretKey));
    loadGate2.complete();
    await tester.pumpAndSettle();
    expect(await clearStore.read(WebhookSettings.urlSecretKey), isNull);

    // 3. Typing during an in-flight async write keeps dirty=true so dispose()
    // persists the latest value instead of losing it.
    final writeGate = Completer<void>();
    final slowWriteStore = _SlowWriteSecretStore(writeGate.future);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('slow-write'),
            settings: settings,
            host: host,
            secrets: slowWriteStore,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final urlField3 = find.descendant(
      of: find.byType(IdeInputBox).first,
      matching: find.byType(TextField),
    );
    await tester.enterText(urlField3, 'https://first.example.com/hook');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    // Keep typing while the first write is still awaiting.
    await tester.enterText(urlField3, 'https://latest.example.com/hook');
    await tester.pump();
    writeGate.complete();
    await tester.pumpAndSettle();
    // Unmount page -> dispose() flushes the retained dirty latest edit.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(
      await slowWriteStore.read(WebhookSettings.urlSecretKey),
      'https://latest.example.com/hook',
    );

    // 4. Clearing URL/token before initial async load finishes and immediately
    // closing the page (dispose without blur/submit) must still delete both.
    final disposeGate = Completer<void>();
    final disposeStore = _TrackingSecretStore(disposeGate.future, {
      WebhookSettings.urlSecretKey: 'https://stale.example.com/hook',
      WebhookSettings.tokenSecretKey: 'stale-token',
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationsSettingsPage(
            key: const ValueKey('dispose-clear'),
            settings: settings,
            host: host,
            secrets: disposeStore,
            webhookTransport: transport,
          ),
        ),
      ),
    );
    await tester.pump();
    final urlField4 = find.descendant(
      of: find.byType(IdeInputBox).first,
      matching: find.byType(TextField),
    );
    final tokenField4 = find.descendant(
      of: find.byType(IdeInputBox).at(1),
      matching: find.byType(TextField),
    );
    // Explicitly edit then clear both fields before load completes.
    await tester.enterText(urlField4, 'x');
    await tester.enterText(urlField4, '');
    await tester.enterText(tokenField4, 'y');
    await tester.enterText(tokenField4, '');
    await tester.pump();
    // Dispose without blur or submit.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    disposeGate.complete();
    await tester.pumpAndSettle();
    expect(disposeStore.deletedKeys, contains(WebhookSettings.urlSecretKey));
    expect(disposeStore.deletedKeys, contains(WebhookSettings.tokenSecretKey));
  });
}

class _SlowWriteSecretStore implements SecretStore {
  _SlowWriteSecretStore(this._firstWriteGate);

  final Future<void> _firstWriteGate;
  bool _gatedOnce = false;
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String id) async => _values[id];

  @override
  Future<void> write(String id, String value) async {
    if (!_gatedOnce) {
      _gatedOnce = true;
      await _firstWriteGate;
    }
    _values[id] = value;
  }

  @override
  Future<void> delete(String id) async => _values.remove(id);
}

class _TrackingSecretStore implements SecretStore {
  _TrackingSecretStore(this.gate, this._values);

  final Future<void> gate;
  final Map<String, String> _values;
  final List<String> deletedKeys = [];

  @override
  Future<String?> read(String id) async {
    await gate;
    return _values[id];
  }

  @override
  Future<void> write(String id, String value) async => _values[id] = value;

  @override
  Future<void> delete(String id) async {
    deletedKeys.add(id);
    _values.remove(id);
  }
}
