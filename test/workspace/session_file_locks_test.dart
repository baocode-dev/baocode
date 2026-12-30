import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/orchestrator/orchestrator_board.dart'
    show
        normalizeOrchestratorScopePath,
        orchestratorRateLimitPattern,
        resolveScopePathAgainstRoot,
        scopeEditOverlapsOwned;
import 'package:baocode/workspace/session_file_locks.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late String rootA;
  late String rootB;
  late Workspace workspace;
  late KernelDescriptor kernel;

  setUp(() {
    rootA = Directory.systemTemp
        .createTempSync('session-locks-a')
        .resolveSymbolicLinksSync();
    rootB = Directory.systemTemp
        .createTempSync('session-locks-b')
        .resolveSymbolicLinksSync();
    kernel = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        kernel,
        context,
        start: (launch) => MockClaudeCodeTransport.start(launch),
      ),
    );
    workspace = Workspace(
      kernels: [kernel],
      projects: [Project('a', rootA), Project('b', rootB)],
    );
  });

  tearDown(() {
    workspace.dispose();
    Directory(rootA).deleteSync(recursive: true);
    Directory(rootB).deleteSync(recursive: true);
  });

  AgentThread newThread(String projectPath, String title) {
    final t = workspace.startAgent(workspace.projectAt(projectPath));
    workspace.rename(t, title);
    return t;
  }

  test('normalizes paths, detects directory/glob overlaps, and rejects conflicting claims', () {
    final locks = SessionFileLocks();
    final t1 = newThread(rootA, 'Backend');
    final t2 = newThread(rootA, 'Frontend');

    locks.claim(
      thread: t1,
      rootPath: rootA,
      filesOwned: ['./lib/api/', r'lib\models\*.dart'],
      fallbackId: 'sess-1',
    );

    // Exact, subdirectory, and glob overlap are blocked with actionable message.
    expect(
      () => locks.claim(
        thread: t2,
        rootPath: rootA,
        filesOwned: ['lib/api/handler.dart'],
        fallbackId: 'sess-2',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('sess-1'),
            contains('Backend'),
            contains('lib/api'),
            contains('session_wait'),
          ),
        ),
      ),
    );

    expect(
      locks.checkConflict(
        filesOwned: ['lib/models/user.dart'],
        rootPath: rootA,
      ),
      contains('lib/models/*.dart'),
    );

    // Disjoint path is allowed.
    locks.claim(
      thread: t2,
      rootPath: rootA,
      filesOwned: ['lib/ui/**'],
      fallbackId: 'sess-2',
    );

    // Same relative path inside a different repo or worktree does NOT conflict.
    final t3 = newThread(rootB, 'OtherRepo');
    locks.claim(
      thread: t3,
      rootPath: rootB,
      filesOwned: ['lib/api/handler.dart'],
      fallbackId: 'sess-3',
    );
    expect(locks.lockOf(t3)?.filesOwned, ['lib/api/handler.dart']);
  });

  test('blocks .. traversal, subdirectory relative paths, and symlink escapes; empty cwd never matches across roots', () {
    Directory(p.join(rootA, 'lib', 'api')).createSync(recursive: true);
    Directory(p.join(rootA, 'lib', 'ui')).createSync(recursive: true);
    File(p.join(rootA, 'lib', 'api', 'routes.dart')).writeAsStringSync('');
    final linkDir = p.join(rootA, 'link_api');
    Link(linkDir).createSync(p.join(rootA, 'lib', 'api'));

    expect(
      normalizeOrchestratorScopePath('lib/ui/../api//routes.dart'),
      'lib/api/routes.dart',
    );
    expect(
      resolveScopePathAgainstRoot(
        'lib/ui/../api/routes.dart',
        rootPath: rootA,
        cwd: rootA,
      ),
      'lib/api/routes.dart',
    );
    expect(resolveScopePathAgainstRoot('routes.dart', rootPath: rootA), isNull);

    final locks = SessionFileLocks();
    final owner = newThread(rootA, 'Owner');
    locks.claim(
      thread: owner,
      rootPath: rootA,
      filesOwned: ['lib/api/**'],
      fallbackId: 'owner-id',
    );

    // Relative `..` traversal.
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: 'lib/ui/../api/routes.dart',
        cwd: rootA,
      ),
      contains('Blocked edit'),
    );
    // Absolute `..` traversal from another root into rootA.
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: '$rootB/../${p.basename(rootA)}/lib/api/routes.dart',
        cwd: rootB,
      ),
      contains('Blocked edit'),
    );
    // Subdirectory cwd relative path.
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: 'routes.dart',
        cwd: p.join(rootA, 'lib', 'api'),
      ),
      contains('Blocked edit'),
    );
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: '../api/routes.dart',
        cwd: p.join(rootA, 'lib', 'ui'),
      ),
      contains('Blocked edit'),
    );
    // Symlink alias resolving inside locked directory.
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: p.join(linkDir, 'routes.dart'),
        cwd: rootA,
      ),
      contains('Blocked edit'),
    );
    // Empty cwd with relative path MUST NOT match across roots.
    expect(
      locks.validateEdit(sessionId: 'other', filePath: 'lib/api/routes.dart'),
      isNull,
    );
  });

  test('validateEdit permits owner and other roots while denying overlapping edits', () {
    final locks = SessionFileLocks();
    final owner = newThread(rootA, 'Owner');
    locks.claim(
      thread: owner,
      rootPath: rootA,
      filesOwned: ['lib/workspace/**'],
      fallbackId: 'owner-id',
    );

    expect(
      locks.validateEdit(
        sessionId: 'owner-id',
        filePath: 'lib/workspace/session_tools.dart',
        cwd: rootA,
      ),
      isNull,
    );
    expect(
      locks.validateEdit(
        sessionId: 'owner-id',
        filePath: p.join(rootA, 'lib/workspace/session_tools.dart'),
        cwd: rootA,
      ),
      isNull,
    );

    final denied = locks.validateEdit(
      sessionId: 'other-id',
      filePath: p.join(rootA, 'lib/workspace/session_tools.dart'),
      cwd: rootA,
    );
    expect(
      denied,
      allOf(
        contains('Blocked edit'),
        contains('Claude Code edit hook'),
        contains('owner-id'),
        contains('lib/workspace/**'),
      ),
    );

    expect(
      locks.validateEdit(
        sessionId: 'other-id',
        filePath: p.join(rootB, 'lib/workspace/session_tools.dart'),
        cwd: rootB,
      ),
      isNull,
    );
    expect(
      locks.validateEdit(
        sessionId: 'other-id',
        filePath: 'lib/workspace/session_tools.dart',
        cwd: rootB,
      ),
      isNull,
    );
    expect(
      locks.validateEdit(
        sessionId: 'other-id',
        filePath: p.join(rootA, 'lib/chat/chat_session.dart'),
        cwd: rootA,
      ),
      isNull,
    );
  });

  test(
    'atomic reserve/commit/releaseReservation prevents TOCTOU conflicts',
    () {
      final locks = SessionFileLocks();
      final r1 = locks.reserve(
        rootPath: rootA,
        filesOwned: ['lib/core/'],
        ownerLabel: 'First',
      );
      expect(
        () => locks.reserve(
          rootPath: rootA,
          filesOwned: ['lib/core/service.dart'],
          ownerLabel: 'Second',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('First'),
          ),
        ),
      );

      locks.releaseReservation(r1);
      final r2 = locks.reserve(
        rootPath: rootA,
        filesOwned: ['lib/core/service.dart'],
        ownerLabel: 'Second',
      );
      final t2 = newThread(rootA, 'Second');
      locks.commit(r2, thread: t2, fallbackId: 's2');
      expect(locks.release(t2), isTrue);
      expect(locks.isEmpty, isTrue);
    },
  );

  test('release and clear lift locks cleanly and rate-limit regex avoids false hits', () {
    final locks = SessionFileLocks();
    final t1 = newThread(rootA, 'One');
    locks.claim(
      thread: t1,
      rootPath: rootA,
      filesOwned: ['lib/a.dart'],
      fallbackId: 's1',
    );
    expect(locks.release(t1), isTrue);
    expect(locks.release(t1), isFalse);
    expect(
      locks.checkConflict(filesOwned: ['lib/a.dart'], rootPath: rootA),
      isNull,
    );
    locks.claim(
      thread: t1,
      rootPath: rootA,
      filesOwned: ['lib/c.dart'],
      fallbackId: 's1',
    );
    locks.clear();
    expect(locks.isEmpty, isTrue);

    expect(
      orchestratorRateLimitPattern.hasMatch('HTTP 429 too many requests'),
      isTrue,
    );
    expect(
      orchestratorRateLimitPattern.hasMatch('at capacity right now'),
      isTrue,
    );
    expect(orchestratorRateLimitPattern.hasMatch('quota exceeded'), isTrue);
    expect(
      orchestratorRateLimitPattern.hasMatch('error on line 429 of foo.dart'),
      isFalse,
    );
    expect(
      orchestratorRateLimitPattern.hasMatch('listening on port 14290'),
      isFalse,
    );
    expect(
      orchestratorRateLimitPattern.hasMatch('array capacity grown to 64'),
      isFalse,
    );
    expect(
      orchestratorRateLimitPattern.hasMatch('configured disk quota is 100GB'),
      isFalse,
    );
  });

  test('supports repo-wide dot lock, symlink+glob prefix, dangling symlinks, '
      'and out-of-root absolute files_owned', () {
    final apiDir = Directory(p.join(rootA, 'lib', 'api'))
      ..createSync(recursive: true);
    File(p.join(apiDir.path, 'routes.dart')).writeAsStringSync('');
    final linkApi = p.join(rootA, 'link_api');
    Link(linkApi).createSync(apiDir.path);
    final dangling = p.join(rootA, 'dangling_file.dart');
    Link(dangling).createSync(p.join(rootA, 'does_not_exist_target.dart'));
    final extFile = p.join(rootB, 'outside.dart');
    File(extFile).writeAsStringSync('');

    // `.` and `./` preserve whole-repo overlap semantics instead of collapsing empty.
    expect(normalizeOrchestratorScopePath('.'), '.');
    expect(normalizeOrchestratorScopePath('./'), '.');
    final locks = SessionFileLocks();
    final t1 = newThread(rootA, 'RepoOwner');
    locks.claim(
      thread: t1,
      rootPath: rootA,
      filesOwned: ['.'],
      fallbackId: 'repo-owner',
    );
    expect(locks.lockOf(t1)?.filesOwned, ['.']);
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: p.join(rootA, 'lib', 'api', 'routes.dart'),
        cwd: rootA,
      ),
      contains('Blocked edit'),
    );
    locks.release(t1);

    // Symlink + glob pattern resolves static directory prefix before matching.
    final t2 = newThread(rootA, 'GlobOwner');
    locks.claim(
      thread: t2,
      rootPath: rootA,
      filesOwned: ['$linkApi/**'],
      fallbackId: 'glob-owner',
    );
    expect(
      locks.validateEdit(
        sessionId: 'other',
        filePath: p.join(rootA, 'lib', 'api', 'routes.dart'),
        cwd: rootA,
      ),
      contains('Blocked edit'),
    );
    locks.release(t2);

    // Dangling symlink still resolves ancestor symlinks (e.g. /tmp -> /private/tmp).
    final relDangling = resolveScopePathAgainstRoot(
      dangling,
      rootPath: rootA,
      cwd: rootA,
    );
    expect(relDangling, 'dangling_file.dart');

    // Out-of-root absolute files_owned is still enforced via absolute comparison.
    final t3 = newThread(rootA, 'ExtOwner');
    locks.claim(
      thread: t3,
      rootPath: rootA,
      filesOwned: [extFile],
      fallbackId: 'ext-owner',
    );
    expect(
      locks.validateEdit(sessionId: 'other', filePath: extFile, cwd: rootB),
      contains('Blocked edit'),
    );
    expect(
      scopeEditOverlapsOwned(
        extFile,
        '${p.dirname(extFile)}/**',
        ownedRoot: rootA,
        editCwd: rootB,
      ),
      isTrue,
    );
    expect(
      scopeEditOverlapsOwned(
        'outside.dart',
        '${p.dirname(extFile)}/**',
        ownedRoot: rootA,
        editCwd: rootB,
      ),
      isTrue,
    );
    expect(
      scopeEditOverlapsOwned(
        'outside.dart',
        '${p.dirname(extFile)}/**',
        ownedRoot: rootA,
        editCwd: '',
      ),
      isFalse,
    );
    locks.release(t3);
  });
}
