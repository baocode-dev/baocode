# Desktop code navigation E2E

This launches the real macOS BaoCode window. It uses the production app,
standard language catalog, a temporary project on disk, and the real Dart SDK
language server. It does not use `flutter_test`, a fake LSP server, or call the
editor's navigation methods to simulate a result.

Build from the repository root:

```sh
flutter build macos --debug --target tool/e2e/code_navigation_app.dart
```

Run with an output directory and the **SDK binary**, rather than the Flutter
`bin/dart` shell wrapper:

```sh
navigation_out="$(mktemp -d /private/tmp/baocode-navigation-e2e.XXXXXX)"
BAOCODE_DATA_DIR="$navigation_out/data" \
BAOCODE_E2E_OUT="$navigation_out" \
BAOCODE_E2E_DART=/absolute/path/to/flutter/bin/cache/dart-sdk/bin/dart \
  build/macos/Build/Products/Debug/BaoCode.app/Contents/MacOS/BaoCode
```

The app creates its own workspace and data folder, brings its window forward,
and drives pointer events through hit testing and keys through the hardware
keyboard and focus tree, using the existing desktop performance input driver.
File setup uses the workbench's regular file-open entrypoint. The navigation
under test uses keyboard and mouse input.

Checks:

1. Click `greet` in the calling file and press F12 while the language server
   is starting. A launcher holds the real server until after the keypress,
   then execs `dart language-server`. The first request must open the
   declaration in the other file at line 1, column 8 without another keypress.
2. Reopen the calling file and Cmd+click `greet`; check the same file and caret.
3. Press Shift+F12; check that the visible References panel contains both the
   call and declaration in their respective files.
4. Click the declaration's reference row; check that it opens the declaration
   and selects exactly `greet`.

The saved IDE layout closes the unrelated chat panel. Flutter errors still
fail the run. There are no model requests or language-server downloads.

The app writes `result.json` with paths, caret/selection positions, errors and
pass/fail results, plus PNG screenshots before and after navigation. Inspect
the screenshots as well as the JSON. The process exits 0 only if every check
passes; startup and scenario timeouts fail the run. Keep the output directory
for evidence, and use a new one for each run.

This driver verifies local macOS navigation. SSH transport and Windows GUI
coverage require a separately authenticated SSH environment and a Windows
runner; a local passing run does not imply those environments were exercised.

## Project repository rescan E2E

The real macOS chat side panel and IDE are exercised by
`repository_rescan_app.dart`, using native Git repositories and the same
pointer-event driver. Build and run from the repository root:

```sh
flutter build macos --debug --target tool/e2e/repository_rescan_app.dart
rescan_out="$(mktemp -d /private/tmp/baocode-repository-rescan.XXXXXX)"
BAOCODE_E2E_OUT="$rescan_out" \
  build/macos/Build/Products/Debug/BaoCode.app/Contents/MacOS/BaoCode
```

Keep the output outside any existing Git worktree, so an ancestor repository
cannot appear as the opened project's repository. The driver creates isolated
app data and throwaway repositories, with no model requests or remote Git calls.
It opens a parent folder containing two existing repositories, then executes
both `git init` and a real local `git clone` into that folder while the window
stays open. Ordinary refresh must leave the dropdown at two choices;
**Rescan Project Repositories** must grow it to four selectable choices. The
existing selection is preserved, loading disables duplicate scans, new dropdown choices
are selectable, repeated scans do not duplicate entries, removed repositories
leave the list, empty projects have a working rescan action, and the IDE can
also discover a newly added repository. A controlled delay exercises the loading
state; repository discovery and Git commands themselves use production code.

The driver writes `result.json` and screenshots of the menu, loading state,
notification, repository dropdown and empty state. It exits 0 only when all
checks pass without Flutter errors. Inspect the screenshots before treating the
run as visual validation. This driver covers local macOS; remote transport and
native Windows UI require separate environments.
