// scripts/pricing.mjs -- runs LAST, after records.mjs. One price list, one set of labor rates, line editing on every job, and employee PINs checked by the server.
// It replaces the browser-only price menu and the fixed prices in the page. Billing, sign-up, payments and owner analytics are not touched. Any mismatch aborts the build.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('pricing: ' + m); };
const swap = (s, find, repl, what, times = 1) => { const n = s.split(find).length - 1; if (n !== times) fail(`${what}: expected ${times} match(es), found ${n}`); return s.split(find).join(repl); };
const region = (s, from, to, repl, what) => { if (s.split(from).length !== 2) fail(`${what}: start not found once`); const i = s.indexOf(from), j = s.indexOf(to, i); if (j < 0) fail(what + ': end not found'); return s.slice(0, i) + repl + s.slice(j); };
const D = process.env.PR_DIR || 'scripts/', edit = (f, list) => { let s = fs.readFileSync(f, 'utf8'); for (const [a, b, w, n] of list) s = swap(s, a, b, f + ' ' + w, n); fs.writeFileSync(f, s); };
fs.writeFileSync('api/_lib/pricing.js', fs.readFileSync(D + 'pr-lib.js'));
edit('api/customers.js', [
  ["import { handleRecords } from './_lib/records.js';\n", "import { handleRecords } from './_lib/records.js';\nimport { handlePricing } from './_lib/pricing.js';\n", 'import'],
  ["    if (req.query.resource === 'records') return", "    if (req.query.resource === 'pricing') return await handlePricing(req, res, db, shopId);\n    if (req.query.resource === 'records') return", 'route']]);
// jobs: lines are saved with quantity, unit price, hours, rate, discount and cost, in one database step that checks the sums and the employee's permissions
edit('api/_lib/jobs.js', [
  ["import { readBody } from './supabase.js';\n", "import { readBody } from './supabase.js';\nimport { priceError, cleanLine } from './pricing.js';\n", 'import'],
  ['technician_name, created_at\'', "technician_name, created_at, items_rev'", 'columns'],
  [`    const label = txt(x?.label, 120);
    const price = Number(x?.price ?? 0);
    if (!label || !Number.isFinite(price) || price < 0 || price > 100000) return null;
    out.push({ label, kind: /^[a-z_]{1,20}$/.test(String(x?.kind)) ? x.kind : 'service', price: Math.round(price * 100) / 100 });
`, `    const l = cleanLine(x); if (!l) return null; out.push(l);
`, 'line check'],
  ["technician: r.technician_name || '', createdAt: r.created_at,", "technician: r.technician_name || '', createdAt: r.created_at, rev: r.items_rev,", 'version'],
  ['.map((i) => ({ label: i.label, kind: i.kind, price: Number(i.price) })) });', '.map((i) => ({ label: i.label, kind: i.kind, price: Number(i.price), ...(i.detail ? { detail: i.detail } : {}), ...(i.cost == null ? {} : { cost: Number(i.cost) }) })) });', 'line out'],
  [`  const { data, error } = await db.from('job_line_items').select('job_id, label, kind, price').in('job_id', ids);
  if (error) throw error; return data || [];`, `  const out = []; for (let i = 0; i < ids.length; i += 100) { const { data, error } = await db.from('job_line_items').select('id, job_id, label, kind, price, detail').in('job_id', ids.slice(i, i + 100)).order('position', { nullsFirst: false }).order('id').limit(1000); if (error) throw error; out.push(...(data || [])); }
  const { data: costs, error } = await db.rpc('job_costs'); if (error) throw error; return out.map((x) => (costs && x.id in costs ? { ...x, cost: costs[x.id] } : x));   // empty unless this person may see costs`, 'read lines'],
  [`async function replaceItems(db, jobId, items) {
  const { error: e1 } = await db.from('job_line_items').delete().eq('job_id', jobId); if (e1) throw e1;
  if (items.length) { const { error: e2 } = await db.from('job_line_items').insert(items.map((x) => ({ job_id: jobId, ...x }))); if (e2) throw e2; }
}`, `async function replaceItems(db, jobId, items, rev = null) { const { data, error } = await db.rpc('job_items_save', { p_job: jobId, p_items: items, p_rev: rev }); if (error) throw error; return data; }`, 'save lines'],
  [`await db.from('jobs').delete().eq('id', data.id); throw e; }`, `await db.from('jobs').delete().eq('id', data.id); throw priceError(e) || e; }`, 'refusal'],
  [`return res.status(201).json({ job: map(data, items.map((i) => ({ ...i, job_id: data.id }))) });`, `const { data: now } = await db.from('jobs').select(COLS).eq('id', data.id).maybeSingle(); return res.status(201).json({ job: map(now || data, await itemsFor(db, [data.id])) });`, 'created'],
  [`    if (items !== undefined) await replaceItems(db, id, items);
    return`, `    if (items !== undefined) {
      try { if (Number.isInteger(b.rev) && b.rev !== row.items_rev) throw { code: '40001', message: 'Someone else changed this job first.' }; const r = await replaceItems(db, id, items, null); row.items_rev = r.rev; }   // checked here, not in job_items_save: the API layer repeats a 40001 refusal forever. 20270103 changes that code and closes the last small gap
      catch (e) { const p = priceError(e); if (!p) throw e; const { data: cur } = await db.from('jobs').select(COLS).eq('id', id).maybeSingle(); return res.status(p.status).json({ error: p.message, job: map(cur || row, await itemsFor(db, [id])) }); }   // the saved job comes back, so the screen can show it again
    }
    return`, 'change lines']]);
