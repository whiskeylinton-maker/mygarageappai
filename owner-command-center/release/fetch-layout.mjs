// Fetches the full-screen layout step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-cc.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '1f2e967a757b65129ae04f4ced17994dc2627df7';
const PINS = {
 "scripts/layout.mjs": "de17c64dfc11302a7a3b790fc8109a1759789c8cc8fc2b301f17c781b6a3928d",
 "scripts/layout-ui.html": "dd572d5dfa1fe00a525c85b878242780891bf7cb8a8eb6c6b4f402f464b7e9de"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-layout: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-layout: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-layout: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-layout ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
