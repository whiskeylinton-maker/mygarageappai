// Supabase Edge Function "contact" -- public contact form for drivemetrik.com/contact.html.
// Public on purpose (no login): it only ADDS a message to contact_requests, using the server-side service key that
// Supabase provides to the function. It never returns data. Spam guards: honeypot, minimum fill time, size limits,
// allowed websites only, and at most 5 messages per sender per hour.
const URL_ = Deno.env.get('SUPABASE_URL')!;
const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ORIGIN_OK = /^https:\/\/((www\.)?drivemetrik\.com|mygarageappai-deploy-13-[a-z0-9-]+\.vercel\.app)$/;
const TOPICS = new Set(['sales', 'support', 'billing', 'other']);
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const clip = (v: unknown, n: number) => (typeof v === 'string' ? v.trim().slice(0, n) : '');

function reply(status: number, body: unknown, origin: string) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Cache-Control': 'no-store',
      ...(origin ? { 'Access-Control-Allow-Origin': origin, Vary: 'Origin' } : {}),
    },
  });
}

async function sha256(s: string) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('').slice(0, 32);
}

Deno.serve(async (req) => {
  const o = req.headers.get('origin') || '';
  const origin = ORIGIN_OK.test(o) ? o : '';
  if (req.method === 'OPTIONS') {
    return new Response(null, { status: origin ? 204 : 403, headers: origin ? {
      'Access-Control-Allow-Origin': origin, 'Access-Control-Allow-Methods': 'POST',
      'Access-Control-Allow-Headers': 'content-type', 'Access-Control-Max-Age': '86400', Vary: 'Origin' } : {} });
  }
  if (req.method !== 'POST') return reply(405, { error: 'Method not allowed' }, origin);
  if (!origin) return reply(403, { error: 'Please use the form on drivemetrik.com.' }, '');
  const raw = await req.text();
  if (raw.length > 20000) return reply(413, { error: 'Message is too long.' }, origin);
  let b: Record<string, unknown> = {};
  try { b = JSON.parse(raw || '{}'); } catch { /* empty */ }

  if (clip(b.website, 200) || (Number(b.elapsed) > 0 && Number(b.elapsed) < 2500)) return reply(200, { ok: true }, origin);

  const row: Record<string, unknown> = {
    name: clip(b.name, 100),
    shop_name: clip(b.shop, 120) || null,
    email: clip(b.email, 160).toLowerCase(),
    phone: clip(b.phone, 40) || null,
    topic: TOPICS.has(String(b.topic)) ? b.topic : 'other',
    message: clip(b.message, 4000),
    page: clip(b.page, 200) || null,
  };
  if (!row.name || !row.message) return reply(400, { error: 'Please fill in your name and a message.' }, origin);
  if (!EMAIL.test(String(row.email))) return reply(400, { error: 'Please enter a valid email address so we can reply.' }, origin);
  const ip = (req.headers.get('x-forwarded-for') || '').split(',')[0].trim() || 'unknown';
  row.sender_hash = await sha256(ip + '|drivemetrik-contact');

  const h = { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' };
  try {
    const since = new Date(Date.now() - 3600e3).toISOString();
    const c = await fetch(`${URL_}/rest/v1/contact_requests?select=id&sender_hash=eq.${row.sender_hash}&created_at=gte.${encodeURIComponent(since)}`,
      { method: 'HEAD', headers: { ...h, Prefer: 'count=exact' } });
    const n = Number((c.headers.get('content-range') || '').split('/')[1] || 0);
    if (n >= 5) return reply(429, { error: 'Too many messages from this connection. Please email drivemetrik@gmail.com.' }, origin);
    const r = await fetch(`${URL_}/rest/v1/contact_requests`, { method: 'POST', headers: { ...h, Prefer: 'return=minimal' }, body: JSON.stringify(row) });
    if (!r.ok) throw new Error('insert ' + r.status);
    return reply(200, { ok: true }, origin);
  } catch (e) {
    console.error('contact error', String(e));
    return reply(500, { error: 'Sorry, your message could not be sent. Please email drivemetrik@gmail.com.' }, origin);
  }
});
