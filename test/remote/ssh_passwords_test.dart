import 'dart:async';

import 'package:bao_remote/client.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/remote/ssh_password_dialog.dart';
import 'package:baocode/remote/ssh_passwords.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final host = SshTarget.parse('dev');
  SshPrompt password({bool retry = false}) =>
      SshPrompt(host, "me@dev's password: ", retry: retry);

  group('SshPasswords', () {
    late MemorySecretStore secrets;
    late List<(SshPrompt, bool)> asked;
    late List<SshPasswordAnswer?> answers;

    SshPasswords passwords() =>
        SshPasswords(secrets: secrets)
          ..ask = (prompt, {required keepable}) async {
            asked.add((prompt, keepable));
            return answers.removeAt(0);
          };

    setUp(() {
      secrets = MemorySecretStore();
      asked = [];
      answers = [];
    });

    test('remembered once signed in: asked no more, in this run or the '
        'next', () async {
      final kept = passwords();
      answers = [(answer: 'hunter2', remember: true)];
      expect(await kept.answer(password()), 'hunter2');
      expect(asked.single.$2, isTrue, reason: 'may be kept');
      expect(await secrets.read(SshPasswords.idOf(password())), isNull);
      // The next ssh of the same connection: from memory.
      expect(await kept.answer(password()), 'hunter2');
      await kept.signedIn('dev');
      expect(await secrets.read(SshPasswords.idOf(password())), 'hunter2');

      // The next run: from the keychain.
      expect(await passwords().answer(password()), 'hunter2');
      expect(asked, hasLength(1));
    });

    test('not remembered: kept for this run only', () async {
      final once = passwords();
      answers = [(answer: 'hunter2', remember: false)];
      expect(await once.answer(password()), 'hunter2');
      await once.signedIn('dev');
      expect(await once.answer(password()), 'hunter2');
      expect(asked, hasLength(1));
      expect(await secrets.read(SshPasswords.idOf(password())), isNull);
    });

    test('a refused one is forgotten and asked again', () async {
      final id = SshPasswords.idOf(password());
      await secrets.write(id, 'old');
      final refused = passwords();
      expect(await refused.answer(password()), 'old');
      expect(asked, isEmpty);

      answers = [(answer: 'new', remember: true)];
      expect(await refused.answer(password(retry: true)), 'new');
      expect(asked.single.$1.retry, isTrue);
      expect(await secrets.read(id), isNull);
      await refused.signedIn('dev');
      expect(await secrets.read(id), 'new');
    });

    test('refused at the end: forgotten, nothing kept', () async {
      final id = SshPasswords.idOf(password());
      await secrets.write(id, 'old');
      final refused = passwords();
      expect(await refused.answer(password()), 'old');
      await refused.failed('dev', SshFailure.authentication);
      expect(await secrets.read(id), isNull);

      answers = [(answer: 'wrong', remember: true)];
      expect(await refused.answer(password()), 'wrong');
      await refused.failed('dev', SshFailure.authentication);
      expect(await secrets.read(id), isNull);
      // Asked again, not answered from memory.
      answers = [null];
      expect(await refused.answer(password()), isNull);
      expect(asked, hasLength(2));
    });

    test('failing otherwise keeps what was remembered', () async {
      final id = SshPasswords.idOf(password());
      await secrets.write(id, 'kept');
      final unreachable = passwords();
      expect(await unreachable.answer(password()), 'kept');
      await unreachable.failed('dev', SshFailure.unreachable);
      expect(await secrets.read(id), 'kept');
    });

    test('a one-time code is asked each time, never kept', () async {
      final code = SshPrompt(host, 'Verification code: ');
      expect(SshPasswords.keepable(code), isFalse);
      expect(
        SshPasswords.keepable(SshPrompt(host, 'Dynamic password: ')),
        isFalse,
      );
      expect(SshPasswords.keepable(SshPrompt(host, 'MFA password: ')), isFalse);
      expect(SshPasswords.keepable(SshPrompt(host, '请输入动态密码: ')), isFalse);
      expect(
        SshPasswords.keepable(SshPrompt(host, '一次性口令 password: ')),
        isFalse,
      );
      expect(
        SshPasswords.keepable(SshPrompt(host, 'Password (令牌): ')),
        isFalse,
      );
      expect(SshPasswords.keepable(SshPrompt(host, 'Password: ')), isTrue);
      expect(
        SshPasswords.keepable(
          SshPrompt(host, "Enter passphrase for key '/me/.ssh/id': "),
        ),
        isTrue,
      );
      final codes = passwords();
      answers = [
        (answer: '123456', remember: true),
        (answer: '654321', remember: true),
      ];
      expect(await codes.answer(code), '123456');
      expect(asked.single.$2, isFalse);
      expect(await codes.answer(code), '654321');
      await codes.signedIn('dev');
      expect(await secrets.read(SshPasswords.idOf(code)), isNull);
    });

    test('nothing answers where no window asks', () async {
      expect(await SshPasswords(secrets: secrets).answer(password()), isNull);
    });

    test('multi-window ask handler stack restores the previous live window '
        'in either close order', () async {
      final store = SshPasswords(secrets: secrets);
      final code = SshPrompt(host, 'Verification code: ');
      var callsA = 0;
      var callsB = 0;
      Future<SshPasswordAnswer?> handlerA(
        SshPrompt prompt, {
        required bool keepable,
      }) async {
        callsA++;
        expect(keepable, isFalse);
        return (answer: 'code-from-a', remember: false);
      }

      Future<SshPasswordAnswer?> handlerB(
        SshPrompt prompt, {
        required bool keepable,
      }) async {
        callsB++;
        expect(keepable, isFalse);
        return (answer: 'code-from-b', remember: false);
      }

      // Mount A, then B: closing B restores A.
      store.addAskHandler(handlerA);
      store.addAskHandler(handlerB);
      expect(await store.answer(code), 'code-from-b');
      expect((callsA, callsB), (0, 1));

      store.removeAskHandler(handlerB);
      expect(await store.answer(code), 'code-from-a');
      expect((callsA, callsB), (1, 1));

      // Non-interactive prompts stay silent even with a live handler.
      expect(
        await store.answer(
          SshPrompt(host, 'Verification code: ', interactive: false),
        ),
        isNull,
      );
      expect((callsA, callsB), (1, 1));

      // Opposite order: mount B over A, closing A keeps B active.
      store.addAskHandler(handlerB);
      store.removeAskHandler(handlerA);
      expect(await store.answer(code), 'code-from-b');
      expect((callsA, callsB), (1, 2));

      // Closing the last window leaves no handler.
      store.removeAskHandler(handlerB);
      expect(store.ask, isNull);
      expect(await store.answer(code), isNull);
      expect((callsA, callsB), (1, 2));

      // Re-registering an existing handler moves it to the top without
      // duplicating its slot.
      store.addAskHandler(handlerA);
      store.addAskHandler(handlerB);
      store.addAskHandler(handlerA);
      expect(await store.answer(code), 'code-from-a');
      expect((callsA, callsB), (2, 2));
      store.removeAskHandler(handlerA);
      expect(await store.answer(code), 'code-from-b');
      expect((callsA, callsB), (2, 3));

      // Direct setter replaces/clears the stack for backward compatibility.
      store.ask = handlerA;
      expect(await store.answer(code), 'code-from-a');
      store.ask = null;
      expect(store.ask, isNull);
      expect(await store.answer(code), isNull);
    });

    test('kept by host and prompt', () {
      expect(
        SshPasswords.idOf(password()),
        isNot(
          SshPasswords.idOf(
            SshPrompt(SshTarget.parse('prod'), password().text),
          ),
        ),
      );
      expect(SshPasswords.idOf(password()), startsWith('ssh:dev:'));
    });

    test('jump-host prompts naming user@host are shared across targets, while '
        'bare Password: prompts stay per-target', () async {
      final jumpPromptA = SshPrompt(
        SshTarget.parse('bw25'),
        '(jump@198.51.100.241) Password: ',
      );
      final jumpPromptB = SshPrompt(
        SshTarget.parse('bw25-docker'),
        '(jump@198.51.100.241) Password: ',
      );
      expect(SshPasswords.sharedIdOf(jumpPromptA), isNotNull);
      expect(
        SshPasswords.sharedIdOf(jumpPromptA),
        SshPasswords.sharedIdOf(jumpPromptB),
      );
      expect(
        SshPasswords.sharedIdOf(SshPrompt(SshTarget.parse('a'), 'Password: ')),
        isNull,
      );
      expect(
        SshPasswords.sharedIdOf(
          SshPrompt(
            SshTarget.parse('bw25'),
            '(jump@198.51.100.241) Verification code: ',
          ),
        ),
        isNull,
      );

      final first = passwords();
      answers = [(answer: 'jump-pw', remember: true)];
      expect(await first.answer(jumpPromptA), 'jump-pw');
      await first.signedIn('bw25');
      // Same run, another target sharing the same jump host: no second prompt.
      expect(await first.answer(jumpPromptB), 'jump-pw');
      expect(asked, hasLength(1));

      // Fresh run (from keychain): still shared across targets.
      final fresh = passwords();
      expect(await fresh.answer(jumpPromptB), 'jump-pw');
      expect(asked, hasLength(1));

      // Bare `Password:` prompt is never shared between different targets.
      answers = [
        (answer: 'pw-a', remember: true),
        (answer: 'pw-b', remember: true),
      ];
      final bareA = SshPrompt(SshTarget.parse('host-a'), 'Password: ');
      final bareB = SshPrompt(SshTarget.parse('host-b'), 'Password: ');
      expect(await fresh.answer(bareA), 'pw-a');
      await fresh.signedIn('host-a');
      expect(await fresh.answer(bareB), 'pw-b');
      expect(asked, hasLength(3));

      // Refused shared password is forgotten so the user is re-prompted.
      await fresh.failed('bw25-docker', SshFailure.authentication);
      answers = [(answer: 'new-jump-pw', remember: true)];
      expect(await passwords().answer(jumpPromptB), 'new-jump-pw');
      expect(asked, hasLength(4));
    });

    test('non-interactive prompts reuse cached/saved passwords silently but never '
        'open a dialog for OTP or unstored credentials', () async {
      final store = passwords();
      answers = [(answer: 'pw-1', remember: true)];
      final jumpPrompt = SshPrompt(
        SshTarget.parse('target-a'),
        '(jump@10.0.0.1) Password:',
      );
      expect(await store.answer(jumpPrompt), 'pw-1');
      await store.signedIn('target-a');
      expect(asked.length, 1);

      // Silent prompt for the same remembered password succeeds with no dialog.
      final silentJump = SshPrompt(
        SshTarget.parse('target-b'),
        '(jump@10.0.0.1) Password:',
        interactive: false,
      );
      expect(await store.answer(silentJump), 'pw-1');
      expect(asked.length, 1);

      // Silent prompt for a one-time verification code returns null, no dialog.
      final silentOtp = SshPrompt(
        SshTarget.parse('target-a'),
        '(jump@10.0.0.1) Verification code:',
        interactive: false,
      );
      expect(await store.answer(silentOtp), isNull);
      expect(asked.length, 1);

      // Silent prompt for an unstored password or rejected retry returns null.
      final silentUnknown = SshPrompt(
        SshTarget.parse('target-c'),
        "other@10.0.0.2's password:",
        interactive: false,
      );
      expect(await store.answer(silentUnknown), isNull);
      final silentRetry = SshPrompt(
        SshTarget.parse('target-a'),
        '(jump@10.0.0.1) Password:',
        retry: true,
        interactive: false,
      );
      expect(await store.answer(silentRetry), isNull);
      expect(asked.length, 1);
    });

    test(
      'SshHost does not auto-retry or re-prompt after a prompted failure',
      () async {
        var attempts = 0;
        final sshHost = SshHost(
          'otp-box',
          connect: (target, {onProgress}) async {
            attempts++;
            throw const SshConnectException(
              SshFailure.unreachable,
              'Connection closed',
              prompted: true,
            );
          },
        );
        addTearDown(sshHost.dispose);
        await expectLater(sshHost.ready, throwsA(isA<SshConnectException>()));
        expect(attempts, 1);
        expect(sshHost.state, SshHostState.failed);
        // Subsequent ready callers get the cached failure instead of re-prompting.
        await expectLater(sshHost.ready, throwsA(isA<SshConnectException>()));
        expect(attempts, 1);
        // Explicit user reconnect tries again once.
        await expectLater(
          sshHost.reconnect(),
          throwsA(isA<SshConnectException>()),
        );
        expect(attempts, 2);
      },
    );

    test('silent needsInteraction failure (null failure) preserves remembered '
        'passwords while real authentication failure forgets rejected ones', () async {
      final store = passwords();
      final jumpPrompt = SshPrompt(
        SshTarget.parse('target-a'),
        '(jump@10.0.0.1) Password:',
      );
      final targetPrompt = SshPrompt(
        SshTarget.parse('target-a'),
        "me@target-a's password:",
      );

      // Initial sign-in remembers the target password.
      answers = [(answer: 'good-target-pw', remember: true)];
      expect(await store.answer(targetPrompt), 'good-target-pw');
      await store.signedIn('target-a');

      // During a silent redial that reuses the cached password and then defers
      // on OTP (needsInteraction -> failed(host, null)), keep the cached pw.
      expect(
        await store.answer(
          SshPrompt(
            SshTarget.parse('target-a'),
            "me@target-a's password:",
            interactive: false,
          ),
        ),
        'good-target-pw',
      );
      await store.failed('target-a', null);
      expect(
        await store.answer(
          SshPrompt(
            SshTarget.parse('target-a'),
            "me@target-a's password:",
            interactive: false,
          ),
        ),
        'good-target-pw',
      );

      // During a redial where the user enters a wrong password and ssh rejects
      // it, failed(host, SshFailure.authentication) clears the bad cached
      // answer so the next retry asks the user instead of replaying it.
      answers = [(answer: 'wrong-jump-pw', remember: true)];
      expect(await store.answer(jumpPrompt), 'wrong-jump-pw');
      await store.failed('target-a', SshFailure.authentication);

      answers = [(answer: 'right-jump-pw', remember: true)];
      expect(await store.answer(jumpPrompt), 'right-jump-pw');
      expect(asked.length, 3);
      await store.signedIn('target-a');
      expect(
        await secrets.read(SshPasswords.idOf(jumpPrompt)),
        'right-jump-pw',
      );
    });

    test('SshHost respects activeHost for initial interactive mode', () async {
      String? active = 'box-a';
      final seen = <String, bool>{};
      SshHost make(String host) => SshHost(
        host,
        connect: (target, {onProgress}) async => throw UnimplementedError(),
        connectWithMode: (target, {onProgress, required interactive}) async {
          seen[target.text] = interactive;
          throw const SshConnectException(
            SshFailure.authentication,
            'interaction required',
            prompted: true,
            needsInteraction: true,
          );
        },
        interactiveByDefault: () => active == host,
      );

      final hostA = make('box-a');
      final hostB = make('box-b');
      addTearDown(() {
        hostA.dispose();
        hostB.dispose();
      });

      await expectLater(hostA.ready, throwsA(isA<SshConnectException>()));
      await expectLater(hostB.ready, throwsA(isA<SshConnectException>()));
      expect(seen, {'box-a': true, 'box-b': false});

      // When a local project is active (active == null), even box-a starts
      // silently unless the user explicitly clicks reconnect().
      active = null;
      final hostC = make('box-c');
      addTearDown(hostC.dispose);
      await expectLater(hostC.ready, throwsA(isA<SshConnectException>()));
      expect(seen['box-c'], isFalse);
      await expectLater(hostC.reconnect(), throwsA(isA<SshConnectException>()));
      expect(seen['box-c'], isTrue);
    });
  });

  group('the dialog', () {
    Future<Future<SshPasswordAnswer?>> open(
      WidgetTester tester, {
      bool keepable = true,
      bool retry = false,
    }) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox(key: Key('home'));
            },
          ),
        ),
      );
      final answer = showSshPasswordDialog(
        context,
        password(retry: retry),
        keepable: keepable,
      );
      await tester.pumpAndSettle();
      return answer;
    }

    testWidgets('masked, remembered unless unchecked', (tester) async {
      final answer = await open(tester);
      expect(find.text('Sign in to dev'), findsOneWidget);
      expect(find.text("me@dev's password:"), findsOneWidget);
      final field = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(IdeInputBox),
          matching: find.byType(EditableText),
        ),
      );
      expect(field.obscureText, isTrue);
      await tester.enterText(find.byType(IdeInputBox), 'hunter2');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(await answer, (answer: 'hunter2', remember: true));

      final unchecked = await open(tester);
      await tester.enterText(find.byType(IdeInputBox), 'hunter2');
      await tester.tap(find.textContaining('Remember on this computer'));
      await tester.pump();
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(await unchecked, (answer: 'hunter2', remember: false));
    });

    testWidgets('Enter connects, once; Escape cancels', (tester) async {
      var answer = await open(tester, retry: true);
      expect(find.textContaining('not accepted'), findsOneWidget);
      await tester.enterText(find.byType(IdeInputBox), 'pw');
      // The key, a shortcut of the dialog's, and the input's submission.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(await answer, (answer: 'pw', remember: true));
      // Closed once: the page under it is still there.
      expect(find.byKey(const Key('home')), findsOneWidget);

      answer = await open(tester, keepable: false);
      expect(find.textContaining('Remember'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await answer, isNull);
    });

    testWidgets('auto-dismisses when prompt.expired completes without closing '
        'other dialogs on top', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox(key: Key('home'));
            },
          ),
        ),
      );

      // Single expired dialog dismisses itself cleanly.
      final expired1 = Completer<void>();
      final first = showSshPasswordDialog(
        context,
        SshPrompt(host, 'Verification code: ', expired: expired1.future),
        keepable: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('Verification code:'), findsOneWidget);
      expired1.complete();
      await tester.pumpAndSettle();
      expect(await first, isNull);
      expect(find.text('Verification code:'), findsNothing);

      // An expired underlying dialog removes only its own route, leaving a
      // newer dialog on top intact.
      final expired2 = Completer<void>();
      final oldDialog = showSshPasswordDialog(
        context,
        SshPrompt(host, 'Old code: ', expired: expired2.future),
        keepable: false,
      );
      await tester.pumpAndSettle();
      final newDialog = showSshPasswordDialog(
        context,
        SshPrompt(host, 'New code: '),
        keepable: false,
      );
      await tester.pumpAndSettle();
      expired2.complete();
      await tester.pumpAndSettle();
      expect(await oldDialog, isNull);
      expect(find.text('Old code:'), findsNothing);
      expect(find.text('New code:'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await newDialog, isNull);
    });
  });
}
