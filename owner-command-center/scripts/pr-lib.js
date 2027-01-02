// Pricing, employee PIN sessions and price history. Runs inside /api/customers?resource=pricing because the hosting plan allows no further functions.
// Every rule here (who may see a cost, change a price, start a PIN session) is decided by the database. This file only passes the question on.
import { readBody, httpError } from './supabase.js';
const must = (r) => { if (r.error) throw r.error; return r.data; };
// Turns a refusal from the price rules into words the person can act on. Anything unexpected is passed through unchanged.
export function priceError(e) {
  const s = { '42501': 403, '22023': 400, '22P02': 400, '40001': 409, PT409: 409, '23514': 409, P0002: 404 }[e?.code]; if (!s) return null;
  return httpError(s, e.code === '22P02' || /^(new row|permission denied|null value)/i.test(e.message || '') ? (s === 403 ? 'Your role cannot do that.' : 'Check the prices and try again.') : e.message);
}
const N = (v) => (v === undefined || v === null || v === '' || !Number.isFinite(Number(v)) ? undefined : Number(v));
// One line of a job, invoice: only known fields go to the database, which checks that quantity x price (or hours x rate) matches the line total.
export function cleanLine(x) {
  const label = String(x?.label ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 120), price = Number(x?.price ?? 0), d = x?.detail && typeof x.detail === 'object' ? x.detail : {};
  if (!label || !Number.isFinite(price) || price < 0 || price > 100000) return null;
  const detail = {}; for (const k of ['qty', 'unit', 'hours', 'rate', 'discount', 'estHours']) { const n = N(d[k]); if (n !== undefined) { if (n < 0 || n > 100000) return null; detail[k] = n; } }
  if (d.partNumber) detail.partNumber = String(d.partNumber).slice(0, 60); if (d.reason) detail.reason = String(d.reason).slice(0, 200);
  if (d.ref && typeof d.ref === 'object' && ['svc', 'inv'].includes(d.ref.t)) detail.ref = { t: d.ref.t, id: String(d.ref.id).slice(0, 80) };
  const o = { label, kind: /^[a-z_]{1,20}$/.test(String(x?.kind)) ? x.kind : 'service', price: Math.round(price * 100) / 100, detail }; const c = N(x.cost); if (c !== undefined) { if (c < 0 || c > 100000) return null; o.cost = Math.round(c * 100) / 100; } return o;
}
export async function handlePricing(req, res, db, shopId) {
  const q = req.query || {}, a = String(q.do || ''); res.setHeader('Cache-Control', 'no-store');
  if (req.method === 'GET' && a === 'me') {
    const [role, perms, id, list] = (await Promise.all([db.rpc('current_shop_role'), db.rpc('shop_my_perms'), db.rpc('staff_employee'), db.rpc('staff_list')])).map(must);
    return res.status(200).json({ shopId, role, perms, list, staff: id ? list.find((x) => x.id === id) || { id, name: 'Staff', role: 'Technician' } : null });
  }
  if (req.method === 'GET' && a === 'history') {
    let r = db.from('price_changes').select('at, employee, role, scope, target, label, field, old_value, new_value, reason'); if (/^[a-z]{3,12}$/.test(String(q.scope || ''))) r = r.eq('scope', q.scope);
    return res.status(200).json({ rows: must(await r.order('at', { ascending: false }).limit(300)) });
  }
  if (req.method !== 'POST') throw httpError(405, 'Method not allowed'); const b = readBody(req);
  if (a === 'start') return res.status(200).json(must(await db.rpc('staff_start', { p_employee: b.employeeId == null ? null : String(b.employeeId).slice(0, 80), p_pin: String(b.pin ?? '') })));
  if (a === 'end') return res.status(200).json(must(await db.rpc('staff_end', { p_pin: String(b.pin ?? '') })));
  throw httpError(404, 'Not found');
}
