import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as p;

import 'lsp_glob.dart';
import 'lsp_server_definition.dart';

/// Reads up to a bounded prefix of a small manifest file (e.g. `Cargo.toml`,
/// `package.json`, `go.work`, `pubspec.yaml`); returns null if absent or
/// unreadable.
typedef LspFileReader = FutureOr<String?> Function(String path);

/// Maximum bytes read from a manifest file during workspace root detection.
const lspMaxManifestBytes = 64 * 1024;

/// Directory names excluded when recursively crawling for LSP file watches
/// (e.g. Linux inotify) and when filtering watched file events.
const lspWatchExcludedDirs = <String>{
  '.git',
  '.hg',
  '.svn',
  '.dart_tool',
  '.idea',
  '.gradle',
  '.next',
  '.nuxt',
  '.svelte-kit',
  '.turbo',
  '.cache',
  '.parcel-cache',
  '.venv',
  'venv',
  '.pub-cache',
  '__pycache__',
  '.pytest_cache',
  '.mypy_cache',
  '.ruff_cache',
  '.tox',
  '.zig-cache',
  'zig-out',
  'bower_components',
  'Pods',
  'Carthage',
  'DerivedData',
  'bazel-out',
  'bazel-bin',
  'bazel-testlogs',
};

/// Segment names inside a project root that hold third-party dependencies or
/// generated build outputs and must never spawn an isolated language server.
const _insideThirdPartySegments = <String>{
  'node_modules',
  '.pnpm',
  '.yarn',
  'bower_components',
  '.venv',
  'venv',
  'site-packages',
  'dist-packages',
  '__pycache__',
  '.tox',
  'vendor',
  'pods',
  'carthage',
  'deriveddata',
  '.dart_tool',
  '.pub-cache',
  '.cargo',
  '.gradle',
  '.next',
  '.nuxt',
  '.svelte-kit',
  '.turbo',
  '.zig-cache',
  'zig-out',
  'bazel-out',
  'bazel-bin',
  'bazel-testlogs',
};

/// Subdirectories of a `target/` folder that identify Rust Cargo or JVM Maven
/// build artifacts rather than user source code.
const _targetBuildChildren = <String>{
  'debug',
  'release',
  'doc',
  'package',
  'rls',
  'classes',
  'test-classes',
  'generated-sources',
  'generated-test-sources',
  'tmp',
  'incremental',
  'deps',
  'build',
  'examples',
  'surefire-reports',
  'failsafe-reports',
  'cachedir.tag',
  '.rustc_info.json',
  '.cargo-lock',
};

bool _isTargetBuildChild(String lowerSegment) =>
    _targetBuildChildren.contains(lowerSegment) ||
    lowerSegment.startsWith('flycheck') ||
    lowerSegment.startsWith('maven-');