edit('api/invoices.js', [
  ["import { handleCoupons } from './_lib/coupons.js';\n", "import { handleCoupons } from './_lib/coupons.js';\nimport { priceError, cleanLine } from './_lib/pricing.js';\n", 'import'],
  ["{ data: items, error: e1 }, { data: pays, error: e2 }]", "{ data: items, error: e1 }, { data: pays, error: e2 }, { data: costs }]", 'costs'],
  ["    db.from('invoice_line_items').select('id, invoice_id, label, kind, price').in('invoice_id', ids),", "    db.from('invoice_line_items').select('id, invoice_id, label, kind, price, detail').in('invoice_id', ids).order('position', { nullsFirst: false }).order('id'),", 'lines'],
  ["created_at').in('invoice_id', ids),\n  ]);", "created_at').in('invoice_id', ids),\n    db.from('invoice_costs').select('invoice_id, total, unknown').in('invoice_id', ids),   // empty unless this person may see costs\n  ]);", 'cost read'],
  ["payments: (pays || []).filter((p) => p.invoice_id === inv.id), ...describeInvoice", "payments: (pays || []).filter((p) => p.invoice_id === inv.id), ...((c) => (c ? { costTotal: Number(c.total), costUnknown: c.unknown } : {}))((costs || []).find((c) => c.invoice_id === inv.id)), ...describeInvoice", 'cost out'],
  ["const items = b.items.map((x) => ({ label: clean(x?.label, 120), kind: /^[a-z_]{1,20}$/.test(String(x?.kind)) ? x.kind : 'service', price: num(x?.price, 0, 100000) }));\n      if (items.some((x) => !x.label))", "const items = b.items.map((x) => { num(x?.price, 0, 100000); return cleanLine(x); });\n      if (items.some((x) => !x))", 'new lines'],
  ["const { error: e4 } = await db.from('invoice_line_items').insert(items.map((x) => ({ invoice_id: inv.id, ...x })));\n      if (e4) { await db.from('invoices').delete().eq('id', inv.id); throw e4; }", "const { error: e4 } = await db.rpc('invoice_items_save', { p_invoice: inv.id, p_items: items });\n      if (e4) { await db.from('invoices').delete().eq('id', inv.id); throw priceError(e4) || e4; }", 'save lines'],
  ["      if (b.status !== 'void') throw", "      if (b.items !== undefined) {   // change the prices of an unpaid invoice. The database refuses once it is paid, part-paid, refunded or void\n        const items = Array.isArray(b.items) && b.items.length && b.items.length <= 200 ? b.items.map(cleanLine) : [null]; if (items.some((x) => !x)) throw httpError(400, 'Check the name and price of every line.');\n        const { error: e9 } = await db.rpc('invoice_items_save', { p_invoice: id, p_items: items }); if (e9) throw priceError(e9) || e9;\n        const { data: now, error: e10 } = await db.from('invoices').select(COLS).eq('id', id).single(); if (e10) throw e10; return res.status(200).json({ invoice: (await withDetails(db, [now]))[0] });\n      }\n      if (b.status !== 'void') throw", 'edit lines']]);

