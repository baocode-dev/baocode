#!/usr/bin/env node
// Builds versioned CDN manifests (`manifest.json` + `latest.json`) and license
// provenance (`SOURCE.txt`) for hosted `dkaraush/tinyasr` model artifacts under
// `https://dl.baocode.dev/models/tinyasr/`.
//
// Uses only Node.js built-ins (no npm install, no Flutter/Rust hooks).
//
// Usage:
//   node tool/build_tinyasr_manifest.mjs \
//     --upstream-dir upstream \
//     --out-dir dist \
//     --commit 8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0 \
//     [--version 8bdecc4d2bdd] \
//     [--base-url https://dl.baocode.dev/models/tinyasr] \
//     [--published-at 2026-12-29T12:00:00Z] \
//     [--upstream-repo https://github.com/dkaraush/tinyasr] \
//     [--skip-copy]

import { createHash } from 'node:crypto';
import {
  copyFileSync,
  createReadStream,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import { join, resolve } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { Transform, Writable } from 'node:stream';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { createGunzip } from 'node:zlib';

export const SCHEMA_VERSION = 1;
export const DEFAULT_CDN_ROOT = 'https://dl.baocode.dev/models/tinyasr';
export const DEFAULT_UPSTREAM_REPO = 'https://github.com/dkaraush/tinyasr';

export const CORE_FILES = Object.freeze({
  tinylid: 'tinylid.bin.gz',
  vad: 'silero_vad.onnx.gz',
  paragraph: 'tinypar.tpar.gz',
});

export const REQUIRED_MODEL_FILES = Object.freeze([
  'zh.tzf.gz',
  'en-ru-uk.tzf.gz',
]);

export const LICENSE_FILES = Object.freeze([
  'LICENSE',
  'LICENSE-EXCEPTION.md',
]);

const SAFE_FILENAME_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const SAFE_VERSION_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const COMMIT_RE = /^[0-9a-f]{40}$/;

export function assertSafeFilename(name, label = 'filename') {
  if (typeof name !== 'string' || name.length === 0) {
    throw new Error(`Invalid ${label}: expected non-empty string`);
  }
  if (
    name.includes('/') ||
    name.includes('\\') ||
    name.includes('..') ||
    name.includes('\0') ||
    !SAFE_FILENAME_RE.test(name)
  ) {
    throw new Error(
      `Invalid ${label} "${name}": must be a plain relative filename without path separators or ".."`,
    );
  }
  return name;
}

export function assertSafeVersion(version) {
  if (
    typeof version !== 'string' ||
    version.includes('..') ||
    !SAFE_VERSION_RE.test(version)
  ) {
    throw new Error(
      `Invalid version "${version}": must match ${SAFE_VERSION_RE}`,
    );
  }
  return version;
}

export function assertSafeCommit(commit) {
  if (typeof commit !== 'string' || !COMMIT_RE.test(commit)) {
    throw new Error(
      `Invalid upstream commit "${commit}": expected 40 lowercase hex characters`,
    );
  }
  return commit;
}

export function assertHttpsUrl(rawUrl, { trailingSlash = false, label = 'URL' } = {}) {
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    throw new Error(`Invalid ${label} "${rawUrl}": not a valid URL`);
  }
  if (parsed.protocol !== 'https:') {
    throw new Error(`Invalid ${label} "${rawUrl}": protocol must be https:`);
  }
  if (parsed.username || parsed.password || parsed.search || parsed.hash) {
    throw new Error(
      `Invalid ${label} "${rawUrl}": must not contain credentials, query string, or fragment`,
    );
  }
  const normalized = parsed.toString();
  if (trailingSlash) {
    return normalized.endsWith('/') ? normalized : `${normalized}/`;
  }
  return normalized.endsWith('/') ? normalized.slice(0, -1) : normalized;
}

