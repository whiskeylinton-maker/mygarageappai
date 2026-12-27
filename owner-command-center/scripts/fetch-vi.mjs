// Fetches the vehicle intelligence step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '8e0c92938ab9f44a4f85f758015e73a12c9d567c';
const PINS = {
 "scripts/vi-lib.js": "e54f0ea4d823d0b25c854743f5e1e6e5bb68d69637731a870c97eb4bb9c2748c",
 "scripts/vi-client.js": "1855086ce0b5a7cc32f881f96e04ff988ebbaf2a8d2fe984177efe3da50e361d",
 "scripts/vehicle-intel.mjs": "28a1732d3132fee59ccd062d3950251b85428f6590b8bf827bef8a81cfdd5013"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-vi: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-vi: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-vi: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-vi ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
