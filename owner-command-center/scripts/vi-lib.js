// Vehicle intelligence: reference lists, VIN decoding (NHTSA vPIC, free), plate search in the shop's OWN records, service specifications,
// filter catalog and brand choices. Runs inside /api/vehicles?resource=... because the hosting plan allows no further functions.
// Database rules keep every shop's records separate; this code never works around them. Customer names, phones and full VINs never leave DriveMetrik.
import { readBody, httpError } from './supabase.js';
import { adminClient } from './admin.js';

const VPIC = 'https://vpic.nhtsa.dot.gov/api/vehicles/';
const key = (s) => String(s ?? '').toLowerCase().replace(/[^a-z0-9]/g, '');
const txt = (v, n = 120) => { const s = String(v ?? '').replace(/[\u0000-\u001f\u007f<>]/g, ' ').replace(/\s+/g, ' ').trim(); return s && s !== '—' ? s.slice(0, n) : null; };
const yr = (v) => { const n = Number.parseInt(v, 10); return n >= 1900 && n <= new Date().getFullYear() + 2 ? n : null; };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
// The database returns at most 1,000 rows at a time.
async function paged(q) { const out = []; for (let a = 0; a < 50000; a += 1000) { const p = must(await q(a)); out.push(...p); if (p.length < 1000) break; } return out; }
const must = ({ data, error }) => { if (error) throw error; return data; };

// ---- names -------------------------------------------------------------------------------------------------------------
const NAMES = { bmw: 'BMW', gmc: 'GMC', mini: 'MINI', ram: 'Ram', amgeneral: 'AM General', smart: 'smart', mercedesbenz: 'Mercedes-Benz', rollsroyce: 'Rolls-Royce', astonmartin: 'Aston Martin', alfaromeo: 'Alfa Romeo', landrover: 'Land Rover', harleydavidson: 'Harley-Davidson', mg: 'MG', ktm: 'KTM', amc: 'AMC', byd: 'BYD', vpg: 'VPG', srt: 'SRT', daf: 'DAF', mv: 'MV', bsa: 'BSA', uaz: 'UAZ', mclaren: 'McLaren', delorean: 'DeLorean', infiniti: 'Infiniti' };
export const makeName = (n) => { const s = String(n || '').trim(); return NAMES[key(s)] || (s === s.toUpperCase() ? s.toLowerCase().replace(/(^|[\s\-/.])([a-z])/g, (m, a, b) => a + b.toUpperCase()) : s); };

// ---- engines -----------------------------------------------------------------------------------------------------------
export function parseEngine(s) {
  const t = String(s || ''); const g = (r) => { const m = r.exec(t); return m ? Number(m.slice(1).find((x) => x !== undefined)) : null; };
  return { l: g(/(\d+(?:\.\d+)?)\s*(?:L\b|liter|litre)/i), cyl: g(/\b[VWIHL]-?(\d{1,2})\b|(\d{1,2})[\s-]*cyl/i), diesel: /diesel|power ?stroke|cummins|duramax|tdi/i.test(t), hybrid: /hybrid/i.test(t), ev: /electric(?!.*hybrid)|\bbev\b/i.test(t) && !/hybrid/i.test(t), turbo: /turbo|ecoboost|supercharg/i.test(t), blank: !t.trim() || t.trim() === '—' };
}
// 'yes' = same engine, 'no' = a different engine, 'unsure' = not enough detail. Never guesses 'yes'.
export function sameEngine(a, b) {
  if (key(a) && key(a) === key(b)) return 'yes';
  const x = parseEngine(a), y = parseEngine(b);
  if (x.blank || y.blank) return 'unsure';
  if (x.ev || y.ev) return x.ev && y.ev ? 'yes' : 'no';
  if (x.l && y.l && Math.abs(x.l - y.l) >= 0.05) return 'no';
  if (x.cyl && y.cyl && x.cyl !== y.cyl) return 'no';
  if (x.diesel !== y.diesel || x.hybrid !== y.hybrid) return x.l && y.l ? 'no' : 'unsure';
  return x.l && y.l && x.cyl && y.cyl && (x.turbo === y.turbo || x.diesel) ? 'yes' : 'unsure';
}