function assertRegularFile(filePath, label) {
  if (!existsSync(filePath)) {
    throw new Error(`Missing required ${label}: ${filePath}`);
  }
  const stat = lstatSync(filePath);
  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw new Error(`Expected regular file (not symlink/directory) for ${label}: ${filePath}`);
  }
  return stat;
}

export function ensureGzName(name) {
  assertSafeFilename(name, 'model filename');
  return name.endsWith('.gz') ? name : `${name}.gz`;
}

export function stripGzSuffix(name) {
  assertSafeFilename(name, 'model filename');
  if (!name.endsWith('.gz')) {
    throw new Error(`Expected .gz filename, got "${name}"`);
  }
  return name.slice(0, -3);
}

/** Computes compressed byte size, SHA-256 hex digest, and verified gzip unpacked size. */
export async function inspectGzipFile(filePath) {
  const stat = assertRegularFile(filePath, `gzip asset ${filePath}`);
  if (stat.size === 0) {
    throw new Error(`Empty gzip file: ${filePath}`);
  }

  const hash = createHash('sha256');
  let compressedBytes = 0;
  let unpackedBytes = 0;
  const hasher = new Transform({
    transform(chunk, _encoding, callback) {
      compressedBytes += chunk.length;
      hash.update(chunk);
      callback(null, chunk);
    },
  });
  const gunzip = createGunzip();
  const sink = new Writable({
    write(chunk, _encoding, callback) {
      unpackedBytes += chunk.length;
      callback();
    },
  });

  const reader = createReadStream(filePath);
  try {
    await pipeline(reader, hasher, gunzip, sink);
  } catch (err) {
    throw new Error(`Invalid gzip stream in ${filePath}: ${err.message}`);
  }

  if (unpackedBytes === 0) {
    throw new Error(`Gzip file unpacks to 0 bytes: ${filePath}`);
  }

  return {
    size: compressedBytes,
    unpackedSize: unpackedBytes,
    sha256: hash.digest('hex'),
  };
}

export function inspectPlainFile(filePath) {
  const stat = assertRegularFile(filePath, `file ${filePath}`);
  const data = readFileSync(filePath);
  return {
    size: stat.size,
    sha256: createHash('sha256').update(data).digest('hex'),
  };
}

function stripJsLineComments(src) {
  let out = '';
  let inString = false;
  let quote = '';
  for (let i = 0; i < src.length; i += 1) {
    const ch = src[i];
    const next = src[i + 1];
    if (inString) {
      out += ch;
      if (ch === '\\' && next !== undefined) {
        out += next;
        i += 1;
      } else if (ch === quote) {
        inString = false;
      }
      continue;
    }
    if (ch === '"' || ch === "'") {
      inString = true;
      quote = ch;
      out += ch;
      continue;
    }
    if (ch === '/' && next === '/') {
      while (i < src.length && src[i] !== '\n') i += 1;
      out += '\n';
      continue;
    }
    out += ch;
  }
  return out;
}

function parseJsonStringArray(raw, label) {
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    throw new Error(`Failed to parse ${label}: ${err.message}`);
  }
  if (!Array.isArray(parsed) || parsed.some((item) => typeof item !== 'string' || !item)) {
    throw new Error(`Invalid ${label}: expected array of non-empty strings`);
  }
  return parsed;
}

/**
 * Parses `MODELS`, `MODEL_OF`, `CODES`, `LID_AT`, and `LID_MOVE` from upstream
 * `web/index.html` without using eval/Function.
 */
