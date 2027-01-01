// slim's side of the media backend (engines/media-backend.cjs, re-exported whole): the placeholder the
// hooks module leaves at the first output through the host's Write tool, removed before the backend runs.
'use strict';

const fs = require('fs');
const path = require('path');

// The whole body of that host Write (hooks/mods/view.ts keeps the same text).
const PLACEHOLDER = 'slim media placeholder';

/**
 * Removes the file at `out` when it holds PLACEHOLDER alone (surrounding whitespace ignored), then its
 * folder when that is left empty (a video's `<name>.frames/` the host's Write made). Any other file, a
 * link or a folder at `out` stays. Never throws.
 */
function clearPlaceholder(out) {
  if (typeof out !== 'string') return;
  try {
    const st = fs.lstatSync(out);
    if (!st.isFile() || st.size > 64 || fs.readFileSync(out, 'utf8').trim() !== PLACEHOLDER) return;
    fs.unlinkSync(out);
    fs.rmdirSync(path.dirname(out));
  } catch (_) {}
}

module.exports = { ...require('../engines/media-backend.cjs'), clearPlaceholder, PLACEHOLDER };
