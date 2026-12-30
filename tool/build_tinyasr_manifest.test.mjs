import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, mkdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, it } from 'node:test';
import { gzipSync } from 'node:zlib';

import {
  assertHttpsUrl,
  assertSafeCommit,
  assertSafeFilename,
  assertSafeVersion,
  buildTinyasrManifest,
  parseUpstreamIndexHtml,
} from './build_tinyasr_manifest.mjs';

const VALID_COMMIT = '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0';
const FIXED_TIME = '2026-12-29T12:00:00.000Z';

const SAMPLE_INDEX_HTML = `<!doctype html>
<script>
const MODELS = [
  { file: "en-ru-uk.tzf", name: "English, Russian, Ukrainian", langs: ["en", "ru", "uk"], mb: 33.4 },
  // Chinese model comment
  { file: "zh.tzf", name: "Chinese (Simplified, Traditional)", langs: ["zh-Hans", "zh-Hant"], mb: 37.2 },
  { file: "ar.tzf", name: "Arabic", langs: ["ar"], mb: 31.3 },
];
const MODEL_OF = { en: 0, ru: 0, uk: 0,
  zh: MODELS.findIndex(m => m.file === "zh.tzf") };
const CODES = { nn: "no-Nynorsk", kmr: "ku-Kurmanji" };
const LID_AT = [[1, 0.85], [2, 0.75]];
const LID_MOVE = 0.4;
</script>`;

function sha256(buf) {
  return createHash('sha256').update(buf).digest('hex');
}

const tempDirs = [];
function makeFixture({
  indexHtml = SAMPLE_INDEX_HTML,
  files = {
    'tinylid.bin.gz': 'fake-tinylid',
    'silero_vad.onnx.gz': 'fake-vad',
    'tinypar.tpar.gz': 'fake-tinypar',
    'en-ru-uk.tzf.gz': 'fake-en-ru-uk',
    'zh.tzf.gz': 'fake-zh',
    'ar.tzf.gz': 'fake-ar',
    'en-fa.tzf.gz': 'fake-legacy-en-fa',
  },
  licenses = true,
} = {}) {
  const root = mkdtempSync(join(tmpdir(), 'tinyasr-manifest-test-'));
  tempDirs.push(root);
  const modelsDir = join(root, 'models');
  const webDir = join(root, 'web');
  mkdirSync(modelsDir, { recursive: true });
  mkdirSync(webDir, { recursive: true });
  writeFileSync(join(webDir, 'index.html'), indexHtml, 'utf8');
  if (licenses) {
    writeFileSync(join(root, 'LICENSE'), 'GPL-3.0-or-later fixture\n', 'utf8');
    writeFileSync(join(root, 'LICENSE-EXCEPTION.md'), 'GPL-3 section 7 exception fixture\n', 'utf8');
  }
  const rawPayloads = {};
  const gzPayloads = {};
  for (const [name, content] of Object.entries(files)) {
    const raw = Buffer.from(content, 'utf8');
    const gz = gzipSync(raw);
    rawPayloads[name] = raw;
    gzPayloads[name] = gz;
    writeFileSync(join(modelsDir, name), gz);
  }
  return { root, modelsDir, rawPayloads, gzPayloads };
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop(), { recursive: true, force: true });
  }
});

describe('safety validators', () => {
  it('rejects path traversal and unsafe filenames', () => {
    for (const bad of [
      '',
      '../evil.tzf.gz',
      'a/b.tzf.gz',
      'a\\b.tzf.gz',
      '..',
      '.hidden.gz',
      'foo\0bar.gz',
      '/etc/passwd',
      'foo..bar.gz',
    ]) {
      assert.throws(() => assertSafeFilename(bad), /Invalid/);
    }
    assert.equal(assertSafeFilename('en-ru-uk.tzf.gz'), 'en-ru-uk.tzf.gz');
    assert.equal(assertSafeFilename('silero_vad.onnx.gz'), 'silero_vad.onnx.gz');
  });

  it('rejects unsafe versions, commits, and non-https URLs', () => {
    assert.throws(() => assertSafeVersion('../v1'));
    assert.throws(() => assertSafeVersion('v1/../../x'));
    assert.throws(() => assertSafeVersion(''));
    assert.equal(assertSafeVersion('8bdecc4d2bdd'), '8bdecc4d2bdd');

    assert.throws(() => assertSafeCommit('8bdecc4d2bdd'));
    assert.throws(() => assertSafeCommit('8BDECC4D2BDD3EB53F3C7961372F8B102EA86DD0'));
    assert.equal(assertSafeCommit(VALID_COMMIT), VALID_COMMIT);

    assert.throws(() => assertHttpsUrl('http://dl.baocode.dev/models/tinyasr'));
    assert.throws(() => assertHttpsUrl('https://dl.baocode.dev/models/tinyasr?x=1'));
    assert.throws(() => assertHttpsUrl('https://user:pass@dl.baocode.dev/models/tinyasr'));
    assert.equal(
      assertHttpsUrl('https://dl.baocode.dev/models/tinyasr/', { trailingSlash: false }),
      'https://dl.baocode.dev/models/tinyasr',
    );
  });
});