export function parseUpstreamIndexHtml(html) {
  if (typeof html !== 'string' || html.length === 0) {
    throw new Error('Upstream web/index.html is empty');
  }

  const modelsBlock = html.match(/const\s+MODELS\s*=\s*\[([\s\S]*?)\n\s*\];/);
  if (!modelsBlock) {
    throw new Error('Could not find `const MODELS = [...]` in upstream web/index.html');
  }

  const cleanedModels = stripJsLineComments(modelsBlock[1]);
  const modelEntryRe = /\{([^{}]*)\}/g;
  const models = [];
  const fileIndex = new Map();
  let match;
  while ((match = modelEntryRe.exec(cleanedModels)) !== null) {
    const body = match[1];
    const fileMatch = body.match(/\bfile\s*:\s*"([^"]+)"/);
    const nameMatch = body.match(/\bname\s*:\s*"([^"]+)"/);
    const langsMatch = body.match(/\blangs\s*:\s*(\[[^\]]*\])/);
    if (!fileMatch || !nameMatch || !langsMatch) {
      throw new Error(`Malformed MODELS entry in upstream web/index.html: {${body.trim()}}`);
    }
    const rawFile = assertSafeFilename(fileMatch[1], 'MODELS[].file');
    const gzFile = ensureGzName(rawFile);
    if (fileIndex.has(gzFile)) {
      throw new Error(`Duplicate model file "${gzFile}" in upstream MODELS`);
    }
    const langs = parseJsonStringArray(langsMatch[1], `MODELS[${models.length}].langs`);
    fileIndex.set(gzFile, models.length);
    models.push({
      file: gzFile,
      unpackedFile: stripGzSuffix(gzFile),
      name: nameMatch[1],
      langs,
    });
  }
  if (models.length === 0) {
    throw new Error('Parsed zero entries from upstream MODELS');
  }

  const modelOfBlock = html.match(/const\s+MODEL_OF\s*=\s*\{([\s\S]*?)\};/);
  if (!modelOfBlock) {
    throw new Error('Could not find `const MODEL_OF = {...}` in upstream web/index.html');
  }

  const cleanedModelOf = stripJsLineComments(modelOfBlock[1]);
  const languageMap = Object.create(null);
  const entryRe = /(?:"([A-Za-z0-9_-]+)"|([A-Za-z0-9_-]+))\s*:\s*(?:(\d+)|MODELS\.findIndex\(\s*m\s*=>\s*m\.file\s*===\s*"([^"]+)"\s*\))/g;
  let strippedCheck = cleanedModelOf;
  while ((match = entryRe.exec(cleanedModelOf)) !== null) {
    const lang = match[1] ?? match[2];
    let targetFile;
    if (match[3] !== undefined) {
      const idx = Number.parseInt(match[3], 10);
      if (!Number.isInteger(idx) || idx < 0 || idx >= models.length) {
        throw new Error(`MODEL_OF["${lang}"] references out-of-range index ${idx}`);
      }
      targetFile = models[idx].file;
    } else {
      targetFile = ensureGzName(assertSafeFilename(match[4], `MODEL_OF["${lang}"]`));
      if (!fileIndex.has(targetFile)) {
        throw new Error(`MODEL_OF["${lang}"] references unknown model "${targetFile}"`);
      }
    }
    if (Object.hasOwn(languageMap, lang)) {
      throw new Error(`Duplicate language "${lang}" in upstream MODEL_OF`);
    }
    languageMap[lang] = targetFile;
    strippedCheck = strippedCheck.replace(match[0], '');
  }
  const leftover = strippedCheck.replace(/[\s,]+/g, '');
  if (leftover.length > 0) {
    throw new Error(`Unparsed content in upstream MODEL_OF: ${leftover}`);
  }
  if (Object.keys(languageMap).length === 0) {
    throw new Error('Parsed zero entries from upstream MODEL_OF');
  }

  const codesMatch = html.match(/const\s+CODES\s*=\s*\{([^}]*)\};/);
  const codeAliases = Object.create(null);
  if (codesMatch) {
    const pairRe = /(?:"([A-Za-z0-9_-]+)"|([A-Za-z0-9_-]+))\s*:\s*"([^"]+)"/g;
    let codeMatch;
    while ((codeMatch = pairRe.exec(stripJsLineComments(codesMatch[1]))) !== null) {
      codeAliases[codeMatch[1] ?? codeMatch[2]] = codeMatch[3];
    }
  }

  let lidThresholds = [];
  const lidAtMatch = html.match(/const\s+LID_AT\s*=\s*(\[[^\n;]*\]);/);
  if (lidAtMatch) {
    let parsed;
    try {
      parsed = JSON.parse(lidAtMatch[1]);
    } catch (err) {
      throw new Error(`Failed to parse upstream LID_AT: ${err.message}`);
    }
    if (
      !Array.isArray(parsed) ||
      parsed.some(
        (pair) =>
          !Array.isArray(pair) ||
          pair.length !== 2 ||
          typeof pair[0] !== 'number' ||
          typeof pair[1] !== 'number',
      )
    ) {
      throw new Error('Invalid upstream LID_AT: expected array of [seconds, probability] pairs');
    }
    lidThresholds = parsed;
  }

  let lidMove = null;
  const lidMoveMatch = html.match(/const\s+LID_MOVE\s*=\s*([0-9]+(?:\.[0-9]+)?);/);
  if (lidMoveMatch) {
    lidMove = Number(lidMoveMatch[1]);
  }

  return {
    models,
    languageMap,
    codeAliases,
    lidThresholds,
    lidMove,
  };
}

