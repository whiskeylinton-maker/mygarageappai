// Fetches the legal pages + contact form step from GitHub at ONE pinned commit and verifies each file's SHA-256 (same model as fetch-layout.mjs).
import { createHash } from 'node:crypto'; import fs from 'node:fs';
const COMMIT = '436d6eb2f32c72f25c52d456c167295668635145';
const PINS = {
 "scripts/legal-contact.mjs": "908be41d2efe28430042d46b2aa1ac2fcaa67fae054f0b05cb6d5dab34c32771",
 "scripts/legal/_style.css": "84895206a0a291cb135888f8c59cb6510c23e9885bc9b4800ef7540fc26007b6",
 "scripts/legal/terms.body.html": "1a99775c09c4227f385ebc32e891469f6eb9f0bada25ae1e93ac1ff9efbe568c",
 "scripts/legal/privacy.body.html": "802742c7913f80fb0a5b559de6273e5e5c6d7b2cd8fe3c9d4d206b51ef520c5a",
 "scripts/legal/refund.body.html": "53f7b8c3db2edcf180ea3a032598484111d05355d5e89b648b354e8f9cacdc23",
 "scripts/legal/contact.body.html": "72e90e616c4d85284ac9a06589abef3d228416f3a469007414b19bfbb61babad"
};
fs.mkdirSync('scripts/legal', { recursive: true });
for (const [f, sha] of Object.entries(PINS)) {
  const r = await fetch('https://raw.githubusercontent.com/whiskeylinton-maker/mygarageappai/' + COMMIT + '/owner-command-center/' + f);
  if (!r.ok) throw new Error('fetch-legal: could not download ' + f + ' (' + r.status + ')');
  const b = Buffer.from(await r.arrayBuffer());
  if (createHash('sha256').update(b).digest('hex') !== sha) throw new Error('fetch-legal: ' + f + ' does not match the reviewed version');
  if (fs.existsSync(f)) throw new Error('fetch-legal: ' + f + ' already exists');
  fs.writeFileSync(f, b);
}
console.log('fetch-legal ok: ' + Object.keys(PINS).length + ' files verified at ' + COMMIT.slice(0, 7));
