// Build build-patches/timings.json (compact ED_SYNC_ALL map embedded into
// the app by patch-html.mjs) from raw forced-alignment word timings.
//
// Usage:
//   node build-patches/make-timings.mjs <raw.json> [build-patches/timings.json]
//
// Raw input, either shape:
//   {"entries":[{"voice":"female","text":"...","words":[[start,end],...]}, ...]}
//   {"female\n<text>":[[start,end],...], ...}
// Canonical entry: one per TTS chunk, `text` = the exact chunk text sent
// to the tts function (edTtsChunks output: sentence chunks, <=170 chars).
// Whole-line entries (<=200 chars, measured on a whole-line recording like
// the pilot) are also honored by the curriculum/extended line player,
// which then requests that line whole; core dialogue say() and long
// reading passages always play chunked, so they need chunk entries.
// `voice`
// the exact voice parameter ('female','male','child-female',...; core
// dialogue say() always requests 'female'), and `words` one [start,end]
// pair in seconds per whitespace-separated word of `text`, measured on the
// stored audio for that voice+text (rate 0.9 generation).
//
// Output: {"v":1,"map":{"<key>":"<encoded>", ...}}
//   key     = FNV-1a 32-bit hash (8 hex chars) of voice + "\n" + normalized
//             text (whitespace collapsed, trimmed), over UTF-16 code units.
//   encoded = base36 centisecond deltas joined by ".": first word start,
//             then each following start minus the previous start, then the
//             last word's end minus its start. Highlighting only needs
//             starts (a word stays lit until the next starts), so ends of
//             non-final words are not stored.
import fs from 'node:fs';

export function normText(t) {
  return String(t || '').replace(/\s+/g, ' ').trim();
}
export function syncKey(voice, text) {
  const s = (voice || 'female') + '\n' + normText(text);
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return ('0000000' + h.toString(16)).slice(-8);
}
export function encodeWords(words) {
  const cs = words.map(w => [Math.round(w[0] * 100), Math.round(w[1] * 100)]);
  const parts = [];
  let prev = 0;
  for (const [start] of cs) {
    parts.push(Math.max(0, start - prev).toString(36));
    prev = start;
  }
  parts.push(Math.max(1, cs[cs.length - 1][1] - cs[cs.length - 1][0]).toString(36));
  return parts.join('.');
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const rawPath = process.argv[2];
  const outPath = process.argv[3] || 'build-patches/timings.json';
  if (!rawPath) {
    console.error('usage: node build-patches/make-timings.mjs <raw.json> [timings.json]');
    process.exit(1);
  }
  const raw = JSON.parse(fs.readFileSync(rawPath, 'utf8'));
  let entries = [];
  if (Array.isArray(raw.entries)) entries = raw.entries;
  else {
    for (const [k, words] of Object.entries(raw)) {
      if (k.startsWith('_')) continue;
      const nl = k.indexOf('\n');
      entries.push({ voice: k.slice(0, nl), text: k.slice(nl + 1), words });
    }
  }
  const map = {};
  let skipped = 0, collisions = 0;
  for (const e of entries) {
    const text = normText(e.text);
    const words = e.words || e.timings;
    if (!text || !Array.isArray(words) || !words.length) { skipped++; continue; }
    const expect = text.split(' ').length;
    if (words.length !== expect) {
      console.error(`word count mismatch (${words.length} timings vs ${expect} words): ${e.voice} "${text.slice(0, 60)}"`);
      skipped++;
      continue;
    }
    const key = syncKey(e.voice, text);
    const enc = encodeWords(words);
    if (map[key] && map[key] !== enc) collisions++;
    map[key] = enc;
  }
  const sorted = {};
  for (const k of Object.keys(map).sort()) sorted[k] = map[k];
  fs.writeFileSync(outPath, JSON.stringify({ v: 1, map: sorted }) + '\n', 'utf8');
  console.log(`wrote ${outPath}: ${Object.keys(sorted).length} entries, ${skipped} skipped, ${collisions} hash collisions overwritten`);
  if (collisions) process.exitCode = 2;
}
