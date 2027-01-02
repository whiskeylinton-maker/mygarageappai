// Fetches the vehicle intelligence and Quick Sell steps from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '8b689f5ae74398de76895235386f784e307d71bd';
const PINS = {
 "scripts/vi-lib.js": "15e266204c5480e5f61b1e5ad2e6afefea7f334cf159ff5ee1872c06903900fb",
 "scripts/vi-client.js": "614f027eb9256ac6bcf6cf920d579537e855c46adea4586649455b46d5476e32",
 "scripts/vehicle-intel.mjs": "28a1732d3132fee59ccd062d3950251b85428f6590b8bf827bef8a81cfdd5013",
 "scripts/qs-lib.js": "04019e305d279d2c611d969be38c2251e3cfb53edafb688ab61bcaaddfe3cce4",
 "scripts/qs-client.js": "5268392d9511e0b2643eecc49ddfd0f378886447f147c0751ee76e69c87749e8",
 "scripts/quick-sell.mjs": "6f50c8c4d038b8a26b463a3c4512634b56eece5f076a8ec1565e1637c034c148"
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
