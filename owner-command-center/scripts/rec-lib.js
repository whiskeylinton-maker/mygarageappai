// Saved shop records (team, time clock, estimates, inspections, fleet, follow-ups, settings). Runs inside /api/customers?resource=records because the hosting
// plan allows no further functions. The shop, role, plan and version checks are made by the database, never by the browser.
import { readBody, httpError } from './supabase.js';
const KINDS = new Set(['employees', 'timeclock', 'commissionLog', 'activityLog', 'estimates', 'followUps', 'fleets', 'fleetVehicles', 'fleetInvoices', 'fleetEmailLog', 'partsRequests', 'purchaseOrders', 'jobExtras', 'photos', 'settings']);
const ID = /^[A-Za-z0-9_.:-]{1,80}$/, PAGE = 200, MAX = 2500000;
export async function handleRecords(req, res, db, shopId) {
  const q = req.query || {}; res.setHeader('Cache-Control', 'no-store');
  if (req.method === 'GET' && q.photo !== undefined) {
    if (!ID.test(String(q.photo))) throw httpError(400, 'Invalid request.');
    const { data, error } = await db.from('shop_records').select('data').eq('kind', 'photos').eq('id', q.photo).is('archived_at', null).maybeSingle(); if (error) throw error;
    if (!data) throw httpError(404, 'Photo not found'); return res.status(200).json({ data: data.data });
  }
  if (req.method === 'GET') { // everything, or only what changed since a time; pages stay well under the hosting response limit
    const role = await db.rpc('current_shop_role'); if (role.error) throw role.error;
    const now = new Date().toISOString(), from = Math.max(0, parseInt(q.offset, 10) || 0); let s = null;
    if (q.since) { const d = new Date(q.since); if (Number.isNaN(+d)) throw httpError(400, 'Invalid request.'); s = d.toISOString(); }
    let r = db.from('shop_records').select('kind, id, data, rev, archived_at, created_at').neq('kind', 'photos');
    r = s ? r.gte('updated_at', s) : r;
    const { data, error } = await r.order('created_at').order('kind').order('id').range(from, from + PAGE - 1); if (error) throw error;
    const rows = []; let size = 0;
    for (const x of data) { const o = { kind: x.kind, id: x.id, rev: x.rev, ...(x.archived_at ? { archived: true } : { data: x.data }) }; size += JSON.stringify(o).length; if (rows.length && size > MAX) break; rows.push(o); }
    return res.status(200).json({ shopId, role: role.data, now, rows, next: rows.length < data.length || data.length === PAGE ? from + rows.length : null });
  }
  if (req.method !== 'POST') throw httpError(405, 'Method not allowed');
  const list = readBody(req).rows; if (!Array.isArray(list) || !list.length || list.length > 100) throw httpError(400, 'Send 1 to 100 records.');
  const p = list.map((x) => { if (!x || !KINDS.has(x.kind) || !ID.test(String(x.id)) || !x.data || typeof x.data !== 'object' || Array.isArray(x.data)) throw httpError(400, 'Invalid record.');
    if (x.kind === 'photos' && !/^data:image\/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$/.test(String(x.data.src || ''))) throw httpError(400, 'That photo type is not supported.');
    return { kind: x.kind, id: String(x.id), data: x.data, rev: Number.isInteger(x.rev) ? x.rev : 0, archived: x.archived === true }; });
  const { data, error } = await db.rpc('shop_records_save', { p });
  if (error) { if (error.code === '42501') throw httpError(403, error.message); if (['22023', '23514', '22P02'].includes(error.code)) throw httpError(400, error.code === '22023' ? error.message : 'A record is too large or not valid.'); throw error; }
  return res.status(200).json({ results: data });
}