export function formatSourceNotice({ upstreamRepo, upstreamCommit }) {
  const repo = assertHttpsUrl(upstreamRepo, { trailingSlash: false, label: 'upstreamRepo' });
  const commit = assertSafeCommit(upstreamCommit);
  return [
    'tinyasr model artifacts hosted for BaoCode on-device voice input',
    `Upstream repository: ${repo}`,
    `Upstream commit: ${commit}`,
    `Corresponding source: ${repo}/tree/${commit}`,
    '',
    'License: GNU General Public License v3.0 or later (see LICENSE), with the',
    'additional permission under GPLv3 section 7 for digital distribution platforms',
    '(see LICENSE-EXCEPTION.md).',
    '',
    'Third-party notices (per upstream README):',
    '- Silero VAD (silero_vad.onnx): MIT — https://github.com/snakers4/silero-vad',
    '- Primary training corpus (YODAS v3): CC BY 3.0 — https://huggingface.co/datasets/espnet/yodas3',
    '',
  ].join('\n');
}

function validatePublishedAt(raw) {
  const value = raw ?? new Date().toISOString();
  if (Number.isNaN(Date.parse(value))) {
    throw new Error(`Invalid publishedAt timestamp "${value}": expected ISO-8601 date string`);
  }
  return new Date(value).toISOString();
}

/**
 * Validates upstream directory contents, computes SHA-256 + uncompressed sizes,
 * and returns `{ manifest, latest, sourceNotice, filesToCopy }`.
 */
