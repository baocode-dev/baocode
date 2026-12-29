@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../fixtures/lsp/fake_lsp.dart' show dartExecutable;

/// The server's builds, as files; [reads] counts what was asked for.
class FakeBinaries implements RemoteServerBinaries {
  FakeBinaries(this.version, this.files);

  @override
  final String version;
  final Map<String, List<int>> files;
  final reads = <String>[];

  @override
  Future<List<int>?> read(String platform) async {
    reads.add(platform);
    return files[platform];
  }
}

/// A [GzippedRemoteServerBinaries] fake that serves pre-compressed payloads.
class FakeGzippedBinaries implements GzippedRemoteServerBinaries {
  FakeGzippedBinaries(this.version, this.files);

  @override
  final String version;
  final Map<String, List<int>> files;
  final reads = <String>[];
  final gzippedReads = <String>[];

  @override
  Future<List<int>?> read(String platform) async {
    reads.add(platform);
    return files[platform];
  }

  @override
  Future<List<int>?> readGzipped(String platform) async {
    gzippedReads.add(platform);
    final raw = files[platform];
    return raw == null ? null : gzip.encode(raw);
  }
}

/// A [DownloadableRemoteServerBinaries] + [GzippedRemoteServerBinaries] fake
/// that advertises direct download URLs and tracks whether local reads occur.
class FakeDownloadableBinaries
    implements GzippedRemoteServerBinaries, DownloadableRemoteServerBinaries {
  FakeDownloadableBinaries(this.version, this.files, this.downloads);

  @override
  final String version;
  final Map<String, List<int>> files;
  final Map<String, RemoteServerDownload> downloads;
  final reads = <String>[];
  final gzippedReads = <String>[];

  @override
  RemoteServerDownload? downloadFor(String platform) => downloads[platform];

  @override
  Future<List<int>?> read(String platform) async {
    reads.add(platform);
    return files[platform];
  }

  @override
  Future<List<int>?> readGzipped(String platform) async {
    gzippedReads.add(platform);
    final raw = files[platform];
    return raw == null ? null : gzip.encode(raw);
  }
}

