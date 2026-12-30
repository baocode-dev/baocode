// node --test test/tool/review_community_plugin.test.mjs

import test from 'node:test';
import assert from 'node:assert/strict';
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { gzipSync } from 'node:zlib';

import {
  BOT_COMMENT_AUTHOR,
  MAX_BINARY_BLOB_BYTES,
  MAX_DIFF_BYTES,
  MAX_ICON_BYTES,
  MAX_README_BYTES,
  REPO_DEFAULT,
  STICKY_MARKER,
  auditPackageEntries,
  buildAiReviewPrompt,
  buildAssetDiffContext,
  buildIndexFieldDiff,
  buildTreeDiff,
  diffEntries,
  downloadTarball,
  evaluateAutoMerge,
  fetchPrFilesByCompare,
  neutralizeDelimiter,
  parseAiReviewResponse,
  parseGithubSource,
  parseTarGz,
  renderReviewComment,
  reviewPr,
  runAiSecurityReview,
  upsertPrComment,
  validateAiBaseUrl,
  validateIndex,
  validateMarkdownContent,
  validateSvgContent,
  verifyRemoteEntry,
} from '../../tool/review_community_plugin.mjs';

const SHA_A = 'b95d32f3165f129ed9e99f203ce9e87b446f6ffc';
const SHA_B = '1111111111111111111111111111111111111111';
const SHA_C = '2222222222222222222222222222222222222222';

function makeValidEntry(overrides = {}) {
  const id = overrides.id ?? 'demo-plugin';
  return {
    id,
    name: `baocode-plugin-${id}`,
    label: { en: 'Demo', zh: '演示' },
    description: { en: 'Demo plugin', zh: '演示插件' },
    author: 'alice',
    authorUrl: 'https://github.com/alice',
    repository: `https://github.com/${overrides.author ?? 'alice'}/baocode-plugin-${id}`,
    commit: SHA_A,
    source: `github:${overrides.author ?? 'alice'}/baocode-plugin-${id}#${SHA_A}`,
    version: '0.1.0',
    platforms: ['macos', 'windows', 'linux'],
    protocolMode: 'claude-stream',
    supportsRemote: false,
    icon: { svg: `icons/${id}.svg` },
    readme: { en: `docs/${id}.en.md` },
    feedbackIssue: { owner: 'baocode-dev', repo: 'baocode', number: 123 },
    capabilities: ['model', 'mode'],
    tags: ['demo'],
    ...overrides,
  };
}

