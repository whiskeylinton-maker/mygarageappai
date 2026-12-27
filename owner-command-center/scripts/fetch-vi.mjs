// Fetches the vehicle intelligence and Quick Sell steps from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = 'c0749b0703b604ad619427f631f469d5974a4e7d';
const PINS = {
 "scripts/vi-lib.js": "e54f0ea4d823d0b25c854743f5e1e6e5bb68d69637731a870c97eb4bb9c2748c",
 "scripts/vi-client.js": "1855086ce0b5a7cc32f881f96e04ff988ebbaf2a8d2fe984177efe3da50e361d",
 "scripts/vehicle-intel.mjs": "28a1732d3132fee59ccd062d3950251b85428f6590b8bf827bef8a81cfdd5013",
 "scripts/qs-lib.js": "eb22bb5100e55b296b94ba4603d137a51b9694e089c2c7500300bf587aa09417",
 "scripts/qs-client.js": "8348c0ef09e9377d864972b1c49d3279462bc9b5d22a51cad6234b1a97dc7416",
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
