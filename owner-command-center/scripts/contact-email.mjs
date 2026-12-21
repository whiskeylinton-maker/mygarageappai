// scripts/contact-email.mjs -- runs LAST in the build chain. Text-only: points every contact email on the built pages at
// the owner's working inbox and removes the old "mygarageappai" brand name from the built pages. No API, billing,
// database, permission or redirect code is touched (the mygarageappai.com -> drivemetrik.com domain redirect lives in
// Vercel domain settings and keeps old printed QR codes working). If the page is not what this step expects, the build
// aborts and nothing is deployed.
import fs from 'node:fs';
import path from 'node:path';
const fail = (m) => { throw new Error('contact-email: ' + m); };
const INBOX = 'drivemetrik@gmail.com';
const OLD_EMAILS = ['support@drivemetrik.com', 'support@mygarageappai.com'];
const OLD_BRAND = /mygarageapp(?:ai)?(?:\.com)?/gi;

const files = fs.readdirSync('public').filter((f) => f.endsWith('.html')).map((f) => path.join('public', f));
if (!files.includes(path.join('public', 'index.html'))) fail('no public/index.html');

let emails = 0, brand = 0;
for (const f of files) {
  const before = fs.readFileSync(f, 'utf8');
  let after = before;
  for (const e of OLD_EMAILS) { const n = after.split(e).length - 1; emails += n; after = after.split(e).join(INBOX); }
  after = after.replace(OLD_BRAND, () => { brand++; return 'the old brand'; });
  // tests for this file
  if (/mygarageapp/i.test(after)) fail(f + ': old brand still present');
  for (const e of OLD_EMAILS) if (after.includes(e)) fail(f + ': ' + e + ' still present');
  if (after.length < before.length * 0.99) fail(f + ': page shrank unexpectedly');
  if (after !== before) fs.writeFileSync(f, after);
}
const index = fs.readFileSync('public/index.html', 'utf8');
if (emails < 4) fail('expected at least 4 contact emails to update, found ' + emails);
if (!index.includes("window.location.href='mailto:" + INBOX + "'")) fail('Contact Sales does not point at ' + INBOX);
if (!index.includes('href="mailto:' + INBOX + '"')) fail('Support link does not point at ' + INBOX);
console.log('contact-email ok: ' + emails + ' contact emails -> ' + INBOX + ', ' + brand + ' old-brand mentions removed, across ' + files.length + ' page(s)');