// ---- VIN ---------------------------------------------------------------------------------------------------------------
const VAL = Object.fromEntries([...'0123456789'].map((c, i) => [c, i]).concat([...'ABCDEFGH'].map((c, i) => [c, i + 1]), [...'JKLMN'].map((c, i) => [c, i + 1]), [['P', 7], ['R', 9]], [...'STUVWXYZ'].map((c, i) => [c, i + 2])));
const WT = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2];
export function checkVin(raw) {
  const vin = String(raw || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  if (vin.length !== 17) return { vin, ok: false, why: `A VIN has 17 characters; this has ${vin.length}. Older vehicles can be entered by hand.` };
  if (/[IOQ]/.test(vin)) return { vin, ok: false, why: 'A VIN never contains the letters I, O or Q. Check for 1 or 0.' };
  const r = [...vin].reduce((s, c, i) => s + VAL[c] * WT[i], 0) % 11;
  return { vin, ok: true, digit: vin[8] === (r === 10 ? 'X' : String(r)) };
}
// The serial number is masked: NHTSA only needs the pattern, so a customer's full VIN is never sent or cached.
export const vinPattern = (v) => v.slice(0, 8) + '*' + v.slice(9, 11) + (v[2] === '9' ? v.slice(11, 14) : '');
const drive = (d) => { const s = String(d || ''); if (!s) return null; if (/4WD|4x4|4-Wheel/i.test(s)) return '4WD'; if (/AWD|All-Wheel/i.test(s)) return 'AWD'; if (/FWD|Front/i.test(s)) return 'FWD'; if (/RWD|Rear|4x2|2WD/i.test(s)) return /4x2|2WD/i.test(s) && !/RWD|Rear/i.test(s) ? '2WD' : 'RWD'; return s.slice(0, 40); };
// NHTSA fills in cc from the rounded litres when it has nothing better (5.3 L -> "5300"). Only a figure that says more than the litres do is kept.
const ccOf = (l, cc) => { const c = Math.round(cc) || 0; return c > 0 && c !== Math.round(Math.round(Number(l) * 10) * 100) ? c : null; };
export function mapVpic(r) {
  const g = (k) => { const s = String(r?.[k] ?? '').trim(); return s && !/^not applicable$/i.test(s) ? s : null; };
  if (!g('Make')) return null;
  const l = Number(g('DisplacementL')) || null, cyl = Number(g('EngineCylinders')) || null, cfg = g('EngineConfiguration'), fuel = g('FuelTypePrimary'), el = g('ElectrificationLevel') || '';
  const ev = /^electric$/i.test(fuel || '') || /BEV/i.test(el), hyb = /PHEV|plug-in/i.test(el) ? 'Plug-in Hybrid' : /HEV|hybrid/i.test(el) ? 'Hybrid' : '';
  const turbo = /^yes/i.test(g('Turbo') || ''), sup = /super/i.test(g('OtherEngineInfo') || '');
  const shape = cyl ? (/^V/i.test(cfg || '') ? 'V' + cyl : cyl + '-Cylinder') : '';
  const engine = ev && !hyb ? 'Battery Electric' : [l ? l.toFixed(1) + 'L' : '', turbo ? 'Turbo' : '', shape, /diesel/i.test(fuel || '') ? 'Diesel' : '', hyb].filter(Boolean).join(' ') || null;
  let model = g('Model'); const series = g('Series'); if (model && series && /^[A-Z]?-?\d{2,4}(HD)?$/i.test(series) && !key(model).includes(key(series))) model += ' ' + series;
  const ts = g('TransmissionStyle'), sp = g('TransmissionSpeeds');
  return { year: yr(g('ModelYear')), make: makeName(g('Make')), model, trim: /\//.test(g('Trim') || '') ? null : g('Trim'), trimOptions: /\//.test(g('Trim') || '') ? g('Trim') : null, engine, displacementL: l ? Math.round(l * 10) / 10 : null, displacementCc: ccOf(l, Number(g('DisplacementCC'))), cylinders: cyl, engineConfig: cfg, engineCode: g('EngineModel'), fuel: hyb ? `${fuel || 'Gasoline'} / Electric` : fuel,
    aspiration: turbo ? 'Turbocharged' : sup ? 'Supercharged' : null, transmission: ts ? [sp ? sp + '-Speed' : '', ts].filter(Boolean).join(' ') : null, drivetrain: drive(g('DriveType')), body: g('BodyClass'), vehicleType: g('VehicleType') };
}
async function vpic(path) {
  const c = new AbortController(), t = setTimeout(() => c.abort(), 8000);
  try { const r = await fetch(VPIC + path, { signal: c.signal, headers: { accept: 'application/json' } }); if (!r.ok) throw new Error('HTTP ' + r.status); const j = await r.json(); if (!Array.isArray(j?.Results)) throw new Error('bad reply'); return j.Results; } finally { clearTimeout(t); }
}
async function decode(pattern, year) {
  const admin = adminClient(); let hit = null;
  if (admin) { const { data } = await admin.from('vin_decodes').select('data, fetched_at').eq('pattern', pattern).eq('model_year', year || 0).maybeSingle(); hit = data; }
  if (hit && Date.now() - new Date(hit.fetched_at) < 180 * 864e5) return { r: hit.data, cached: true };
  try {
    const [r] = await vpic(`DecodeVinValues/${encodeURIComponent(pattern)}?format=json${year ? '&modelyear=' + year : ''}`);
    const keep = {}; for (const [k, v] of Object.entries(r || {})) if (v !== '' && v !== null && k !== 'VIN' && k !== 'SuggestedVIN') keep[k] = v;
    if (admin && keep.Make) { if (hit) await admin.from('vin_decodes').update({ data: keep, fetched_at: new Date().toISOString() }).eq('pattern', pattern).eq('model_year', year || 0); else await admin.from('vin_decodes').insert({ pattern, model_year: year || 0, data: keep }); }
    return { r: keep, cached: false };
  } catch (e) { if (hit) return { r: hit.data, cached: true }; console.error('vPIC:', e?.message || e); throw httpError(502, 'The free VIN service did not answer. Enter the vehicle by hand, or try again in a minute.'); }
}

// ---- reference lists ---------------------------------------------------------------------------------------------------
async function models(db, year, make) {
  const k = key(make); const out = new Map(); const add = (name, src, sure) => { const s = txt(name, 80), q = key(s); if (s && !out.has(q)) out.set(q, { name: s, source: src, yearConfirmed: sure }); };
  for (const c of must(await db.from('vehicle_configs').select('model, base_model').eq('year', year).eq('make_key', k).limit(1000))) add(c.base_model || c.model, 'EPA', true);
  const mk = must(await db.from('vehicle_makes').select('id').eq('make_key', k).limit(1))[0]; let limited = false;
  if (mk && year >= 1996) {
    let done = must(await db.from('vehicle_model_fetches').select('models, fetched_at').eq('make_id', mk.id).eq('year', year).maybeSingle());
    const stale = done && year >= new Date().getFullYear() - 1 && Date.now() - new Date(done.fetched_at) > 30 * 864e5; const admin = adminClient();
    if ((!done || stale) && admin) try {
      const rows = await vpic(`GetModelsForMakeIdYear/makeId/${mk.id}/modelyear/${year}?format=json`); const seen = new Map(rows.filter((r) => r.Model_ID && r.Model_Name).map((r) => [r.Model_ID, String(r.Model_Name).slice(0, 120)]));
      if (seen.size) {
        const have = new Set(must(await admin.from('vehicle_models').select('model_id').eq('make_id', mk.id).limit(1000)).map((r) => r.model_id)); const fresh = [...seen].filter(([id]) => !have.has(id)).map(([model_id, name]) => ({ make_id: mk.id, model_id, name }));
        if (fresh.length) await admin.from('vehicle_models').insert(fresh);
        const hy = new Set(must(await admin.from('vehicle_model_years').select('model_id').eq('make_id', mk.id).eq('year', year).limit(1000)).map((r) => r.model_id)); const ny = [...seen.keys()].filter((id) => !hy.has(id)).map((model_id) => ({ make_id: mk.id, year, model_id }));
        if (ny.length) must(await admin.from('vehicle_model_years').insert(ny));
      }
      if (done) await admin.from('vehicle_model_fetches').update({ fetched_at: new Date().toISOString(), models: seen.size }).eq('make_id', mk.id).eq('year', year); else await admin.from('vehicle_model_fetches').insert({ make_id: mk.id, year, models: seen.size });
      done = { models: seen.size };
    } catch (e) { console.error('vPIC models:', e?.message || e); }
    const ids = must(await db.from('vehicle_model_years').select('model_id').eq('make_id', mk.id).eq('year', year).limit(1000)).map((r) => r.model_id);
    if (ids.length) for (const m of must(await db.from('vehicle_models').select('name').eq('make_id', mk.id).in('model_id', ids).limit(1000))) add(m.name, 'NHTSA', true);
    limited = !done;
  }
  if (mk && (year < 1996 || !out.size)) { limited = true; for (const m of must(await db.from('vehicle_models').select('name').eq('make_id', mk.id).limit(1000))) add(m.name, 'NHTSA', false); }
  return { models: [...out.values()].sort((a, b) => a.name.localeCompare(b.name, 'en', { numeric: true })), limited };
}
// The EPA and NHTSA name some vehicles differently ("Silverado K15 4WD" / "Silverado 1500"). This matches whole words only and never crosses weight classes: a 2500 never gets a 1500's engines.
export function configFits(row, model) {
  const words = String(row.model || '').split(/\s+/), k = key(model); for (let n = 1; n <= words.length; n++) if (key(words.slice(0, n).join('')) === k) return true;
  const m = /^(.+?)\s*(1500|2500|3500)(?:\s*HD)?$/i.exec(String(model || '').trim()); if (!m || key(row.base_model) !== key(m[1])) return false;
  const other = /\b(1500|2500|3500)\b/.exec(row.model); if (other) return other[1] === m[2]; return m[2] === '1500' && !/\bEV\b/i.test(row.model);
}
async function engines(db, year, make, model) {
  const mk = key(make), k = key(model), q = (m) => db.from('vehicle_configs').select('model, base_model, engine, transmission, drive, fuel, aspiration, displacement_l, cylinders, body').eq('year', year).eq('make_key', m);
  let rows = must(await q(mk).eq('base_key', k).limit(500)); if (!rows.length) rows = must(await q(mk).limit(1000)).filter((r) => configFits(r, model));
  if (!rows.length && mk === 'ram' && year <= 2012) rows = must(await q('dodge').limit(1000)).filter((r) => configFits(r, 'Ram ' + model)); // Ram was sold as Dodge until then, and the EPA still lists it there
  const by = new Map(); for (const r of rows) { if (!r.engine) continue; const e = by.get(r.engine) || by.set(r.engine, { engine: r.engine, displacementL: r.displacement_l === null ? null : Number(r.displacement_l), cylinders: r.cylinders, fuel: r.fuel, aspiration: r.aspiration, body: r.body, transmissions: [], drives: [] }).get(r.engine); for (const [a, v] of [['transmissions', r.transmission], ['drives', r.drive]]) if (v && !e[a].includes(v)) e[a].push(v); }
  return { engines: [...by.values()].sort((a, b) => (a.displacementL || 0) - (b.displacementL || 0)), source: rows.length ? 'EPA' : null };
}

// ---- the shop's own records ---------------------------------------------------------------------------------------------
const VCOLS = 'id, owner_id, year, make, model, trim, engine, drivetrain, transmission, color, vin, license_plate, plate_state, plate_history, mileage';
const plateKey = (p) => String(p || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
async function ownVehicles(db, vin, plate, match) {
  const found = must(await db.rpc('vi_find_vehicles', { p_vin: vin, p_plate: plate })).map((x) => (typeof x === 'string' ? x : x.id ?? x.vi_find_vehicles)); if (!found.length) return [];
  const rows = must(await db.from('vehicles').select(VCOLS).in('id', found)).map((v) => ({ v, why: match(v) })).filter((x) => x.why);
  const ids = [...new Set(rows.map((x) => x.v.owner_id).filter(Boolean))]; const names = ids.length ? new Map(must(await db.from('customers').select('id, name').in('id', ids)).map((c) => [c.id, c.name])) : new Map();
  return rows.slice(0, 25).map(({ v, why }) => ({ id: v.id, year: v.year, make: v.make, model: v.model, trim: v.trim, engine: v.engine, drivetrain: v.drivetrain, transmission: v.transmission, color: v.color, vin: v.vin, licensePlate: v.license_plate, plateState: v.plate_state, mileage: v.mileage, customer: names.get(v.owner_id) || null, match: why }));
}

// ---- specifications and filters -------------------------------------------------------------------------------------------
export const ITEMS = new Set('oil_viscosity oil_viscosity_alt oil_temp_note oil_capacity_with_filter oil_capacity_without_filter oil_oem_spec oil_class oil_diesel_spec oil_drain_torque oil_life_reset trans_id trans_type trans_fluid trans_oem_spec trans_drain_fill trans_total trans_note diff_front diff_front_capacity diff_rear diff_rear_capacity transfer_case transfer_case_capacity diff_oem_spec limited_slip axle coolant_spec coolant_capacity coolant_mix coolant_approved brake_fluid ps_fluid hydraulic_fluid def ac_type ac_capacity ac_oil wiper_driver wiper_passenger wiper_rear tire_pressure service_note'.split(' '));
export const CATS = ['oil', 'engine_air', 'cabin_air', 'fuel', 'diesel_fuel', 'fuel_water', 'transmission', 'hydraulic', 'other'];
const SRC = new Set(['oem', 'catalog', 'shop_verified', 'historical']);
const SCOLS = 'id, shop_id, year_from, year_to, make, model, engine, all_engines, item, value, note, source_type, source_ref, status, share_requested, created_at, verified_at';
const FCOLS = 'id, shop_id, category, brand, part_number, part_key, brand_key, year_from, year_to, make, model, engine, all_engines, qualifiers, source_type, source_ref, status, share_requested, created_at, verified_at';
const norm = (v) => String(v).toLowerCase().replace(/quarts?|qts?\b/g, 'qt').replace(/[^a-z0-9.]/g, '').replace(/(\.\d*?)0+(?=\D|$)/g, '$1').replace(/\.(?=\D|$)/g, '');
function judge(row, engine, modified) { // green / yellow for one record against one vehicle; null = it is for a different engine
  const m = row.all_engines ? 'yes' : row.engine ? sameEngine(row.engine, engine) : 'unsure'; if (m === 'no') return null;
  const why = []; if (row.status !== 'verified') why.push(row.source_type === 'historical' ? 'Used before. That is not proof it fits' : 'Not checked against a source yet');
  if (m === 'unsure') why.push(engine && engine !== '—' ? `Recorded for ${row.engine || 'an unstated engine'}. Confirm the engine` : 'This vehicle has no engine on file');
  if (row.qualifiers) why.push('Only fits: ' + row.qualifiers); if (modified) why.push('Engine swapped or modified. Factory data may not apply');
  return { status: row.status === 'verified' && m === 'yes' && !modified ? 'verified' : 'check', why, qualified: !!row.qualifiers };
}
async function specsFor(db, q) {
  const year = yr(q.year), make = key(q.make), model = key(q.model), engine = txt(q.engine), modified = q.modified === '1' || q.modified === true;
  if (!year || !make || !model) throw httpError(400, 'Year, make and model are needed');
  const f = (t, c) => db.from(t).select(c).eq('make_key', make).eq('model_key', model).lte('year_from', year).gte('year_to', year).is('superseded_at', null).order('created_at', { ascending: false }).limit(500);
  const [sp, fi, st] = await Promise.all([f('service_specs', SCOLS), f('filter_fitments', FCOLS), db.from('shop_filter_settings').select('*').limit(1)]);
  const specs = {}; for (const r of must(sp)) { const j = judge(r, engine, modified); if (j) (specs[r.item] = specs[r.item] || []).push({ id: r.id, value: r.value, note: r.note, sourceType: r.source_type, source: r.source_ref, shared: !r.shop_id, ...j, verifiedAt: r.verified_at }); }
  const items = {}; for (const [k, l] of Object.entries(specs)) { const v = l.filter((x) => x.status === 'verified'), use = v.length ? v : l; items[k] = new Set(use.map((x) => norm(x.value))).size > 1 ? { status: 'conflict', options: use } : { ...use[0], options: l }; }
  const filters = {}; const rows = must(fi); for (const r of rows) { const j = judge(r, engine, modified); if (j) (filters[r.category] = filters[r.category] || []).push({ id: r.id, brand: r.brand, partNumber: r.part_number, sourceType: r.source_type, source: r.source_ref, shared: !r.shop_id, ...j, verifiedAt: r.verified_at }); }
  const keys = [...new Set(rows.map((r) => r.part_key))];
  if (keys.length) for (const x of must(await db.from('filter_crossrefs').select('brand_key, part_key, alt_brand, alt_part_number, status, source_ref').in('part_key', keys).is('superseded_at', null).limit(500))) for (const l of Object.values(filters)) { const base = l.find((a) => key(a.brand) === x.brand_key && key(a.partNumber) === x.part_key); if (base && !l.some((a) => key(a.brand) === key(x.alt_brand) && key(a.partNumber) === key(x.alt_part_number))) { const good = x.status === 'verified' && base.status === 'verified'; l.push({ brand: x.alt_brand, partNumber: x.alt_part_number, source: x.source_ref, crossOf: `${base.brand} ${base.partNumber}`, status: good ? 'verified' : 'check', why: good ? base.why : ['Cross-reference not checked yet'], qualified: base.qualified }); } }
  const s = must(st)[0]; const settings = settingsOut(s);
  for (const [cat, l] of Object.entries(filters)) { const p = settings.brands[cat] || {}; const rank = (a) => (settings.prioritizePreferred ? (key(a.brand) === key(p.brand) && p.brand ? 0 : key(a.brand) === key(p.secondary) && p.secondary ? 1 : 2) : 0); for (const a of l) a.preferred = !!p.brand && key(a.brand) === key(p.brand); l.sort((a, b) => (a.status === b.status ? 0 : a.status === 'verified' ? -1 : 1) || rank(a) - rank(b)); }
  return { items, filters, settings };
}
const settingsOut = (s) => ({ brands: s?.brands || {}, prioritizePreferred: s?.prioritize_preferred ?? true, showAlternatives: s?.show_alternatives ?? true, checkStock: s?.check_stock ?? true, confirmSubstitutes: true });
function application(b) {
  const from = yr(b.yearFrom ?? b.year), to = yr(b.yearTo ?? b.yearFrom ?? b.year), make = txt(b.make, 60), model = txt(b.model, 80);
  if (!from || !to || to < from) return 'Enter valid years'; if (!make || !model) return 'Make and model are needed'; if (to - from > 40) return 'That year range is too wide';
  if (!SRC.has(b.sourceType)) return 'Say where this came from'; const status = b.verified === true ? 'verified' : 'needs_check', ref = txt(b.source, 300);
  if (status === 'verified') { if (b.sourceType === 'historical') return 'A part used before is not proof that it fits'; if (!ref || ref.length < 3) return 'Verified needs a source'; if (!txt(b.engine) && b.allEngines !== true) return 'Verified needs an engine, or a tick for all engines'; }
  return { year_from: from, year_to: to, make, model, engine: txt(b.engine), all_engines: b.allEngines === true, source_type: b.sourceType, source_ref: ref, status, share_requested: b.share === true };
}
function specRow(b) { const a = application(b); if (typeof a === 'string') return a; if (!ITEMS.has(b.item)) return 'Unknown specification'; const value = txt(b.value, 300); if (!value) return 'Enter a value'; if (/capacity|_total$|drain_fill$/.test(b.item) && !/\d/.test(value)) return 'A capacity needs a number'; if (/^oil_viscosity/.test(b.item) && !/^(\d{1,2}W-?\d{2}|SAE ?\d{2}|\d{2})\b/i.test(value)) return 'Enter a viscosity such as 5W-30'; return { ...a, item: b.item, value, note: txt(b.note, 300) }; }
function filterRow(b) { const a = application(b); if (typeof a === 'string') return a; if (!CATS.includes(b.category)) return 'Unknown filter type'; const brand = txt(b.brand, 60), pn = txt(b.partNumber, 60); if (!brand || !pn || !/\d/.test(pn)) return 'Brand and part number are needed'; return { ...a, category: b.category, brand, part_number: pn, qualifiers: txt(b.qualifiers, 200) }; }
const save = async (db, table, row, replaces) => { const { data, error } = await db.rpc('vi_save', { p_table: table, p_row: row, p_replaces: UUID.test(String(replaces || '')) ? replaces : null }); if (error) { if (error.code === '42501') throw httpError(403, /row-level/.test(error.message) ? 'Not permitted' : error.message); if (error.code === '23514') throw httpError(400, /constraint/.test(error.message) ? 'That record is not valid' : error.message); throw error; } return data; };

// ---- outside plate lookup (Auto.dev): built, OFF. It works only when the owner buys a plan, saves the key on the server AND sets PLATE_LOOKUP_ENABLED=true.
// Without both, no request is ever sent and nothing can be charged. The key never reaches the browser. Only the vehicle is read from the answer; anything about a person is dropped.
const plateOn = () => process.env.PLATE_LOOKUP_ENABLED === 'true' && !!process.env.AUTODEV_API_KEY;
export const plateProvider = () => (plateOn() ? { enabled: true } : { enabled: false, reason: 'Outside plate lookup is not switched on. This searches your own shop records only.' });
export const UNVERIFIED = 'Vehicle could not be verified. Please enter the VIN or select the vehicle manually.';
export async function plateToVin(plate, state, shopId, userId, io = {}) {
  const get = io.fetch || fetch, admin = io.admin || adminClient(); if (!plateOn() || !state || !admin) return null; const cap = Number(process.env.PLATE_LOOKUP_DAILY_LIMIT) || 25;
  const { count, error } = await admin.from('vehicle_lookups').select('id', { count: 'exact', head: true }).eq('shop_id', shopId).eq('kind', 'plate_external').gte('created_at', new Date(Date.now() - 864e5).toISOString()); if (error) return null; if ((count || 0) >= cap) return { limit: true };
  const { error: e2 } = await admin.from('vehicle_lookups').insert({ shop_id: shopId, user_id: userId, kind: 'plate_external' }); if (e2) return null;   // counted before asking: a paid request is never repeated without limit
  const c = new AbortController(), t = setTimeout(() => c.abort(), 8000); let r; try { const x = await get(`https://api.auto.dev/plate/${state}/${encodeURIComponent(plate)}`, { signal: c.signal, headers: { authorization: 'Bearer ' + process.env.AUTODEV_API_KEY, accept: 'application/json' } }); r = x.ok ? await x.json() : null; } catch { r = null; } finally { clearTimeout(t); }
  const v = checkVin(r?.vin); if (!r || !v.ok || !v.digit) return null; const g = (k, n) => txt(typeof r[k] === 'string' || typeof r[k] === 'number' ? r[k] : null, n);
  return { vin: v.vin, provider: { year: yr(r.year), make: g('make', 60), model: g('model', 80), trim: g('trim', 80), engine: g('engine', 80), transmission: g('transmission', 80), drivetrain: drive(g('drivetrain', 40)) } };
}

export async function handleVehicleIntel(req, res, db, shopId, user) {
  const q = req.query || {}, r = q.resource, get = req.method === 'GET', post = req.method === 'POST', b = post ? readBody(req) : {};
  res.setHeader('Cache-Control', 'no-store');
  if (r === 'makes' && get) { const rows = []; for (let i = 0; i < 10; i++) { const p = must(await db.from('vehicle_makes').select('id, name, types').gte('id', rows.length ? rows[rows.length - 1].id + 1 : 0).order('id').limit(1000)); rows.push(...p); if (p.length < 1000) break; } return res.status(200).json({ makes: rows.map((m) => ({ name: makeName(m.name), types: m.types })).sort((a, z) => a.name.localeCompare(z.name)) }); }
  if (r === 'models' && get) { const y = yr(q.year); if (!y || !key(q.make)) throw httpError(400, 'Year and make are needed'); return res.status(200).json(await models(db, y, q.make)); }
  if (r === 'engines' && get) { const y = yr(q.year); if (!y || !key(q.make) || !key(q.model)) throw httpError(400, 'Year, make and model are needed'); return res.status(200).json(await engines(db, y, q.make, q.model)); }
  if (r === 'vin' && post) {
    const v = checkVin(b.vin); if (!v.ok) throw httpError(400, v.why);
    const own = await ownVehicles(db, v.vin, null, (x) => (x.vin && x.vin.toUpperCase() === v.vin ? 'vin' : null));
    if (must(await db.rpc('vi_lookup_allowed', { p_kind: 'vin' })) !== true) throw httpError(429, 'Too many lookups. Wait a few minutes, or enter the vehicle by hand.');
    let d; try { d = await decode(vinPattern(v.vin), yr(b.year)); } catch (e) { if (own.length) return res.status(200).json({ vehicle: null, existing: own, warnings: [e.message] }); throw e; }
    const vehicle = mapVpic(d.r); const warnings = []; if (!v.digit) warnings.push('The check digit in this VIN does not add up. Compare it with the vehicle.');
    if (vehicle) { for (const [k, n] of [['year', 'year'], ['model', 'model'], ['engine', 'engine']]) if (!vehicle[k]) warnings.push(`NHTSA has no ${n} for this VIN. Fill it in by hand.`); if (vehicle.trimOptions) warnings.push(`NHTSA lists several trims for this VIN (${vehicle.trimOptions}). Check the badge.`); if (vehicle.engine && !(vehicle.cylinders || /electric/i.test(vehicle.engine))) warnings.push('Engine details are incomplete. Check them.'); }
    return res.status(200).json({ vin: v.vin, vehicle, existing: own, warnings: vehicle ? warnings : ['NHTSA has no information for this VIN. Enter the vehicle by hand.', ...warnings], source: 'NHTSA' });
  }
  if (r === 'plate' && post) {
    const p = plateKey(b.plate), st = /^[A-Z]{2}$/.test(String(b.state || '').toUpperCase()) ? b.state.toUpperCase() : null; if (p.length < 2 || p.length > 10) throw httpError(400, 'Enter a license plate');
    if (must(await db.rpc('vi_lookup_allowed', { p_kind: 'plate_shop' })) !== true) throw httpError(429, 'Too many lookups. Wait a few minutes.');
    const matches = await ownVehicles(db, null, p, (v) => { if (plateKey(v.license_plate) === p) return !st || !v.plate_state || v.plate_state === st ? 'plate' : 'other_state'; return (Array.isArray(v.plate_history) ? v.plate_history : []).some((h) => plateKey(h?.plate) === p) ? 'old_plate' : null; });
    let candidate = null, limited = false; if (!matches.length && plateOn()) { const o = await plateToVin(p, st, shopId, user.id); limited = !!o?.limit; if (o?.vin) { const d = await decode(vinPattern(o.vin), o.provider.year).catch(() => null), v = d && mapVpic(d.r), pv = o.provider, warnings = [];
      const x = {}; for (const k of ['year', 'make', 'model', 'trim', 'engine', 'transmission', 'drivetrain']) x[k] = v?.[k] || pv[k] || null; if (v) { if (pv.year && v.year && pv.year !== v.year) warnings.push(`The two sources disagree on the year (${v.year} or ${pv.year}).`); if (pv.make && v.make && key(pv.make) !== key(v.make)) warnings.push(`The two sources disagree on the make (${v.make} or ${pv.make}).`); } else warnings.push('NHTSA did not confirm this VIN. Compare every detail with the vehicle.');
      if (x.year && x.make && x.model) candidate = { ...(v || {}), ...x, vin: o.vin, licensePlate: p, plateState: st, warnings }; } }
    return res.status(200).json({ candidate, limited, matches: matches.sort((a, z) => (a.match === 'plate' ? 0 : 1) - (z.match === 'plate' ? 0 : 1)), external: plateProvider() });
  }
  if (r === 'specs' && get) return res.status(200).json(await specsFor(db, q));
  if (r === 'library' && get) {
    const f = (t, c) => db.from(t).select(c).is('superseded_at', null).order('created_at', { ascending: false }).limit(1000); const [s, i, m, own] = await Promise.all([f('service_specs', SCOLS), f('filter_fitments', FCOLS), db.rpc('vi_can_verify'), db.rpc('is_platform_owner')]);
    const mine = (x) => !x.shop_id || x.shop_id === shopId; const S = must(s), F = must(i); return res.status(200).json({ specs: S.filter(mine), filters: F.filter(mine), canVerify: m.data === true, platformOwner: own.data === true, review: own.data === true ? { specs: S.filter((x) => x.shop_id && x.share_requested), filters: F.filter((x) => x.shop_id && x.share_requested) } : null });
  }
  if (r === 'spec' && post) { const row = specRow(b); if (typeof row === 'string') throw httpError(400, row); return res.status(201).json({ id: await save(db, 'service_specs', row, b.replaces) }); }
  if (r === 'filter' && post) { const row = filterRow(b); if (typeof row === 'string') throw httpError(400, row); return res.status(201).json({ id: await save(db, 'filter_fitments', row, b.replaces) }); }
  if (r === 'crossref' && post) { const g = (k) => txt(b[k], 60); if (!g('brand') || !g('partNumber') || !g('altBrand') || !g('altPartNumber') || !SRC.has(b.sourceType)) throw httpError(400, 'Both brands and part numbers, and where this came from, are needed'); return res.status(201).json({ id: await save(db, 'filter_crossrefs', { brand: g('brand'), part_number: g('partNumber'), alt_brand: g('altBrand'), alt_part_number: g('altPartNumber'), source_type: b.sourceType, source_ref: txt(b.source, 300), status: b.verified === true ? 'verified' : 'needs_check' }, b.replaces) }); }
  if (r === 'share' && post) { // platform owner only: publish a shop's requested record to every shop. The database refuses anyone else.
    if ((await db.rpc('is_platform_owner')).data !== true) throw httpError(403, 'Not permitted'); const t = b.table === 'filter_fitments' ? b.table : 'service_specs'; if (!UUID.test(String(b.id))) throw httpError(400, 'Invalid record');
    const x = must(await db.from(t).select(t === 'service_specs' ? SCOLS : FCOLS).eq('id', b.id).eq('share_requested', true).maybeSingle()); if (!x) throw httpError(404, 'Not found'); if (x.status !== 'verified') throw httpError(400, 'Only verified records can be shared');
    const { id, shop_id, created_at, verified_at, part_key, brand_key, share_requested, ...row } = x; return res.status(201).json({ id: await save(db, t, { ...row, shared: true }) });
  }
  if (r === 'import' && post) { // the shop's own filter list. Preview first; nothing is written until commit is true.
    const rows = Array.isArray(b.rows) ? b.rows : []; if (!rows.length || rows.length > 1000) throw httpError(400, 'Send between 1 and 1,000 rows');
    const sig = (x) => [x.category, key(x.brand), key(x.part_number), x.year_from, x.year_to, key(x.make), key(x.model), key(x.engine)].join('|'); const have = new Set((await paged((a) => db.from('filter_fitments').select(FCOLS).is('superseded_at', null).order('id').range(a, a + 999))).map(sig)); const good = [], errors = []; let duplicates = 0;
    rows.forEach((x, i) => { const v = filterRow({ ...x, verified: false, share: false }); if (typeof v === 'string') return errors.push({ row: i + 1, error: v }); const s = sig(v); if (have.has(s)) return void duplicates++; have.add(s); good.push(v); });
    if (b.commit === true) for (const v of good) await save(db, 'filter_fitments', v);
    return res.status(200).json({ ready: good.length, duplicates, errors: errors.slice(0, 50), errorCount: errors.length, saved: b.commit === true ? good.length : 0 });
  }
  if (r === 'brands') {
    if (get) { const s = must(await db.from('shop_filter_settings').select('*').limit(1))[0]; return res.status(200).json({ settings: settingsOut(s), canEdit: (await db.rpc('vi_can_manage')).data === true }); }
    if (post) {
      if ((await db.rpc('vi_can_manage')).data !== true) throw httpError(403, 'Only the owner or a manager can change filter brands.');
      const brands = {}; for (const c of CATS) { const x = b.brands?.[c]; const p = txt(x?.brand, 60), s = txt(x?.secondary, 60); if (p || s) brands[c] = { ...(p ? { brand: p } : {}), ...(s ? { secondary: s } : {}) }; }
      const row = { brands, prioritize_preferred: b.prioritizePreferred !== false, show_alternatives: b.showAlternatives !== false, check_stock: b.checkStock !== false, updated_by: user.id, updated_at: new Date().toISOString() };
      const up = must(await db.from('shop_filter_settings').update(row).eq('shop_id', shopId).select('*')); const s = up.length ? up[0] : must(await db.from('shop_filter_settings').insert({ shop_id: shopId, ...row }).select('*').single()); return res.status(200).json({ settings: settingsOut(s), canEdit: true });
    }
  }
  if (r === 'details') {
    const C = 'vehicle_id, fuel, aspiration, displacement_l, cylinders, engine_config, engine_code, body, modified, modified_note, confirmed_source, confirmed_at';
    if (get) return res.status(200).json({ details: await paged((a) => db.from('vehicle_details').select(C).order('vehicle_id').range(a, a + 999)) });
    if (post) {
      if (!UUID.test(String(b.vehicleId))) throw httpError(400, 'Invalid vehicle'); const n = (v, lo, hi) => { const x = Number(v); return Number.isFinite(x) && x > lo && x <= hi ? x : null; };
      const row = { fuel: txt(b.fuel, 60), aspiration: txt(b.aspiration, 60), displacement_l: n(b.displacementL, 0, 99), cylinders: n(b.cylinders, 0, 24), engine_config: txt(b.engineConfig, 60), engine_code: txt(b.engineCode, 120), body: txt(b.body, 120), modified: b.modified === true, modified_note: txt(b.modifiedNote, 300), confirmed_source: ['vin', 'plate', 'existing', 'manual'].includes(b.confirmedSource) ? b.confirmedSource : 'manual', confirmed_at: new Date().toISOString(), updated_at: new Date().toISOString() };
      const up = must(await db.from('vehicle_details').update(row).eq('vehicle_id', b.vehicleId).select(C)); return res.status(200).json({ details: up.length ? up[0] : must(await db.from('vehicle_details').insert({ vehicle_id: b.vehicleId, shop_id: shopId, ...row }).select(C).single()) });
    }
  }
  throw httpError(get || post ? 404 : 405, get || post ? 'Not found' : 'Method not allowed');
}