/// Whether [path] is inside a third-party dependency cache, vendored package,
/// language toolchain / SDK / stdlib, or generated build output.
///
/// Language servers must never be spawned rooted inside such paths; if the
/// user navigates into one (e.g. Go to Definition into `~/.cargo/registry` or
/// `node_modules`), the existing workspace server should be reused instead.
bool isThirdPartyOrDependencyPath(
  String path, {
  required String root,
  Iterable<String> workspaceRoots = const [],
  required p.Context paths,
}) {
  final effectiveRoot = containingWorkspaceRoot(
    path,
    root: root,
    workspaceRoots: workspaceRoots,
    paths: paths,
  );
  if (effectiveRoot != null) {
    final relative = paths.relative(path, from: effectiveRoot);
    if (relative == '.' || relative.isEmpty) return false;
    final segments = _splitNormalized(relative);
    for (var i = 0; i < segments.length; i++) {
      final lower = segments[i].toLowerCase();
      if (_insideThirdPartySegments.contains(lower) ||
          lower.startsWith('cmake-build-')) {
        return true;
      }
      if (lower == '.build' &&
          i + 1 < segments.length &&
          segments[i + 1].toLowerCase() == 'checkouts') {
        return true;
      }
      if (lower == 'target' &&
          i + 1 < segments.length &&
          _isTargetBuildChild(segments[i + 1].toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  // Outside all workspace roots: match third-party caches, toolchains, SDKs,
  // and system headers/libraries across POSIX and Windows.
  final slash = '/${path.replaceAll(r'\', '/').toLowerCase()}';
  const outsideMarkers = [
    '/.cargo/registry/',
    '/.cargo/git/',
    '/registry/src/',
    '/git/checkouts/',
    '/.rustup/toolchains/',
    '/toolchains/',
    '/lib/rustlib/src/',
    '/rustlib/src/',
    '/pkg/mod/',
    '/node_modules/',
    '/.pnpm-store/',
    '/.npm/',
    '/.yarn/cache/',
    '/.yarn/berry/',
    '/.bun/install/',
    '/site-packages/',
    '/dist-packages/',
    '/.venv/',
    '/venv/',
    '/.pyenv/versions/',
    '/python.framework/',
    '/.uv/cache/',
    '/.pub-cache/',
    '/pub/cache/',
    '/flutter/packages/',
    '/flutter/bin/cache/',
    '/.m2/repository/',
    '/.gradle/caches/',
    '/.ivy2/',
    '/.sbt/',
    '/.coursier/',
    '/.jdks/',
    '/.nuget/packages/',
    '/.gem/',
    '/gems/',
    '/.composer/',
    '/.hex/',
    '/.cache/',
    '/nix/store/',
    '/usr/include/',
    '/usr/lib/',
    '/usr/local/include/',
    '/usr/local/lib/',
    '/usr/local/go/src/',
    '/opt/homebrew/include/',
    '/opt/homebrew/cellar/',
    '/library/developer/',
    '/applications/xcode.app/',
    '/sdks/',
    '/include/c++/',
    '/program files/',
    '/program files (x86)/',
    '/windows/system32/',
    '/appdata/local/pub/cache/',
    '/appdata/local/programs/',
    '/.build/checkouts/',
    '/deriveddata/',
  ];
  for (final marker in outsideMarkers) {
    if (slash.contains(marker)) return true;
  }
  // Go stdlib outside workspace (e.g. `/opt/go/src/fmt/print.go` or `C:/go/src/...`).
  if (RegExp(r'/(?:go|golang)[^/]*/(?:libexec/)?src/').hasMatch(slash)) {
    return true;
  }
  // Python stdlib outside workspace (e.g. `/usr/lib/python3.12/...`).
  if (RegExp(r'/lib/python\d').hasMatch(slash)) {
    return true;
  }
  return false;
}

/// Returns the deepest workspace root containing [path] (among [root] and
/// [workspaceRoots]), or null when [path] lies outside all of them.
String? containingWorkspaceRoot(
  String path, {
  required String root,
  Iterable<String> workspaceRoots = const [],
  required p.Context paths,
}) {
  String? best;
  void consider(String candidate) {
    if (paths.equals(candidate, path) || paths.isWithin(candidate, path)) {
      if (best == null || candidate.length > best!.length) best = candidate;
    }
  }

  consider(root);
  for (final extra in workspaceRoots) {
    consider(extra);
  }
  return best;
}

/// Whether [path] should be ignored by LSP file watching (`didChangeWatchedFiles`
/// and OS watcher event filtering).
///
/// Matches VS Code's `files.watcherExclude` defaults (`node_modules/*/**`,
/// `.git/objects/**`, `.git/subtree-cache/**`, `.hg/store/**`) plus build
/// artifact and package cache trees (`target/debug`, `target/release`,
/// `.dart_tool`, `.gradle`, `.next`, `.venv`, `__pycache__`, etc.) that
/// otherwise flood LSP servers during builds.
bool isLspWatchExcluded(String path, {required p.Context paths}) {
  final slash = path.replaceAll(r'\', '/');
  final segments = slash.split('/');
  for (var i = 0; i < segments.length; i++) {
    final seg = segments[i];
    if (seg.isEmpty) continue;
    final lower = seg.toLowerCase();
    // Preserve `node_modules/<entry>` (one level deep) while dropping package
    // internals (`node_modules/<pkg>/...`), matching VS Code's watcher rule.
    if (lower == 'node_modules') {
      if (i + 2 < segments.length) return true;
      continue;
    }
    if (lower == '.git' && i + 1 < segments.length) {
      final sub = segments[i + 1].toLowerCase();
      if (sub == 'objects' ||
          sub == 'subtree-cache' ||
          sub == 'logs' ||
          sub == 'pack') {
        return true;
      }
      continue;
    }
    if (lower == '.hg' &&
        i + 1 < segments.length &&
        segments[i + 1].toLowerCase() == 'store') {
      return true;
    }
    if (lower == '.build' &&
        i + 1 < segments.length &&
        segments[i + 1].toLowerCase() == 'checkouts') {
      return true;
    }
    if (lower == 'target' && i + 1 < segments.length) {
      if (_isTargetBuildChild(segments[i + 1].toLowerCase())) return true;
      continue;
    }
    if (lower.startsWith('cmake-build-')) return true;
    if (i + 1 < segments.length && _watchExcludedLowerDirs.contains(lower)) {
      return true;
    }
  }
  return false;
}

final _watchExcludedLowerDirs = {
  for (final dir in lspWatchExcludedDirs)
    if (dir != '.git' && dir != '.hg') dir.toLowerCase(),
};

/// Whether a directory at [dirPath] should be skipped completely during a
/// per-directory recursive crawl (Linux inotify).
bool shouldSkipWatchDirectory(
  String dirPath, {
  required p.Context paths,
  required bool Function(String path) existsSync,
}) {
  final name = paths.basename(dirPath);
  final lower = name.toLowerCase();
  if (lspWatchExcludedDirs.contains(name) ||
      _watchExcludedLowerDirs.contains(lower) ||
      lower == 'node_modules' ||
      lower == '.git' ||
      lower == '.hg' ||
      lower.startsWith('cmake-build-')) {
    return true;
  }
  if (lower == 'target') {
    // Only skip `target/` when it looks like a Rust or JVM build output dir,
    // not an unrelated source folder named `target`.
    if (existsSync(paths.join(dirPath, 'CACHEDIR.TAG')) ||
        existsSync(paths.join(dirPath, '.rustc_info.json')) ||
        existsSync(paths.join(dirPath, 'debug')) ||
        existsSync(paths.join(dirPath, 'release')) ||
        existsSync(paths.join(dirPath, 'classes'))) {
      return true;
    }
    final parent = paths.dirname(dirPath);
    if (existsSync(paths.join(parent, 'Cargo.toml')) ||
        existsSync(paths.join(parent, 'pom.xml')) ||
        existsSync(paths.join(parent, 'build.sbt'))) {
      return true;
    }
  }
  return false;
}

/// Build files whose modules are imported by the build at the top: Maven's
/// and Gradle's, sbt's and Mill's.
const _jvmBuildMarkers = {
  'pom.xml',
  'settings.gradle',
  'settings.gradle.kts',
  'build.gradle',
  'build.gradle.kts',
  'build.sbt',
  'build.sc',
};

const _rustMarkers = {'Cargo.toml', 'Cargo.lock', 'rust-project.json'};
const _jsTsMarkers = {'package.json', 'tsconfig.json', 'jsconfig.json'};
const _jsMonorepoMarkers = [
  'pnpm-workspace.yaml',
  'pnpm-workspace.yml',
  'turbo.json',
  'nx.json',
  'lerna.json',
  'rush.json',
];
const _jsLockMarkers = [
  'pnpm-lock.yaml',
  'yarn.lock',
  'package-lock.json',
  'bun.lock',
  'bun.lockb',
];
const _pythonMarkers = {
  'pyproject.toml',
  'setup.py',
  'poetry.lock',
  'pyrightconfig.json',
  'uv.lock',
  'Pipfile',
};
const _pythonWorkspaceMarkers = [
  'uv.lock',
  'poetry.lock',
  'Pipfile',
  'pyrightconfig.json',
];
const _dotnetSolutionMarkers = ['*.slnx', '*.sln'];
const _cmakeBuildMarkers = {'CMakeLists.txt', 'meson.build'};

/// Resolves the workspace root folder for [path] and [definition] within
/// [root] (and optional [workspaceRoots]), consolidating workspace/monorepo
/// members (Rust Cargo workspaces, Go `go.work`, JS/TS monorepos, Dart
/// `workspace:`/`melos.yaml`, C# `.sln`, Python `uv`/`poetry`, JVM multi-module,
/// Elixir umbrellas, PHP `composer.json`, CMake) onto a single shared server
/// while keeping genuinely independent nested projects isolated.
FutureOr<String?> resolveLspWorkspaceFolder({
  required String path,
  required String root,
  Iterable<String> workspaceRoots = const [],
  required LspServerDefinition definition,
  required LspLanguage language,
  required p.Context paths,
  required FutureOr<bool> Function(String path) pathExists,
  required FutureOr<List<String>> Function(String directory) listDirectory,
  LspFileReader? readFile,
}) {
  final markers = definition.rootMarkers.isNotEmpty
      ? definition.rootMarkers
      : language.rootMarkers;
  final effectiveRoot = containingWorkspaceRoot(
    path,
    root: root,
    workspaceRoots: workspaceRoots,
    paths: paths,
  );
  final inside = effectiveRoot != null;

  if (markers.isEmpty) {
    return _noMarker(
      path,
      definition,
      root: effectiveRoot ?? root,
      inside: inside,
      paths: paths,
    );
  }

  final nearestToRoot = _ancestorDirs(
    path,
    boundary: effectiveRoot,
    paths: paths,
  );
  final rootToNearest = nearestToRoot.reversed.toList();

  FutureOr<bool> hasMarker(String dir, String marker) {
    if (!marker.contains(RegExp(r'[*?\[{]'))) {
      return pathExists(paths.join(dir, marker));
    }
    final glob = LspGlob(marker);
    final names = listDirectory(dir);
    if (names is Future<List<String>>) {
      return names.then((list) => list.any(glob.matches));
    }
    return names.any(glob.matches);
  }

  FutureOr<String?> findFirst(
    List<String> dirs,
    List<String> candidateMarkers,
  ) {
    for (var i = 0; i < dirs.length; i++) {
      final dir = dirs[i];
      for (var j = 0; j < candidateMarkers.length; j++) {
        final found = hasMarker(dir, candidateMarkers[j]);
        if (found is Future<bool>) {
          return () async {
            if (await found) return dir;
            for (var k = j + 1; k < candidateMarkers.length; k++) {
              if (await hasMarker(dir, candidateMarkers[k])) return dir;
            }
            for (var d = i + 1; d < dirs.length; d++) {
              final next = dirs[d];
              for (final marker in candidateMarkers) {
                if (await hasMarker(next, marker)) return next;
              }
            }
            return null;
          }();
        }
        if (found) return dir;
      }
    }
    return null;
  }

  FutureOr<String?> finish(FutureOr<String?> found) {
    if (found is Future<String?>) {
      return found.then(
        (dir) =>
            dir ??
            _noMarker(
              path,
              definition,
              root: effectiveRoot ?? root,
              inside: inside,
              paths: paths,
            ),
      );
    }
    return found ??
        _noMarker(
          path,
          definition,
          root: effectiveRoot ?? root,
          inside: inside,
          paths: paths,
        );
  }

  if (!inside) {
    return finish(findFirst(nearestToRoot, markers));
  }

  // 1. JVM multi-module builds: outermost marker wins immediately (zero
  //    extra probing of submodules).
  if (markers.any(_jvmBuildMarkers.contains)) {
    return finish(findFirst(rootToNearest, markers));
  }

  // 2. Rust Cargo workspaces.
  if (markers.any(_rustMarkers.contains)) {
    return finish(
      _resolveRustWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 3. Go workspaces (`go.work` outermost wins over `go.mod`).
  if (markers.contains('go.work') || markers.contains('go.mod')) {
    return finish(
      _resolveGoWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 4. JS / TS / Vue monorepos.
  if (markers.any(_jsTsMarkers.contains)) {
    return finish(
      _resolveJsTsWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 5. Dart / Flutter workspaces (`melos.yaml`, `pubspec.yaml` with `workspace:`
  //    or shared root `pubspec.lock`).
  if (markers.contains('pubspec.yaml')) {
    return finish(
      _resolveDartWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 6. C# / .NET solutions (`*.slnx`, `*.sln` outermost wins over `*.csproj`).
  if (markers.any(_dotnetSolutionMarkers.contains)) {
    return finish(
      _resolvePriorityThenNearest(
        rootToNearest: rootToNearest,
        nearestToRoot: nearestToRoot,
        priorityMarkers: [
          for (final m in _dotnetSolutionMarkers)
            if (markers.contains(m)) m,
        ],
        fallbackMarkers: markers,
        findFirst: findFirst,
      ),
    );
  }

  // 7. Python workspaces (`uv.lock`, `poetry.lock`, `Pipfile`,
  //    `pyrightconfig.json`, or `pyproject.toml` with `[tool.uv.workspace]`).
  if (markers.any(_pythonMarkers.contains)) {
    return finish(
      _resolvePythonWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 8. Elixir umbrella projects (`mix.lock` / `mix.exs` with `apps_path`).
  if (markers.contains('mix.exs')) {
    return finish(
      _resolveElixirWorkspace(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
      ),
    );
  }

  // 9. PHP (`composer.json` always beats `index.php`).
  if (markers.contains('composer.json')) {
    return finish(
      _resolvePriorityThenNearest(
        rootToNearest: rootToNearest,
        nearestToRoot: nearestToRoot,
        priorityMarkers: const ['composer.json'],
        fallbackMarkers: markers,
        findFirst: findFirst,
      ),
    );
  }

  // 10. C / C++ CMake / Meson nested build files.
  if (markers.any(_cmakeBuildMarkers.contains)) {
    return finish(
      _resolvePriorityThenNearest(
        rootToNearest: rootToNearest,
        nearestToRoot: nearestToRoot,
        priorityMarkers: [
          if (markers.contains('compile_commands.json'))
            'compile_commands.json',
          if (markers.contains('.clangd')) '.clangd',
          for (final m in _cmakeBuildMarkers)
            if (markers.contains(m)) m,
        ],
        fallbackMarkers: markers,
        findFirst: findFirst,
      ),
    );
  }

  return finish(findFirst(nearestToRoot, markers));
}

FutureOr<String?> _resolvePriorityThenNearest({
  required List<String> rootToNearest,
  required List<String> nearestToRoot,
  required List<String> priorityMarkers,
  required List<String> fallbackMarkers,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
}) {
  final priority = findFirst(rootToNearest, priorityMarkers);
  if (priority is Future<String?>) {
    return priority.then((found) => found ?? findFirst(nearestToRoot, fallbackMarkers));
  }
  return priority ?? findFirst(nearestToRoot, fallbackMarkers);
}

FutureOr<String?> _resolveRustWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final rustProject = findFirst(rootToNearest, const ['rust-project.json']);
  if (rustProject is Future<String?>) {
    return rustProject.then(
      (found) =>
          found ??
          _resolveRustWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
          ),
    );
  }
  if (rustProject != null) return rustProject;

  final nearestCrate = findFirst(nearestToRoot, const ['Cargo.toml']);
  if (nearestCrate is Future<String?>) {
    return _resolveRustWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestCratePending: nearestCrate,
    );
  }
  if (nearestCrate == null) return findFirst(rootToNearest, markers);

  final nearestIdxInOuter = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearestCrate),
  );
  if (nearestIdxInOuter <= 0) return nearestCrate;

  final nearestHasLock = hasMarker(nearestCrate, 'Cargo.lock');
  if (nearestHasLock is Future<bool>) {
    return _resolveRustWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestCrateResolved: nearestCrate,
      nearestHasLockPending: nearestHasLock,
    );
  }

  for (var i = 0; i < nearestIdxInOuter; i++) {
    final outer = rootToNearest[i];
    final outerHasToml = hasMarker(outer, 'Cargo.toml');
    final outerHasLock = hasMarker(outer, 'Cargo.lock');
    if (outerHasToml is Future<bool> || outerHasLock is Future<bool>) {
      return _resolveRustWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestCrateResolved: nearestCrate,
        nearestHasLockResolved: nearestHasLock,
        startIndex: i,
      );
    }
    if (!outerHasToml && !outerHasLock) continue;
    final rel = paths.relative(nearestCrate, from: outer).replaceAll(r'\', '/');
    if (outerHasToml && readFile != null) {
      final content = readFile(paths.join(outer, 'Cargo.toml'));
      if (content is Future<String?>) {
        return _resolveRustWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestCrateResolved: nearestCrate,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (content != null) {
        final verdict = cargoWorkspaceMembership(content, rel);
        if (verdict == CargoWorkspaceMembership.member) return outer;
        if (verdict == CargoWorkspaceMembership.excluded) continue;
        if (verdict == CargoWorkspaceMembership.workspaceUnlisted &&
            !nearestHasLock &&
            outerHasLock) {
          return outer;
        }
        continue;
      }
    }
    if (outerHasLock && !nearestHasLock) return outer;
  }
  return nearestCrate;
}

Future<String?> _resolveRustWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestCratePending,
  String? nearestCrateResolved,
  Future<bool>? nearestHasLockPending,
  bool? nearestHasLockResolved,
  int startIndex = 0,
}) async {
  final nearestCrate =
      nearestCrateResolved ??
      (nearestCratePending != null
          ? await nearestCratePending
          : await findFirst(nearestToRoot, const ['Cargo.toml']));
  if (nearestCrate == null) {
    return await findFirst(rootToNearest, markers);
  }
  final nearestIdxInOuter = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearestCrate),
  );
  if (nearestIdxInOuter <= 0) return nearestCrate;
  final nearestHasLock =
      nearestHasLockResolved ??
      (nearestHasLockPending != null
          ? await nearestHasLockPending
          : await hasMarker(nearestCrate, 'Cargo.lock'));
  for (var i = startIndex; i < nearestIdxInOuter; i++) {
    final outer = rootToNearest[i];
    final outerHasToml = await hasMarker(outer, 'Cargo.toml');
    final outerHasLock = await hasMarker(outer, 'Cargo.lock');
    if (!outerHasToml && !outerHasLock) continue;
    final rel = paths.relative(nearestCrate, from: outer).replaceAll(r'\', '/');
    if (outerHasToml && readFile != null) {
      final content = await readFile(paths.join(outer, 'Cargo.toml'));
      if (content != null) {
        final verdict = cargoWorkspaceMembership(content, rel);
        if (verdict == CargoWorkspaceMembership.member) return outer;
        if (verdict == CargoWorkspaceMembership.excluded) continue;
        if (verdict == CargoWorkspaceMembership.workspaceUnlisted &&
            !nearestHasLock &&
            outerHasLock) {
          return outer;
        }
        continue;
      }
    }
    if (outerHasLock && !nearestHasLock) return outer;
  }
  return nearestCrate;
}

FutureOr<String?> _resolveGoWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final nearestMod = findFirst(nearestToRoot, const ['go.mod']);
  if (nearestMod is Future<String?>) {
    return _resolveGoWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestModPending: nearestMod,
    );
  }
  for (var i = 0; i < rootToNearest.length; i++) {
    final outer = rootToNearest[i];
    final hasWork = hasMarker(outer, 'go.work');
    if (hasWork is Future<bool>) {
      return _resolveGoWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestModResolved: nearestMod,
        startIndex: i,
      );
    }
    if (!hasWork) continue;
    if (readFile != null &&
        nearestMod != null &&
        !paths.equals(outer, nearestMod)) {
      final content = readFile(paths.join(outer, 'go.work'));
      if (content is Future<String?>) {
        return _resolveGoWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestModResolved: nearestMod,
          startIndex: i,
        );
      }
      if (content != null) {
        final rel = paths
            .relative(nearestMod, from: outer)
            .replaceAll(r'\', '/');
        final uses = parseGoWorkUses(content);
        if (uses.isNotEmpty && !uses.any((u) => _goWorkMatches(u, rel))) {
          continue;
        }
      }
    }
    return outer;
  }
  return nearestMod ?? findFirst(nearestToRoot, markers);
}

Future<String?> _resolveGoWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestModPending,
  String? nearestModResolved,
  int startIndex = 0,
}) async {
  final nearestMod =
      nearestModResolved ??
      (nearestModPending != null ? await nearestModPending : null);
  for (var i = startIndex; i < rootToNearest.length; i++) {
    final outer = rootToNearest[i];
    if (!await hasMarker(outer, 'go.work')) continue;
    if (readFile != null &&
        nearestMod != null &&
        !paths.equals(outer, nearestMod)) {
      final content = await readFile(paths.join(outer, 'go.work'));
      if (content != null) {
        final rel = paths
            .relative(nearestMod, from: outer)
            .replaceAll(r'\', '/');
        final uses = parseGoWorkUses(content);
        if (uses.isNotEmpty && !uses.any((u) => _goWorkMatches(u, rel))) {
          continue;
        }
      }
    }
    return outer;
  }
  return nearestMod ?? await findFirst(nearestToRoot, markers);
}

FutureOr<String?> _resolveJsTsWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final monorepo = findFirst(rootToNearest, _jsMonorepoMarkers);
  if (monorepo is Future<String?>) {
    return monorepo.then(
      (found) =>
          found ??
          _resolveJsTsWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
          ),
    );
  }
  if (monorepo != null) return monorepo;

  final nearest = findFirst(nearestToRoot, markers);
  if (nearest is Future<String?>) {
    return _resolveJsTsWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestPending: nearest,
    );
  }
  if (nearest == null) return null;

  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;

  final nearestLock = findFirst([nearest], _jsLockMarkers);
  if (nearestLock is Future<String?>) {
    return _resolveJsTsWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestResolved: nearest,
    );
  }
  final nearestHasLock = nearestLock != null;

  for (var i = 0; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    final outerHasPkg = hasMarker(outer, 'package.json');
    final outerHasTs = hasMarker(outer, 'tsconfig.json');
    if (outerHasPkg is Future<bool> || outerHasTs is Future<bool>) {
      return _resolveJsTsWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestResolved: nearest,
        nearestHasLockResolved: nearestHasLock,
        startIndex: i,
      );
    }
    if (readFile != null) {
      if (outerHasPkg) {
        final pkg = readFile(paths.join(outer, 'package.json'));
        if (pkg is Future<String?>) {
          return _resolveJsTsWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
            nearestResolved: nearest,
            nearestHasLockResolved: nearestHasLock,
            startIndex: i,
          );
        }
        if (pkg != null && packageJsonHasWorkspaces(pkg)) return outer;
      }
      if (outerHasTs) {
        final tsconfig = readFile(paths.join(outer, 'tsconfig.json'));
        if (tsconfig is Future<String?>) {
          return _resolveJsTsWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
            nearestResolved: nearest,
            nearestHasLockResolved: nearestHasLock,
            startIndex: i,
          );
        }
        if (tsconfig != null && tsconfigHasReferences(tsconfig)) return outer;
      }
    }
    if (!nearestHasLock && outerHasPkg) {
      final outerLock = findFirst([outer], _jsLockMarkers);
      if (outerLock is Future<String?>) {
        return _resolveJsTsWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestResolved: nearest,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (outerLock != null) return outer;
    }
  }
  return nearest;
}

