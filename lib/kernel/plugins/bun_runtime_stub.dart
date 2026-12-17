import 'bun_runtime.dart';

BunRuntime createBunRuntime() => _StubBunRuntime();

class _StubBunRuntime extends BunRuntime {
  String? _configuredPath;

  @override
  BunInstall? get current => null;

  @override
  bool get downloading => false;

  @override
  double get progress => 0;

  @override
  String? get error => 'Plugin runtime is only available on desktop.';

  @override
  String? get configuredPath => _configuredPath;

  @override
  set configuredPath(String? path) => _configuredPath = path;

  @override
  Future<BunInstall?> detect() async => null;

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) => Future.error(
    UnsupportedError('Plugin runtime is only available on desktop.'),
  );

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      Future.error(
        UnsupportedError('Plugin runtime is only available on desktop.'),
      );
}