// The vehicle page on screen comes from vehicle-ui.js, which was hiding the service specifications. Its empty "Fluid & Parts Reference" box becomes the real panel; the rest of the page stays as it is.
{ const f = 'public/vehicle-ui.js'; let u = fs.readFileSync(f, 'utf8');
  u = region(u, "      '<div class=\"d-panel\" style=\"margin-top:16px;\">' + panelTitle(svgIn('droplet'", "      (canManage() ? '<div class=\"d-panel\" style=\"margin-top:16px;border-color:rgba(248", "      '<div style=\"margin-top:16px;\">' + VI.panel(v, activeJob ? 'job' : '', activeJob ? activeJob.id : '') + '</div>' +\n", 'specifications on the vehicle page');
  u = swap(u, "'<button class=\"btn btn-secondary btn-sm\" onclick=\"showVehicleQrModal(", "'<button class=\"btn btn-primary btn-sm\" onclick=\"VI.editVehicle(\\'' + vid + '\\')\">Edit Vehicle</button> <button class=\"btn btn-secondary btn-sm\" onclick=\"showVehicleQrModal(", 'edit vehicle button');
  new Function(u); fs.writeFileSync(f, u); const p0 = fs.readFileSync('public/index.html', 'utf8'); fs.writeFileSync('public/index.html', swap(p0, '<script src="/vehicle-ui.js"></script>', `<script src="/vehicle-ui.js?v=${createHash('sha1').update(u).digest('hex').slice(0, 10)}"></script>`, 'vehicle page version')); }