Future<String?> _resolveJsTsWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestPending,
  String? nearestResolved,
  bool? nearestHasLockResolved,
  int startIndex = 0,
}) async {
  final nearest =
      nearestResolved ??
      (nearestPending != null
          ? await nearestPending
          : await findFirst(nearestToRoot, markers));
  if (nearest == null) return null;
  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;
  final nearestHasLock =
      nearestHasLockResolved ??
      (await findFirst([nearest], _jsLockMarkers) != null);
  for (var i = startIndex; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    final outerHasPkg = await hasMarker(outer, 'package.json');
    if (readFile != null) {
      if (outerHasPkg) {
        final pkg = await readFile(paths.join(outer, 'package.json'));
        if (pkg != null && packageJsonHasWorkspaces(pkg)) return outer;
      }
      if (await hasMarker(outer, 'tsconfig.json')) {
        final tsconfig = await readFile(paths.join(outer, 'tsconfig.json'));
        if (tsconfig != null && tsconfigHasReferences(tsconfig)) return outer;
      }
    }
    if (!nearestHasLock &&
        outerHasPkg &&
        await findFirst([outer], _jsLockMarkers) != null) {
      return outer;
    }
  }
  return nearest;
}

FutureOr<String?> _resolveDartWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final melos = findFirst(rootToNearest, const ['melos.yaml']);
  if (melos is Future<String?>) {
    return melos.then(
      (found) =>
          found ??
          _resolveDartWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
          ),
    );
  }
  if (melos != null) return melos;

  final nearest = findFirst(nearestToRoot, markers);
  if (nearest is Future<String?>) {
    return _resolveDartWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestPending: nearest,
    );
  }
  if (nearest == null) return null;

  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;

  final nearestHasLock = hasMarker(nearest, 'pubspec.lock');
  if (nearestHasLock is Future<bool>) {
    return _resolveDartWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestResolved: nearest,
    );
  }
  for (var i = 0; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    final outerHasPubspec = hasMarker(outer, 'pubspec.yaml');
    if (outerHasPubspec is Future<bool>) {
      return _resolveDartWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestResolved: nearest,
        nearestHasLockResolved: nearestHasLock,
        startIndex: i,
      );
    }
    if (!outerHasPubspec) continue;
    if (readFile != null) {
      final content = readFile(paths.join(outer, 'pubspec.yaml'));
      if (content is Future<String?>) {
        return _resolveDartWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestResolved: nearest,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (content != null && pubspecHasWorkspace(content)) return outer;
    }
    if (!nearestHasLock) {
      final outerHasLock = hasMarker(outer, 'pubspec.lock');
      if (outerHasLock is Future<bool>) {
        return _resolveDartWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestResolved: nearest,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (outerHasLock) return outer;
    }
  }
  return nearest;
}