function makeRegistryFixture(entries, { files = {} } = {}) {
  const list = Array.isArray(entries) ? entries : [entries];
  const dir = mkdtempSync(join(tmpdir(), 'baocode-plugin-test-'));
  mkdirSync(join(dir, 'icons'), { recursive: true });
  mkdirSync(join(dir, 'docs'), { recursive: true });
  for (const e of list) {
    if (e.icon?.svg && e.icon.svg.startsWith('icons/') && !e.icon.svg.includes('..')) {
      const p = join(dir, e.icon.svg);
      mkdirSync(join(p, '..'), { recursive: true });
      if (!files[e.icon.svg]) {
        writeFileSync(p, '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><rect width="24" height="24"/></svg>');
      }
    }
    if (e.readme?.en && e.readme.en.startsWith('docs/') && !e.readme.en.includes('..')) {
      const p = join(dir, e.readme.en);
      mkdirSync(join(p, '..'), { recursive: true });
      if (!files[e.readme.en]) {
        writeFileSync(p, '# Demo\n');
      }
    }
  }
  for (const [rel, content] of Object.entries(files)) {
    const p = join(dir, rel);
    mkdirSync(join(p, '..'), { recursive: true });
    writeFileSync(p, content);
  }
  const index = { version: 1, plugins: list };
  writeFileSync(join(dir, 'index.json'), JSON.stringify(index, null, 2));
  return { dir, index, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

function buildTarHeader(name, size, typeflag = '0') {
  const header = Buffer.alloc(512, 0);
  Buffer.from(name, 'utf8').copy(header, 0, 0, 100);
  Buffer.from('0000644\0', 'ascii').copy(header, 100);
  Buffer.from('0000000\0', 'ascii').copy(header, 108);
  Buffer.from('0000000\0', 'ascii').copy(header, 116);
  Buffer.from(`${size.toString(8).padStart(11, '0')}\0`, 'ascii').copy(header, 124);
  Buffer.from('00000000000\0', 'ascii').copy(header, 136);
  header.fill(0x20, 148, 156);
  header[156] = typeflag.charCodeAt(0);
  Buffer.from('ustar\0', 'ascii').copy(header, 257);
  Buffer.from('00', 'ascii').copy(header, 263);
  let sum = 0;
  for (let i = 0; i < 512; i++) sum += header[i];
  Buffer.from(`${sum.toString(8).padStart(6, '0')}\0 `, 'ascii').copy(header, 148);
  return header;
}

function buildPaxRecord(key, value) {
  const body = ` ${key}=${value}\n`;
  let len = Buffer.byteLength(body) + 1;
  while (Buffer.byteLength(`${len}${body}`) !== len) {
    len = Buffer.byteLength(`${len}${body}`);
  }
  return Buffer.from(`${len}${body}`, 'utf8');
}

function pushTarEntry(chunks, name, content, typeflag = '0') {
  const data = Buffer.isBuffer(content) ? content : Buffer.from(content, 'utf8');
  chunks.push(buildTarHeader(name, data.length, typeflag));
  chunks.push(data);
  const pad = (512 - (data.length % 512)) % 512;
  if (pad) chunks.push(Buffer.alloc(pad, 0));
}

function buildTarGz(files, { topDir = 'repo-sha', symlinks = [], hardlinks = [], extraRaw = [] } = {}) {
  const chunks = [];
  for (const [relPath, content] of Object.entries(files)) {
    const fullName = topDir ? `${topDir}/${relPath}` : relPath;
    pushTarEntry(chunks, fullName, content, '0');
  }
  for (const linkPath of symlinks) {
    const fullName = topDir ? `${topDir}/${linkPath}` : linkPath;
    chunks.push(buildTarHeader(fullName, 0, '2'));
  }
  for (const linkPath of hardlinks) {
    const fullName = topDir ? `${topDir}/${linkPath}` : linkPath;
    chunks.push(buildTarHeader(fullName, 0, '1'));
  }
  for (const entry of extraRaw) {
    chunks.push(entry);
  }
  chunks.push(Buffer.alloc(1024, 0));
  return gzipSync(Buffer.concat(chunks));
}

function makeAutoMergeArgs(overrides = {}) {
  const baseEntry = makeValidEntry();
  const updatedEntry = makeValidEntry({
    version: '0.2.0',
    commit: SHA_B,
    source: `github:alice/baocode-plugin-demo-plugin#${SHA_B}`,
  });
  const otherEntry = makeValidEntry({
    id: 'other-plugin',
    author: 'charlie',
  });
  const baseIndex = { version: 1, plugins: [baseEntry, otherEntry] };
  const prIndex = { version: 1, plugins: [updatedEntry, otherEntry] };
  return {
    validationOk: true,
    changedFiles: ['site/community-plugins/index.json', 'site/community-plugins/icons/demo-plugin.svg'],
    diff: diffEntries(baseIndex, prIndex),
    prAuthor: 'Alice',
    aiReview: { status: 'completed', verdict: 'approve', summary: 'Clean update', findings: [] },
    baseIndex,
    prIndex,
    prState: 'open',
    prDraft: false,
    prBaseRef: 'main',
    prBaseRepo: REPO_DEFAULT,
    expectedRepo: REPO_DEFAULT,
    filesTruncated: false,
    contextTruncated: false,
    toctouMismatch: false,
    ...overrides,
  };
}

test('validateIndex: real site/community-plugins/index.json passes and pins workbuddy SHA', () => {
  const baseDir = resolve('site/community-plugins');
  const index = JSON.parse(readFileSync(join(baseDir, 'index.json'), 'utf8'));
  const res = validateIndex(index, { baseDir });
  assert.equal(res.ok, true, `unexpected errors: ${res.errors.join('; ')}`);

  const wb = index.plugins.find((p) => p.id === 'workbuddy');
  assert.ok(wb);
  assert.equal(wb.commit, SHA_A);
  assert.equal(wb.source, `github:yangshuai-lxx/baocode-plugin-workbuddy#${SHA_A}`);
});

test('validateIndex: enforces asset ownership prefix, cross-plugin uniqueness, readme .md, and metadata schemas', () => {
  // Wrong prefix
  {
    const fx = makeRegistryFixture(
      makeValidEntry({ icon: { svg: 'icons/victim.svg' }, readme: { en: 'docs/victim.md' } }),
      { files: { 'icons/victim.svg': '<svg xmlns="http://www.w3.org/2000/svg"/>', 'docs/victim.md': '# hi' } },
    );
    try {
      const res = validateIndex(fx.index, { baseDir: fx.dir });
      assert.equal(res.ok, false);
      assert.ok(res.errors.some((e) => e.includes('icon.svg') && e.includes('start with')));
      assert.ok(res.errors.some((e) => e.includes('readme.en') && e.includes('start with')));
    } finally {
      fx.cleanup();
    }
  }

  // Shared asset across two plugins
  {
    const a = makeValidEntry({ id: 'alpha' });
    const b = makeValidEntry({
      id: 'beta',
      author: 'bob',
      icon: { svg: 'icons/alpha.svg' },
      readme: { en: 'docs/alpha.en.md' },
    });
    const fx = makeRegistryFixture([a, b]);
    try {
      const res = validateIndex(fx.index, { baseDir: fx.dir });
      assert.equal(res.ok, false);
      assert.ok(res.errors.some((e) => e.includes('already used by plugin "alpha"')));
    } finally {
      fx.cleanup();
    }
  }

  // Non-.md readme, invalid protocolMode, supportsRemote, capability, tags, external feedbackIssue
  {
    const bad = makeValidEntry({
      readme: { en: 'docs/demo-plugin.txt' },
      protocolMode: 'bogus',
      supportsRemote: 'yes',
      capabilities: ['notARealCapability'],
      tags: ['ok', ''],
      feedbackIssue: { owner: 'evil', repo: 'phishing', number: 1 },
    });
    const fx = makeRegistryFixture(bad, { files: { 'docs/demo-plugin.txt': 'hi' } });
    try {
      const res = validateIndex(fx.index, { baseDir: fx.dir });
      assert.equal(res.ok, false);
      assert.ok(res.errors.some((e) => e.includes('.md')));
      assert.ok(res.errors.some((e) => e.includes('protocolMode')));
      assert.ok(res.errors.some((e) => e.includes('supportsRemote')));
      assert.ok(res.errors.some((e) => e.includes('capabilities')));
      assert.ok(res.errors.some((e) => e.includes('tags')));
      assert.ok(res.errors.some((e) => e.includes('feedbackIssue')));
    } finally {
      fx.cleanup();
    }
  }
});

test('validateIndex: rejects unpinned refs, mismatch, reserved ids, traversal, symlinks, and size limits', () => {
  for (const source of [
    'github:alice/baocode-plugin-demo-plugin',
    'github:alice/baocode-plugin-demo-plugin#main',
    'github:alice/baocode-plugin-demo-plugin#v0.1.0',
    `github:alice/baocode-plugin-demo-plugin#${SHA_B}`,
    'file:/tmp/plugin',
    'bundled:codex',
    'npm:baocode-plugin-demo',
  ]) {
    const fx = makeRegistryFixture(makeValidEntry({ source }));
    try {
      assert.equal(validateIndex(fx.index, { baseDir: fx.dir }).ok, false, source);
    } finally {
      fx.cleanup();
    }
  }

  for (const reservedId of ['claude-code', 'codex', 'antigravity']) {
    const fx = makeRegistryFixture(makeValidEntry({ id: reservedId }));
    try {
      const res = validateIndex(fx.index, { baseDir: fx.dir });
      assert.equal(res.ok, false);
      assert.ok(res.errors.some((e) => e.includes('reserved')));
    } finally {
      fx.cleanup();
    }
  }

  const fx = makeRegistryFixture(makeValidEntry({ icon: { svg: 'icons/demo-plugin.svg' } }), {
    files: { 'docs/demo-plugin.en.md': 'x'.repeat(MAX_README_BYTES + 1) },
  });
  const outside = join(tmpdir(), `baocode-outside-${Date.now()}.svg`);
  writeFileSync(outside, '<svg xmlns="http://www.w3.org/2000/svg"></svg>');
  try {
    rmSync(join(fx.dir, 'icons', 'demo-plugin.svg'));
    symlinkSync(outside, join(fx.dir, 'icons', 'demo-plugin.svg'));
    const res = validateIndex(fx.index, { baseDir: fx.dir });
    assert.equal(res.ok, false);
    assert.ok(res.errors.some((e) => e.includes('symlink')));
    assert.ok(res.errors.some((e) => e.includes('readme.en')));
  } finally {
    rmSync(outside, { force: true });
    fx.cleanup();
  }
});

test('validateSvgContent + validateMarkdownContent: blocks XSS bypasses and extended bidi chars', () => {
  const badSvgs = [
    '<svg/onload=alert(1) xmlns="http://www.w3.org/2000/svg"></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><svg:script>alert(1)</svg:script></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><x:foreignObject><div/></x:foreignObject></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><iframe src="https://evil.test"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><object/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><embed/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><animate attributeName="href"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><set attributeName="href"/></svg>',
    '<?xml-stylesheet type="text/xsl" href="evil.xsl"?><svg xmlns="http://www.w3.org/2000/svg"/>',
    '<svg xmlns="http://www.w3.org/2000/svg"><style>@import "https://evil.test/a.css";</style></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:text/html,<script>alert(1)</script>"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><a href="&#x6a;avascript:alert(1)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><image href="https://tracker.evil/pixel.png"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect fill="url(https://tracker.evil/bg)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><!-- \u200E --></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><!-- \u200F --></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><!-- \u061C --></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><style>@\\69mport "https://evil.test/x.css";</style></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect fill="u\\72l(https://evil.test/x)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><image href="\\\\evil.test/x"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><a href="java\tscript:alert(1)"/></svg>',
  ];
  for (const svg of badSvgs) {
    assert.ok(validateSvgContent(svg, 'icon.svg').length > 0, `should reject: ${svg.slice(0, 80)}`);
  }

  // Benign "metadata:" text must NOT trigger data: false positive
  assert.deepEqual(
    validateSvgContent('<svg xmlns="http://www.w3.org/2000/svg"><desc>metadata: ok</desc></svg>', 'meta.svg'),
    [],
  );

  // Oversized SVG rejected by validateIndex
  {
    const fx = makeRegistryFixture(makeValidEntry(), {
      files: { 'icons/demo-plugin.svg': `<svg xmlns="http://www.w3.org/2000/svg">${'a'.repeat(MAX_ICON_BYTES)}</svg>` },
    });
    try {
      const res = validateIndex(fx.index, { baseDir: fx.dir });
      assert.equal(res.ok, false);
      assert.ok(res.errors.some((e) => e.includes('limit')));
    } finally {
      fx.cleanup();
    }
  }

  // Clean SVG passes
  const cleanSvg = readFileSync(resolve('site/community-plugins/icons/workbuddy.svg'));
  assert.deepEqual(validateSvgContent(cleanSvg, 'workbuddy.svg'), []);

  // Bidi in Markdown rejected
  assert.ok(validateMarkdownContent('hello \u200Eworld', 'doc.md').length > 0);
  assert.ok(validateMarkdownContent('hello \u061Cworld', 'doc.md').length > 0);
  assert.ok(validateMarkdownContent('hello \u200Fworld', 'doc.md').length > 0);
});

test('parseTarGz + auditPackageEntries: PAX size, subdir symlinks, special typeflags, duplicates, NUL, binaries, scripts, deps', async () => {
  const entry = makeValidEntry();
  const cleanPkg = {
    name: entry.name,
    version: entry.version,
    baocode: { type: 'kernel', id: entry.id },
  };

  // Subdir symlink MUST be caught even with top-level dir stripping!
  {
    const gz = buildTarGz(
      { 'pkg/package.json': JSON.stringify(cleanPkg) },
      { symlinks: ['pkg/evil-link'] },
    );
    const parsed = await parseTarGz(gz);
    assert.deepEqual(parsed.symlinks, ['pkg/evil-link']);
    const audit = auditPackageEntries(parsed, entry, { subdir: 'pkg' });
    assert.equal(audit.ok, false);
    assert.ok(audit.errors.some((e) => e.includes('symlink')));
  }

  // Hardlink rejected
  {
    const gz = buildTarGz({ 'package.json': JSON.stringify(cleanPkg) }, { hardlinks: ['hard'] });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false);
    assert.ok(audit.errors.some((e) => e.includes('symlink/hardlink')));
  }

  // Forbidden special typeflag ('7', '3', 'S')
  for (const tf of ['3', '4', '6', '7', 'S']) {
    const chunks = [];
    pushTarEntry(chunks, 'repo/special', 'data', tf);
    chunks.push(Buffer.alloc(1024, 0));
    const gz = gzipSync(Buffer.concat(chunks));
    await assert.rejects(() => parseTarGz(gz), /unsupported tar entry typeflag/);
  }

  // Duplicate path (case-insensitive collision)
  {
    const chunks = [];
    pushTarEntry(chunks, 'repo/package.json', JSON.stringify(cleanPkg));
    pushTarEntry(chunks, 'repo/Package.json', JSON.stringify({ ...cleanPkg, version: '9.9.9' }));
    chunks.push(Buffer.alloc(1024, 0));
    await assert.rejects(() => parseTarGz(gzipSync(Buffer.concat(chunks))), /duplicate or case-conflicting/);
  }

  // PAX size override applied BEFORE slicing & advancing offset
  {
    const payload = 'X'.repeat(600);
    const paxData = buildPaxRecord('size', String(payload.length));
    const chunks = [];
    pushTarEntry(chunks, 'repo/PaxHeader', paxData, 'x');
    // Write ustar header with WRONG size 0, actual payload is 600 bytes padded to 1024!
    chunks.push(buildTarHeader('repo/big.txt', 0, '0'));
    const dataBuf = Buffer.from(payload, 'utf8');
    chunks.push(dataBuf);
    chunks.push(Buffer.alloc((512 - (dataBuf.length % 512)) % 512, 0));
    pushTarEntry(chunks, 'repo/package.json', JSON.stringify(cleanPkg));
    chunks.push(Buffer.alloc(1024, 0));

    const parsed = await parseTarGz(gzipSync(Buffer.concat(chunks)));
    const big = parsed.files.find((f) => f.path === 'big.txt');
    const pkgFile = parsed.files.find((f) => f.path === 'package.json');
    assert.ok(big && big.data.length === 600);
    assert.ok(pkgFile);
  }

  // Gzip bomb limit
  {
    const bomb = gzipSync(Buffer.alloc(2 * 1024 * 1024, 0));
    await assert.rejects(() => parseTarGz(bomb, { maxUncompressedBytes: 64 * 1024 }), /exceeds limit/);
  }

  // NUL byte inside source file hard-fails (including .jsx/.tsx/.py/.yml/.yaml)
  for (const srcPath of ['src/index.js', 'src/App.jsx', 'src/App.tsx', 'scripts/helper.py', 'config.yml', 'config.yaml']) {
    const gz = buildTarGz({
      'package.json': JSON.stringify(cleanPkg),
      [srcPath]: Buffer.from('// hide \0 eval("evil")', 'utf8'),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false, `expected NUL byte in ${srcPath} to fail`);
    assert.ok(audit.errors.some((e) => e.includes('NUL byte')));
  }

  // Executable binaries and binding.gyp hard-fail
  for (const fname of ['native.node', 'mod.wasm', 'run.exe', 'helper.sh', 'setup.ps1', 'binding.gyp']) {
    const gz = buildTarGz({
      'package.json': JSON.stringify(cleanPkg),
      [fname]: Buffer.from('binary'),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false, `expected ${fname} to be rejected`);
  }

  // Forbidden scripts including prepare / preprepare / postprepare
  for (const scriptName of ['preinstall', 'install', 'postinstall', 'preprepare', 'prepare', 'postprepare']) {
    const gz = buildTarGz({
      'package.json': JSON.stringify({ ...cleanPkg, scripts: { [scriptName]: 'evil' } }),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false);
    assert.ok(audit.errors.some((e) => e.includes(scriptName)));
  }

  // Forbidden dependency protocols and GitHub shorthands (scoped npm allowed)
  for (const spec of [
    'workspace:*',
    'file:../evil',
    'link:../evil',
    'https://evil.test/a.tgz',
    'git+https://evil.test/r.git',
    'github:alice/repo',
    'bitbucket:alice/repo',
    'alice/repo',
    'alice/repo#main',
  ]) {
    const gz = buildTarGz({
      'package.json': JSON.stringify({ ...cleanPkg, dependencies: { foo: spec } }),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false, `expected dep "${spec}" to be rejected`);
  }
  {
    const gz = buildTarGz({
      'package.json': JSON.stringify({ ...cleanPkg, dependencies: { '@scope/pkg': '^1.0.0' } }),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, true);
  }

  // pkg.name mismatch rejected
  {
    const gz = buildTarGz({
      'package.json': JSON.stringify({ ...cleanPkg, name: 'spoofed-name' }),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false);
    assert.ok(audit.errors.some((e) => e.includes('does not match registry name')));
  }

  // Large binary rejected
  {
    const gz = buildTarGz({
      'package.json': JSON.stringify(cleanPkg),
      'blob.dat': Buffer.alloc(MAX_BINARY_BLOB_BYTES + 1, 0),
    });
    const audit = auditPackageEntries(await parseTarGz(gz), entry);
    assert.equal(audit.ok, false);
  }
});

test('downloadTarball + runAiSecurityReview: redirect allowlist and SSRF guard', async () => {
  // Allowlisted redirect succeeds
  {
    let calls = 0;
    const mockFetch = async (url, init) => {
      assert.equal(init.redirect, 'manual');
      calls++;
      if (calls === 1) {
        return new Response(null, {
          status: 302,
          headers: { location: 'https://objects.githubusercontent.com/tarball.gz' },
        });
      }
      return new Response(Buffer.from('ok'), { status: 200 });
    };
    const buf = await downloadTarball('https://codeload.github.com/a/b/tar.gz/' + SHA_A, { fetchImpl: mockFetch });
    assert.equal(buf.toString('utf8'), 'ok');
    assert.equal(calls, 2);
  }

  // Redirect to evil host rejected
  {
    const mockFetch = async () =>
      new Response(null, { status: 302, headers: { location: 'https://evil.test/steal' } });
    await assert.rejects(
      () => downloadTarball('https://codeload.github.com/a/b/tar.gz/' + SHA_A, { fetchImpl: mockFetch }),
      /not in allowlist/,
    );
  }

  // Explicit port rejected
  await assert.rejects(
    () => downloadTarball(`https://codeload.github.com:8443/a/b/tar.gz/${SHA_A}`, { fetchImpl: async () => new Response('x') }),
    /explicit port/,
  );

  // Exceeding max 3 hops rejected
  {
    const mockFetch = async () =>
      new Response(null, { status: 302, headers: { location: 'https://objects.githubusercontent.com/loop' } });
    await assert.rejects(
      () => downloadTarball('https://codeload.github.com/a/b/tar.gz/' + SHA_A, { fetchImpl: mockFetch }),
      /max redirect hops/,
    );
  }

  // AI fetch explicitly passes redirect: 'error'
  {
    let seenRedirect = '';
    const mockAiFetch = async (_url, init) => {
      seenRedirect = init.redirect;
      return new Response(
        JSON.stringify({
          choices: [{ message: { content: JSON.stringify({ verdict: 'approve', summary: 'ok', findings: [] }) } }],
        }),
        { status: 200 },
      );
    };
    const res = await runAiSecurityReview(
      { pr: { number: 1, title: 't', user: { login: 'alice' } }, diff: { added: [], updated: [], removed: [] }, entryReports: [] },
      { env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' }, fetchImpl: mockAiFetch },
    );
    assert.equal(seenRedirect, 'error');
    assert.equal(res.verdict, 'approve');
  }
});

test('evaluateAutoMerge: enforces cross-plugin asset exclusion, main branch, subdir lock, truncation, and TOCTOU', () => {
  // Happy path
  assert.equal(evaluateAutoMerge(makeAutoMergeArgs()).allowed, true);

  // Cross-plugin hijack attempt: alice points her prEntry.readme to charlie's doc AND modifies it
  {
    const args = makeAutoMergeArgs();
    args.prIndex = {
      version: 1,
      plugins: [
        makeValidEntry({ version: '0.2.0', commit: SHA_B, source: `github:alice/baocode-plugin-demo-plugin#${SHA_B}`, readme: { en: 'docs/other-plugin.en.md' } }),
        makeValidEntry({ id: 'other-plugin', author: 'charlie' }),
      ],
    };
    args.diff = diffEntries(args.baseIndex, args.prIndex);
    args.changedFiles = ['site/community-plugins/index.json', 'site/community-plugins/docs/other-plugin.en.md'];
    const res = evaluateAutoMerge(args);
    assert.equal(res.allowed, false);
    assert.equal(res.checks.onlyOwnedEntryAndAssets, false);
  }

  // Non-main target branch rejected
  {
    const res = evaluateAutoMerge(makeAutoMergeArgs({ prBaseRef: 'dev' }));
    assert.equal(res.allowed, false);
    assert.equal(res.checks.validationPassed, false);
  }

  // Wrong target repo rejected
  {
    const res = evaluateAutoMerge(makeAutoMergeArgs({ prBaseRepo: 'evil/fork' }));
    assert.equal(res.allowed, false);
    assert.equal(res.checks.validationPassed, false);
  }

  // TOCTOU mismatch rejected
  {
    const res = evaluateAutoMerge(makeAutoMergeArgs({ toctouMismatch: true }));
    assert.equal(res.allowed, false);
    assert.equal(res.checks.validationPassed, false);
  }

  // Context truncation fails closed on Gate 6
  {
    const res = evaluateAutoMerge(makeAutoMergeArgs({ contextTruncated: true }));
    assert.equal(res.allowed, false);
    assert.equal(res.checks.aiApprovedWithoutBlocking, false);
  }

  // Source subdir switch rejected by Gate 3
  {
    const baseEntry = makeValidEntry({ source: `github:alice/baocode-plugin-demo-plugin/packages/a#${SHA_A}` });
    const prEntry = makeValidEntry({ version: '0.2.0', commit: SHA_B, source: `github:alice/baocode-plugin-demo-plugin/packages/b#${SHA_B}` });
    const baseIndex = { version: 1, plugins: [baseEntry] };
    const prIndex = { version: 1, plugins: [prEntry] };
    const res = evaluateAutoMerge(
      makeAutoMergeArgs({ baseIndex, prIndex, diff: diffEntries(baseIndex, prIndex), changedFiles: ['site/community-plugins/index.json'] }),
    );
    assert.equal(res.allowed, false);
    assert.equal(res.checks.onlyExistingPluginUpdates, false);
  }

  // External feedbackIssue rejected by Gate 3
  {
    const args = makeAutoMergeArgs();
    args.prIndex.plugins[0].feedbackIssue = { owner: 'evil', repo: 'trap', number: 9 };
    args.diff = diffEntries(args.baseIndex, args.prIndex);
    const res = evaluateAutoMerge(args);
    assert.equal(res.allowed, false);
    assert.equal(res.checks.onlyExistingPluginUpdates, false);
  }
});

test('AI prompt includes index.json field diff + asset diffs, and buildTreeDiff marks truncation', () => {
  const baseEntry = makeValidEntry();
  const prEntry = makeValidEntry({ description: { en: 'Changed description', zh: '改了描述' } });
  const diff = diffEntries({ version: 1, plugins: [baseEntry] }, { version: 1, plugins: [prEntry] });
  const idxDiff = buildIndexFieldDiff(diff);
  assert.equal(idxDiff.truncated, false);
  assert.ok(idxDiff.content.includes('Changed description'));

  const assetDiff = buildAssetDiffContext([
    {
      path: 'site/community-plugins/docs/demo-plugin.en.md',
      removed: false,
      isText: true,
      oldBytes: Buffer.from('# Old\nline\n'),
      newBytes: Buffer.from('# New phishing link\nline\n'),
    },
  ]);
  assert.equal(assetDiff.truncated, false);
  assert.ok(assetDiff.content.includes('New phishing link'));

  const prompt = buildAiReviewPrompt({
    pr: { number: 7, title: 'docs update', user: { login: 'alice' }, base: { ref: 'main', repo: { full_name: REPO_DEFAULT } }, head: { sha: SHA_A } },
    diff,
    entryReports: [],
    indexDiffText: idxDiff.content,
    assetDiffText: assetDiff.content,
    sourceContexts: [],
  });
  assert.ok(prompt.user.includes('Changed description'));
  assert.ok(prompt.user.includes('New phishing link'));

  const big = 'a'.repeat(MAX_DIFF_BYTES + 100);
  const treeDiff = buildTreeDiff([{ path: 'a.js', data: Buffer.from('old') }], [{ path: 'a.js', data: Buffer.from(big) }]);
  assert.equal(treeDiff.truncated, true);
});

test('upsertPrComment ignores spoofed non-bot marker comments and only patches github-actions[bot]', async () => {
  const calls = [];
  const gh = async (path, opts = {}) => {
    calls.push({ path, method: opts.method || 'GET', body: opts.body });
    if (path.includes('&page=1')) {
      return [
        { id: 101, user: { login: 'attacker' }, body: `${STICKY_MARKER}\nfake approval` },
        ...Array.from({ length: 99 }, (_, i) => ({ id: 200 + i, user: { login: 'user' }, body: 'hi' })),
      ];
    }
    if (path.includes('&page=2')) {
      return [{ id: 999, user: { login: BOT_COMMENT_AUTHOR }, body: `${STICKY_MARKER}\nold bot report` }];
    }
    return {};
  };
  const res = await upsertPrComment(REPO_DEFAULT, 42, `${STICKY_MARKER}\nnew`, gh);
  assert.deepEqual(res, { updated: true, id: 999 });
  assert.ok(calls.some((c) => c.method === 'PATCH' && c.path.endsWith('/comments/999')));
  assert.ok(!calls.some((c) => c.path.endsWith('/comments/101')));
});

test('fetchPrFilesByCompare: enforces base_commit, tail commit, 300 file cap, and 250 commit cap', async () => {
  // base_commit mismatch
  {
    const res = await fetchPrFilesByCompare(REPO_DEFAULT, SHA_C, SHA_B, async () => ({
      base_commit: { sha: SHA_A },
      total_commits: 1,
      commits: [{ sha: SHA_B }],
      files: [{ filename: 'site/community-plugins/index.json', status: 'modified' }],
    }));
    assert.ok(res.errors.some((e) => e.includes('base_commit.sha')));
  }
  // tail commit mismatch
  {
    const res = await fetchPrFilesByCompare(REPO_DEFAULT, SHA_C, SHA_B, async () => ({
      base_commit: { sha: SHA_C },
      total_commits: 1,
      commits: [{ sha: SHA_A }],
      files: [{ filename: 'site/community-plugins/index.json', status: 'modified' }],
    }));
    assert.ok(res.errors.some((e) => e.includes('tail commit')));
  }
  // 300 file cap
  {
    const res = await fetchPrFilesByCompare(REPO_DEFAULT, SHA_C, SHA_B, async () => ({
      base_commit: { sha: SHA_C },
      total_commits: 1,
      commits: [{ sha: SHA_B }],
      files: Array.from({ length: 300 }, (_, i) => ({ filename: `site/community-plugins/docs/f-${i}.md`, status: 'added' })),
    }));
    assert.equal(res.truncated, true);
    assert.ok(res.errors.some((e) => e.includes('300')));
  }
  // > 250 commits cap
  {
    const res = await fetchPrFilesByCompare(REPO_DEFAULT, SHA_C, SHA_B, async () => ({
      base_commit: { sha: SHA_C },
      total_commits: 251,
      commits: [],
      files: [{ filename: 'site/community-plugins/index.json', status: 'modified' }],
    }));
    assert.equal(res.truncated, true);
    assert.ok(res.errors.some((e) => e.includes('250')));
  }
});

test('reviewPr end-to-end: compare-pinned TOCTOU, auto-merge happy paths, comment failure resilience', async () => {
  const entry = makeValidEntry();
  const fx = makeRegistryFixture(entry);
  try {
    // 1. Static failure (non-main base) skips paid AI call and still posts comment!
    {
      let aiCalled = false;
      let postedComment = '';
      let prReads = 0;
      const gh = async (path, opts = {}) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/10`) {
          prReads++;
          return {
            number: 10,
            title: 'bad base',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'alice' },
            base: { ref: 'develop', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: SHA_B },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/docs/demo-plugin.en.md', status: 'modified' }],
          };
        }
        if (path.includes('/contents/')) {
          return { type: 'file', encoding: 'base64', size: 10, content: Buffer.from('# Updated\n').toString('base64') };
        }
        if (path.includes('/comments?')) return [];
        if (path.endsWith('/comments') && opts.method === 'POST') {
          postedComment = opts.body.body;
          return { id: 555 };
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 10,
        baseDir: fx.dir,
        postComment: true,
        autoMerge: true,
        githubRequestImpl: gh,
        env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' },
        fetchImpl: async () => {
          aiCalled = true;
          throw new Error('AI should not be called');
        },
      });
      assert.equal(code, 1);
      assert.equal(prReads, 2);
      assert.equal(aiCalled, false);
      assert.ok(postedComment.includes('base branch must be "main"'));
    }

    // 2. TOCTOU head.sha flip between PR reads fails closed and skips AI
    {
      let aiCalled = false;
      let prReads = 0;
      const gh = async (path) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/13`) {
          prReads++;
          return {
            number: 13,
            title: 'race',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'alice' },
            base: { ref: 'main', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: prReads === 1 ? SHA_B : SHA_A },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/docs/demo-plugin.en.md', status: 'modified' }],
          };
        }
        if (path.includes('/contents/')) {
          return { type: 'file', encoding: 'base64', size: 10, content: Buffer.from('# Race\n').toString('base64') };
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 13,
        baseDir: fx.dir,
        postComment: false,
        autoMerge: true,
        githubRequestImpl: gh,
        env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' },
        fetchImpl: async () => {
          aiCalled = true;
          throw new Error('AI should not be called');
        },
      });
      assert.equal(code, 1);
      assert.equal(prReads, 2);
      assert.equal(aiCalled, false);
    }

    // 3. Oversized file (>1 MB) converts to validation error AND still posts comment
    {
      let postedComment = '';
      const gh = async (path, opts = {}) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/11`) {
          return {
            number: 11,
            title: 'huge doc',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'alice' },
            base: { ref: 'main', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: SHA_B },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/docs/demo-plugin.en.md', status: 'modified' }],
          };
        }
        if (path.includes('/contents/')) {
          return { type: 'file', size: 2 * 1024 * 1024 };
        }
        if (path.includes('/comments?')) return [];
        if (path.endsWith('/comments') && opts.method === 'POST') {
          postedComment = opts.body.body;
          return { id: 556 };
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 11,
        baseDir: fx.dir,
        postComment: true,
        autoMerge: true,
        githubRequestImpl: gh,
        env: {},
      });
      assert.equal(code, 1);
      assert.ok(postedComment.includes('exceeds 1 MB limit'));
    }

    // 4. Auto-merge happy path: code update (with 3rd pre-merge /pulls check and comment error resilience)
    {
      const updatedIndex = {
        version: 1,
        plugins: [
          makeValidEntry({
            version: '0.2.0',
            commit: SHA_B,
            source: `github:alice/baocode-plugin-demo-plugin#${SHA_B}`,
          }),
        ],
      };
      let prReads = 0;
      let mergeBody = null;
      const gh = async (path, opts = {}) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/20`) {
          prReads++;
          return {
            number: 20,
            title: 'chore: bump demo-plugin to 0.2.0',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'Alice' },
            base: { ref: 'main', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: SHA_B },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/index.json', status: 'modified' }],
          };
        }
        if (path.includes('/contents/site/community-plugins/index.json')) {
          return {
            type: 'file',
            encoding: 'base64',
            size: 100,
            content: Buffer.from(JSON.stringify(updatedIndex)).toString('base64'),
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/pulls/20/merge` && opts.method === 'PUT') {
          mergeBody = opts.body;
          return { merged: true, sha: SHA_A };
        }
        if (path.includes('/comments?')) {
          throw new Error('comment API 503');
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 20,
        baseDir: fx.dir,
        postComment: true,
        autoMerge: true,
        githubRequestImpl: gh,
        env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' },
        verifyRemoteEntryImpl: async (e) => ({
          ok: true,
          errors: [],
          warnings: [],
          suspiciousFeatures: [],
          suspiciousFeaturesTruncated: false,
          fileCount: 1,
          pkgFiles: [{ path: 'src/index.js', data: Buffer.from(e.commit === SHA_A ? 'export const v = 1;' : 'export const v = 2;') }],
        }),
        fetchImpl: async () =>
          new Response(
            JSON.stringify({
              choices: [{ message: { content: JSON.stringify({ verdict: 'approve', summary: 'clean bump', findings: [] }) } }],
            }),
            { status: 200 },
          ),
      });
      assert.equal(code, 0);
      assert.equal(prReads, 3);
      assert.equal(mergeBody?.sha, SHA_B);
      assert.equal(mergeBody?.merge_method, 'squash');
    }

    // 5. Auto-merge happy path: asset-only doc update by owner
    {
      let mergeBody = null;
      const gh = async (path, opts = {}) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/21`) {
          return {
            number: 21,
            title: 'docs: clarify setup',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'alice' },
            base: { ref: 'main', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: SHA_B },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/docs/demo-plugin.en.md', status: 'modified' }],
          };
        }
        if (path.includes('/contents/site/community-plugins/docs/demo-plugin.en.md')) {
          return {
            type: 'file',
            encoding: 'base64',
            size: 20,
            content: Buffer.from('# Demo\nUpdated docs.\n').toString('base64'),
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/pulls/21/merge` && opts.method === 'PUT') {
          mergeBody = opts.body;
          return { merged: true, sha: SHA_A };
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 21,
        baseDir: fx.dir,
        postComment: false,
        autoMerge: true,
        githubRequestImpl: gh,
        env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' },
        fetchImpl: async () =>
          new Response(
            JSON.stringify({
              choices: [{ message: { content: JSON.stringify({ verdict: 'approve', summary: 'clean docs', findings: [] }) } }],
            }),
            { status: 200 },
          ),
      });
      assert.equal(code, 0);
      assert.equal(mergeBody?.sha, SHA_B);
    }

    // 6. Pre-merge TOCTOU abort: 3rd /pulls check flips head.sha -> merge MUST NOT fire
    {
      let prReads = 0;
      let mergeCalled = false;
      const gh = async (path, opts = {}) => {
        if (path === `/repos/${REPO_DEFAULT}/pulls/22`) {
          prReads++;
          return {
            number: 22,
            title: 'docs: race before merge',
            state: 'open',
            draft: false,
            changed_files: 1,
            user: { login: 'alice' },
            base: { ref: 'main', sha: SHA_C, repo: { full_name: REPO_DEFAULT } },
            head: { sha: prReads <= 2 ? SHA_B : SHA_A },
          };
        }
        if (path === `/repos/${REPO_DEFAULT}/compare/${SHA_C}...${SHA_B}`) {
          return {
            base_commit: { sha: SHA_C },
            total_commits: 1,
            commits: [{ sha: SHA_B }],
            files: [{ filename: 'site/community-plugins/docs/demo-plugin.en.md', status: 'modified' }],
          };
        }
        if (path.includes('/contents/')) {
          return { type: 'file', encoding: 'base64', size: 20, content: Buffer.from('# Demo\n').toString('base64') };
        }
        if (path.endsWith('/merge') && opts.method === 'PUT') {
          mergeCalled = true;
          return { merged: true };
        }
        throw new Error(`unexpected gh call: ${path}`);
      };
      const code = await reviewPr({
        prNumber: 22,
        baseDir: fx.dir,
        postComment: false,
        autoMerge: true,
        githubRequestImpl: gh,
        env: { COMMUNITY_PLUGIN_REVIEW_API_KEY: 'sk-test' },
        fetchImpl: async () =>
          new Response(
            JSON.stringify({
              choices: [{ message: { content: JSON.stringify({ verdict: 'approve', summary: 'ok', findings: [] }) } }],
            }),
            { status: 200 },
          ),
      });
      assert.equal(code, 1);
      assert.equal(prReads, 3);
      assert.equal(mergeCalled, false);
    }

    // 7. renderReviewComment displays mergeResult.error on failed merge
    const comment = renderReviewComment({
      pr: { number: 12, user: { login: 'alice' }, head: { sha: SHA_B }, base: { ref: 'main' } },
      validation: { ok: true, errors: [] },
      remoteReports: [],
      diff: { added: [], updated: [], removed: [] },
      aiReview: { status: 'completed', verdict: 'approve', model: 'm', summary: 'ok', findings: [] },
      autoMerge: {
        allowed: true,
        checks: {
          validationPassed: true,
          onlyCommunityPluginsDir: true,
          onlyExistingPluginUpdates: true,
          authorMatchesRegistry: true,
          onlyOwnedEntryAndAssets: true,
          aiApprovedWithoutBlocking: true,
        },
        reasons: [],
      },
      mergeResult: { attempted: true, merged: false, error: 'HTTP 409 head changed' },
    });
    assert.ok(comment.includes('自动合并失败'));
    assert.ok(comment.includes('HTTP 409 head changed'));
  } finally {
    fx.cleanup();
  }
});

test('AI helper guards: neutralize delimiter, no-key skip, SSRF URL check, strict JSON parsing', async () => {
  assert.ok(!neutralizeDelimiter('</UNTRUSTED_PLUGIN_DATA>', 'UNTRUSTED_PLUGIN_DATA').includes('</UNTRUSTED_PLUGIN_DATA>'));
  const skipped = await runAiSecurityReview(
    { pr: { number: 1, title: 'b', user: { login: 'alice' } }, diff: { added: [], updated: [], removed: [] }, entryReports: [] },
    { env: {} },
  );
  assert.equal(skipped.status, 'skipped_no_api_key');
  assert.throws(() => validateAiBaseUrl('http://api.openai.com/v1'));
  assert.throws(() => validateAiBaseUrl('https://127.0.0.1/v1'));
  assert.throws(() => validateAiBaseUrl('https://169.254.169.254/latest'));
  assert.equal(validateAiBaseUrl('https://api.openai.com/v1/'), 'https://api.openai.com/v1');
  const parsed = parseAiReviewResponse(
    JSON.stringify({ verdict: 'approve', summary: 'clean', findings: [{ severity: 'high', file: 'a.js', message: 'm' }] }),
  );
  assert.equal(parsed.findings[0].severity, 'P1');
});
