// scripts/vehicle-intel.mjs -- runs LAST in the build chain, after conversion.mjs. Adds vehicle intelligence. Any mismatch aborts the build.
// Billing, sign-up, checkout, invoices, payments and analytics are not touched.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('vehicle-intel: ' + m); };
const swap = (s, find, repl, what, times = 1) => { const n = s.split(find).length - 1; if (n !== times) fail(`${what}: expected ${times} match(es), found ${n}`); return s.split(find).join(repl); };
const cut = (s, a, b, repl, what) => { const i = s.indexOf(a), j = s.indexOf(b, i + 1); if (i < 0 || j < 0 || s.indexOf(a, i + 1) >= 0) fail(what + ': block not found'); return s.slice(0, i) + repl + s.slice(j); };
const D = process.env.VI_DIR || 'scripts/';

const lib = fs.readFileSync(D + 'vi-lib.js', 'utf8'); fs.writeFileSync('api/_lib/vehicle-intel.js', lib);
let a = fs.readFileSync('api/vehicles.js', 'utf8');
a = swap(a, "import { requireUser, requireShop, readBody, sendError, httpError } from './_lib/supabase.js';\n", "import { requireUser, requireShop, readBody, sendError, httpError } from './_lib/supabase.js';\nimport { handleVehicleIntel } from './_lib/vehicle-intel.js';\n", 'vehicles import');
a = swap(a, "    const shopId = await requireShop(db);\n", "    const shopId = await requireShop(db);\n    if (req.query.resource) return await handleVehicleIntel(req, res, db, shopId, user);   // same route: stays within the 12-function plan limit\n", 'vehicles route');
fs.writeFileSync('api/vehicles.js', a);

// The browser uses the same VIN and engine rules as the server.
const pure = lib.slice(lib.indexOf('// ---- names'), lib.indexOf('async function vpic(')).replace(/export /g, '');
let c = fs.readFileSync(D + 'vi-client.js', 'utf8');
c = swap(c, '/*VIC*/', `const VIC = (() => { const key = (s) => String(s ?? '').toLowerCase().replace(/[^a-z0-9]/g, ''), yr = (v) => { const n = Number.parseInt(v, 10); return n >= 1900 && n <= new Date().getFullYear() + 2 ? n : null; };\n${pure}\nreturn { makeName, parseEngine, sameEngine, checkVin, vinPattern, mapVpic }; })();`, 'client rules');
new Function(c); fs.writeFileSync('public/vehicle-intel.js', c); const v = createHash('sha1').update(c).digest('hex').slice(0, 10);

