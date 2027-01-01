#!/usr/bin/env node
/*
 * pack-engines.cjs — packs plugins/slim/scripts/engines/ as the npm archive `slim-engines`, for a
 * release asset (CONTRACT.md §9). It never publishes, tags or pushes.
 *
 *   node scripts/pack-engines.cjs --out <dir>
 *
 * npm packs the files on disk, so run it from a clean checkout of the release commit. In a container,
 * with no network (docker on Linux creates a missing bind folder as root, so make it first):
 *
 *   mkdir -p "<dir>"
 *   docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/repo:ro" \
 *     -v "<dir>:/out" node:22-slim node /repo/scripts/pack-engines.cjs --out /out
 *
 * stdout, two lines: `archive=<absolute path>` and `integrity=sha512-<base64>`, the value npm writes to
 * a caller's package-lock.json. <dir> is created when it is missing.
 * Exit codes: 0 packed, 1 usage, 2 <dir> cannot be created, npm did not start, npm failed, or the
 * archive of this version is already in <dir> (a packed version is never replaced).
 *
 * Pure Node built-ins only (repo policy): fs, path, crypto, child_process.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const PKG = path.resolve(__dirname, '../plugins/slim/scripts/engines');
const die = (code, msg) => { process.stderr.write(`pack-engines: ${msg}\n`); process.exit(code); };

const [flag, dir, ...rest] = process.argv.slice(2);
if (flag !== '--out' || !dir || rest.length) die(1, 'usage: node scripts/pack-engines.cjs --out <dir>');

const { name, version } = JSON.parse(fs.readFileSync(path.join(PKG, 'package.json'), 'utf8'));
const out = path.resolve(dir);
const archive = path.join(out, `${name}-${version}.tgz`);
if (fs.existsSync(archive)) die(2, `${archive} already exists: a packed version is never replaced`);
try { fs.mkdirSync(out, { recursive: true }); } catch (e) { die(2, `cannot create ${out} (${e.code})`); }

const r = spawnSync('npm', ['pack', PKG, '--pack-destination', out], { encoding: 'utf8' });
if (r.error) die(2, `npm did not start (${r.error.code})`);
if (r.status !== 0) die(2, `npm pack failed: ${r.stderr.trim()}`);
if (!fs.existsSync(archive)) die(2, `npm pack wrote no ${archive}`);
const integrity = crypto.createHash('sha512').update(fs.readFileSync(archive)).digest('base64');
process.stdout.write(`archive=${archive}\nintegrity=sha512-${integrity}\n`);