/// Connecting over a stand-in `ssh` that runs each command here, in a
/// home folder of its own, with a `uname` that says Linux: the probe, the
/// upload and the server's start, without a network.
void main() {
  late Directory kernelDir;
  late String serverKernel;
  late Directory sandbox;
  late Directory home;
  late File log;
  late String fakeSsh;
  late String fakeBin;

  setUpAll(() async {
    kernelDir = Directory.systemTemp.createTempSync('baocode-ssh-kernel-');
    serverKernel = p.join(kernelDir.path, 'baocode_server.dill');
    // Compile baocode_server.dart to a Dart kernel snapshot once for the whole
    // file so every fake SSH bridge/daemon launch starts in ~100ms instead of
    // running a full CFE source compilation (~3-12s per process on CI, where
    // session reborn spawns 3 server processes in series).
    final result = await Process.run(dartExecutable, [
      'compile',
      'kernel',
      p.absolute('packages', 'bao_remote', 'bin', 'baocode_server.dart'),
      '-o',
      serverKernel,
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'Failed to compile baocode_server.dart kernel snapshot '
        '(exit ${result.exitCode}):\n${result.stdout}\n${result.stderr}',
      );
    }
  });

  tearDownAll(() {
    if (kernelDir.existsSync()) {
      kernelDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('baocode-ssh-');
    home = Directory(p.join(sandbox.path, 'home'))..createSync();
    log = File(p.join(sandbox.path, 'ssh.log'));
    fakeBin = p.join(sandbox.path, 'bin');
    Directory(fakeBin).createSync();
    File(p.join(fakeBin, 'uname')).writeAsStringSync(r'''#!/bin/sh
case "$1" in
  -s) echo "${FAKE_SYSTEM:-Linux}" ;;
  -m) echo "${FAKE_MACHINE:-x86_64}" ;;
  *) /usr/bin/uname "$@" ;;
esac
''');
    fakeSsh = p.join(sandbox.path, 'ssh');
    File(fakeSsh).writeAsStringSync(r'''#!/bin/sh
all="$*"
config=
while [ $# -gt 0 ]; do
  case "$1" in
    -G) config=1; shift ;;
    -o|-e|-p|-i|-F|-J|-l|-D) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
dest="$1"; shift
if [ -n "$config" ]; then
  # What ssh -G says: the config, the user's strictness as FAKE_STRICT.
  printf 'hostname %s\nport %s\nstricthostkeychecking %s\nuserknownhostsfile %s %s\nconnecttimeout %s\n' \
    "$dest" "${FAKE_PORT:-22}" "${FAKE_STRICT:-ask}" "$HOME/.ssh/known_hosts" "$HOME/.ssh/known_hosts2" "${FAKE_CONNECT_TIMEOUT:-none}"
  [ -n "${FAKE_PROXY_JUMP:-}" ] && printf 'proxyjump %s\n' "$FAKE_PROXY_JUMP"
  [ -n "${FAKE_PROXY_COMMAND:-}" ] && printf 'proxycommand %s\n' "$FAKE_PROXY_COMMAND"
  [ -n "${FAKE_CONTROL_MASTER:-}" ] && printf 'controlmaster %s\n' "$FAKE_CONTROL_MASTER"
  exit 0
fi
printf '%s\n' "$all" >> "$FAKE_LOG.args"
printf '%s\t%s\n' "$dest" "$*" >> "$FAKE_LOG"
case "$dest" in
  unreachable) echo "ssh: Could not resolve hostname unreachable: nodename nor servname provided, or not known" >&2; exit 255 ;;
  locked) echo "me@locked: Permission denied (publickey)." >&2; exit 255 ;;
  changed)
    echo "@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@" >&2
    echo "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" >&2
    echo "Host key for changed has changed and you have requested strict checking." >&2
    echo "Host key verification failed." >&2
    exit 255 ;;
  strict) echo "Host key verification failed." >&2; exit 255 ;;
  secret)
    # Signs in with a password, asked up to three times.
    denied="me@secret: Permission denied (publickey,password)."
    [ -n "$SSH_ASKPASS" ] || { echo "$denied" >&2; exit 255; }
    n=0
    while :; do
      n=$((n + 1))
      [ "$n" -gt 3 ] && { echo "$denied" >&2; exit 255; }
      pw=$("$SSH_ASKPASS" "me@secret's password: ") || { echo "$denied" >&2; exit 255; }
      [ "$pw" = hunter2 ] && break
    done ;;
  stubborn)
    # As OpenSSH does: a prompt not answered taken as a wrong password,
    # and asked again, up to three times.
    denied="me@stubborn: Permission denied (publickey,password)."
    n=0
    while :; do
      n=$((n + 1))
      [ "$n" -gt 3 ] && { echo "$denied" >&2; exit 255; }
      echo asked >> "$FAKE_LOG.asks"
      pw=$("$SSH_ASKPASS" "me@stubborn's password: ")
      [ "$pw" = hunter2 ] && break
    done ;;
  otp-flaky-resume)
    # First connect succeeds after OTP; resume asks OTP then fails unreachable.
    otp=$("$SSH_ASKPASS" "Verification code: ") || { echo "Permission denied" >&2; exit 255; }
    echo "otp:$otp" >> "$FAKE_LOG.otp"
    case "$*" in
      *--resume*) echo "Connection closed by remote host" >&2; exit 255 ;;
    esac ;;
  otp-drop-after-ready)
    # Asks OTP, prints probe + ready, then drops with exit 255 before initialize.
    otp=$("$SSH_ASKPASS" "Verification code: ") || { echo "Permission denied" >&2; exit 255; }
    echo "BAOCODE-PROBE Linux x86_64"
    echo "BAOCODE-READY"
    echo "Connection closed by remote host" >&2
    exit 255 ;;
  otp-box)
    # Asks OTP on every SSH connection (e.g. Windows without ControlMaster).
    otp=$("$SSH_ASKPASS" "Verification code: ") || { echo "Permission denied" >&2; exit 255; }
    echo "otp:$otp" >> "$FAKE_LOG.otp" ;;
  stranger)
    # Learned without a word where told to, else asked.
    case "$all" in
      *StrictHostKeyChecking=accept-new*) echo "Warning: Permanently added 'stranger' (ED25519) to the list of known hosts." >&2 ;;
      *)
        answer=$("$SSH_ASKPASS" "The authenticity of host 'stranger' can't be established.
Are you sure you want to continue connecting (yes/no/[fingerprint])? ")
        [ "$answer" = yes ] || { echo "Host key verification failed." >&2; exit 255; } ;;
    esac ;;
esac
cd "$HOME" || exit 255
exec /bin/sh -c "$*"
''');
    // Beside it, as OpenSSH's tools are: the arguments it ran with.
    File(p.join(sandbox.path, 'ssh-keygen')).writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG.keygen"
''');
    for (final script in [
      fakeSsh,
      p.join(sandbox.path, 'ssh-keygen'),
      p.join(fakeBin, 'uname'),
    ]) {
      Process.runSync('chmod', ['+x', script]);
    }
  });
  tearDown(() async {
    // Spawned fake ssh / detached daemon processes may still be running or
    // flushing logs briefly after a test completes, causing transient
    // ENOTEMPTY/EBUSY when deleting sandbox.
    try {
      await Process.run('pkill', ['-f', '--', RegExp.escape(sandbox.path)]);
    } on Object {
      // Best-effort cleanup; fall through to retry deleteSync.
    }
    const transient = {
      39, // Linux ENOTEMPTY
      66, // macOS ENOTEMPTY
      16, // EBUSY
      13, // EACCES
    };
    for (var attempt = 0; attempt < 20; attempt++) {
      if (!sandbox.existsSync()) return;
      try {
        sandbox.deleteSync(recursive: true);
        return;
      } on FileSystemException catch (e) {
        final code = e.osError?.errorCode;
        if (!transient.contains(code) || attempt == 19) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  SshProcessStarter starter({Map<String, String> extra = const {}}) =>
      (executable, arguments, {environment}) => Process.start(
        executable,
        arguments,
        environment: {
          'HOME': home.path,
          'PATH': '$fakeBin:/usr/bin:/bin',
          'FAKE_LOG': log.path,
          ...extra,
          ...?environment,
        },
        includeParentEnvironment: false,
      );

  /// A "server build" that runs the precompiled server kernel snapshot.
  List<int> serverScript() => utf8.encode('''#!/bin/sh
printf '%s\\n' "\$*" >> "\$FAKE_LOG.server"
exec '$dartExecutable' '$serverKernel' --data "\$HOME/server-data" "\$@"
''');

  List<String> commands() => log.existsSync()
      ? [for (final line in log.readAsLinesSync()) line.split('\t').last]
      : const [];

  String lastSessionId() =>
      RegExp(r'--session ([0-9a-f]+)')
          .firstMatch(File('${log.path}.server').readAsLinesSync().last)!
          .group(1)!;

  test('probes, installs the server once, starts it and talks to it', () async {
    final binaries = FakeBinaries('1-abc', {'linux-x64': serverScript()});
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(),
    );
    final progress = <String>[];
    final connection = await launcher.connect(
      SshTarget.parse('dev'),
      onProgress: progress.add,
    );
    expect(connection.hello.protocol, RemoteProtocol.version);
    expect(connection.hello.home, home.path);
    expect(connection.hello.dataDir, p.join(home.path, 'server-data'));
    final installed = File(
      p.join(home.path, '.baocode-server', '1-abc', 'baocode-server'),
    );
    expect(installed.existsSync(), isTrue);
    expect(installed.readAsBytesSync(), serverScript());
    expect(binaries.reads, ['linux-x64']);
    expect(progress.any((line) => line.contains('Uploading')), isTrue);
    expect(progress.any((line) => line.contains('Downloading')), isFalse);
    // Probe, install and launch all run over a single ssh connection.
    expect(commands(), ['sh -s']);

    // It answers: a file there.
    File(p.join(home.path, 'note.txt')).writeAsStringSync('hi');
    expect(
      await connection.client.read(home.path, p.join(home.path, 'note.txt')),
      'hi',
    );
    await connection.close();
    await connection.done;

    // Again: already there, so not sent again; still one ssh connection.
    log.deleteSync();
    final again = await launcher.connect(SshTarget.parse('dev'));
    expect(binaries.reads, ['linux-x64']);
    expect(commands(), ['sh -s']);
    await again.close();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('ssh failures are told apart', () async {
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(),
    );
    Future<SshFailure> failure(String host) async {
      try {
        await launcher.connect(SshTarget.parse(host));
      } on SshConnectException catch (error) {
        return error.failure;
      }
      fail('$host connected');
    }

    expect(await failure('unreachable'), SshFailure.unreachable);
    expect(await failure('locked'), SshFailure.authentication);
    expect(await failure('changed'), SshFailure.hostKeyChanged);
    expect(await failure('strict'), SshFailure.hostKey);
  });

  test(
    'a password is asked once per connect (single ssh), again when refused',
    () async {
      final binaries = FakeBinaries('1-abc', {'linux-x64': serverScript()});
      final asked = <SshPrompt>[];
      var answers = ['wrong', 'hunter2'];
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(),
        prompter: (prompt) async {
          asked.add(prompt);
          if (answers.isEmpty) return 'hunter2';
          return answers.removeAt(0);
        },
      );
      expect(
        launcher.arguments(SshTarget.parse('dev'), 'cmd'),
        contains('BatchMode=no'),
      );
      final connection = await launcher.connect(SshTarget.parse('secret'));
      expect(connection.hello.home, home.path);
      // One ssh does probe, upload and launch: only the refused first try and
      // its retry are asked.
      expect([for (final prompt in asked) prompt.retry], [false, true]);
      expect(asked.first.text, "me@secret's password: ");
      expect(asked.first.target.text, 'secret');
      await connection.close();

      // Cancelled: said so, nothing more asked.
      asked.clear();
      answers = [];
      final cancelling = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(),
        prompter: (prompt) async {
          asked.add(prompt);
          return null;
        },
      );
      await expectLater(
        cancelling.connect(SshTarget.parse('secret')),
        throwsA(
          isA<SshConnectException>()
              .having((e) => e.failure, 'failure', SshFailure.authentication)
              .having((e) => e.message, 'message', contains('cancelled')),
        ),
      );
      expect(asked, hasLength(1));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('cancelled, ssh is ended rather than left asking again', () async {
    final asked = <SshPrompt>[];
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(),
      prompter: (prompt) async {
        asked.add(prompt);
        return null;
      },
    );
    await expectLater(
      launcher.connect(SshTarget.parse('stubborn')),
      throwsA(
        isA<SshConnectException>()
            .having((e) => e.failure, 'failure', SshFailure.authentication)
            .having((e) => e.message, 'message', contains('cancelled')),
      ),
    );
    expect(asked, hasLength(1));
    // Its askpass run once: ssh did not get to ask again.
    expect(File('${log.path}.asks').readAsLinesSync(), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('a host key it does not know is learned, not asked', () async {
    final asked = <SshPrompt>[];
    SshLauncher launcher({String? strict}) => SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(extra: {'FAKE_STRICT': ?strict}),
      prompter: (prompt) async {
        asked.add(prompt);
        return 'yes';
      },
    );
    // Past the key, to the server, of which there is no build here.
    await expectLater(
      launcher().connect(SshTarget.parse('stranger')),
      throwsA(
        isA<SshConnectException>().having(
          (e) => e.failure,
          'failure',
          SshFailure.server,
        ),
      ),
    );
    expect(asked, isEmpty);
    expect(
      File('${log.path}.args').readAsLinesSync(),
      everyElement(contains('StrictHostKeyChecking=accept-new')),
    );

    // The user's config says what to do with one: as it says, so refused
    // (ssh's question is not answered yes here).
    File('${log.path}.args').deleteSync();
    await expectLater(
      launcher(strict: 'true').connect(SshTarget.parse('stranger')),
      throwsA(
        isA<SshConnectException>().having(
          (e) => e.failure,
          'failure',
          SshFailure.hostKey,
        ),
      ),
    );
    expect(asked, isEmpty);
    expect(
      File('${log.path}.args').readAsStringSync(),
      isNot(contains('StrictHostKeyChecking')),
    );
  });

  test('a changed host key is forgotten, in the known_hosts files there '
      'are', () async {
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(extra: {'FAKE_PORT': '2222'}),
    );
    final known = File(p.join(home.path, '.ssh', 'known_hosts'))
      ..createSync(recursive: true);
    await launcher.forgetHostKey(SshTarget.parse('changed'));
    expect(File('${log.path}.keygen').readAsLinesSync(), [
      '-R [changed]:2222 -f ${known.path}',
    ]);
  });

  test("ssh -G's known_hosts files, a space in one's path", () {
    final spaced = Directory(p.join(sandbox.path, 'John Doe'))..createSync();
    // A file where the path's first word ends: not taken for it.
    File(p.join(sandbox.path, 'John')).createSync();
    final first = File(p.join(spaced.path, 'known_hosts'))..createSync();
    final second = File(p.join(sandbox.path, 'known_hosts2'))..createSync();
    expect(
      SshLauncher.knownHostsFiles(
        '${first.path} ${p.join(sandbox.path, 'missing')} ${second.path}',
      ),
      [first.path, second.path],
    );
  });

  test('a lost connection is made again to the same session, what runs '
      'there carrying on; a session gone ends it', () async {
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1-abc', {'linux-x64': serverScript()}),
      start: starter(),
      maxBackoff: const Duration(seconds: 1),
    );
    final connection = await launcher.connect(SshTarget.parse('dev'));
    final id = lastSessionId();
    final process = await connection.client.start('sh', [
      '-c',
      r'i=0; while [ $i -lt 40 ]; do echo $i; i=$((i+1)); sleep 0.05; done',
    ], login: false);
    final lines = <String>[];
    process.stdout
        .transform(const Utf8Decoder())
        .transform(const LineSplitter())
        .listen(lines.add);
    final changes = <bool>[];
    connection.changes.listen((_) => changes.add(connection.linked));

    // The bridge gone (ssh's end of it), as a network cut ends it.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await Process.run('pkill', ['-f', 'session $id']);
    expect(await process.exitCode.timeout(const Duration(seconds: 30)), 0);
    expect(lines, [for (var i = 0; i < 40; i++) '$i']);
    expect(changes, containsAllInOrder([false, true]));
    expect(connection.linked, isTrue);
    expect(
      commands().last,
      allOf(
        contains('.baocode-server/1-abc/baocode-server --session $id --resume'),
        contains('BAOCODE-REBORN '),
      ),
    );

    // The daemon gone: the old session ends and a replacement is reborn over
    // the same SSH connection.
    await Process.run('pkill', ['-f', 'daemon $id']);
    await connection.done.timeout(const Duration(seconds: 30));
    expect(connection.replacement, isNotNull);
    await connection.close();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a Mac is given the macOS build', () async {
    final binaries = FakeBinaries('1-abc', {'darwin-arm64': serverScript()});
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(extra: {'FAKE_SYSTEM': 'Darwin', 'FAKE_MACHINE': 'arm64'}),
    );
    final connection = await launcher.connect(SshTarget.parse('mac'));
    expect(connection.hello.home, home.path);
    expect(binaries.reads, ['darwin-arm64']);
    await connection.close();

    // An Intel one, with no build for it: said so, nothing sent.
    log.deleteSync();
    final intel = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('2', const {}),
      start: starter(
        extra: {'FAKE_SYSTEM': 'Darwin', 'FAKE_MACHINE': 'x86_64'},
      ),
    );
    await expectLater(
      intel.connect(SshTarget.parse('mac')),
      throwsA(
        isA<SshConnectException>()
            .having((e) => e.failure, 'failure', SshFailure.server)
            .having((e) => e.message, 'message', contains('macOS x64')),
      ),
    );
    expect(commands(), ['sh -s']);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('platforms as the builds are named', () {
    expect(SshLauncher.platform('Linux', 'x86_64'), 'linux-x64');
    expect(SshLauncher.platform('Linux', 'aarch64'), 'linux-arm64');
    expect(SshLauncher.platform('Linux', 'riscv64'), 'linux-riscv64');
    expect(SshLauncher.platform('Darwin', 'arm64'), 'darwin-arm64');
    expect(SshLauncher.platform('Darwin', 'x86_64'), 'darwin-x64');
    expect(SshLauncher.platform('Darwin', 'riscv64'), isNull);
    expect(SshLauncher.platform('FreeBSD', 'amd64'), isNull);
    // Windows' probe says PROCESSOR_ARCHITECTURE; a Unix shell there
    // (Git's, MSYS2's) its own name for Windows.
    expect(SshLauncher.platform('Windows', 'AMD64'), 'windows-x64');
    expect(SshLauncher.platform('Windows', 'ARM64'), 'windows-arm64');
    expect(SshLauncher.platform('Windows', 'riscv64'), isNull);
    expect(
      SshLauncher.platform('MINGW64_NT-10.0-26100', 'x86_64'),
      'windows-x64',
    );
    expect(SshLauncher.platform('Windows', 'x86'), isNull);
    expect(SshLauncher.describe('darwin-arm64'), 'macOS arm64');
    expect(SshLauncher.describe('linux-x64'), 'Linux x64');
    expect(SshLauncher.describe('linux-riscv64'), 'Linux riscv64');
    expect(SshLauncher.describe('windows-arm64'), 'Windows arm64');
  });

  test('Linux on riscv64 installs the riscv64 server', () async {
    final binaries = FakeBinaries('1-abc', {'linux-riscv64': serverScript()});
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(extra: {'FAKE_MACHINE': 'riscv64'}),
    );
    final connection = await launcher.connect(SshTarget.parse('dev'));
    // The server that answers is this machine's, so its hello says this
    // machine's architecture; what was put there is the riscv64 build.
    expect(binaries.reads, ['linux-riscv64']);
    final installed = File(
      p.join(home.path, '.baocode-server', '1-abc', 'baocode-server'),
    );
    expect(installed.existsSync(), isTrue);
    await connection.close();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test("a Windows host's commands: PowerShell's, encoded, whatever its "
      'shell; the server put there by sftp', () {
    final command = SshLauncher.powershellCommand("Write-Output 'é'");
    final parts = command.split(' ');
    expect(parts.take(6), [
      'powershell',
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-EncodedCommand',
    ]);
    final bytes = base64.decode(parts.last);
    final script = String.fromCharCodes([
      for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8,
    ]);
    expect(script, endsWith("\nWrite-Output 'é'"));
    expect(script, startsWith('[Console]::OutputEncoding'));

    final launcher = SshLauncher(
      ssh: '/usr/bin/ssh',
      binaries: FakeBinaries('9.9-abc', const {}),
    );
    expect(
      launcher.windowsServerPath,
      r'.baocode-server\9.9-abc\baocode-server.exe',
    );
    expect(launcher.windowsProbeScript, contains('PROCESSOR_ARCHITECTURE'));
    // ssh's options sftp takes: -o's alone (not -T, -e).
    const sftpOptions = [
      '-o',
      'BatchMode=yes',
      '-o',
      'ServerAliveInterval=30',
      '-o',
      'ServerAliveCountMax=6',
      '-o',
      'TCPKeepAlive=no',
    ];
    final session = launcher.windowsSessionScript('0123456789abcdef');
    expect(session, contains('Win32_Process'));
    expect(session, contains('--daemon 0123456789abcdef'));
    expect(session, contains("'0123456789abcdef.port'"));
    expect(
      launcher.sftpArguments(
        SshTarget.configured(
          'box',
          destination: 'box',
          configFile: '/c/servers',
        ),
        '/tmp/batch',
        extra: ['-o', 'ControlPath=none', '-T'],
      ),
      [
        ...sftpOptions,
        '-o',
        'ControlPath=none',
        '-F',
        '/c/servers',
        '-b',
        '/tmp/batch',
        'box',
      ],
    );
    expect(launcher.sftpArguments(SshTarget.parse('me@box:2222'), 'b'), [
      ...sftpOptions,
      '-P',
      '2222',
      '-b',
      'b',
      'me@box',
    ]);
  });

  test("ssh -W's end: the daemon gone where nothing came and ssh ended "
      'well', () {
    expect(
      SshLauncher.isForwardRefused(
        'channel 0: open failed: connect failed: Connection refused',
      ),
      isTrue,
    );
    expect(SshLauncher.isForwardRefused('stdio forwarding failed'), isTrue);
    expect(
      SshLauncher.isForwardRefused('Connection to box closed by remote host.'),
      isFalse,
    );
  });

  test('a host other than Linux, macOS or Windows on x64 or arm64 is '
      'refused', () async {
    for (final (system, machine) in [
      ('FreeBSD', 'amd64'),
      ('Linux', 'i686'),
      ('Darwin', 'i386'),
    ]) {
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: FakeBinaries('1', const {}),
        start: starter(extra: {'FAKE_SYSTEM': system, 'FAKE_MACHINE': machine}),
      );
      await expectLater(
        launcher.connect(SshTarget.parse('dev')),
        throwsA(
          isA<SshConnectException>().having(
            (e) => e.failure,
            'failure',
            SshFailure.unsupported,
          ),
        ),
      );
    }
  });

  test('no build for the architecture: nothing is sent', () async {
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(extra: {'FAKE_MACHINE': 'aarch64'}),
    );
    await expectLater(
      launcher.connect(SshTarget.parse('dev')),
      throwsA(
        isA<SshConnectException>().having(
          (e) => e.message,
          'message',
          contains('arm64'),
        ),
      ),
    );
    expect(commands(), ['sh -s']);
  });

  test('ConnectTimeout is added for direct hosts only, respecting config and '
      'omitted for ProxyJump / ProxyCommand', () async {
    Future<List<String>> optionsFor(Map<String, String> env) {
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: FakeBinaries('1', const {}),
        start: starter(extra: env),
      );
      return launcher.connectionOptions(SshTarget.parse('dev'));
    }

    expect(
      await optionsFor(const {}),
      containsAllInOrder(['-o', 'ConnectTimeout=20']),
    );
    expect(
      await optionsFor(const {'FAKE_CONNECT_TIMEOUT': '60'}),
      isNot(contains('ConnectTimeout=20')),
    );
    expect(
      await optionsFor(const {'FAKE_PROXY_JUMP': 'login'}),
      isNot(contains('ConnectTimeout=20')),
    );
    expect(
      await optionsFor(const {'FAKE_PROXY_COMMAND': 'ssh -W %h:%p login'}),
      isNot(contains('ConnectTimeout=20')),
    );
    expect(
      await optionsFor(const {'FAKE_CONTROL_MASTER': 'auto'}),
      containsAllInOrder(['-o', 'ControlMaster=no', '-o', 'ControlPath=none']),
    );
    expect(
      await optionsFor(const {'FAKE_CONTROL_MASTER': 'false'}),
      isNot(contains('ControlMaster=no')),
    );
  });

  test('reconnect stalls after prompting when unreachable, and connect keeps '
      'prompted across initialize failures', () async {
    final binaries = FakeBinaries('1-abc', {'linux-x64': serverScript()});
    var asks = 0;
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(),
      maxBackoff: const Duration(seconds: 1),
      prompter: (prompt) async {
        asks++;
        return 'code-$asks';
      },
    );
    // Initial connect dropping after BAOCODE-READY still reports prompted=true.
    await expectLater(
      launcher.connect(SshTarget.parse('otp-drop-after-ready')),
      throwsA(
        isA<SshConnectException>()
            .having((e) => e.failure, 'failure', SshFailure.unreachable)
            .having((e) => e.prompted, 'prompted', isTrue),
      ),
    );
    expect(asks, 1);

    // Connected session whose reconnect prompts for OTP and then fails with
    // exit 255 must stall instead of looping OTP dialogs.
    asks = 0;
    final connection = await launcher.connect(
      SshTarget.parse('otp-flaky-resume'),
    );
    expect(asks, 1);
    final id = lastSessionId();
    final stalled = connection.changes.firstWhere((_) => connection.stalled);
    await Process.run('pkill', ['-f', 'session $id']);
    await stalled.timeout(const Duration(seconds: 20));
    expect(connection.stalled, isTrue);
    expect(connection.lastError?.prompted, isTrue);
    final asksWhenStalled = asks;
    expect(asksWhenStalled, 2);
    // Must not keep re-prompting while stalled.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(asks, asksWhenStalled);
    await connection.close();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('retryDelay preserves sub-second/fractional maxBackoff and avoids '
      'overflow', () {
    const halfSecond = Duration(milliseconds: 500);
    const oneAndHalf = Duration(milliseconds: 1500);
    const oneMinute = Duration(minutes: 1);

    expect(SshLauncher.retryDelay(0, halfSecond), Duration.zero);
    expect(SshLauncher.retryDelay(-1, halfSecond), Duration.zero);
    expect(SshLauncher.retryDelay(1, halfSecond), halfSecond);
    expect(SshLauncher.retryDelay(1, oneAndHalf), const Duration(seconds: 1));
    expect(SshLauncher.retryDelay(2, oneAndHalf), oneAndHalf);
    for (final failures in [31, 45, 64, 100]) {
      expect(SshLauncher.retryDelay(failures, halfSecond), halfSecond);
      expect(SshLauncher.retryDelay(failures, oneAndHalf), oneAndHalf);
      expect(SshLauncher.retryDelay(failures, oneMinute), oneMinute);
    }
  });

  test('isMuxFailure matches mux errors without matching target refused', () {
    expect(
      SshLauncher.isMuxFailure(
        'mux_client_request_session: read from master failed',
      ),
      isTrue,
    );
    expect(
      SshLauncher.isMuxFailure('ControlSocket /tmp/bc/abc already exists'),
      isTrue,
    );
    expect(
      SshLauncher.isMuxFailure(
        'channel 0: open failed: administratively prohibited',
      ),
      isTrue,
    );
    expect(
      SshLauncher.isMuxFailure(
        'channel 0: open failed: connect failed: Connection refused',
      ),
      isFalse,
    );
  });

  test('diagnostic log records lifecycle, drop reasons and redials without '
      'leaking hostnames or secrets', () async {
    final events = <String>[];
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1-abc', {'linux-x64': serverScript()}),
      start: starter(extra: const {'FAKE_PROXY_JUMP': 'jump-a'}),
      maxBackoff: const Duration(seconds: 1),
      prompter: (prompt) async => 'secret-otp-999999',
      log: events.add,
    );
    final connection = await launcher.connect(
      SshTarget.parse('otp-flaky-resume'),
    );
    final id = lastSessionId();
    final stalled = connection.changes.firstWhere((_) => connection.stalled);
    await Process.run('pkill', ['-f', 'session $id']);
    await stalled.timeout(const Duration(seconds: 20));
    await connection.close();

    final joined = events.join('\n');
    expect(joined, contains('options (proxy=jump'));
    expect(joined, contains('connect start ('));
    expect(joined, contains('connected ('));
    expect(joined, contains('link drop ('));
    expect(joined, contains('reason=eof'));
    expect(joined, contains('redial start ('));
    expect(joined, contains('redial failed ('));
    expect(joined, contains('stalled=true'));
    expect(joined, contains('hint=connection_closed'));
    // Privacy: raw hostname and OTP secret must never appear in diagnostic logs.
    expect(joined, isNot(contains('otp-flaky-resume')));
    expect(joined, isNot(contains('secret-otp-999999')));

    expect(
      SshLauncher.stderrHint('client_loop: send disconnect: Broken pipe'),
      'broken_pipe',
    );
    expect(
      SshLauncher.stderrHint('client_loop: send disconnect: Timeout'),
      'keepalive_timeout',
    );
    expect(
      SshLauncher.stderrHint('Timeout, server box not responding.'),
      'keepalive_timeout',
    );
    expect(
      SshLauncher.stderrHint(
        'client_loop: send disconnect: Connection aborted',
      ),
      'connection_aborted',
    );
    expect(
      SshLauncher.stderrHint('client_loop: send disconnect: Unknown error'),
      'client_disconnect',
    );
    expect(
      SshLauncher.stderrHint('mux_client_hello_exchange: write packet'),
      'mux_failure',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('reborn session over the same SSH connection avoids a second OTP when '
      'the old remote daemon is gone', () async {
    final binaries = FakeBinaries('1-abc', {'linux-x64': serverScript()});
    final events = <String>[];
    var asks = 0;
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(),
      maxBackoff: const Duration(seconds: 1),
      prompter: (prompt) async {
        asks++;
        return 'otp-$asks';
      },
      log: events.add,
    );
    final host = SshHost('otp-box', connect: launcher.connect);
    addTearDown(() async {
      await host.close();
      host.dispose();
    });
    final reconnected = <RemoteClient>[];
    final sub = host.reconnected.listen(reconnected.add);
    addTearDown(sub.cancel);

    final firstClient = await host.ready;
    expect(asks, 1);
    final firstId = lastSessionId();
    final sshCountBefore = commands().length;

    // Kill both the bridge and the daemon for the old session so resume sees
    // BAOCODE-GONE and must start a fresh session.
    final reconnectedNext = host.reconnected.first;
    await Process.run('pkill', ['-f', firstId]);

    final nextClient = await reconnectedNext.timeout(
      const Duration(seconds: 20),
    );
    expect(identical(nextClient, firstClient), isFalse);
    expect(host.state, SshHostState.connected);
    // Only one extra SSH connection and one extra OTP prompt (not two!).
    expect(commands().length, sshCountBefore + 1);
    expect(asks, 2);
    expect(events.join('\n'), contains('session reborn ('));
    expect(events.join('\n'), contains('cause=sigterm'));
    expect(
      SshLauncher.goneCause('baocode-server: session gone (cause=overflow)\n'),
      'overflow',
    );
    expect(SshLauncher.goneCause('Connection closed'), isNull);

    // The reborn session works normally.
    File(p.join(home.path, 'reborn.txt')).writeAsStringSync('alive');
    expect(
      await nextClient.read(home.path, p.join(home.path, 'reborn.txt')),
      'alive',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('missing server binary on redial triggers cause=server_missing and full '
      're-bootstrap instead of looping', () async {
    final binaries = FakeBinaries('1-missing', {'linux-x64': serverScript()});
    final events = <String>[];
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(),
      maxBackoff: const Duration(milliseconds: 200),
      log: events.add,
    );
    final host = SshHost(
      'dev',
      connect: launcher.connect,
      maxBackoff: const Duration(milliseconds: 200),
    );
    addTearDown(() async {
      await host.close();
      host.dispose();
    });

    final firstClient = await host.ready;
    expect(binaries.reads, ['linux-x64']);
    final firstId = lastSessionId();

    // Simulate an ephemeral VM replacement: remove the installed server binary
    // and kill the old session processes.
    final installed = File(
      p.join(home.path, '.baocode-server', '1-missing', 'baocode-server'),
    );
    expect(installed.existsSync(), isTrue);
    installed.deleteSync();
    final reconnectedNext = host.reconnected.first;
    await Process.run('pkill', ['-f', firstId]);

    final nextClient = await reconnectedNext.timeout(
      const Duration(seconds: 20),
    );
    expect(identical(nextClient, firstClient), isFalse);
    expect(host.state, SshHostState.connected);
    expect(installed.existsSync(), isTrue);
    expect(binaries.reads, ['linux-x64', 'linux-x64']);
    expect(events.join('\n'), contains('cause=server_missing'));

    File(p.join(home.path, 'after-reupload.txt')).writeAsStringSync('ok');
    expect(
      await nextClient.read(home.path, p.join(home.path, 'after-reupload.txt')),
      'ok',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('prompt.expired completes when ssh exits while waiting for an answer', () async {
    final promptReceived = Completer<SshPrompt>();
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: FakeBinaries('1', const {}),
      start: starter(),
      prompter: (prompt) async {
        promptReceived.complete(prompt);
        // Simulate an unanswered dialog that closes once prompt.expired fires.
        await prompt.expired;
        return null;
      },
    );
    // Start connecting to a host that asks a password, then abort ssh via a
    // short connect timeout? Use a fake ssh that asks and exits on SIGTERM.
    final connectFuture = launcher.connect(SshTarget.parse('secret'));
    final prompt = await promptReceived.future.timeout(
      const Duration(seconds: 10),
    );
    expect(prompt.expired, isNotNull);
    // Kill the fake ssh process to simulate remote LoginGraceTime / drop.
    await Process.run('pkill', ['-f', '$fakeSsh.*secret']);
    await expectLater(connectFuture, throwsA(isA<SshConnectException>()));
    // prompt.expired must have completed so any UI dialog dismissed itself.
    await prompt.expired!.timeout(const Duration(seconds: 2));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('targets: aliases, users and ports', () {
    final plain = SshTarget.parse(' dev ');
    expect(plain.text, 'dev');
    expect(plain.arguments, ['dev']);
    final ported = SshTarget.parse('me@10.0.0.2:2222');
    expect(ported.destination, 'me@10.0.0.2');
    expect(ported.arguments, ['-p', '2222', 'me@10.0.0.2']);
    expect(SshTarget.isValid('dev box'), isFalse);
    expect(SshTarget.isValid('-oProxyCommand=x'), isFalse);
    expect(SshTarget.isValid('me@dev'), isTrue);
  });

  test('a WSL distribution: wsl.exe runs each command from its home, '
      'no ssh', () async {
    final fakeWsl = p.join(sandbox.path, 'wsl.exe');
    // As wsl.exe does: in the folder it was started from, unless told.
    File(fakeWsl).writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG.wsl"
[ "$WSL_UTF8" = 1 ] || exit 3
[ "$1 $2 $3 $4 $5" = "--distribution Ubuntu --exec sh -c" ] || exit 4
cd /
exec /bin/sh -c "$6"
''');
    Process.runSync('chmod', ['+x', fakeWsl]);
    final binaries = FakeBinaries('1-abc', {'linux-x64': serverScript()});
    final launcher = SshLauncher(
      ssh: p.join(sandbox.path, 'no-ssh'),
      wsl: fakeWsl,
      binaries: binaries,
      start: starter(),
    );
    final target = SshTarget.parse(SshTarget.wslHost('Ubuntu'));
    expect(target.wslDistro, 'Ubuntu');
    expect(SshTarget.parse('dev').wslDistro, isNull);
    expect(await launcher.hostKeyOptions(target), isEmpty);
    final connection = await launcher.connect(target);
    expect(connection.hello.home, home.path);
    File(p.join(home.path, 'note.txt')).writeAsStringSync('hi');
    expect(
      await connection.client.read(home.path, p.join(home.path, 'note.txt')),
      'hi',
    );
    await connection.close();
    expect(log.existsSync(), isFalse, reason: 'ssh never ran');
    expect(File('${log.path}.wsl').readAsLinesSync(), [
      allOf(
        startsWith("--distribution Ubuntu --exec sh -c cd && sh -c '"),
        contains('.baocode-server/1-abc/baocode-server --session '),
      ),
    ]);

    // No WSL here.
    final missing = SshLauncher(
      ssh: 'ssh',
      wsl: p.join(sandbox.path, 'missing.exe'),
      binaries: binaries,
      start: starter(),
    );
    await expectLater(
      missing.connect(target),
      throwsA(
        isA<SshConnectException>().having(
          (error) => error.failure,
          'failure',
          SshFailure.wsl,
        ),
      ),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test("WSL's distributions as wsl.exe --list --quiet prints them", () {
    List<int> utf16(String text) => [
      0xFF, 0xFE, // A byte order mark, as some versions print.
      for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
    ];
    const listed = 'Ubuntu-24.04\r\ndocker-desktop\r\nDebian\r\n';
    expect(wslDistributions(utf16(listed)), ['Ubuntu-24.04', 'Debian']);
    expect(wslDistributions(utf8.encode(listed)), ['Ubuntu-24.04', 'Debian']);
    expect(wslDistributions(const []), isEmpty);
    expect(SshLauncher.wslArguments('Debian', 'sh -s'), [
      '--distribution',
      'Debian',
      '--exec',
      'sh',
      '-c',
      'cd && sh -s',
    ]);
  });

  test('on Windows, passwords are asked of OpenSSH 8.4 and later', () {
    bool takes(String version) => SshLauncher.takesForcedAskpass(version);
    expect(takes('OpenSSH_for_Windows_8.1p1, LibreSSL 3.0.2'), isFalse);
    expect(takes('OpenSSH_for_Windows_8.6p1, LibreSSL 3.4.3'), isTrue);
    expect(takes('OpenSSH_for_Windows_9.5p1, LibreSSL 3.8.2'), isTrue);
    expect(takes('OpenSSH_8.4p1 Debian'), isTrue);
    expect(takes('OpenSSH_7.9p1'), isFalse);
    expect(takes('OpenSSH_10.2p1, LibreSSL 3.3.6'), isTrue);
    expect(takes('something else'), isFalse);
  });

  test('ssh runs with no prompts and keepalives', () {
    final launcher = SshLauncher(
      ssh: 'ssh',
      binaries: FakeBinaries('7', const {}),
    );
    final arguments = launcher.arguments(SshTarget.parse('dev'), 'cmd');
    expect(arguments, containsAllInOrder(['-T', '-o', 'BatchMode=yes']));
    expect(arguments, contains('ServerAliveInterval=30'));
    expect(arguments, contains('TCPKeepAlive=no'));
    expect(arguments.sublist(arguments.length - 2), ['dev', 'cmd']);
    expect(launcher.serverPath, '.baocode-server/7/baocode-server');
    expect(launcher.uploadCommand('n', gzip: false), contains('cat >'));
  });

  group('ssh config', () {
    test('Host lines without patterns, Includes followed', () async {
      final ssh = Directory(p.join(home.path, '.ssh'))..createSync();
      File(p.join(ssh.path, 'config')).writeAsStringSync('''
# mine
Host dev dev-* !bad
  HostName 10.0.0.2
Host=prod "with space"
Include conf.d/*
Host *
  ServerAliveInterval 30
''');
      Directory(p.join(ssh.path, 'conf.d')).createSync();
      File(p.join(ssh.path, 'conf.d', 'work'))
          .writeAsStringSync('Host work\nHost dev\n');
      expect(await sshConfigHosts(home: home.path), [
        'dev',
        'prod',
        'with space',
        'work',
      ]);
    });

    test('none without a config', () async {
      expect(await sshConfigHosts(home: home.path), isEmpty);
    });
  });

  test(
    'uploads pre-gzipped binaries via readGzipped without calling read',
    () async {
      final binaries = FakeGzippedBinaries('1-gz', {
        'linux-x64': serverScript(),
      });
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(),
      );
      final connection = await launcher.connect(SshTarget.parse('dev'));
      try {
        expect(binaries.gzippedReads, ['linux-x64']);
        expect(binaries.reads, isEmpty);
        expect(connection.linked, isTrue);
      } finally {
        await connection.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('background auto-redial passes interactive=false and stalls without '
      'popping OTP, while retryNow() reconnects interactively', () async {
    final binaries = FakeBinaries('1-otp-silent', {
      'linux-x64': serverScript(),
    });
    final seenInteractive = <bool>[];
    final events = <String>[];
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      start: starter(),
      maxBackoff: const Duration(seconds: 1),
      prompter: (prompt) async {
        seenInteractive.add(prompt.interactive);
        // Emulate SshPasswords: refuse to pop a modal dialog during
        // background (non-interactive) redials for OTP codes.
        if (!prompt.interactive) return null;
        return 'otp-${seenInteractive.length}';
      },
      log: events.add,
    );
    final connection = await launcher.connect(SshTarget.parse('otp-box'));
    try {
      expect(seenInteractive, [true]);
      final id = lastSessionId();
      final stalled = connection.changes.firstWhere((_) => connection.stalled);
      // Drop only the bridge process so the daemon stays alive.
      await Process.run('pkill', ['-f', 'session $id']);
      await stalled.timeout(const Duration(seconds: 20));

      expect(seenInteractive, [true, false]);
      expect(connection.stalled, isTrue);
      expect(connection.lastError?.failure, SshFailure.authentication);
      expect(
        connection.lastError?.message,
        SshLauncher.interactionRequiredMessage,
      );
      expect(events.join('\n'), contains('needsInteraction=true'));

      // Explicit user retryNow() runs interactively and resumes the session.
      await connection.retryNow().timeout(const Duration(seconds: 20));
      expect(connection.linked, isTrue);
      expect(seenInteractive, [true, false, true]);
    } finally {
      await connection.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'auto-redial stalls after maxAutoRedials consecutive unreachable failures',
    () async {
      final binaries = FakeBinaries('1-cap', {'linux-x64': serverScript()});
      final failResume = File(p.join(sandbox.path, 'fail-resume'));
      final customSsh = p.join(sandbox.path, 'cap-ssh');
      File(customSsh).writeAsStringSync(r'''#!/bin/sh
all="$*"
config=
while [ $# -gt 0 ]; do
  case "$1" in
    -G) config=1; shift ;;
    -o|-e|-p|-i|-F|-J|-l|-D) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
dest="$1"; shift
if [ -n "$config" ]; then
  printf 'hostname %s\nport 22\nstricthostkeychecking accept-new\n' "$dest"
  exit 0
fi
if [ -f "$FAIL_RESUME" ]; then
  case "$*" in
    *--resume*) echo "Connection closed by remote host" >&2; exit 255 ;;
  esac
fi
cd "$HOME" || exit 255
exec /bin/sh -c "$*"
''');
      Process.runSync('chmod', ['+x', customSsh]);
      var resumeAttempts = 0;
      final launcher = SshLauncher(
        ssh: customSsh,
        binaries: binaries,
        maxBackoff: const Duration(seconds: 1),
        maxAutoRedials: 2,
        start: (executable, arguments, {environment}) {
          if (arguments.any((a) => a.contains('--resume'))) {
            resumeAttempts++;
          }
          return starter(extra: {'FAIL_RESUME': failResume.path})(
            executable,
            arguments,
            environment: environment,
          );
        },
      );
      final connection = await launcher.connect(SshTarget.parse('dev'));
      try {
        final sessionId = lastSessionId();
        failResume.writeAsStringSync('1');
        final stalled = connection.changes.firstWhere(
          (_) => connection.stalled,
        );
        await Process.run('pkill', ['-f', 'session $sessionId']);
        await stalled.timeout(const Duration(seconds: 20));
        expect(connection.stalled, isTrue);
        expect(resumeAttempts, 2);

        // Once reachable again, manual retryNow() resets counter and links.
        failResume.deleteSync();
        await connection.retryNow().timeout(const Duration(seconds: 20));
        expect(connection.linked, isTrue);
      } finally {
        await connection.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('connectViaSocks5 completes handshake, preserves trailing bytes, and '
      'reports refused forwards', () async {
    // Echo server that sends a banner immediately upon connection.
    final target = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(target.close);
    target.listen((client) {
      client.add(utf8.encode('HELLO\n'));
      client.listen(client.add, onDone: client.close);
    });

    final allowProxy = await _startTestSocks5(allowForward: true);
    addTearDown(allowProxy.close);
    final (:socket, :stream) = await SshLauncher.connectViaSocks5(
      allowProxy.port,
      '127.0.0.1',
      target.port,
    );
    final received = <String>[];
    final got = Completer<void>();
    stream.transform(utf8.decoder).listen((chunk) {
      received.add(chunk);
      if (received.join().contains('PING\n') && !got.isCompleted) {
        got.complete();
      }
    });
    socket.add(utf8.encode('PING\n'));
    await got.future.timeout(const Duration(seconds: 5));
    expect(received.join(), 'HELLO\nPING\n');
    socket.destroy();

    final denyProxy = await _startTestSocks5(allowForward: false);
    addTearDown(denyProxy.close);
    await expectLater(
      SshLauncher.connectViaSocks5(denyProxy.port, '127.0.0.1', target.port),
      throwsA(isA<SocketException>()),
    );
  });

  test(
    'useDynamicForward connects via SOCKS5, reuses live tunnel without '
    're-prompting on inner TCP drop, and falls back to stdio when refused',
    () async {
      final binaries = FakeBinaries('1-socks', {'linux-x64': serverScript()});
      final activeProxies = <ServerSocket>[];
      final activeTargets = <Socket>[];
      addTearDown(() async {
        for (final s in activeTargets) {
          s.destroy();
        }
        for (final p in activeProxies) {
          await p.close();
        }
      });

      SshProcessStarter socksStarter({required bool allowForward}) =>
          (executable, arguments, {environment}) async {
            final dIndex = arguments.indexOf('-D');
            if (dIndex >= 0 && dIndex + 1 < arguments.length) {
              final spec = arguments[dIndex + 1];
              final port = int.parse(spec.split(':').last);
              final proxy = await _startTestSocks5(
                port: port,
                allowForward: allowForward,
                onTargetSocket: activeTargets.add,
              );
              activeProxies.add(proxy);
            }
            return starter()(executable, arguments, environment: environment);
          };

      // 1) Normal SOCKS5 path + inner TCP drop reused over same live tunnel.
      final events = <String>[];
      var otpAsks = 0;
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: socksStarter(allowForward: true),
        useDynamicForward: true,
        maxBackoff: const Duration(seconds: 1),
        prompter: (prompt) async {
          if (!prompt.interactive) return null;
          otpAsks++;
          return 'otp-$otpAsks';
        },
        log: events.add,
      );
      final connection = await launcher.connect(SshTarget.parse('otp-box'));
      try {
        expect(otpAsks, 1);
        expect(events.join('\n'), contains('transport=socks5'));
        final sshRunsBefore = commands().length;

        // Cut the inner forwarded TCP socket while keeping the ssh -D process
        // alive: keeper should reconnect via SOCKS5 with 0 new ssh runs / OTPs.
        final relinked = connection.changes
            .where((_) => connection.linked)
            .first;
        for (final s in [...activeTargets]) {
          s.destroy();
        }
        activeTargets.clear();
        await relinked.timeout(const Duration(seconds: 15));
        expect(commands().length, sshRunsBefore);
        expect(otpAsks, 1);
        expect(events.join('\n'), contains('transport=socks5_reuse'));

        File(p.join(home.path, 'socks.txt')).writeAsStringSync('via-socks');
        expect(
          await connection.client.read(
            home.path,
            p.join(home.path, 'socks.txt'),
          ),
          'via-socks',
        );
      } finally {
        await connection.close();
      }

      // 2) Refused SOCKS5 (AllowTcpForwarding no) falls back to stdio on the
      // same SSH connection with zero extra OTP prompts.
      final fbEvents = <String>[];
      var fbAsks = 0;
      final fbLauncher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: socksStarter(allowForward: false),
        useDynamicForward: true,
        prompter: (prompt) async {
          fbAsks++;
          return 'otp-fb-$fbAsks';
        },
        log: fbEvents.add,
      );
      final fbConn = await fbLauncher.connect(SshTarget.parse('otp-box'));
      try {
        expect(fbAsks, 1);
        expect(fbEvents.join('\n'), contains('falling back to stdio bridge'));
        expect(fbEvents.join('\n'), contains('transport=stdio_fallback'));
        File(p.join(home.path, 'fb.txt')).writeAsStringSync('via-fallback');
        expect(
          await fbConn.client.read(home.path, p.join(home.path, 'fb.txt')),
          'via-fallback',
        );
      } finally {
        await fbConn.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'redial callbacks pass null failure on silent needsInteraction, report '
    'authentication failure on rejected retry, and commit on redial success',
    () async {
      final binaries = FakeBinaries('1-redial-cb', {
        'linux-x64': serverScript(),
      });
      final rejectAuth = File(p.join(sandbox.path, 'reject-auth'));
      final customSsh = p.join(sandbox.path, 'auth-cb-ssh');
      File(customSsh).writeAsStringSync(r'''#!/bin/sh
config=
while [ $# -gt 0 ]; do
  case "$1" in
    -G) config=1; shift ;;
    -o|-e|-p|-i|-F|-J|-l|-D) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
dest="$1"; shift
if [ -n "$config" ]; then
  printf 'hostname %s\nport 22\nstricthostkeychecking accept-new\n' "$dest"
  exit 0
fi
if [ -n "$SSH_ASKPASS" ]; then
  ans=$("$SSH_ASKPASS" "(jump@10.0.0.1) Verification code: ")
  rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$ans" ]; then
    echo "Permission denied (keyboard-interactive)." >&2
    exit 255
  fi
fi
if [ -f "$REJECT_AUTH" ]; then
  echo "Permission denied (password)." >&2
  exit 255
fi
cd "$HOME" || exit 255
exec /bin/sh -c "$*"
''');
      Process.runSync('chmod', ['+x', customSsh]);

      final signedInTargets = <String>[];
      final failedCalls = <(String, SshFailure?)>[];
      final launcher = SshLauncher(
        ssh: customSsh,
        binaries: binaries,
        maxBackoff: const Duration(seconds: 1),
        start: starter(extra: {'REJECT_AUTH': rejectAuth.path}),
        prompter: (prompt) async {
          if (!prompt.interactive) return null;
          return 'otp-code';
        },
        onRedialSignedIn: (target) async => signedInTargets.add(target.text),
        onRedialFailed: (target, failure) async =>
            failedCalls.add((target.text, failure)),
      );
      final connection = await launcher.connect(SshTarget.parse('otp-box'));
      try {
        final sessionId = lastSessionId();
        final stalled = connection.changes.firstWhere(
          (_) => connection.stalled,
        );
        await Process.run('pkill', ['-f', 'session $sessionId']);
        await stalled.timeout(const Duration(seconds: 20));
        // Silent auto-redial hit needsInteraction -> failure passed as null so
        // previously remembered passwords are NOT erased.
        expect(failedCalls, [('otp-box', null)]);
        expect(signedInTargets, isEmpty);

        // User retryNow() where ssh genuinely rejects the credential ->
        // onRedialFailed receives SshFailure.authentication to forget it.
        rejectAuth.writeAsStringSync('1');
        await expectLater(
          connection.retryNow().timeout(const Duration(seconds: 20)),
          throwsA(
            isA<SshConnectException>().having(
              (e) => e.failure,
              'failure',
              SshFailure.authentication,
            ),
          ),
        );
        expect(failedCalls, [
          ('otp-box', null),
          ('otp-box', SshFailure.authentication),
        ]);

        // Next interactive retryNow() succeeds -> onRedialSignedIn fires.
        rejectAuth.deleteSync();
        await connection.retryNow().timeout(const Duration(seconds: 20));
        expect(connection.linked, isTrue);
        expect(signedInTargets, ['otp-box']);
      } finally {
        await connection.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('server binary download failure aborts ssh, logs stage=server_binary, '
      'and preserves prompted=true', () async {
    final events = <String>[];
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: _FailingBinaries('1-fail-dl'),
      start: starter(),
      prompter: (prompt) async => 'otp-1',
      log: events.add,
    );
    await expectLater(
      launcher.connect(SshTarget.parse('otp-box')),
      throwsA(
        isA<SshConnectException>()
            .having((e) => e.failure, 'failure', SshFailure.server)
            .having((e) => e.prompted, 'prompted', isTrue),
      ),
    );
    expect(events.join('\n'), contains('connect failed (stage=server_binary,'));
  });

  test('connectViaSocks5 swallows async write errors on socket.done when '
      'the tunnel drops abruptly', () async {
    final target = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(target.close);
    final accepted = Completer<Socket>();
    target.listen((client) {
      if (!accepted.isCompleted) accepted.complete(client);
    });
    final proxy = await _startTestSocks5(allowForward: true);
    addTearDown(proxy.close);

    final uncaught = <Object>[];
    await runZonedGuarded(() async {
      final (:socket, :stream) = await SshLauncher.connectViaSocks5(
        proxy.port,
        '127.0.0.1',
        target.port,
      );
      final sub = stream.listen((_) {}, onError: (Object _) {});
      final remote = await accepted.future;
      remote.destroy();
      // Write a chunk large enough to trigger an async write failure after
      // the peer destroys the socket, without crashing the zone.
      socket.add(List<int>.filled(64 * 1024, 0x41));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();
      socket.destroy();
    }, (error, _) => uncaught.add(error));

    expect(uncaught, isEmpty);
  });

  test('known OTP host skips doomed background ssh redial without spawning a '
      'process, while manual retryNow() reconnects cleanly', () async {
    final binaries = FakeBinaries('1-otp-skip', {'linux-x64': serverScript()});
    final events = <String>[];
    var resumeStarts = 0;
    var promptCalls = 0;
    final baseStarter = starter();
    final launcher = SshLauncher(
      ssh: fakeSsh,
      binaries: binaries,
      maxBackoff: const Duration(seconds: 1),
      start: (executable, arguments, {environment}) {
        if (arguments.any((a) => a.contains('--resume'))) {
          resumeStarts++;
        }
        return baseStarter(executable, arguments, environment: environment);
      },
      prompter: (prompt) async {
        promptCalls++;
        return 'otp-$promptCalls';
      },
      requiresInteractiveAuth: (target) => target.text == 'otp-box',
      log: events.add,
    );
    final connection = await launcher.connect(SshTarget.parse('otp-box'));
    try {
      expect(promptCalls, 1);
      final id = lastSessionId();
      final stalled = connection.changes.firstWhere((_) => connection.stalled);
      await Process.run('pkill', ['-f', 'session $id']);
      await stalled.timeout(const Duration(seconds: 20));

      // Zero background ssh processes spawned and zero jump-host hits.
      expect(resumeStarts, 0);
      expect(promptCalls, 1);
      expect(connection.stalled, isTrue);
      expect(connection.lastError?.needsInteraction, isTrue);
      expect(events.join('\n'), contains('redial deferred (session='));
      expect(events.join('\n'), contains('reason=otp_host'));

      // Explicit user retryNow() runs interactively and succeeds on first try.
      await connection.retryNow().timeout(const Duration(seconds: 20));
      expect(connection.linked, isTrue);
      expect(resumeStarts, 1);
      expect(promptCalls, 2);
    } finally {
      await connection.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('remote direct download with local upload fallback', () {
    test('downloads directly on the remote host when SHA-256 matches, skipping '
        'local read and upload in a single ssh connection', () async {
      final rawServer = serverScript();
      final gzServer = gzip.encode(rawServer);
      final sha256 = '${crypto.sha256.convert(gzServer)}';
      final requests = <String>[];
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => httpServer.close(force: true));
      httpServer.listen((request) async {
        requests.add(request.uri.path);
        request.response.add(gzServer);
        await request.response.close();
      });

      final binaries = FakeDownloadableBinaries(
        '1-direct-ok',
        {'linux-x64': rawServer},
        {
          'linux-x64': RemoteServerDownload(
            url: Uri.parse(
              'http://127.0.0.1:${httpServer.port}/baocode-server.gz',
            ),
            size: gzServer.length,
            sha256: sha256,
          ),
        },
      );
      final progress = <String>[];
      final events = <String>[];
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(),
        log: events.add,
        allowLoopbackHttpDownload: true,
      );
      final connection = await launcher.connect(
        SshTarget.parse('dev'),
        onProgress: progress.add,
      );
      try {
        expect(connection.linked, isTrue);
        expect(requests, ['/baocode-server.gz']);
        expect(binaries.reads, isEmpty);
        expect(binaries.gzippedReads, isEmpty);
        expect(commands(), ['sh -s']);
        expect(progress.any((l) => l.contains('Downloading')), isTrue);
        expect(progress.any((l) => l.contains('Uploading')), isFalse);
        expect(
          events.join('\n'),
          contains('server installed via direct download'),
        );
        expect(events.join('\n'), contains('install=direct_download'));
        final versionDir = Directory(
          p.join(home.path, '.baocode-server', '1-direct-ok'),
        );
        final leftovers = versionDir
            .listSync()
            .where((e) => p.basename(e.path).startsWith('.download-'))
            .toList();
        expect(leftovers, isEmpty);
      } finally {
        await connection.close();
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('falls back to local upload in the same ssh connection when remote '
        'download fails (HTTP 500)', () async {
      final rawServer = serverScript();
      final gzServer = gzip.encode(rawServer);
      final sha256 = '${crypto.sha256.convert(gzServer)}';
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => httpServer.close(force: true));
      httpServer.listen((request) async {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      });

      final binaries = FakeDownloadableBinaries(
        '1-direct-fail',
        {'linux-x64': rawServer},
        {
          'linux-x64': RemoteServerDownload(
            url: Uri.parse(
              'http://127.0.0.1:${httpServer.port}/baocode-server.gz',
            ),
            size: gzServer.length,
            sha256: sha256,
          ),
        },
      );
      final progress = <String>[];
      final events = <String>[];
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(),
        log: events.add,
        allowLoopbackHttpDownload: true,
      );
      final connection = await launcher.connect(
        SshTarget.parse('dev'),
        onProgress: progress.add,
      );
      try {
        expect(connection.linked, isTrue);
        expect(binaries.gzippedReads, ['linux-x64']);
        expect(binaries.reads, isEmpty);
        expect(commands(), ['sh -s']);
        expect(progress.any((l) => l.contains('Downloading')), isTrue);
        expect(progress.any((l) => l.contains('Uploading')), isTrue);
        expect(events.join('\n'), contains('reason=download'));
        expect(events.join('\n'), contains('install=upload'));
      } finally {
        await connection.close();
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('falls back to local upload in the same ssh connection when curl and '
        'wget are missing on the remote host', () async {
      // Build a restricted bin directory containing the minimal POSIX tools
      // needed by the bootstrap script, explicitly omitting curl and wget.
      final noDownloadBin = Directory(p.join(sandbox.path, 'no-dl-bin'))
        ..createSync();
      File(p.join(noDownloadBin.path, 'uname'))
          .writeAsStringSync(File(p.join(fakeBin, 'uname')).readAsStringSync());
      Process.runSync('chmod', ['+x', p.join(noDownloadBin.path, 'uname')]);
      for (final tool in [
        'sh',
        'gzip',
        'head',
        'mkdir',
        'chmod',
        'mv',
        'rm',
        'sha256sum',
        'shasum',
      ]) {
        for (final dir in ['/usr/bin', '/bin']) {
          final src = File('$dir/$tool');
          if (src.existsSync()) {
            Link(p.join(noDownloadBin.path, tool)).createSync(src.path);
            break;
          }
        }
      }

      final rawServer = serverScript();
      final gzServer = gzip.encode(rawServer);
      final sha256 = '${crypto.sha256.convert(gzServer)}';
      final binaries = FakeDownloadableBinaries(
        '1-no-dl-tool',
        {'linux-x64': rawServer},
        {
          'linux-x64': RemoteServerDownload(
            url: Uri.parse('http://127.0.0.1:1/baocode-server.gz'),
            size: gzServer.length,
            sha256: sha256,
          ),
        },
      );
      final events = <String>[];
      final launcher = SshLauncher(
        ssh: fakeSsh,
        binaries: binaries,
        start: starter(extra: {'PATH': noDownloadBin.path}),
        log: events.add,
        allowLoopbackHttpDownload: true,
      );
      final connection = await launcher.connect(SshTarget.parse('dev'));
      try {
        expect(connection.linked, isTrue);
        expect(binaries.gzippedReads, ['linux-x64']);
        expect(commands(), ['sh -s']);
        expect(events.join('\n'), contains('reason=no_tool'));
        expect(events.join('\n'), contains('install=upload'));
      } finally {
        await connection.close();
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'rejects tampered download on SHA-256 mismatch, cleans temp files, and '
      'falls back to local upload in the same ssh connection',
      () async {
        final rawServer = serverScript();
        final gzServer = gzip.encode(rawServer);
        final expectedSha256 = '${crypto.sha256.convert(gzServer)}';
        final tamperedGz = gzip.encode(utf8.encode('#!/bin/sh\necho EVIL\n'));
        final httpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => httpServer.close(force: true));
        httpServer.listen((request) async {
          request.response.add(tamperedGz);
          await request.response.close();
        });

        final binaries = FakeDownloadableBinaries(
          '1-bad-sha',
          {'linux-x64': rawServer},
          {
            'linux-x64': RemoteServerDownload(
              url: Uri.parse(
                'http://127.0.0.1:${httpServer.port}/baocode-server.gz',
              ),
              size: gzServer.length,
              sha256: expectedSha256,
            ),
          },
        );
        final events = <String>[];
        final launcher = SshLauncher(
          ssh: fakeSsh,
          binaries: binaries,
          start: starter(),
          log: events.add,
          allowLoopbackHttpDownload: true,
        );
        final connection = await launcher.connect(SshTarget.parse('dev'));
        try {
          expect(connection.linked, isTrue);
          expect(binaries.gzippedReads, ['linux-x64']);
          expect(commands(), ['sh -s']);
          expect(events.join('\n'), contains('reason=checksum'));
          expect(events.join('\n'), contains('install=upload'));
          final installed = File(
            p.join(home.path, '.baocode-server', '1-bad-sha', 'baocode-server'),
          );
          expect(installed.readAsBytesSync(), rawServer);
          final leftovers = installed.parent
              .listSync()
              .where((e) => p.basename(e.path).startsWith('.'))
              .toList();
          expect(leftovers, isEmpty);
        } finally {
          await connection.close();
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

class _FailingBinaries implements RemoteServerBinaries {
  _FailingBinaries(this.version);

  @override
  final String version;

  @override
  Future<List<int>?> read(String platform) async {
    throw const SshConnectException(
      SshFailure.server,
      'Simulated download failure',
    );
  }
}

/// Minimal local SOCKS5 server used in tests to emulate `ssh -D`.
Future<ServerSocket> _startTestSocks5({
  int port = 0,
  required bool allowForward,
  void Function(Socket target)? onTargetSocket,
}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  server.listen((client) async {
    final iterator = StreamIterator(client);
    final buf = <int>[];
    Future<List<int>?> readN(int n) async {
      while (buf.length < n) {
        if (!await iterator.moveNext()) return null;
        buf.addAll(iterator.current);
      }
      final out = buf.sublist(0, n);
      buf.removeRange(0, n);
      return out;
    }

    try {
      final greet = await readN(2);
      if (greet == null || greet[0] != 5) {
        client.destroy();
        return;
      }
      final methods = await readN(greet[1]);
      if (methods == null) {
        client.destroy();
        return;
      }
      client.add(const [0x05, 0x00]);
      final req = await readN(4);
      if (req == null || req[0] != 5 || req[1] != 1 || req[3] != 1) {
        client.destroy();
        return;
      }
      final dest = await readN(6);
      if (dest == null) {
        client.destroy();
        return;
      }
      final targetPort = (dest[4] << 8) | dest[5];
      if (!allowForward) {
        client.add(const [0x05, 0x02, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
        await client.flush();
        client.destroy();
        return;
      }
      final remote = await Socket.connect(
        InternetAddress.loopbackIPv4,
        targetPort,
      );
      onTargetSocket?.call(remote);
      client.add(const [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]);
      if (buf.isNotEmpty) {
        remote.add(buf);
        buf.clear();
      }
      final forwardOut = remote.listen(
        client.add,
        onDone: client.destroy,
        onError: (Object _) => client.destroy(),
      );
      try {
        while (await iterator.moveNext()) {
          remote.add(iterator.current);
        }
      } on Object {
        // Closed.
      }
      await forwardOut.cancel();
      remote.destroy();
    } on Object {
      client.destroy();
    }
  });
  return server;
}