export async function buildTinyasrManifest({
  upstreamDir,
  commit,
  version,
  cdnRoot = DEFAULT_CDN_ROOT,
  upstreamRepo = DEFAULT_UPSTREAM_REPO,
  publishedAt,
  requiredModelFiles = REQUIRED_MODEL_FILES,
}) {
  const resolvedCommit = assertSafeCommit(commit);
  const resolvedVersion = assertSafeVersion(version ?? resolvedCommit.slice(0, 12));
  const resolvedRoot = assertHttpsUrl(cdnRoot, { trailingSlash: false, label: 'cdnRoot' });
  const resolvedRepo = assertHttpsUrl(upstreamRepo, { trailingSlash: false, label: 'upstreamRepo' });
  const resolvedPublishedAt = validatePublishedAt(publishedAt);

  const modelsDir = join(upstreamDir, 'models');
  const indexHtmlPath = join(upstreamDir, 'web', 'index.html');
  if (!existsSync(modelsDir) || !lstatSync(modelsDir).isDirectory()) {
    throw new Error(`Missing models directory: ${modelsDir}`);
  }
  assertRegularFile(indexHtmlPath, 'web/index.html');

  const html = readFileSync(indexHtmlPath, 'utf8');
  const parsed = parseUpstreamIndexHtml(html);

  const coreValues = Object.values(CORE_FILES);
  const diskEntries = readdirSync(modelsDir).sort();
  const gzFilesOnDisk = new Set();
  for (const entry of diskEntries) {
    assertSafeFilename(entry, 'models directory entry');
    if (entry.endsWith('.gz')) {
      assertRegularFile(join(modelsDir, entry), `models/${entry}`);
      gzFilesOnDisk.add(entry);
    }
  }

  for (const [role, file] of Object.entries(CORE_FILES)) {
    assertSafeFilename(file, `core.${role}`);
    if (!gzFilesOnDisk.has(file)) {
      throw new Error(`Missing required core file "${file}" (${role}) in ${modelsDir}`);
    }
  }

  const parsedModelFiles = new Set(parsed.models.map((m) => m.file));
  for (const reqFile of requiredModelFiles) {
    const safe = ensureGzName(reqFile);
    if (!gzFilesOnDisk.has(safe)) {
      throw new Error(`Missing required model file "${safe}" in ${modelsDir}`);
    }
    if (!parsedModelFiles.has(safe)) {
      throw new Error(`Required model file "${safe}" is missing from web/index.html MODELS`);
    }
  }

  for (const model of parsed.models) {
    if (!gzFilesOnDisk.has(model.file)) {
      throw new Error(`Model "${model.file}" listed in web/index.html is missing from ${modelsDir}`);
    }
  }

  for (const [lang, file] of Object.entries(parsed.languageMap)) {
    if (!parsedModelFiles.has(file)) {
      throw new Error(`languageMap["${lang}"] references "${file}" not present in models`);
    }
  }

  const statsCache = new Map();
  async function getGzStats(file) {
    if (!statsCache.has(file)) {
      statsCache.set(file, await inspectGzipFile(join(modelsDir, file)));
    }
    return statsCache.get(file);
  }

  const core = {};
  for (const [role, file] of Object.entries(CORE_FILES)) {
    const meta = await getGzStats(file);
    core[role] = {
      file,
      unpackedFile: stripGzSuffix(file),
      size: meta.size,
      unpackedSize: meta.unpackedSize,
      sha256: meta.sha256,
    };
  }

  const models = [];
  for (const entry of parsed.models) {
    const meta = await getGzStats(entry.file);
    models.push({
      file: entry.file,
      unpackedFile: entry.unpackedFile,
      name: entry.name,
      langs: entry.langs,
      size: meta.size,
      unpackedSize: meta.unpackedSize,
      sha256: meta.sha256,
    });
  }

  const coreSet = new Set(coreValues);
  const extraFiles = [];
  for (const file of diskEntries) {
    if (!file.endsWith('.gz')) continue;
    if (coreSet.has(file) || parsedModelFiles.has(file)) continue;
    const meta = await getGzStats(file);
    extraFiles.push({
      file,
      unpackedFile: stripGzSuffix(file),
      size: meta.size,
      unpackedSize: meta.unpackedSize,
      sha256: meta.sha256,
    });
  }

  const sourceNotice = formatSourceNotice({
    upstreamRepo: resolvedRepo,
    upstreamCommit: resolvedCommit,
  });

  const licenseEntries = [];
  for (const file of LICENSE_FILES) {
    const safe = assertSafeFilename(file, 'license file');
    const meta = inspectPlainFile(join(upstreamDir, safe));
    licenseEntries.push({ file: safe, size: meta.size, sha256: meta.sha256 });
  }
  const sourceNoticeBuf = Buffer.from(sourceNotice, 'utf8');
  licenseEntries.push({
    file: 'SOURCE.txt',
    size: sourceNoticeBuf.length,
    sha256: createHash('sha256').update(sourceNoticeBuf).digest('hex'),
  });

  const baseUrl = `${resolvedRoot}/${resolvedVersion}/`;
  const manifest = {
    schemaVersion: SCHEMA_VERSION,
    version: resolvedVersion,
    upstreamRepo: resolvedRepo,
    upstreamCommit: resolvedCommit,
    baseUrl,
    license: {
      spdx: 'GPL-3.0-or-later',
      sourceUrl: `${resolvedRepo}/tree/${resolvedCommit}`,
      files: licenseEntries,
      thirdParty: [
        {
          component: 'silero_vad.onnx',
          license: 'MIT',
          sourceUrl: 'https://github.com/snakers4/silero-vad',
        },
        {
          component: 'training-corpus',
          license: 'CC-BY-3.0',
          sourceUrl: 'https://huggingface.co/datasets/espnet/yodas3',
        },
      ],
    },
    core,
    models,
    languageMap: parsed.languageMap,
    codeAliases: parsed.codeAliases,
    lid: {
      thresholds: parsed.lidThresholds,
      moveThreshold: parsed.lidMove,
    },
    extraFiles,
  };

  const manifestJson = `${JSON.stringify(manifest, null, 2)}\n`;
  const manifestSha256 = createHash('sha256').update(manifestJson, 'utf8').digest('hex');

  const latest = {
    schemaVersion: SCHEMA_VERSION,
    version: resolvedVersion,
    manifestUrl: `${baseUrl}manifest.json`,
    manifestSha256,
    upstreamRepo: resolvedRepo,
    upstreamCommit: resolvedCommit,
    publishedAt: resolvedPublishedAt,
  };

  const gzFilesToCopy = [...statsCache.keys()].sort();
  return {
    version: resolvedVersion,
    manifest,
    manifestJson,
    latest,
    latestJson: `${JSON.stringify(latest, null, 2)}\n`,
    sourceNotice,
    gzFilesToCopy,
  };
}