describe('parseUpstreamIndexHtml', () => {
  it('parses MODELS, MODEL_OF, CODES, LID_AT, and LID_MOVE without eval', () => {
    const parsed = parseUpstreamIndexHtml(SAMPLE_INDEX_HTML);
    assert.equal(parsed.models.length, 3);
    assert.deepEqual(parsed.models[0], {
      file: 'en-ru-uk.tzf.gz',
      unpackedFile: 'en-ru-uk.tzf',
      name: 'English, Russian, Ukrainian',
      langs: ['en', 'ru', 'uk'],
    });
    assert.equal(Object.getPrototypeOf(parsed.languageMap), null);
    assert.deepEqual(
      { ...parsed.languageMap },
      {
        en: 'en-ru-uk.tzf.gz',
        ru: 'en-ru-uk.tzf.gz',
        uk: 'en-ru-uk.tzf.gz',
        zh: 'zh.tzf.gz',
      },
    );
    assert.equal(Object.getPrototypeOf(parsed.codeAliases), null);
    assert.deepEqual(
      { ...parsed.codeAliases },
      {
        nn: 'no-Nynorsk',
        kmr: 'ku-Kurmanji',
      },
    );
    assert.deepEqual(parsed.lidThresholds, [
      [1, 0.85],
      [2, 0.75],
    ]);
    assert.equal(parsed.lidMove, 0.4);
  });

  it('rejects path traversal inside MODELS[].file', () => {
    const malicious = SAMPLE_INDEX_HTML.replace('"en-ru-uk.tzf"', '"../escape.tzf"');
    assert.throws(() => parseUpstreamIndexHtml(malicious), /Invalid MODELS\[\]\.file/);
  });

  it('rejects unexpected syntax inside MODEL_OF', () => {
    const bad = SAMPLE_INDEX_HTML.replace('en: 0,', 'en: process.exit(1),');
    assert.throws(() => parseUpstreamIndexHtml(bad), /Unparsed content/);
  });
});