let p = fs.readFileSync('public/index.html', 'utf8');
// Remove the invented data: random "plate lookup" vehicles, made-up VINs and the unsourced sample specifications.
p = cut(p, '  // Simulate plate lookup (in production', 'function bayManualEntry(){', "  bayState.vehicleLookup = null; showToast('Not in your records. Enter the VIN or choose the vehicle.');\n}\n\n", 'invented plate vehicles');
p = swap(p, "|| ('VIN'+Math.random().toString(36).slice(2,12).toUpperCase())", "|| ''", 'invented VIN (customer form)');
p = swap(p, "enteredVin||('VIN'+Math.random().toString(36).slice(2,12).toUpperCase())", "enteredVin||''", 'invented VIN (Bay Station)');
p = cut(p, 'const DEFAULT_VEHICLE_SPECS = [', 'function loadVehicleSpecs(){', 'const DEFAULT_VEHICLE_SPECS = [];\n\n', 'unsourced sample specs');
p = swap(p, "OEM oil spec: <b style=\"color:var(--orange);\">${oilInfo.type}</b> &nbsp;·&nbsp; ${oilInfo.qts} qt capacity", "Oil type and capacity: <b style=\"color:var(--orange);\">confirmed by the shop at service</b>. Prices assume up to ${oilInfo.qts} qt.", 'invented oil spec text');
p = swap(p, "const oilCapacity = spec?.oil?.capacity || `${qts} qt`;", "const oilCapacity = spec?.oil?.capacity || 'Confirmed at service';", 'invented oil capacity text');
// Stock is matched by the exact part number, never by a number that merely contains another.
p = swap(p, "        const partPN = p.partNumber.toLowerCase();\n        return itemPN.includes(partPN) || partPN.includes(itemPN);", "        const pk = (s) => s.split(/[\\/,;]/).map((x) => x.toLowerCase().replace(/[^a-z0-9]/g,'')).filter(Boolean);\n        return (item.partId!=null && p.id===item.partId) || pk(itemPN).some((x) => pk(p.partNumber).includes(x));", 'exact part match', 2);
// Quantity and cost of a part survive Bay Station checkout and the trip through the database (saved lines keep only label and price).
p = swap(p, "return {label:i.label,price,kind,hours,cost};", "return Object.assign({label:i.label,price,kind:i.kind==='part'?'part':kind,hours:i.kind==='part'?0:hours,cost:i.kind==='part'&&i.cost!=null?i.cost:cost}, i.partNumber?{qty:i.qty||1,unitPrice:i.unitPrice,partNumber:i.partNumber,partId:i.partId}:{});", 'bay part lines');
p = swap(p, "    if(!part) part = DATA.parts.find(p=>p.name && p.name.toLowerCase()===(item.label||'').toLowerCase());", "    const lq = /^(.*) × (\\d+)$/.exec(item.label||'');\n    if(!part) part = DATA.parts.find(p=>p.name && p.name.toLowerCase()===(lq?lq[1]:(item.label||'')).toLowerCase());", 'part by name and quantity', 2);
p = swap(p, "      const part = DATA.parts.find(p=>p.name && p.name.toLowerCase()===(item.label||'').toLowerCase());", "      const part = DATA.parts.find(p=>p.name && p.name.toLowerCase()===(item.label||'').replace(/ × \\d+$/,'').toLowerCase());", 'commission by part name');
p = swap(p, "const qty = parseInt(item.qty)||1;", "const qty = parseInt(item.qty)||(lq?parseInt(lq[2]):1);", 'part quantity', 2);
p = swap(p, 'drivetrain:v.drivetrain,\n    color:v.color, vin,', 'drivetrain:v.drivetrain, transmission:v.transmission,\n    color:v.color, vin,', 'save transmission');
// Screens
p = swap(p, "<div class=\"d-shopname\">${DATA.vehicles.length} on file</div></div></div>", "<div class=\"d-shopname\">${DATA.vehicles.length} on file</div></div><button class=\"btn btn-primary btn-sm\" onclick=\"VI.addVehicle()\">+ Add Vehicle</button></div>", 'vehicles list button');
p = swap(p, "    <button class=\"btn btn-secondary btn-sm\" onclick=\"showVehicleQrModal('${v.id}')\">📱 Vehicle QR</button>\n  </div>\n  ${activeJob ?", "    <div style=\"display:flex;gap:8px;flex-wrap:wrap;\"><button class=\"btn btn-primary btn-sm\" onclick=\"VI.editVehicle('${v.id}')\">Edit Vehicle</button><button class=\"btn btn-secondary btn-sm\" onclick=\"showVehicleQrModal('${v.id}')\">📱 Vehicle QR</button></div>\n  </div>\n  ${activeJob ?", 'vehicle edit button');
p = cut(p, "  <div class=\"d-panel\" style=\"margin-top:16px;\">\n    <div class=\"d-panel-title\">${svgIn('droplet',15)} Fluid & Parts Reference", "/* ===== ESTIMATES ===== */", "  <div style=\"margin-top:16px;\">${VI.panel(v, activeJob?'job':'', activeJob?activeJob.id:'')}</div>`;\n}\n\n", 'vehicle specs panel');
p = swap(p, "        <div class=\"d-panel-title\">Vehicles</div>\n        ${vehicles.map(", "        <div class=\"d-panel-title\" style=\"display:flex;justify-content:space-between;align-items:center;\"><span>Vehicles</span><button class=\"btn btn-secondary btn-sm\" onclick=\"VI.addVehicle('${c.id}')\">+ Add Vehicle</button></div>\n        ${vehicles.map(", 'customer add vehicle');
p = swap(p, "      <div class=\"d-panel\" style=\"margin-bottom:16px;\">\n        <div class=\"d-panel-title\">Customer Concern</div>\n        <div style=\"font-size:13px;color:var(--text-mid);\">${j.concern}</div>", "      ${v?VI.panel(v,'job',j.id):''}\n      <div class=\"d-panel\" style=\"margin-bottom:16px;\">\n        <div class=\"d-panel-title\">Customer Concern</div>\n        <div style=\"font-size:13px;color:var(--text-mid);\">${j.concern}</div>", 'job specs panel');
p = swap(p, "${showHelpButton('estimates')}${statusPill(e.status)}</div>\n  <div class=\"d-panel\" style=\"max-width:520px;\">", "${showHelpButton('estimates')}${statusPill(e.status)}</div>\n  ${v&&e.status!=='Converted'?`<div style=\"max-width:520px;\">${VI.panel(v,'est',e.id)}</div>`:''}\n  <div class=\"d-panel\" style=\"max-width:520px;\">", 'estimate specs panel');
p = swap(p, "    {key:'employees',label:'Team & Pay'},\n    {key:'notifications'", "    {key:'filters',label:'Preferred Filter Brands'},\n    {key:'employees',label:'Team & Pay'},\n    {key:'notifications'", 'settings tab');
p = swap(p, "  const panels = {\n    navigation:(function(){", "  const panels = {\n    filters: settingsTab==='filters' ? viBrandsPanel() : '',\n    navigation:(function(){", 'settings panel');
const end = p.lastIndexOf('</body>'); if (end < 0) fail('page end not found'); p = p.slice(0, end) + `<script src="/vehicle-intel.js?v=${v}"></script>\n` + p.slice(end);
if (/demoVehicles|'VIN'\+Math\.random/.test(p)) fail('invented vehicle data still present');
fs.writeFileSync('public/index.html', p);
console.log(`vehicle-intel ok: page ${Buffer.byteLength(p)} bytes; vehicle-intel.js ${Buffer.byteLength(c)} bytes sha1 ${v}; api/vehicles.js sha1 ${createHash('sha1').update(a).digest('hex')}`);
