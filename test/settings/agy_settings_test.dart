import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/upstream.dart';
import 'package:baocode/settings/pages/agy_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAgyRuntime implements AgyRuntime {
  _FakeAgyRuntime({this.account, this.nextAccountAfterSignIn});

  String? account;
  bool signedIn = true;
  String? nextAccountAfterSignIn;

  static const _modelList = [
    AgyModel('gemini-4-neon', 'Gemini 4 Neon', efforts: ['low', 'high']),
    AgyModel('claude-sonnet-5-5', 'Claude Sonnet 5.5'),
  ];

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
  Future<List<AgyModel>> models() async {
    if (!signedIn) {
      throw const AgyUnavailable('Sign in to Antigravity', signIn: true);
    }
    return _modelList;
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
    await tester.pumpAndSettle();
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
  });
}
