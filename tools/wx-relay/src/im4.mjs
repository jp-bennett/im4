// The im4 JavaScript build of this repository (bash tool/build_js.sh).
import { createRequire } from 'node:module';
import { existsSync } from 'node:fs';

const path = new URL('../../../build/im4.js', import.meta.url);
if (!existsSync(path)) {
  throw new Error('build/im4.js is missing: run "bash tool/build_js.sh" in the repository root first');
}
export const Im4 = createRequire(import.meta.url)(path.pathname);