Future<String?> _resolveDartWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestPending,
  String? nearestResolved,
  bool? nearestHasLockResolved,
  int startIndex = 0,
}) async {
  final nearest =
      nearestResolved ??
      (nearestPending != null
          ? await nearestPending
          : await findFirst(nearestToRoot, markers));
  if (nearest == null) return null;
  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;
  final nearestHasLock =
      nearestHasLockResolved ?? await hasMarker(nearest, 'pubspec.lock');
  for (var i = startIndex; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    if (!await hasMarker(outer, 'pubspec.yaml')) continue;
    if (readFile != null) {
      final content = await readFile(paths.join(outer, 'pubspec.yaml'));
      if (content != null && pubspecHasWorkspace(content)) return outer;
    }
    if (!nearestHasLock && await hasMarker(outer, 'pubspec.lock')) return outer;
  }
  return nearest;
}

FutureOr<String?> _resolvePythonWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final ws = findFirst(rootToNearest, _pythonWorkspaceMarkers);
  if (ws is Future<String?>) {
    return ws.then(
      (found) =>
          found ??
          _resolvePythonWorkspaceAsync(
            nearestToRoot: nearestToRoot,
            rootToNearest: rootToNearest,
            markers: markers,
            paths: paths,
            hasMarker: hasMarker,
            findFirst: findFirst,
            readFile: readFile,
          ),
    );
  }
  if (ws != null) return ws;

  final nearest = findFirst(nearestToRoot, markers);
  if (nearest is Future<String?>) {
    return _resolvePythonWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestPending: nearest,
    );
  }
  if (nearest == null) return null;

  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0 || readFile == null) return nearest;

  for (var i = 0; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    final hasPyproject = hasMarker(outer, 'pyproject.toml');
    if (hasPyproject is Future<bool>) {
      return _resolvePythonWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestResolved: nearest,
        startIndex: i,
      );
    }
    if (!hasPyproject) continue;
    final content = readFile(paths.join(outer, 'pyproject.toml'));
    if (content is Future<String?>) {
      return _resolvePythonWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestResolved: nearest,
        startIndex: i,
      );
    }
    if (content != null && pyprojectHasWorkspace(content)) return outer;
  }
  return nearest;
}

