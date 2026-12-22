// Stands in for send.py in tests. FAKE_MODE picks the behaviour of the first
// start: ok, exit-once (answer one request, then exit) or hang-once (never
// answer); later starts always answer. FAKE_STATE counts the starts.
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { createInterface } from 'node:readline';

const state = process.env.FAKE_STATE;
const starts = (existsSync(state) ? Number(readFileSync(state, 'utf8')) : 0) + 1;
writeFileSync(state, String(starts));
const mode = starts === 1 ? process.env.FAKE_MODE : 'ok';
let n = 0;
createInterface({ input: process.stdin }).on('line', (line) => {
  const request = JSON.parse(line);
  n++;
  if (mode === 'hang-once') return;
  if (request.text === 'fail') console.log(JSON.stringify({ error: 'radio said no' }));
  else console.log(JSON.stringify({ id: starts * 100 + n, kind: request.text !== undefined ? 'text' : 'media', args: process.argv.slice(2) }));
  if (mode === 'exit-once') process.exit(3);
});
