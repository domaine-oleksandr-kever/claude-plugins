// Every entry of `slim-engines` through import = require(), checked by tsc in tests/pack-engines-sim.sh
// and never run. TypeScript 5 with `module: commonjs` finds the types without the manifest's `exports`.
import engines = require('slim-engines');
import media = require('slim-engines/media');
import jq = require('slim-engines/jq');
import spans = require('slim-engines/spans');
import backend = require('slim-engines/media-backend');

const text: string = engines.compress({ data: '[]' }).text;
const kind: media.MediaKind | null = media.kindOf(Buffer.alloc(64));
const narrowed: jq.Narrowed = jq.narrow('{}', '.');
const found: spans.Span[] = spans.spans('');
const outputs: { path: string }[] = backend.normalize('/x', { allowedOut: '/y' }).outputs;
console.log(text, kind, narrowed, found, outputs);