Future<String?> _resolvePythonWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestPending,
  String? nearestResolved,
  int startIndex = 0,
}) async {
  final nearest =
      nearestResolved ??
      (nearestPending != null
          ? await nearestPending
          : await findFirst(nearestToRoot, markers));
  if (nearest == null) return null;
  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0 || readFile == null) return nearest;
  for (var i = startIndex; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    if (!await hasMarker(outer, 'pyproject.toml')) continue;
    final content = await readFile(paths.join(outer, 'pyproject.toml'));
    if (content != null && pyprojectHasWorkspace(content)) return outer;
  }
  return nearest;
}

FutureOr<String?> _resolveElixirWorkspace({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
}) {
  final nearest = findFirst(nearestToRoot, const ['mix.exs']);
  if (nearest is Future<String?>) {
    return _resolveElixirWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestPending: nearest,
    );
  }
  if (nearest == null) return findFirst(nearestToRoot, markers);
  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;
  final nearestHasLock = hasMarker(nearest, 'mix.lock');
  if (nearestHasLock is Future<bool>) {
    return _resolveElixirWorkspaceAsync(
      nearestToRoot: nearestToRoot,
      rootToNearest: rootToNearest,
      markers: markers,
      paths: paths,
      hasMarker: hasMarker,
      findFirst: findFirst,
      readFile: readFile,
      nearestResolved: nearest,
    );
  }
  for (var i = 0; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    final outerHasMix = hasMarker(outer, 'mix.exs');
    if (outerHasMix is Future<bool>) {
      return _resolveElixirWorkspaceAsync(
        nearestToRoot: nearestToRoot,
        rootToNearest: rootToNearest,
        markers: markers,
        paths: paths,
        hasMarker: hasMarker,
        findFirst: findFirst,
        readFile: readFile,
        nearestResolved: nearest,
        nearestHasLockResolved: nearestHasLock,
        startIndex: i,
      );
    }
    if (!outerHasMix) continue;
    if (readFile != null) {
      final content = readFile(paths.join(outer, 'mix.exs'));
      if (content is Future<String?>) {
        return _resolveElixirWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestResolved: nearest,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (content != null && content.contains('apps_path:')) return outer;
    }
    if (!nearestHasLock) {
      final outerHasLock = hasMarker(outer, 'mix.lock');
      if (outerHasLock is Future<bool>) {
        return _resolveElixirWorkspaceAsync(
          nearestToRoot: nearestToRoot,
          rootToNearest: rootToNearest,
          markers: markers,
          paths: paths,
          hasMarker: hasMarker,
          findFirst: findFirst,
          readFile: readFile,
          nearestResolved: nearest,
          nearestHasLockResolved: nearestHasLock,
          startIndex: i,
        );
      }
      if (outerHasLock) return outer;
    }
  }
  return nearest;
}

