// The caller side of the package `slim-engines`, for tests/pack-engines-sim.sh: runs under Node's type
// stripping in a project where the archive is installed, with the repository mounted at /repo.
//   check.mts compress               one line per fixture: same result as /repo's index.cjs, same text twice,
//                                    and the sha256 of the text
//   check.mts entries                every entry answers
//   check.mts png <file>             writes a 2400×1600 PNG
//   check.mts media <file> <first>   normalize() with <first> as the allowed output
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { crc32, deflateSync } from 'node:zlib';
import { compress, jsonBlobs, peek, sniff, spans, ENGINES, REGISTRY, VERSION, type EngineId, type Result } from 'slim-engines';
import { kindOf, plan, target, LONG_EDGE, type Facts } from 'slim-engines/media';
import { narrow } from 'slim-engines/jq';
import { MIN, spans as spansEntry } from 'slim-engines/spans';
import { backend, normalize, probe, NO_BACKEND } from 'slim-engines/media-backend';

const [mode, file = '', first = ''] = process.argv.slice(2);

function compressAll(): void {
  const repo = createRequire(import.meta.url)('/repo/plugins/slim/scripts/engines/index.cjs') as { compress: typeof compress };
  const fixture = (name: string): string => readFileSync(`/repo/tests/fixtures/${name}`, 'utf8');
  const sha = (s: string): string => createHash('sha256').update(s).digest('hex');
  const hash = (r: Result): string => sha(JSON.stringify({ ...r, stats: { ...r.stats, ms: 0 } }));
  const jira = fixture('jira-issue-ELC-104.json');
  const adf: object = JSON.parse(jira).fields.customfield_10040;
  for (const [name, data] of [['jira', jira], ['adf', adf], ['log', fixture('app.log')], ['gradients', fixture('slim-engines-package/gradients.json')]] as const) {
    const a = compress({ data }, { maxMs: 0 });
    const b = compress({ data }, { maxMs: 0 });
    const r = repo.compress({ data }, { maxMs: 0 });
    console.log(`${name} engine=${a.engine} decision=${a.decision} bytes=${a.stats.bytesIn}->${a.stats.bytesOut} text=${sha(a.text)} package=${hash(a)} repo=${hash(r)} same-hash=${hash(a) === hash(r)} same-text-twice=${a.text === b.text}`);
  }
}

function entries(): void {
  const ids: EngineId[] = ENGINES;
  const facts: Facts = { kind: 'image', format: 'png', name: 'x', ext: 'png', width: 3000, height: 2000 };
  const p = plan(facts);
  const steps = 'refused' in p || p.kind !== 'image' ? 0 : p.steps.length;
  const n = narrow('{"a":{"b":1}}', '.a.b');
  console.log(`main v${VERSION} engines=${ids.length} json-ext=${REGISTRY.json.ext} sniff=${sniff({ data: '{"a":1}' }).engine} peek=${peek('[1]').hint} blobs=${jsonBlobs('x').blobs.length}`);
  console.log(`media kind=${kindOf(Buffer.from('GIF89a'))?.format} target=${target(facts)} long-edge=${LONG_EDGE} steps=${steps}`);
  console.log(`jq ${n.decision === 'narrowed' ? n.text : n.decision}`);
  console.log(`spans same=${spans === spansEntry} min=${MIN}`);
  console.log(`media-backend ${backend(process.env)?.name}`);
}

function writePng(out: string): void {
  const [w, h] = [2400, 1600];
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const o = y * (w * 3 + 1) + 1 + x * 3;
    raw[o] = x; raw[o + 1] = y; raw[o + 2] = x ^ y;
  }
  const chunk = (type: string, data: Buffer): Buffer => {
    const body = Buffer.concat([Buffer.from(type), data]);
    const [len, crc] = [Buffer.alloc(4), Buffer.alloc(4)];
    len.writeUInt32BE(data.length);
    crc.writeUInt32BE(crc32(body));
    return Buffer.concat([len, body, crc]);
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head[8] = 8; head[9] = 2;
  writeFileSync(out, Buffer.concat([Buffer.from('\x89PNG\r\n\x1a\n', 'latin1'), chunk('IHDR', head), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]));
}

function media(): void {
  const r = normalize(file, { allowedOut: first });
  if (r.decision === 'refused') {
    console.log(`refused reason=${r.reason} figure="${r.figure}" install-message=${r.figure === NO_BACKEND} written=${existsSync(first)}`);
    return;
  }
  const out = r.outputs[0].path;
  const d = probe({ name: 'js' }, out, process.env);
  const jpeg = readFileSync(out).subarray(0, 2).toString('hex') === 'ffd8';
  console.log(`${r.decision} kind=${r.kind} format=${r.format} backend=${r.backend} outputs=${r.outputs.length} jpeg=${jpeg} size=${d?.width}x${d?.height} fits=${!!d && Math.max(d.width, d.height) <= LONG_EDGE} bytes=${r.bytesIn}->${r.bytesOut} figure="${r.figure}"`);
}

if (mode === 'compress') compressAll();
else if (mode === 'entries') entries();
else if (mode === 'png') writePng(file);
else if (mode === 'media') media();
else throw new Error('usage: check.mts compress | entries | png <file> | media <file> <first>');
