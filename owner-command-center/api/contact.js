// POST /api/contact -- public contact form (drivemetrik.com/contact.html).
// Stores the message in the contact_requests table with the server-only service key; the browser never gets a key.
// Spam guards: hidden honeypot field, minimum fill time, size limits, and at most 5 messages per sender per hour.
import { createHash } from 'node:crypto';

const URL_ = process.env.SUPABASE_URL;
const KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const TOPICS = new Set(['sales', 'support', 'billing', 'other']);
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const clip = (v, n) => (typeof v === 'string' ? v.trim().slice(0, n) : '');

async function body(req) {
  if (req.body && typeof req.body === 'object') return req.body;
  if (typeof req.body === 'string') { try { return JSON.parse(req.body); } catch { return {}; } }
  let raw = '';
  for await (const c of req) { raw += c; if (raw.length > 20000) break; }
  try { return JSON.parse(raw || '{}'); } catch { return {}; }
}

async function rest(path, init = {}) {
  const r = await fetch(`${URL_}/rest/v1/${path}`, {
    ...init,
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json', ...(init.headers || {}) },
  });
  if (!r.ok) throw new Error(`database ${r.status}`);
  return r;
}

export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Method not allowed' }); }
  if (!URL_ || !KEY) return res.status(503).json({ error: 'Contact form is not available right now. Please email drivemetrik@gmail.com.' });
  const b = await body(req);

  // Bots: pretend success so they do not retry, but store nothing.
  if (clip(b.website, 200) || (Number(b.elapsed) > 0 && Number(b.elapsed) < 2500)) return res.status(200).json({ ok: true });

  const row = {
    name: clip(b.name, 100),
    shop_name: clip(b.shop, 120) || null,
    email: clip(b.email, 160).toLowerCase(),
    phone: clip(b.phone, 40) || null,
    topic: TOPICS.has(b.topic) ? b.topic : 'other',
    message: clip(b.message, 4000),
    page: clip(b.page, 200) || null,
  };
  if (!row.name || !row.message) return res.status(400).json({ error: 'Please fill in your name and a message.' });
  if (!EMAIL.test(row.email)) return res.status(400).json({ error: 'Please enter a valid email address so we can reply.' });

  const ip = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim() || 'unknown';
  row.sender_hash = createHash('sha256').update(ip + '|drivemetrik-contact').digest('hex').slice(0, 32);

  try {
    const since = new Date(Date.now() - 3600e3).toISOString();
    const r = await rest(`contact_requests?select=id&sender_hash=eq.${row.sender_hash}&created_at=gte.${encodeURIComponent(since)}`, {
      method: 'HEAD', headers: { Prefer: 'count=exact' },
    });
    const n = Number((r.headers.get('content-range') || '').split('/')[1] || 0);
    if (n >= 5) return res.status(429).json({ error: 'Too many messages from this connection. Please email drivemetrik@gmail.com.' });
    await rest('contact_requests', { method: 'POST', headers: { Prefer: 'return=minimal' }, body: JSON.stringify(row) });
    return res.status(200).json({ ok: true });
  } catch (e) {
    console.error('contact form error:', e?.message || e);
    return res.status(500).json({ error: 'Sorry, your message could not be sent. Please email drivemetrik@gmail.com.' });
  }
}
