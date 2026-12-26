// Website traffic analytics: public collector + owner-only reports. Installed as api/_lib/web-analytics.js and routed from
// api/watchtower.js (?view=pulse) and api/_lib/owner.js (?view=owner&part=traffic), so no new serverless function is needed.
// The collector is write-only and returns nothing about anyone. It stores no IP address: the address is only turned into a
// one-way, daily-rotating hash for rate limiting.
import { createHmac } from 'node:crypto';
import { readBody, requireSession, httpError } from './supabase.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const BOT = /bot\b|bot[\/;_-]|crawl|spider|slurp|headless|lighthouse|pagespeed|pingdom|uptime|monitor|statuscake|gtmetrix|preview|facebookexternalhit|facebookcatalog|meta-external|embedly|whatsapp\/|telegram|curl|wget|python|axios|node-fetch|undici|okhttp|java\/|go-http|libwww|httpclient|scrapy|phantom|selenium|puppeteer|playwright|vercel-|ahrefs|semrush|gptbot|chatgpt|claude|perplexity|bytespider|dataforseo/i;
const KINDS = new Set(['view', 'beat', 'end', 'stage', 'link']);

export function isBot(ua, webdriver) { return !ua || ua.length < 20 || webdriver === true || BOT.test(ua); }

// Marketing labels only. Anything that looks like it carries a person (an email address or a phone number) is dropped.
export function cleanTag(v) {
  if (typeof v !== 'string') return null;
  const s = v.replace(/[\u0000-\u001f<>"'`]/g, '').trim().slice(0, 80);
  return !s || s.includes('@') || /\+?\d[\d\s().-]{8,}\d/.test(s) && !/^\d+$/.test(s) ? null : s;
}
export function cleanHost(v) {
  if (typeof v !== 'string') return null;
  const s = v.toLowerCase().replace(/^www\./, '').slice(0, 100);
  return /^[a-z0-9.-]+\.[a-z]{2,}$/.test(s) ? s : null;
}
const NAMES = [
  [/^(facebook|fb|meta)$|(^|\.)(facebook\.com|fb\.com|fb\.me|messenger\.com)$/, 'Facebook'],
  [/^(instagram|ig|insta)$|(^|\.)instagram\.com$/, 'Instagram'],
  [/^(tiktok|tt)$|(^|\.)tiktok\.com$/, 'TikTok'],
  [/^(google|adwords|googleads)$|(^|\.)google\.[a-z.]+$|^com\.google/, 'Google'],
  [/^(youtube|yt)$|(^|\.)(youtube\.com|youtu\.be)$/, 'YouTube'],
  [/^bing$|(^|\.)bing\.com$/, 'Bing'], [/(^|\.)yahoo\.com$|^yahoo$/, 'Yahoo'], [/(^|\.)duckduckgo\.com$/, 'DuckDuckGo'],
  [/^linkedin$|(^|\.)(linkedin\.com|lnkd\.in)$/, 'LinkedIn'], [/^(twitter|x)$|(^|\.)(twitter\.com|x\.com|t\.co)$/, 'X (Twitter)'],
  [/^(email|newsletter|gmail)$|^mail\./, 'Email'], [/^(qr|flyer|counter-card)$/, 'Flyer / QR code'],
];
const nameOf = (v) => { const s = (v || '').toLowerCase(); const m = s && NAMES.find(([re]) => re.test(s)); return m ? m[1] : null; };
// Priority: campaign tag, then ad click marker, then the website they came from, then the app they opened the link in.
export function classifySource({ utmSource, click, host, ua }) {
  if (utmSource) return nameOf(utmSource) || utmSource.slice(0, 40);
  if (click) { const c = { facebook: 'Facebook', instagram: 'Instagram', tiktok: 'TikTok', google: 'Google', bing: 'Bing' }[click];
    if (c === 'Facebook' && (nameOf(host) === 'Instagram' || /Instagram/i.test(ua || ''))) return 'Instagram';
    if (c) return c; }
  if (host) return nameOf(host) || host.slice(0, 40);
  if (/Instagram/i.test(ua || '')) return 'Instagram';
  if (/FBAN|FBAV|FB_IAB/i.test(ua || '')) return 'Facebook';
  if (/musical_ly|BytedanceWebview|TikTok/i.test(ua || '')) return 'TikTok';
  return 'Direct';
}
const own = (host, req) => !host || host === String(req.headers.host || '').toLowerCase().replace(/^www\./, '') || /(^|\.)(drivemetrik\.com|mygarageappai\.com)$/.test(host) || /(^|\.)stripe\.com$/.test(host);
const geo = (v, n) => { if (typeof v !== 'string' || !v) return null; try { v = decodeURIComponent(v); } catch { /* keep as sent */ } return v.replace(/[<>"\u0000-\u001f]/g, '').slice(0, n) || null; };

async function track(p) {
  const base = (process.env.SUPABASE_URL || '').replace(/\/+$/, ''), key = process.env.SUPABASE_SERVICE_ROLE_KEY || '';
  if (!base || !key) return { off: true };
  const r = await fetch(base + '/rest/v1/rpc/web_track', { method: 'POST', signal: AbortSignal.timeout(5000),
    headers: { apikey: key, authorization: 'Bearer ' + key, 'content-type': 'application/json' }, body: JSON.stringify({ p }) });
  if (r.ok) return await r.json();
  if (r.status === 404) return { off: true };                                   // analytics not installed in this database
  throw new Error('web_track ' + r.status);
}

// POST /api/watchtower?view=pulse   Never throws to the page: analytics must not be able to break the website.
export async function handlePulse(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Method not allowed' }); }
  const h = req.headers;
  let from = ''; try { from = new URL(h.origin || '').host; } catch { /* no origin */ }
  if (!from || from !== h.host || (h['sec-fetch-site'] && h['sec-fetch-site'] !== 'same-origin')) return res.status(403).json({ off: true });
  if (Number(h['content-length'] || 0) > 4096) return res.status(413).json({ off: true });
  let b; try { b = readBody(req) || {}; } catch { b = {}; }
  if (!KINDS.has(b.kind) || !UUID.test(String(b.visitor)) || !UUID.test(String(b.session))) return res.status(400).json({ off: true });
  try {
    const ua = String(h['user-agent'] || '');
    if (isBot(ua, b.webdriver === true)) { await track({ kind: 'bot' }); return res.status(200).json({ off: true }); }
    const ip = String(h['x-real-ip'] || h['x-forwarded-for'] || '').split(',')[0].trim();
    const rateKey = createHmac('sha256', (process.env.SUPABASE_SERVICE_ROLE_KEY || 'x') + new Date().toISOString().slice(0, 10)).update(ip || 'none').digest('hex').slice(0, 32);
    const p = { kind: b.kind, visitor: b.visitor, session: b.session, rateKey, page: typeof b.page === 'string' ? b.page.slice(0, 30) : null, engaged: b.engaged === true, resume: b.resume === true };
    if (b.kind === 'stage') p.stage = String(b.stage || '').slice(0, 20);
    if (b.kind === 'link') {
      const { db, user } = await requireSession(req);                             // 401 unless a valid login
      p.user = user.id;
      const { data } = await db.rpc('is_platform_owner'); p.owner = data === true;
    }
    if (b.kind === 'view') {
      p.persistent = b.persistent !== false; p.device = b.device;
      const host = cleanHost(b.referrer), ref = own(host, req) ? null : host;
      p.referrer = ref;
      for (const k of ['source', 'medium', 'campaign', 'term', 'content']) p['utm_' + k] = cleanTag(b['utm_' + k]);
      p.source = classifySource({ utmSource: p.utm_source, click: b.click, host: ref, ua });
      p.country = geo(h['x-vercel-ip-country'], 2); p.region = geo(h['x-vercel-ip-country-region'], 8);
      p.city = p.persistent ? geo(h['x-vercel-ip-city'], 80) : null;
    }
    const r = await track(p);
    return res.status(200).json({ ...(r.off ? { off: true } : {}), ...(r.expired ? { expired: true } : {}), ...(r.limited ? { limited: true } : {}) });
  } catch (e) {
    if (e?.status !== 401) console.error('web analytics:', e?.message || e);
    return res.status(200).json({ retry: true });
  }
}

const DATE = /^\d{4}-\d{2}-\d{2}$/;
// Called only from api/_lib/owner.js, after the platform-owner check. The database function checks the owner again.
export async function trafficReport(db, q) {
  const live = q.live === '1';
  const { data, error } = live ? await db.rpc('owner_web_live') : await db.rpc('owner_web_analytics', {
    p_from: DATE.test(q.from || '') ? q.from : null, p_to: DATE.test(q.to || '') ? q.to : null,
    p_grain: ['day', 'week', 'month', 'year'].includes(q.grain) ? q.grain : 'day' });
  if (error) {
    if (error.code === '42501') throw httpError(403, 'Not authorized.');
    if (['PGRST202', '42883', '42P01'].includes(error.code)) return { available: false, reason: 'Website traffic is not switched on yet: its database update has not been applied.' };
    if (['22007', '22008'].includes(error.code)) throw httpError(400, 'Invalid dates.');
    console.error('traffic report:', error.code || '', error.message || error);
    return { available: false, reason: 'Website traffic is unavailable right now.' };
  }
  return { available: true, ...data };
}
