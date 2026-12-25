import 'dart:convert';

import 'package:bao_remote/client.dart';
import 'package:crypto/crypto.dart' as crypto;

import '../models/secret_store.dart';

/// What the user answered: [remember] to keep it in the system's keychain.
typedef SshPasswordAnswer = ({String answer, bool remember});

/// Asks the user what [prompt] asks; [keepable] when it may be kept (a
/// password, a passphrase: not a one-time code). Null when cancelled.
typedef SshPasswordAsk = Future<SshPasswordAnswer?> Function(
  SshPrompt prompt, {
  required bool keepable,
});

/// Answers what `ssh` asks while signing in to a host ([SshPrompter]):
/// what was answered before in this run of the app, else what the user
/// kept in the system's keychain, else the user ([ask]). An answer to be
/// remembered is kept once it signed in ([signedIn]); one refused is
/// forgotten, here and in the keychain.
class SshPasswords {
  SshPasswords({this._secrets});

  final SecretStore? _secrets;
  SecretStore get secrets => _secrets ?? SecretStore.instance;

  /// Registered window prompt handlers, ordered oldest to newest; the last
  /// entry receives interactive prompts so closing one window restores the
  /// previous live window.
  final List<SshPasswordAsk> _askHandlers = [];

  /// Shows the user the question: the top registered window's (see
  /// Workbench); null when there is none, so that nothing is answered.
  SshPasswordAsk? get ask => _askHandlers.isEmpty ? null : _askHandlers.last;

  /// Replaces registered handlers with [handler], or clears them for null.
  set ask(SshPasswordAsk? handler) {
    _askHandlers.clear();
    if (handler != null) _askHandlers.add(handler);
  }

  /// Registers [handler] on top of the active prompt handler stack.
  ///
  /// If [handler] is already registered, it is moved to the top so closing it
  /// restores the previous remaining handler.
  void addAskHandler(SshPasswordAsk handler) {
    _askHandlers
      ..remove(handler)
      ..add(handler);
  }

  /// Unregisters [handler], restoring the previous live handler when the top
  /// handler is removed.
  void removeAskHandler(SshPasswordAsk handler) {
    _askHandlers.remove(handler);
  }

  /// Answers of this run, by id.
  final Map<String, String> _answers = {};

  /// Those to keep once [signedIn], by host and id.
  final Map<String, Map<String, String>> _toKeep = {};

  /// Those answered for each host while it signs in, by id.
  final Map<String, Set<String>> _given = {};

  /// Whether [prompt] asks for a secret worth keeping: a password or a
  /// key's passphrase, not a one-time code.
  static bool keepable(SshPrompt prompt) {
    final text = prompt.text.toLowerCase();
    return (text.contains('password') || text.contains('passphrase')) &&
        !RegExp(
          r'one-time|otp|verification|token|code|dynamic|passcode|mfa|2fa|totp|authenticator|动态|验证|一次性|令牌|口令',
        ).hasMatch(text);
  }

  /// The keychain's name for [prompt]'s answer: the host's, and the
  /// prompt's (`me@host's password`, a key's path), hashed.
  static String idOf(SshPrompt prompt) {
    final hash = crypto.sha256.convert(utf8.encode(prompt.text.trim()));
    return 'ssh:${prompt.target.text}:${'$hash'.substring(0, 16)}';
  }

  /// A cross-target keychain name when [prompt] itself identifies the remote
  /// account (`user@host`, e.g. `(jump@198.51.100.241) Password:` or
  /// `jump@bastion's password:`), so different targets sharing the same jump
  /// host reuse the remembered jump-host password without prompting again.
  /// Null for bare prompts like `Password:` or key passphrases.
  static String? sharedIdOf(SshPrompt prompt) {
    final text = prompt.text.trim();
    if (!keepable(prompt)) return null;
    if (!RegExp(r'''[^\s@()]+@[^\s@()'"]+''').hasMatch(text)) return null;
    final hash = crypto.sha256.convert(utf8.encode(text));
    return 'ssh-shared:${'$hash'.substring(0, 16)}';
  }

  /// The keychain's name for the password of [host], a server saved in the
  /// app (its form's).
  static String serverId(String host) => 'ssh-server:$host:password';

  /// The keychain's name for [prompt]'s answer where it is not [idOf]'s:
  /// a saved server's password ([serverId]; see SshHosts). Null for none.
  String? Function(SshPrompt prompt)? savedIdOf;

  /// Keeps [answer] as [id]'s (the form's password, [serverId]), or forgets
  /// it for null: in this run and in the keychain.
  Future<void> keep(String id, String? answer) async {
    if (answer == null) {
      _answers.remove(id);
      await secrets.delete(id);
    } else {
      _answers[id] = answer;
      await secrets.write(id, answer);
    }
  }

  /// Whether a password is kept as [id]'s.
  Future<bool> has(String id) async =>
      _answers.containsKey(id) || await _kept(id) != null;

  Future<String?> answer(SshPrompt prompt) async {
    final keeps = keepable(prompt);
    final host = prompt.target.text;
    final savedId = keeps ? savedIdOf?.call(prompt) : null;
    final id = savedId ?? idOf(prompt);
    final sharedId = (keeps && savedId == null) ? sharedIdOf(prompt) : null;
    final ids = [id, ?sharedId];
    if (keeps) {
      if (prompt.retry) {
        for (final key in ids) {
          await _forget(host, key);
        }
      } else {
        for (final key in ids) {
          if (_answers[key] case final answer?) {
            (_given[host] ??= {}).addAll(ids);
            return answer;
          }
        }
        for (final key in ids) {
          if (await _kept(key) case final kept?) {
            for (final k in ids) {
              _answers[k] = kept;
            }
            (_given[host] ??= {}).addAll(ids);
            return kept;
          }
        }
      }
    }
    if (!prompt.interactive) return null;
    final asked = await ask?.call(prompt, keepable: keeps);
    if (asked == null) return null;
    if (keeps) {
      for (final key in ids) {
        _answers[key] = asked.answer;
      }
      (_given[host] ??= {}).addAll(ids);
      if (asked.remember) {
        for (final key in ids) {
          (_toKeep[host] ??= {})[key] = asked.answer;
        }
      } else {
        for (final key in ids) {
          _toKeep[host]?.remove(key);
        }
      }
    }
    return asked.answer;
  }

  /// [host] signed in: what was to be remembered is kept.
  Future<void> signedIn(String host) async {
    _given.remove(host);
    final keep = _toKeep.remove(host) ?? const {};
    for (final MapEntry(key: id, value: answer) in keep.entries) {
      try {
        await secrets.write(id, answer);
      } on SecretStoreException {
        // Asked for again next time.
      }
    }
  }

  /// [host] could not sign in ([failure]): when it refused, what was
  /// answered for it is forgotten.
  Future<void> failed(String host, SshFailure? failure) async {
    final given = _given.remove(host) ?? const {};
    _toKeep.remove(host);
    if (failure != SshFailure.authentication) return;
    for (final id in given) {
      await _forget(host, id);
    }
  }

  Future<String?> _kept(String id) async {
    try {
      return await secrets.read(id);
    } on SecretStoreException {
      return null;
    }
  }

  Future<void> _forget(String host, String id) async {
    _answers.remove(id);
    _toKeep[host]?.remove(id);
    try {
      await secrets.delete(id);
    } on SecretStoreException {
      // Refused again next time, and forgotten then.
    }
  }
}
