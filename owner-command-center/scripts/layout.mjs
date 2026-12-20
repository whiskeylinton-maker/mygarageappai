// scripts/layout.mjs -- runs LAST in the build chain. Full-screen layout + compact, grouped sidebar for the shop dashboard.
// Page-only and additive: it appends one reviewed <style>/<script> block before </body>. No API, billing, database or
// permission code is touched. The block must hash to the reviewed version, the page must have the expected structure,
// and the tests below must pass, or the build aborts and nothing is deployed.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('layout: ' + m); };
const PIN = 'dd572d5dfa1fe00a525c85b878242780891bf7cb8a8eb6c6b4f402f464b7e9de';
const ui = fs.readFileSync('scripts/layout-ui.html', 'utf8');
if (createHash('sha256').update(ui).digest('hex') !== PIN) fail('scripts/layout-ui.html is not the reviewed version');

const before = fs.readFileSync('public/index.html', 'utf8');
const once = (s) => before.split(s).length === 2;
if (!once('id="desktopShell"')) fail('expected exactly one #desktopShell');
if (!once('.d-main{flex:1;padding:26px 30px;overflow-y:auto;max-height:760px;}')) fail('the .d-main rule changed since this step was written');
if (!once('class="d-sidebar-scroll"') && !before.includes('d-sidebar-scroll')) fail('no .d-sidebar-scroll in the page');
if (before.includes('id="dm-layout"') || before.includes('id="dm-layout-js"')) fail('layout block already present');
const i = before.lastIndexOf('</body>'); if (i < 0) fail('no </body>');
const after = before.slice(0, i) + ui + before.slice(i);

// tests: only the block was added, it is the exact reviewed block, and its script compiles
if (after.length !== before.length + ui.length) fail('test: unexpected size');
if (after.slice(0, i) !== before.slice(0, i) || after.slice(i + ui.length) !== before.slice(i)) fail('test: page changed outside the block');
const js = ui.match(/<script id="dm-layout-js">([\s\S]*?)<\/script>/); if (!js) fail('test: no layout script');
try { new Function(js[1]); } catch (e) { fail('test: layout script does not compile: ' + e.message); }
if (!/<style id="dm-layout">[\s\S]*?<\/style>/.test(ui)) fail('test: no layout style');
for (const bad of ['fetch(', 'XMLHttpRequest', 'supabase', 'stripe', 'Authorization', 'service_role']) if (ui.includes(bad)) fail('test: layout block must not contain ' + bad);

fs.writeFileSync('public/index.html', after);
console.log('layout ok: full-screen shell + grouped sidebar added (' + ui.length + ' bytes), 7 checks passed');
