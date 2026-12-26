// Fetches the sign-up fixes step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '2a01111055123651c94777274c9a311485e4be48';
const PINS = {
 "scripts/conversion.mjs": "cd6fc92431ffea1462a92262b6a45b6780f87a67fe6caba6667719808df967fb"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-conversion: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-conversion: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-conversion: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-conversion ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