const c = fs.readFileSync(D + 'pr-client.js', 'utf8'); new Function(c); fs.writeFileSync('public/pricing.js', c); const v = createHash('sha1').update(c).digest('hex').slice(0, 10);
let p = fs.readFileSync('public/index.html', 'utf8'); const S = (a, b, w, n) => { p = swap(p, a, b, w, n); };
// totals: cents, real costs, and hours of flat-price services
S('const tax = job.taxExempt ? 0 : subtotal * (DATA.shop.taxRatePct/100);\n  const total = subtotal+tax;', 'const tax = job.taxExempt ? 0 : Math.round((subtotal * (DATA.shop.taxRatePct/100) + 1e-9) * 100) / 100;\n  const total = Math.round((subtotal+tax) * 100) / 100;', 'job tax');
S("job.lineItems.filter(li=>li.kind==='part').reduce((s,li)=>s+(li.cost||0),0);", "job.lineItems.filter(li=>li.kind!=='labor').reduce((s,li)=>s+(Number(li.cost)||0),0);", 'job cost');
S("job.lineItems.filter(li=>li.kind==='labor').reduce((s,li)=>s+(li.hours||0),0);", "job.lineItems.reduce((s,li)=>s+(Number(li.kind==='labor'?(li.hours??li.estHours):li.estHours)||0),0);", 'job hours');
S("const laborRevenue = job.lineItems.filter(li=>li.kind==='labor')", "const laborRevenue = job.lineItems.filter(li=>PR.kindOf(li)==='labor')", 'job labor');
S('tech ? (tech.hourlyRate*laborHours) + (tech.commissionPct/100*laborRevenue) : 0', 'tech ? ((tech.hourlyRate||0)*laborHours) + ((tech.commissionPct||0)/100*laborRevenue) : 0', 'tech pay');
S('discountedSubtotal*(rate/100));', 'Math.round((discountedSubtotal*(rate/100) + 1e-9) * 100) / 100);', 'document tax');
S('return {subtotal, discount, discountedSubtotal, tax, total:discountedSubtotal+tax};', 'return {subtotal, discount, discountedSubtotal, tax, total:Math.round((discountedSubtotal+tax) * 100) / 100};', 'document total');
S("const kind = item.kind || inferKind(item.label||'');", 'const kind = PR.kindOf(item);', 'line kind', 3);
// reports used made-up costs (35% parts, 15% pay) when a job was missing: use the real saved cost, or nothing
S('jt ? jt.partsCost : t.subtotal*0.35', 'PR.cost(i, jt)', 'report cost'); S('jt ? jt.techPay   : t.subtotal*0.15', 'jt ? jt.techPay : 0', 'report pay');
S('jt ? jt.partsCost : t.subtotal * 0.35', 'PR.cost(inv, jt)', 'profit cost'); S('jt ? jt.techPay   : t.subtotal * 0.15', 'jt ? jt.techPay : 0', 'profit pay');
// repair order, estimate, invoice and Bay Station all use the same line list and the same editor
p = region(p, '        ${(()=>{\n          const indexed = j.lineItems.map((li,idx)=>({li,idx}));', "\n      </div>\n      <div class=\"d-panel\" style=\"margin-bottom:16px;\">\n        <div class=\"d-panel-title\">🔧 Technician Notes</div>", "        ${PR.lines('job', j)}", 'repair order');
p = region(p, "    ${e.lineItems.map((li,idx)=>`<div class=\"d-line-item-row\"><span style=\"display:flex;align-items:center;gap:8px;flex:1;min-width:0;\">", "    ${e.status!=='Converted'?`<button onclick=\"showCatalogPicker(", "    ${PR.lines('est', e)}\n", 'estimate lines');
S("${i.lineItems.map(li=>`<div class=\"d-line-item-row\"><span>${li.label}</span><span class=\"mono\">$${parseFloat(li.price||0).toFixed(2)}</span></div>`).join('')}\n    <div class=\"d-cost-row\" style=\"margin-top:10px;\"><span>Subtotal</span>", "${PR.lines('inv', i)}\n    <div class=\"d-cost-row\" style=\"margin-top:10px;\"><span>Subtotal</span>", 'invoice lines');
p = region(p, '        allItems.map(s=>`<div class="d-line-item-row">\n          <div style="flex:1;">\n            <span style="font-size:13px;">${s.label}</span>', "\n\n        ${allItems.length>0?`\n        <div class=\"d-cost-row\" style=\"margin-top:10px;\"><span>Subtotal</span>", "        PR.lines('bay', {lineItems:allItems})}", 'bay lines');
S("const inCart=bayState.selectedServices.some(s=>s.label===svc.label);", 'const inCart=PR.inBay(svc);', 'bay selected');
S("onclick=\"bayToggleService('${svc.label.replace(/'/g,\"\\'\")}',${svc.price})\"", 'onclick="PR.bayToggle(\'${svc.id}\')"', 'bay toggle');
S("bayState.customItems.push({label: li.label, price: li.price, kind: li.kind});", 'bayState.customItems.push(li);', 'bay add');
p = region(p, '  const lineItems=allItems.map(i=>{\n    const kind=inferKind(i.label);', '\n\n  // Coupon\n', '  const lineItems=allItems.map(i=>PR.own(i));', 'bay made-up costs');
S('  const tax=subtotal*(DATA.shop.taxRatePct/100);\n  if(!bayState.technicianId && DATA.employees.length>0) bayState.technicianId=DATA.employees[0].id;', '  const offer=bayState.couponCode?lookupCoupon(bayState.couponCode):null;\n  const tax=Math.round((Math.max(0,subtotal-(offer?calcCouponDiscount(offer,subtotal):0))*(DATA.shop.taxRatePct/100)+1e-9)*100)/100;', 'bay tax');
S("<select onchange=\"bayState.technicianId=parseInt(this.value);dRenderMain()\"", "<select onchange=\"bayState.technicianId=this.value?(DATA.employees.find(e=>String(e.id)===this.value)||{}).id||null:null;dRenderMain()\"", 'bay technician');
S("${DATA.employees.length?DATA.employees.map(e=>`<option value=\"${e.id}\" ${e.id===bayState.technicianId?'selected':''}>", "${DATA.employees.length?'<option value=\"\">Not assigned yet</option>'+DATA.employees.map(e=>`<option value=\"${e.id}\" ${e.id===bayState.technicianId?'selected':''}>", 'bay not assigned');
S("${assignedTech.name} · ${assignedTech.role} · $${assignedTech.hourlyRate||0}/hr", '${assignedTech.name} · ${assignedTech.role}', 'bay pay rate shown');
S('const techId=bayState.technicianId||(DATA.employees[0]&&DATA.employees[0].id)||1;', 'const techId=bayState.technicianId||null;', 'bay made-up technician');
// converting: same lines, same prices, no made-up cost, hours or technician
S('technicianId:(DATA.employees[1]||DATA.employees[0]||{}).id||null,', 'technicianId:null,', 'estimate technician');
S("    lineItems:e.lineItems.map(li=>inferKind(li.label)==='labor'?{label:li.label,price:li.price,kind:'labor',hours:+(li.price/DATA.shop.laborRate).toFixed(1)}:{label:li.label,price:li.price,kind:'part',cost:+(li.price*0.42).toFixed(2)})};", '    lineItems:e.lineItems.map(li=>PR.own(li))};', 'estimate lines to job');
S('{label:li.label,price:parseFloat(li.price)||0,kind:inferKind(li.label),hours:+(parseFloat(li.price)/DATA.shop.laborRate).toFixed(1),cost:0}', 'PR.own(li)', 'quote lines to job', 2);
S('parseInt(techEl.value)||(DATA.employees[0]&&DATA.employees[0].id):(DATA.employees[0]&&DATA.employees[0].id)', 'parseInt(techEl.value)||null:null', 'quote technician');
S('vehicleId:q.vehicleId,technicianId:DATA.employees[0]&&DATA.employees[0].id,', 'vehicleId:q.vehicleId,technicianId:null,', 'quick quote technician');
S("function cloud(){ try{ return typeof DM_CLOUD!=='undefined' && DM_CLOUD; }catch(e){ return false; } }\n  function isDemo", "function cloud(){ try{ return typeof DM_CLOUD!=='undefined' && DM_CLOUD && !!window.PR; }catch(e){ return false; } }\n  function isDemo", 'jobs wait for pricing');
S("if(typeof DM_CLOUD==='undefined'||!DM_CLOUD||DM_INV.busy) return;", "if(typeof DM_CLOUD==='undefined'||!DM_CLOUD||DM_INV.busy||!window.PR) return;", 'invoices wait for pricing');
// saving jobs: send what each line is made of; a refused or outdated change shows the saved job again
S("items:(j.lineItems||[]).filter(function(li){return li&&li.label;}).map(function(li){ return {label:String(li.label), kind:li.kind||'service', price:Math.max(0,Number(li.price)||0)}; })};", 'items:(j.lineItems||[]).filter(function(li){return li&&li.label;}).map(PR.toItem)};', 'job lines out');
S("{status:f.status,concern:f.concern,technician:f.technician,items:f.items});", "Object.assign({status:f.status,concern:f.concern,technician:f.technician}, PR.sameItems(synced.get(j.dbId),f) ? {} : {items:f.items,rev:j.itemsRev}));", 'job change');
S("        if(r.ok || (isNew && r.status===409)){", "        if(!isNew && !r.ok && r.data && r.data.job && (r.status===400||r.status===403||r.status===409)){ PR.takeJob(j,r.data.job); synced.set(j.dbId,JSON.stringify(fields(j,c,v))); try{ showToast(r.data.error+' Showing the saved job.'); window.dRenderMain(); }catch(e){} continue; }\n        if(r.ok && r.data && r.data.job) j.itemsRev=r.data.job.rev; if(r.ok && r.data && r.data.job && JSON.stringify(fields(j,c,v))===sig){ PR.takeJob(j,r.data.job); sig=JSON.stringify(fields(j,c,v)); }\n        if(r.ok || (isNew && r.status===409)){", 'job answer');
S('else if(r.status===400 || r.status===404){ failed.set', 'else if(r.status===400 || r.status===403 || r.status===404){ failed.set', 'job refused');
S("lineItems: row.items.map(function(li,i){ var o=(old.lineItems||[])[i]||{}; return Object.assign({},o,{label:li.label,kind:li.kind,price:li.price}); })", "itemsRev: row.rev, lineItems: row.items.map(function(li,i){ return PR.fromItem(li,(old.lineItems||[])[i]); })", 'job lines in');
S("  window.dmJobsStatus=function(){", "  window.dmJobsReload=function(){ return load(true); };\n  window.dmJobsIdle=async function(){ for(var i=0;i<100;i++){ if(!running&&!loading){ await sync(); if(!running&&(DATA.jobs||[]).every(function(j){ var c=custByLocal(j.customerId),v=vehByLocal(j.vehicleId); return isDemo(j)||!j.dbId||!inCloud('c',c)||!inCloud('v',v)||failed.has(j.dbId)||synced.get(j.dbId)===JSON.stringify(fields(j,c,v)); })) return true; } await new Promise(function(r){ setTimeout(r,120); }); } return false; };\n  window.dmJobsStatus=function(){", 'job helpers');
S("lineItems:(r.items||[]).map(x=>({label:x.label,price:Number(x.price)})),", "lineItems:(r.items||[]).map(x=>PR.fromItem(x)),costTotal:r.costTotal,costUnknown:r.costUnknown,", 'invoice lines in');
S('items:job.lineItems.map(item=>({label:String(item.label||\'\'),price:Number(Number(item.price).toFixed(2))}))', "items:job.lineItems.map(item=>({label:String(item.label||'').replace(/[\\u0000-\\u001f\\u007f]/g,' ').replace(/\\s+/g,' ').trim().slice(0,120),price:Number(Number(item.price).toFixed(2))}))", 'checkout lines');
S("if(nav.screen==='splash') goto('welcome'); }, 2400);", "if(nav.screen==='splash' && document.getElementById('desktopShell').style.display!=='flex') goto('welcome'); }, 2400);", 'home page no longer opens on top of the shop');
S("${US_STATES.map(s=>`<option value=\"${s}\" ${s==='TX'?'selected':''}>${s}</option>`).join('')}\n        </select>\n      </div>\n      <button class=\"btn btn-primary btn-block\" style=\"font-size:15px;padding:16px;\" onclick=\"bayLookupPlate()\">", "${US_STATES.map(s=>`<option value=\"${s}\" ${s===(DATA.shop.plateState||'TX')?'selected':''}>${s}</option>`).join('')}\n        </select>\n      </div>\n      <button class=\"btn btn-primary btn-block\" style=\"font-size:15px;padding:16px;\" onclick=\"bayLookupPlate()\">", 'usual plate state');
// settings: one Pricing & Services section instead of a separate menu, catalog and second labor rate
S("{key:'pricing',label:'Services & Pricing'},", "{key:'pricing',label:'Pricing & Services'},", 'tab name');
p = region(p, '    pricing:`\n      <div class="d-panel" style="margin-bottom:16px;border-color:rgba(77,141,255,0.4)', '\n    employees:`', "    pricing: settingsTab==='pricing' ? PR.screen() : '',\n", 'settings panel');
S("          ${inp('s_labor',DATA.shop.laborRate,'Default Labor Rate ($/hr)','number')}\n", "          <div style=\"margin-bottom:14px;font-size:13px;color:var(--text-mid)\">Labor rate: <b style=\"color:var(--text-hi)\">$${Number(DATA.shop.laborRate).toFixed(2)}/hr</b> <button class=\"btn btn-secondary btn-sm\" onclick=\"PR.open('rates')\">Change in Pricing & Services</button></div>\n", 'second labor rate');
S("['s_labor','shop.laborRate'],", '', 'second labor rate save'); S('>Save Rates</button>', '>Save Hours & Tax</button>', 'save label'); S('<div class="d-panel-title">Hours & Rates</div>', '<div class="d-panel-title">Hours & Tax</div>', 'panel label');
S('🛠️ Service Catalog</button>`:\'\'}', 'Pricing & Services</button>`:\'\'}', 'dashboard button');
S('value="${getManagerEditPin()}"', 'value="${getManagerEditPin()||\'\'}"', 'owner PIN field');
S("onclick=\"DATA.shop.managerEditPin=document.getElementById('mgr_edit_pin_field').value.trim()||'0000';showToast('Manager Edit PIN updated');\"", "onclick=\"PR.savePin(document.getElementById('mgr_edit_pin_field').value)\"", 'owner PIN save');
S('🔒 Manager Edit PIN</div>', '🔒 Owner / Manager PIN</div>', 'owner PIN name');
S('Required before anyone can edit time entries or adjust PTO — separate from individual staff login PINs.', 'Needed to edit time entries, and to return to the owner screen after an employee has used this device. Choose 4 digits no employee uses. Keep it private.', 'owner PIN text');
const end = p.lastIndexOf('</body>'); if (end < 0 || !p.includes('/records.js?v=')) fail('records step must run first'); p = p.slice(0, end) + `<script src="/pricing.js?v=${v}"></script>\n` + p.slice(end);
fs.writeFileSync('public/index.html', p);
console.log(`pricing ok: page ${Buffer.byteLength(p)} bytes; pricing.js ${Buffer.byteLength(c)} bytes sha1 ${v}`);
