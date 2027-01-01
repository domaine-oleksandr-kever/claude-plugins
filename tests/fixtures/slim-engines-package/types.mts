// Type rows of the package `slim-engines`, checked by tsc in tests/pack-engines-sim.sh and never run:
// each @ts-expect-error fails the check when the line under it compiles.
import { compress, type Options } from 'slim-engines';
import { plan, type Facts } from 'slim-engines/media';
import { normalize } from 'slim-engines/media-backend';

// @ts-expect-error unknown engine id
compress({ data: 'x' }, { engine: 'yaml' });
// @ts-expect-error data is required
compress({});
// @ts-expect-error unknown option
const bad: Options = { maxBytes: 1 };
// @ts-expect-error allowedOut is required
normalize('/x', {});

const r = compress({ data: 'x' });
if (r.meta && 'hunks' in r.meta) console.log(r.meta.hunks.length);
if (r.meta && 'format' in r.meta) console.log(r.meta.cut);

const p = plan({} as Facts);
if ('refused' in p) console.log(p.refused);
else if (p.kind === 'video') console.log(p.interval);
else console.log(p.steps.length, p.same);

const m = normalize('/x', { allowedOut: '/y' });
if (m.decision === 'refused') console.log(m.reason);
else console.log(m.outputs[0].path, m.backend, bad);
