// scripts/quick-sell.mjs -- runs LAST, after vehicle-intel.mjs. Adds Release 1: business types and the Quick Sell register. Any mismatch aborts the build.
// Billing, sign-up, checkout, invoices, payments and owner analytics are not touched.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('quick-sell: ' + m); };
const swap = (s, find, repl, what, times = 1) => { const n = s.split(find).length - 1; if (n !== times) fail(`${what}: expected ${times} match(es), found ${n}`); return s.split(find).join(repl); };
const D = process.env.VI_DIR || 'scripts/'; fs.writeFileSync('api/_lib/quick-sell.js', fs.readFileSync(D + 'qs-lib.js'));
let a = fs.readFileSync('api/customers.js', 'utf8');
a = swap(a, "import { handleJobs } from './_lib/jobs.js';\n", "import { handleJobs } from './_lib/jobs.js';\nimport { handleRegister } from './_lib/quick-sell.js';\n", 'route import');
a = swap(a, "    if (req.query.resource === 'appointments') return", "    if (req.query.resource === 'register') return await handleRegister(req, res, db, shopId);   // same route: stays within the 12-function plan limit\n    if (req.query.resource === 'appointments') return", 'route');
fs.writeFileSync('api/customers.js', a);
const c = fs.readFileSync(D + 'qs-client.js', 'utf8'); new Function(c); fs.writeFileSync('public/quick-sell.js', c); const v = createHash('sha1').update(c).digest('hex').slice(0, 10);
let p = fs.readFileSync('public/index.html', 'utf8');
p = swap(p, 'pos:dRenderPOS,dailyReport:', 'quickSell:function(){return qsScreen()},pos:dRenderPOS,dailyReport:', 'screen');
p = swap(p, "['dashboard','dailyReport','pos','greeterCheckIn'", "['dashboard','quickSell','dailyReport','pos','greeterCheckIn'", 'menu group');
p = swap(p, 'onclick="showQuickSaleModal()">⚡ Quick Sale</button>', 'onclick="showQuickSaleModal()">Quick Sell</button>', 'cashier button');
p = swap(p, "    {key:'filters',label:'Preferred Filter Brands'},", "    {key:'modes',label:'Business Type & Taxes'},\n    {key:'filters',label:'Preferred Filter Brands'},", 'settings tab');
p = swap(p, "    filters: settingsTab==='filters' ? viBrandsPanel() : '',", "    modes: settingsTab==='modes' ? qsModesPanel() : '',\n    filters: settingsTab==='filters' ? viBrandsPanel() : '',", 'settings panel');
const end = p.lastIndexOf('</body>'); if (end < 0 || !p.includes('/vehicle-intel.js?v=')) fail('vehicle step must run first'); p = p.slice(0, end) + `<script src="/quick-sell.js?v=${v}"></script>\n` + p.slice(end);
fs.writeFileSync('public/index.html', p);
console.log(`quick-sell ok: page ${Buffer.byteLength(p)} bytes; quick-sell.js ${Buffer.byteLength(c)} bytes sha1 ${v}; api/customers.js sha1 ${createHash('sha1').update(a).digest('hex')}`);
