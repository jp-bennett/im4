// Checks the C++ decoder against the corpus from tool/cpp_corpus.dart:
//
//   node cpp/tools/conformance.mjs <im4dump> <corpus dir> [documents|raster|text ...] [--show N]
//
// A case passes when the C++ result equals Dart's: the same decoded value, or
// a failure of the same kind (invalid or unsupported; messages may differ).
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { isDeepStrictEqual } from 'node:util';

const [dump, dir, ...rest] = process.argv.slice(2);
const showAt = rest.indexOf('--show');
const show = showAt >= 0 ? Number(rest[showAt + 1]) : 5;
const wanted = rest.filter((a, i) => !a.startsWith('--') && rest[i - 1] !== '--show');
const suites = { documents: 'doc', raster: 'raster', text: 'txt' };
let failedAny = false;

for (const [suite, mode] of Object.entries(suites)) {
  if (wanted.length && !wanted.includes(suite)) continue;
  const cases = readFileSync(`${dir}/${suite}.jsonl`, 'utf8').trim().split('\n').map((l) => JSON.parse(l));
  const input = cases.map((c) => (mode === 'doc' ? c.hex : mode === 'raster' ? `${c.profile} ${c.hex}` : `${c.bitLength} ${c.hex}`)).join('\n') + '\n';
  const run = spawnSync(dump, [mode], { input, maxBuffer: 1 << 30, encoding: 'utf8' });
  if (run.status !== 0) {
    console.log(`${suite}: im4dump exited with ${run.status ?? run.signal}\n${run.stderr}`);
    failedAny = true;
    continue;
  }
  const outputs = run.stdout.trim().split('\n');
  const failures = [];
  const byAlgorithm = {};
  cases.forEach((c, i) => {
    let got;
    try { got = JSON.parse(outputs[i]); } catch { got = { unparsable: outputs[i] }; }
    const want = c.expected;
    const pass = want.ok ? got.ok === true && isDeepStrictEqual(strip(got), strip(want)) : got.ok === false && got.kind === want.kind;
    if (c.algorithm) {
      const a = (byAlgorithm[c.algorithm] ??= [0, 0]);
      a[pass ? 0 : 1]++;
    }
    if (!pass) failures.push({ name: c.name, want, got });
  });
  const passed = cases.length - failures.length;
  console.log(`${suite}: ${passed}/${cases.length} pass`);
  if (suite === 'raster') {
    const bad = Object.entries(byAlgorithm).filter(([, [, f]]) => f).map(([a, [p, f]]) => `${a} ${p}/${p + f}`);
    if (bad.length) console.log(`  failing algorithms: ${bad.join(', ')}`);
  }
  for (const f of failures.slice(0, show)) {
    console.log(`  FAIL ${f.name}\n    want ${brief(f.want)}\n    got  ${brief(f.got)}`);
  }
  if (failures.length) failedAny = true;
}
process.exit(failedAny ? 1 : 0);

function strip(r) {
  const { ok, message, ...rest } = r;
  return rest;
}
function brief(v) {
  const s = JSON.stringify(v);
  return s.length > 300 ? s.slice(0, 300) + '…' : s;
}
