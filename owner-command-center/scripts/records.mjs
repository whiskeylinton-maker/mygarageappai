// scripts/records.mjs -- runs LAST, after quick-sell.mjs. Saves the screens that lived only in the browser, saves the sales tax rate, adds the estimate form,
// and makes emailed links from a PREVIEW point back to that preview. Live links are unchanged. Any mismatch aborts the build.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('records: ' + m); };
const swap = (s, find, repl, what, times = 1) => { const n = s.split(find).length - 1; if (n !== times) fail(`${what}: expected ${times} match(es), found ${n}`); return s.split(find).join(repl); };
const D = process.env.REC_DIR || 'scripts/', sha = (x) => createHash('sha1').update(x).digest('hex');
fs.writeFileSync('api/_lib/records.js', fs.readFileSync(D + 'rec-lib.js'));
let a = fs.readFileSync('api/customers.js', 'utf8');
a = swap(a, "import { handleRegister } from './_lib/quick-sell.js';\n", "import { handleRegister } from './_lib/quick-sell.js';\nimport { handleRecords } from './_lib/records.js';\n", 'route import');
a = swap(a, "    if (req.query.resource === 'register') return", "    if (req.query.resource === 'records') return await handleRecords(req, res, db, shopId);\n    if (req.query.resource === 'register') return", 'route');
fs.writeFileSync('api/customers.js', a);
let u = fs.readFileSync('api/auth/[action].js', 'utf8');
u = swap(u, "const originOf = (req) => (ORIGINS.has(req.headers?.origin) ? req.headers.origin : 'https://drivemetrik.com');",
`// A preview build uses the test database, so its emailed links must open that same preview, never the live site. Only on previews, only this project's own addresses.
const PREVIEW = /^https:\\/\\/mygarageappai-deploy-13-[a-z0-9-]+-mygarageapp\\.vercel\\.app$/;
const originOf = (req) => { const o = req.headers?.origin; return ORIGINS.has(o) || (process.env.VERCEL_ENV === 'preview' && PREVIEW.test(o || '')) ? o : 'https://drivemetrik.com'; };`, 'link origin');
fs.writeFileSync('api/auth/[action].js', u);
const c = fs.readFileSync(D + 'rec-client.js', 'utf8'); new Function(c); fs.writeFileSync('public/records.js', c); const v = sha(c).slice(0, 10);
let p = fs.readFileSync('public/index.html', 'utf8');
// record numbers used the last digits of the clock and repeated every 10 to 100 seconds, so two fleet bills could share a number
p = swap(p, "'FI-'+String(Date.now()).slice(-5)", "'FI-'+dmShortId()", 'fleet bill number', 4);
p = swap(p, "'FL-'+String(Date.now()).slice(-4)", "'FL-'+dmShortId()", 'fleet number', 2);
p = swap(p, "'F-'+String(Date.now()).slice(-4)", "'F-'+dmShortId()", 'fleet vehicle number');
p = swap(p, "const newId='EST-'+String(DATA.estimates.length+101);", 'const newId=dmEstNo();', 'estimate number');
p = swap(p, 'const newId=Math.max(0,...DATA.employees.map(e=>e.id))+1;', 'const newId=Date.now();', 'team member number');
p = swap(p, `onclick="showToast('New estimate form')">+ New Estimate</button>`, 'onclick="REC.newEstimate()">+ New Estimate</button>', 'new estimate button');
p = swap(p, `onclick="showToast('Exporting report PDF (demo)')">Export Report</button>`, 'onclick="window.print()">Print or Save as PDF</button>', 'export button');
// two notices that are no longer true
p = swap(p, "if(DM_UNSAVED[s]) return box('<b>Heads up: '+DM_UNSAVED[s]+' are not saved to your account yet.</b> They stay in this browser session only and are lost when you refresh or sign out. Customers, vehicles, appointments and invoices made with New Invoice are saved.');", "if(DM_UNSAVED[s]) return window.REC && REC.on && !REC.failed ? '' : box('<b>'+DM_UNSAVED[s]+' are not connected to your account right now.</b> Changes save by themselves once the connection is back. Keep this page open.');", 'estimate notice');
p = swap(p, 'Quick sales stay on this device. Use a saved coupon', 'Walk-in sales are in Quick Sell. Use a saved coupon', 'invoice notice');
// sales tax: show what is really stored (0 when not set) and save changes
p = swap(p, 'if(shop.tax_rate_pct!=null && Number(shop.tax_rate_pct)>0) DATA.shop.taxRatePct', 'if(shop.tax_rate_pct!=null) DATA.shop.taxRatePct', 'tax load');
p = swap(p, 'email:t(DATA.shop.email), address:t(DATA.shop.address)};', "email:t(DATA.shop.email), address:t(DATA.shop.address), ...(String(DATA.shop.taxRatePct??'').trim()!=='' && Number(DATA.shop.taxRatePct)>=0 && Number(DATA.shop.taxRatePct)<=25 ? {taxRatePct:Number(DATA.shop.taxRatePct)} : {})};", 'tax save');
// several locations under one login do not exist yet: say so wherever the feature is listed
p = swap(p, '<div>Multi-Location Support</div>', '<div>Multi-Location Support (coming soon)</div>', 'plan list', 2);
p = swap(p, '<td>Multi-Location Support <span', '<td>Multi-Location Support (coming soon) <span', 'plan table');
p = swap(p, 'Run several locations from one shared dashboard.', 'Coming soon: run several locations from one shared dashboard.', 'feature card');
p = swap(p, 'Business adds multi-location management, a dedicated', 'Business adds multi-location management (coming soon), a dedicated', 'help answer 1');
p = swap(p, 'adds multi-location management and a dedicated', 'adds multi-location management (coming soon) and a dedicated', 'help answer 2');
p = swap(p, 'Everything in Pro, plus multi-location management, a dedicated', 'Everything in Pro, plus multi-location management (coming soon), a dedicated', 'plan summary');
const end = p.lastIndexOf('</body>'); if (end < 0 || !p.includes('/quick-sell.js?v=')) fail('quick-sell step must run first');
p = p.slice(0, end) + `<script src="/records.js?v=${v}"></script>\n` + p.slice(end); fs.writeFileSync('public/index.html', p);
console.log(`records ok: page ${Buffer.byteLength(p)} bytes; records.js ${Buffer.byteLength(c)} bytes sha1 ${v}; api/customers.js sha1 ${sha(a)}; auth sha1 ${sha(u)}`);