Future<String?> _resolveElixirWorkspaceAsync({
  required List<String> nearestToRoot,
  required List<String> rootToNearest,
  required List<String> markers,
  required p.Context paths,
  required FutureOr<bool> Function(String dir, String marker) hasMarker,
  required FutureOr<String?> Function(List<String>, List<String>) findFirst,
  required LspFileReader? readFile,
  Future<String?>? nearestPending,
  String? nearestResolved,
  bool? nearestHasLockResolved,
  int startIndex = 0,
}) async {
  final nearest =
      nearestResolved ??
      (nearestPending != null
          ? await nearestPending
          : await findFirst(nearestToRoot, const ['mix.exs']));
  if (nearest == null) return await findFirst(nearestToRoot, markers);
  final nearestIdx = rootToNearest.indexWhere(
    (dir) => paths.equals(dir, nearest),
  );
  if (nearestIdx <= 0) return nearest;
  final nearestHasLock =
      nearestHasLockResolved ?? await hasMarker(nearest, 'mix.lock');
  for (var i = startIndex; i < nearestIdx; i++) {
    final outer = rootToNearest[i];
    if (!await hasMarker(outer, 'mix.exs')) continue;
    if (readFile != null) {
      final content = await readFile(paths.join(outer, 'mix.exs'));
      if (content != null && content.contains('apps_path:')) return outer;
    }
    if (!nearestHasLock && await hasMarker(outer, 'mix.lock')) return outer;
  }
  return nearest;
}

