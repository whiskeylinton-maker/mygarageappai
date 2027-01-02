// Fetches the Pricing & Services step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '243650b3099a19824bbfae645ebde63d83c087c7';
const PINS = {
 "scripts/pr-lib.js": "0173c7faac03a4ea6627f98def737b8e1dcc9eca94f3fb8752fea5c168bad0b2",
 "scripts/pr-client.js": "1b527ffa57cbe7d65c8490de61307c8417e56dca703854d8e1210f3c949820d3",
 "scripts/pricing.mjs": "edaf2e6caea57b64bd4959971a13978ef503efff0f212b258e36b37708060204"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-pr: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-pr: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-pr: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-pr ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
