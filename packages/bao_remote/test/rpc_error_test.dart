import 'package:bao_remote/acp.dart';
import 'package:bao_remote/git.dart';
import 'package:bao_remote/protocol.dart';
import 'package:test/test.dart';

/// The error as it crosses the wire: serialised to JSON by the answering
/// side and read back by the asking one, as `RpcPeer` does.
Object acrossTheWire(Object error) =>
    RpcError.fromJson(RpcError.from(error).toJson()).toException();

void main() {
  group('RpcError round-trips', () {
    // `runGit` throws this on the remote host; the welcome screen there
    // decides on it (Install Git, not Initialize Repository), so it must
    // survive the hop. The refusal does not cross: `repositoryRoot()` probes
    // for it on the asking side, where the screen is.
    test('Git not there on the remote host keeps its type and message', () {
      final thrown = acrossTheWire(
        const IdeGitUnavailableException(
          'Git did not respond within 60 seconds.',
        ),
      );

      expect(thrown, isA<IdeGitUnavailableException>());
      expect(
        (thrown as IdeGitUnavailableException).message,
        'Git did not respond within 60 seconds.',
      );
      // A timeout: not what installing Git would fix.
      expect(thrown.notInstalled, isFalse);
    });

    test('Git not installed on the remote host says so across the wire', () {
      final thrown = acrossTheWire(
        const IdeGitUnavailableException(
          'Git is not installed or could not be started.',
          notInstalled: true,
        ),
      );

      expect(thrown, isA<IdeGitUnavailableException>());
      expect((thrown as IdeGitUnavailableException).notInstalled, isTrue);
    });

    test('a plain Git failure stays plain', () {
      final thrown = acrossTheWire(const IdeGitException('fatal: something'));

      expect(thrown, isA<IdeGitException>());
      expect(thrown, isNot(isA<IdeGitUnavailableException>()));
    });

    test('AgyUnavailable keeps its message and flags', () {
      final thrown = acrossTheWire(
        const AgyUnavailable(
          'Sign in required',
          notInstalled: true,
          signIn: true,
          detail: 'No cached token',
        ),
      );

      expect(thrown, isA<AgyUnavailable>());
      final error = thrown as AgyUnavailable;
      expect(error.message, 'Sign in required');
      expect(error.notInstalled, isTrue);
      expect(error.signIn, isTrue);
      expect(error.detail, 'No cached token');
    });
  });
}
