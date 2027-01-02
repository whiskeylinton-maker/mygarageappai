// Fetches the saved-records step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-legal.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '243650b3099a19824bbfae645ebde63d83c087c7';
const PINS = {
 "scripts/rec-lib.js": "35d6a09115f831e76fb2388c9bf7a74b44adbc0d296c159199d420ee2712def5",
 "scripts/rec-client.js": "3be01f864ab735bbb1ffcf17a1af3f123fcc5042e5e9d861a91ad95599c05e80",
 "scripts/records.mjs": "7ab6cec6098d7e56997422c928678cf1d1d5c3bcb3102bc128440c270eda183b"
};
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-rec: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-rec: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-rec: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-rec ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