describe('buildTinyasrManifest', () => {
  it('generates manifest.json and latest.json with exact sha256 and sizes', async () => {
    const { root, rawPayloads, gzPayloads } = makeFixture();
    const res = await buildTinyasrManifest({
      upstreamDir: root,
      commit: VALID_COMMIT,
      publishedAt: FIXED_TIME,
    });

    assert.equal(res.version, '8bdecc4d2bdd');
    assert.equal(res.manifest.schemaVersion, 1);
    assert.equal(res.manifest.upstreamCommit, VALID_COMMIT);
    assert.equal('publishedAt' in res.manifest, false);
    assert.equal(res.manifest.baseUrl, 'https://dl.baocode.dev/models/tinyasr/8bdecc4d2bdd/');

    // Core files
    assert.deepEqual(res.manifest.core.tinylid, {
      file: 'tinylid.bin.gz',
      unpackedFile: 'tinylid.bin',
      size: gzPayloads['tinylid.bin.gz'].length,
      unpackedSize: rawPayloads['tinylid.bin.gz'].length,
      sha256: sha256(gzPayloads['tinylid.bin.gz']),
    });
    assert.equal(res.manifest.core.vad.file, 'silero_vad.onnx.gz');
    assert.equal(res.manifest.core.paragraph.file, 'tinypar.tpar.gz');

    // Models & languageMap
    assert.equal(res.manifest.models.length, 3);
    assert.equal(res.manifest.models[1].file, 'zh.tzf.gz');
    assert.equal(res.manifest.models[1].sha256, sha256(gzPayloads['zh.tzf.gz']));
    assert.equal(res.manifest.languageMap.zh, 'zh.tzf.gz');
    assert.equal(res.manifest.languageMap.en, 'en-ru-uk.tzf.gz');

    // Extra legacy file present in models/ is still cataloged with checksum
    assert.equal(res.manifest.extraFiles.length, 1);
    assert.equal(res.manifest.extraFiles[0].file, 'en-fa.tzf.gz');
    assert.equal(res.manifest.extraFiles[0].sha256, sha256(gzPayloads['en-fa.tzf.gz']));

    // License provenance
    assert.equal(res.manifest.license.spdx, 'GPL-3.0-or-later');
    assert.deepEqual(
      res.manifest.license.files.map((f) => f.file),
      ['LICENSE', 'LICENSE-EXCEPTION.md', 'SOURCE.txt'],
    );
    assert.equal(
      res.manifest.license.files[2].sha256,
      sha256(Buffer.from(res.sourceNotice, 'utf8')),
    );

    // latest.json contract
    assert.deepEqual(res.latest, {
      schemaVersion: 1,
      version: '8bdecc4d2bdd',
      manifestUrl: 'https://dl.baocode.dev/models/tinyasr/8bdecc4d2bdd/manifest.json',
      manifestSha256: sha256(Buffer.from(res.manifestJson, 'utf8')),
      upstreamRepo: 'https://github.com/dkaraush/tinyasr',
      upstreamCommit: VALID_COMMIT,
      publishedAt: FIXED_TIME,
    });
  });

  it('produces byte-identical immutable manifest.json and SOURCE.txt across different publishedAt times', async () => {
    const { root } = makeFixture();
    const first = await buildTinyasrManifest({
      upstreamDir: root,
      commit: VALID_COMMIT,
      publishedAt: '2026-12-29T00:00:00.000Z',
    });
    const second = await buildTinyasrManifest({
      upstreamDir: root,
      commit: VALID_COMMIT,
      publishedAt: '2027-01-15T18:30:45.000Z',
    });

    assert.equal(first.manifestJson, second.manifestJson);
    assert.equal(first.sourceNotice, second.sourceNotice);
    assert.equal(first.latest.manifestSha256, second.latest.manifestSha256);
    assert.equal('publishedAt' in first.manifest, false);
    assert.equal(first.sourceNotice.includes('Published at:'), false);
    assert.notEqual(first.latest.publishedAt, second.latest.publishedAt);
    assert.equal(first.latest.publishedAt, '2026-12-29T00:00:00.000Z');
    assert.equal(second.latest.publishedAt, '2027-01-15T18:30:45.000Z');
  });

  it('fails fast when a required core or default model file is missing', async () => {
    const missingCore = makeFixture({
      files: {
        'silero_vad.onnx.gz': 'fake-vad',
        'tinypar.tpar.gz': 'fake-tinypar',
        'en-ru-uk.tzf.gz': 'fake-en-ru-uk',
        'zh.tzf.gz': 'fake-zh',
        'ar.tzf.gz': 'fake-ar',
      },
    });
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: missingCore.root, commit: VALID_COMMIT }),
      /Missing required core file "tinylid\.bin\.gz"/,
    );

    const missingZh = makeFixture({
      indexHtml: SAMPLE_INDEX_HTML.replace(
        /\s*\{\s*file:\s*"zh\.tzf"[\s\S]*?\},/,
        '',
      ).replace(/\s*zh:[\s\S]*?\};/, ' };'),
      files: {
        'tinylid.bin.gz': 'fake-tinylid',
        'silero_vad.onnx.gz': 'fake-vad',
        'tinypar.tpar.gz': 'fake-tinypar',
        'en-ru-uk.tzf.gz': 'fake-en-ru-uk',
        'ar.tzf.gz': 'fake-ar',
      },
    });
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: missingZh.root, commit: VALID_COMMIT }),
      /Missing required model file "zh\.tzf\.gz"/,
    );

    const zhNotInModels = makeFixture({
      indexHtml: SAMPLE_INDEX_HTML.replace(
        /\s*\{\s*file:\s*"zh\.tzf"[\s\S]*?\},/,
        '',
      ).replace(/\s*zh:[\s\S]*?\};/, ' };'),
    });
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: zhNotInModels.root, commit: VALID_COMMIT }),
      /Required model file "zh\.tzf\.gz" is missing from web\/index\.html MODELS/,
    );
  });

  it('fails fast on missing license files, invalid gzip, or symlinks', async () => {
    const noLic = makeFixture({ licenses: false });
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: noLic.root, commit: VALID_COMMIT }),
      /Missing required file .*LICENSE/,
    );

    const badGz = makeFixture();
    writeFileSync(join(badGz.modelsDir, 'tinylid.bin.gz'), 'not-a-valid-gzip');
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: badGz.root, commit: VALID_COMMIT }),
      /Invalid gzip stream/,
    );

    const withLink = makeFixture();
    const outside = join(withLink.root, 'outside.gz');
    writeFileSync(outside, gzipSync(Buffer.from('outside')));
    symlinkSync(outside, join(withLink.modelsDir, 'evil.tzf.gz'));
    await assert.rejects(
      () => buildTinyasrManifest({ upstreamDir: withLink.root, commit: VALID_COMMIT }),
      /Expected regular file/,
    );
  });
});