String? _noMarker(
  String path,
  LspServerDefinition definition, {
  required String root,
  required bool inside,
  required p.Context paths,
}) {
  if (definition.requiredRoot) return null;
  return inside || paths.equals(paths.dirname(path), root)
      ? root
      : paths.dirname(path);
}

List<String> _ancestorDirs(
  String path, {
  required String? boundary,
  required p.Context paths,
}) {
  final dirs = <String>[];
  var dir = paths.dirname(path);
  while (true) {
    dirs.add(dir);
    if (boundary != null && paths.equals(dir, boundary)) break;
    final parent = paths.dirname(dir);
    if (parent == dir) break;
    dir = parent;
  }
  return dirs;
}

List<String> _splitNormalized(String relative) => relative
    .replaceAll(r'\', '/')
    .split('/')
    .where((s) => s.isNotEmpty)
    .toList();

// --- Manifest parsers (lightweight, comment-safe, zero dependencies) --------

enum CargoWorkspaceMembership { notWorkspace, member, excluded, workspaceUnlisted }

/// Determines whether [relativeCrateDir] (POSIX relative path from the
/// workspace root, e.g. `crates/foo`) belongs to the Cargo workspace declared
/// by [cargoToml].
CargoWorkspaceMembership cargoWorkspaceMembership(
  String cargoToml,
  String relativeCrateDir,
) {
  final stripped = _stripTomlComments(cargoToml);
  final workspaceSection = _extractTomlSection(stripped, 'workspace');
  final hasWorkspaceHeader =
      workspaceSection != null ||
      RegExp(r'^\s*\[\s*workspace\.', multiLine: true).hasMatch(stripped);
  if (!hasWorkspaceHeader) return CargoWorkspaceMembership.notWorkspace;

  final normalizedRel = relativeCrateDir
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'^(\./)+|/+$'), '');
  final body = workspaceSection ?? '';
  final excludes = _parseTomlStringArray(body, 'exclude');
  for (final pattern in excludes) {
    if (_cargoPatternMatches(pattern, normalizedRel)) {
      return CargoWorkspaceMembership.excluded;
    }
  }
  final members = _parseTomlStringArray(body, 'members');
  if (members.isEmpty) {
    // Implicit workspace (no explicit `members` array): member unless excluded.
    return CargoWorkspaceMembership.member;
  }
  for (final pattern in members) {
    if (_cargoPatternMatches(pattern, normalizedRel)) {
      return CargoWorkspaceMembership.member;
    }
  }
  return CargoWorkspaceMembership.workspaceUnlisted;
}

