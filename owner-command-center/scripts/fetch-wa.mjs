// Fetches the website traffic step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '0e0ba852f5e8b6580cd13ccf54a6049a268da91b';
const PINS = {
 "scripts/web-analytics.mjs": "4ace9779229dd6cbd3b8797c7c7f17b7a95251d9c814b1ffcfe068f2cdc56f9f",
 "scripts/wa-lib.js": "fcff2b37cd7b07be7285e660776550e488a0a2788df7d5eaca42a7774d02019b",
 "scripts/wa-client.html": "302b529f6a841edb44b9a85155aab1d0018dbd37e6ba0a83dc93f76c6501e0ca",
 "scripts/wa-ui.html": "f76706e598c3ca835ca2cc6c33fc6dc6f8c0f997362887c581516a04d9b4f60a",
 "scripts/wa-tests.mjs": "28ca647cf572c372960f1f82678a4381ae7c4db660af298f8b9735f5e67ad133"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-wa: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-wa: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-wa: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-wa ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
