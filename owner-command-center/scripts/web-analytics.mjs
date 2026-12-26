// scripts/web-analytics.mjs -- runs LAST in the build chain. Website traffic analytics: a small collector on the public pages and a
// "Website Traffic" section inside the existing Owner Analytics screen. Additive only: no billing, signup, checkout or shop code changes.
// Every server file it edits must first hash to the reviewed version, every edit must match exactly once and the tests must pass, or the build aborts.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('web-analytics: ' + m); };
const sha1 = (s) => createHash('sha1').update(s).digest('hex');
const swap = (s, find, repl, file) => { const n = s.split(find).length - 1; if (n !== 1) fail(`${file}: expected 1 match, found ${n}: ${find.slice(0, 80)}`); return s.replace(find, () => repl); };
const load = (f, pin) => { const s = fs.readFileSync(f, 'utf8'); if (sha1(s) !== pin) fail(f + ' is not the reviewed version (' + sha1(s) + ')'); return s; };

if (fs.existsSync('api/_lib/web-analytics.js')) fail('already installed');
// 1) routes, inside functions that already exist (the plan allows 12 and all 12 are used)
let wt = load('api/watchtower.js', '1f25bf3baff99d10c9c559493b0814b857753692');
wt = swap(wt, "import { handlePresenceBeat } from './_lib/presence.js';\n", "import { handlePresenceBeat } from './_lib/presence.js';\nimport { handlePulse } from './_lib/web-analytics.js';\n", 'watchtower.js');
wt = swap(wt, "    if (req.query?.view === 'presence') return await handlePresenceBeat(req, res);", "    if (req.query?.view === 'pulse') return await handlePulse(req, res); // public website statistics: write-only, returns no data\n    if (req.query?.view === 'presence') return await handlePresenceBeat(req, res);", 'watchtower.js');
let ow = load('api/_lib/owner.js', 'd1655fa4dfd1c5bd11e8676cc76e8fd8639fc88f');
ow = swap(ow, "from './command-center.js';\n", "from './command-center.js';\nimport { trafficReport } from './web-analytics.js';\n", 'owner.js');
ow = swap(ow, "  if (req.method === 'GET' && req.query?.part === 'presence') {", "  if (req.method === 'GET' && req.query?.part === 'traffic') { res.setHeader('Cache-Control', 'no-store'); return res.status(200).json(await trafficReport(db, req.query)); }   // website traffic (no Stripe calls)\n  if (req.method === 'GET' && req.query?.part === 'presence') {", 'owner.js');
fs.copyFileSync('scripts/wa-lib.js', 'api/_lib/web-analytics.js');
fs.writeFileSync('api/watchtower.js', wt); fs.writeFileSync('api/_lib/owner.js', ow);

// 2) pages
const client = fs.readFileSync('scripts/wa-client.html', 'utf8'), ui = fs.readFileSync('scripts/wa-ui.html', 'utf8');
const atEnd = (s, add, f) => { const i = s.lastIndexOf('</body>'); if (i < 0) fail(f + ': no </body>'); return s.slice(0, i) + add + s.slice(i); };
let p = fs.readFileSync('public/index.html', 'utf8');
if (p.includes('dm-pulse-js') || p.split('id="dm-cc-js"').length !== 2) fail('unexpected page structure');
p = swap(p, "    if(window.dmCC) h+=window.dmCC.render(data,{from:f.from,to:f.to});\n", "    if(window.dmCC) h+=window.dmCC.render(data,{from:f.from,to:f.to});\n    if(window.dmWT) h+=window.dmWT.render();\n", 'index.html');
p = swap(p, '<div><button class="btn btn-secondary btn-sm" onclick="dmOwnerReload()">↻ Refresh</button></div></div>\';', '<div style="display:flex;flex-wrap:wrap;gap:8px;justify-content:flex-end"><button class="btn btn-secondary btn-sm" onclick="var e=document.getElementById(\\\'dmwt\\\');if(e)e.scrollIntoView({behavior:\\\'smooth\\\'})">Website Traffic ↓</button> <button class="btn btn-secondary btn-sm" onclick="if(window.dmWT)dmWT.load();dmOwnerReload()">↻ Refresh</button></div></div>\';', 'index.html');
fs.writeFileSync('public/index.html', atEnd(p, ui + client, 'index.html'));
for (const f of ['contact', 'terms', 'privacy', 'refund']) {
  let s = fs.readFileSync(`public/${f}.html`, 'utf8');
  if (f === 'privacy') {
    s = swap(s, 'Last updated: December 22, 2026', 'Last updated: December 26, 2026', 'privacy.html');
    s = swap(s, '<h2>How we use information</h2>', `<p><b>Website statistics.</b> We count visits to drivemetrik.com ourselves, without outside advertising or analytics companies. For each visit we record the pages viewed, time on the page, device type, the website or campaign link that brought you here, and an approximate city, state and country. We do not save your IP address. We keep a random identifier in your browser so a repeat visit is not counted as a new person, and if you create or sign in to an account from the same browser, we connect those visits to it so we can see whether our website works. If your browser sends a Do Not Track or Global Privacy Control signal, we count the visit without storing an identifier, city or account link. We delete these records after 25 months. <button type="button" id="dm-stats-optout" style="font:inherit;color:inherit;text-decoration:underline;background:none;border:0;padding:0;cursor:pointer">Do not count my visits on this browser</button></p>

<h2>How we use information</h2>`, 'privacy.html');
    s = atEnd(s, `<script>document.getElementById('dm-stats-optout').onclick=function(){ try{ localStorage.setItem('dm-stats-off','1'); localStorage.removeItem('dm-v'); localStorage.removeItem('dm-s'); if(window.dmStatsOptOut) window.dmStatsOptOut(); this.textContent='Done. This browser is no longer counted.'; }catch(e){ this.textContent='Your browser blocks storage, so nothing is kept on it.'; } };</script>\n`, f);
  }
  fs.writeFileSync(`public/${f}.html`, atEnd(s, client, f));
}

// 3) tests: the patched routes load, the existing owner and command-center tests still pass, then the new tests
await import(new URL('../api/watchtower.js', import.meta.url));
const { runOwnerTests } = await import(new URL('./owner-tests.mjs', import.meta.url)); const a = await runOwnerTests('.');
const { runCommandCenterTests } = await import(new URL('./cc-tests.mjs', import.meta.url)); const c = await runCommandCenterTests('.');
const { runWebAnalyticsTests } = await import(new URL('./wa-tests.mjs', import.meta.url)); const w = await runWebAnalyticsTests('.');
for (const l of w) console.log('web-analytics test ok:', l);
console.log(`web-analytics ok: ${a.length} owner tests and ${c.length} command-center tests still pass; ${w.length} new tests pass; watchtower.js sha1 ${sha1(wt)}; owner.js sha1 ${sha1(ow)}`);
