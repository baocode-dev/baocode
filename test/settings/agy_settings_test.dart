import 'dart:async';

import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/upstream.dart';
import 'package:baocode/settings/pages/agy_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAgyRuntime implements AgyRuntime {
  _FakeAgyRuntime({
    this.account,
    this.nextAccountAfterSignIn,
    this.nextAccountOnRefresh,
    this.cached,
    this.modelsGate,
  });

  String? account;
  bool signedIn = true;
  String? nextAccountAfterSignIn;
  String? nextAccountOnRefresh;
  List<AgyModel>? cached;
  Completer<void>? modelsGate;

  int modelsCalls = 0;
  final refreshFlags = <bool>[];

  static const modelList = [
    AgyModel('gemini-4-neon', 'Gemini 4 Neon', efforts: ['low', 'high']),
    AgyModel('claude-sonnet-5-5', 'Claude Sonnet 5.5'),
  ];

  static const refreshedModelList = [
    ...modelList,
    AgyModel('gemini-4-flash', 'Gemini 4 Flash'),
  ];

  @override
  List<AgyModel>? get cachedModels => signedIn ? cached : null;

  @override
  String? get signedInAccount => signedIn ? account : null;

  @override
  Future<String?> version() async => '1.5.20';

  @override
  Future<String> latestVersion() async => '1.5.20';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<AcpTransport> start(String cwd) => throw UnimplementedError();

  @override
  void warm() {}

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async {
    modelsCalls++;
    refreshFlags.add(refresh);
    if (modelsGate != null) await modelsGate!.future;
    if (!signedIn) {
      cached = null;
      throw const AgyUnavailable('Sign in to Antigravity', signIn: true);
    }
    if (refresh && nextAccountOnRefresh != null) {
      account = nextAccountOnRefresh;
    }
    final listed = refresh && nextAccountOnRefresh != null
        ? refreshedModelList
        : modelList;
    cached = listed;
    return listed;
  }

  @override
  Future<void> signIn({Future<void>? cancel}) async {
    signedIn = true;
    if (nextAccountAfterSignIn != null) {
      account = nextAccountAfterSignIn;
    }
  }

  @override
  Future<void> signOut() async {
    signedIn = false;
    account = null;
    cached = null;
  }

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  Future<void> stopAll() async {}
}

void main() {
  Future<void> pumpGroup(
    WidgetTester tester,
    AgyRuntime runtime, {
    Locale locale = const Locale('en'),
    void Function(List<RemoteModel>)? onModels,
    bool settle = true,
  }) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AgySettingsGroup(
            runtime: runtime,
            onModels: onModels ?? (_) {},
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  testWidgets('shows signed-in Google account alongside model count', (
    tester,
  ) async {
    final runtime = _FakeAgyRuntime(account: 'alice@gmail.com');
    await pumpGroup(tester, runtime);

    expect(
      find.text('Signed in as alice@gmail.com · 2 models'),
      findsOneWidget,
    );
    expect(runtime.modelsCalls, 1);
  });

  testWidgets('shows signed-in Google account in Chinese locale', (
    tester,
  ) async {
    final runtime = _FakeAgyRuntime(account: 'alice@gmail.com');
    await pumpGroup(tester, runtime, locale: const Locale('zh'));

    expect(find.text('已登录：alice@gmail.com · 2 个模型'), findsOneWidget);
  });

  testWidgets('falls back to model count only when account is unavailable', (
    tester,
  ) async {
    final runtime = _FakeAgyRuntime(account: null);
    await pumpGroup(tester, runtime);

    expect(find.text('Signed in: 2 models'), findsOneWidget);
  });

  testWidgets(
    'uses cached account and models without calling models() on reopen, and refreshes on demand',
    (tester) async {
      final runtime = _FakeAgyRuntime(
        account: 'alice@gmail.com',
        cached: _FakeAgyRuntime.modelList,
        nextAccountOnRefresh: 'carol@gmail.com',
      );
      final synced = <List<RemoteModel>>[];
      await pumpGroup(tester, runtime, onModels: synced.add);

      expect(
        find.text('Signed in as alice@gmail.com · 2 models'),
        findsOneWidget,
      );
      expect(runtime.modelsCalls, 0);
      expect(synced, hasLength(1));
      expect(synced.single, hasLength(2));

      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();

      expect(runtime.modelsCalls, 1);
      expect(runtime.refreshFlags, [true]);
      expect(
        find.text('Signed in as carol@gmail.com · 3 models'),
        findsOneWidget,
      );
      expect(synced.last, hasLength(3));
    },
  );

  testWidgets('shows checking state while initial probe is in flight', (
    tester,
  ) async {
    final gate = Completer<void>();
    final runtime = _FakeAgyRuntime(
      account: 'alice@gmail.com',
      modelsGate: gate,
    );
    await pumpGroup(tester, runtime, settle: false);

    expect(find.text('Checking account…'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Checking account…'), findsNothing);
    expect(
      find.text('Signed in as alice@gmail.com · 2 models'),
      findsOneWidget,
    );
  });

  testWidgets('clears account on sign out and refreshes on sign in', (
    tester,
  ) async {
    final runtime = _FakeAgyRuntime(
      account: 'alice@gmail.com',
      nextAccountAfterSignIn: 'bob@gmail.com',
    );
    await pumpGroup(tester, runtime);
    expect(
      find.text('Signed in as alice@gmail.com · 2 models'),
      findsOneWidget,
    );

    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.textContaining('alice@gmail.com'), findsNothing);

    await tester.tap(find.text('Sign In'));
    await tester.pumpAndSettle();
    expect(find.text('Signed in as bob@gmail.com · 2 models'), findsOneWidget);
    expect(runtime.refreshFlags.last, isTrue);
  });
}