bool _cargoPatternMatches(String rawPattern, String relPath) {
  final pattern = rawPattern
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'^(\./)+|/+$'), '');
  if (pattern.isEmpty) return false;
  if (pattern == '.' && relPath == '.') return true;
  if (pattern == relPath) return true;
  if (pattern.contains(RegExp(r'[*?\[{]'))) {
    try {
      return LspGlob(pattern).matches(relPath);
    } on FormatException {
      return false;
    }
  }
  return false;
}

String _stripTomlComments(String text) {
  final out = StringBuffer();
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '\n') {
      inSingle = false;
      inDouble = false;
      escaped = false;
      out.write(c);
      continue;
    }
    if (inDouble) {
      out.write(c);
      if (escaped) {
        escaped = false;
      } else if (c == r'\') {
        escaped = true;
      } else if (c == '"') {
        inDouble = false;
      }
      continue;
    }
    if (inSingle) {
      out.write(c);
      if (c == "'") inSingle = false;
      continue;
    }
    if (c == '#') {
      while (i + 1 < text.length && text[i + 1] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '"') inDouble = true;
    if (c == "'") inSingle = true;
    out.write(c);
  }
  return out.toString();
}

String? _extractTomlSection(String strippedToml, String sectionName) {
  final header = RegExp(
    '^\\s*\\[\\s*${RegExp.escape(sectionName)}\\s*\\]\\s*\$',
    multiLine: true,
  );
  final match = header.firstMatch(strippedToml);
  if (match == null) return null;
  final start = match.end;
  final nextSection = RegExp(
    r'^\s*\[',
    multiLine: true,
  ).firstMatch(strippedToml.substring(start));
  return nextSection == null
      ? strippedToml.substring(start)
      : strippedToml.substring(start, start + nextSection.start);
}

List<String> _parseTomlStringArray(String section, String key) {
  final pattern = RegExp(
    '^\\s*${RegExp.escape(key)}\\s*=\\s*\\[([\\s\\S]*?)\\]',
    multiLine: true,
  );
  final match = pattern.firstMatch(section);
  if (match == null) return const [];
  final inner = match.group(1)!;
  final quoted = RegExp('"([^"\\\\]*(?:\\\\.[^"\\\\]*)*)"|\'([^\']*)\'');
  return [
    for (final m in quoted.allMatches(inner)) ?(m.group(1) ?? m.group(2)),
  ];
}

/// Parses `use` directory entries from a `go.work` file.
List<String> parseGoWorkUses(String content) {
  final stripped = content.replaceAll(RegExp(r'//[^\n]*'), '');
  final uses = <String>[];
  for (final block in RegExp(r'\buse\s*\(([\s\S]*?)\)').allMatches(stripped)) {
    for (final rawLine in block.group(1)!.split('\n')) {
      final cleaned = rawLine.trim().replaceAll(RegExp(r'^["`]|["`]$'), '');
      if (cleaned.isNotEmpty) uses.add(cleaned);
    }
  }
  for (final single in RegExp(
    r'^\s*use\s+([^\s(][^\n]*)',
    multiLine: true,
  ).allMatches(stripped)) {
    final cleaned = single.group(1)!.trim().replaceAll(RegExp(r'^["`]|["`]$'), '');
    if (cleaned.isNotEmpty) uses.add(cleaned);
  }
  return uses;
}

bool _goWorkMatches(String useEntry, String relDir) {
  final normUse = useEntry
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'^(\./)+|/+$'), '');
  final normRel = relDir
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'^(\./)+|/+$'), '');
  if (normUse == '.' || normUse.isEmpty) return true;
  return normRel == normUse || normRel.startsWith('$normUse/');
}

bool packageJsonHasWorkspaces(String content) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! Map) return false;
    final ws = decoded['workspaces'];
    if (ws is List) return ws.isNotEmpty;
    if (ws is Map) {
      final pkgs = ws['packages'];
      return pkgs is List && pkgs.isNotEmpty;
    }
    return false;
  } on Object {
    return false;
  }
}

bool tsconfigHasReferences(String content) =>
    RegExp(r'"references"\s*:\s*\[').hasMatch(content);

bool pubspecHasWorkspace(String content) =>
    RegExp(r'^\s*workspace\s*:', multiLine: true).hasMatch(content);

bool pyprojectHasWorkspace(String content) => RegExp(
  r'^\s*\[\s*tool\.(?:uv|rye|pdm)\.workspace\s*\]',
  multiLine: true,
).hasMatch(_stripTomlComments(content));