async function main() {
  const { values: args } = parseArgs({
    options: {
      'upstream-dir': { type: 'string' },
      'out-dir': { type: 'string' },
      commit: { type: 'string' },
      version: { type: 'string' },
      'base-url': { type: 'string', default: DEFAULT_CDN_ROOT },
      'upstream-repo': { type: 'string', default: DEFAULT_UPSTREAM_REPO },
      'published-at': { type: 'string' },
      'skip-copy': { type: 'boolean', default: false },
    },
  });

  if (!args['upstream-dir'] || !args['out-dir'] || !args.commit) {
    console.error(
      'Usage: node tool/build_tinyasr_manifest.mjs --upstream-dir <dir> --out-dir <dir> --commit <40-hex>',
    );
    process.exit(2);
  }

  const upstreamDir = resolve(args['upstream-dir']);
  const outDir = resolve(args['out-dir']);
  const result = await buildTinyasrManifest({
    upstreamDir,
    commit: args.commit,
    version: args.version,
    cdnRoot: args['base-url'],
    upstreamRepo: args['upstream-repo'],
    publishedAt: args['published-at'],
  });

  const versionDir = join(outDir, result.version);
  mkdirSync(versionDir, { recursive: true });

  if (!args['skip-copy']) {
    for (const gzFile of result.gzFilesToCopy) {
      copyFileSync(join(upstreamDir, 'models', gzFile), join(versionDir, gzFile));
    }
    for (const licFile of LICENSE_FILES) {
      copyFileSync(join(upstreamDir, licFile), join(versionDir, licFile));
    }
  }

  writeFileSync(join(versionDir, 'SOURCE.txt'), result.sourceNotice, 'utf8');
  writeFileSync(join(versionDir, 'manifest.json'), result.manifestJson, 'utf8');
  writeFileSync(join(outDir, 'latest.json'), result.latestJson, 'utf8');

  console.log(
    `Generated tinyasr manifest version=${result.version} commit=${args.commit} ` +
      `core=${Object.keys(result.manifest.core).length} ` +
      `models=${result.manifest.models.length} ` +
      `extra=${result.manifest.extraFiles.length} ` +
      `languages=${Object.keys(result.manifest.languageMap).length}`,
  );
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await main();
}
