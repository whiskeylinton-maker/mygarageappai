// Website traffic tests. Run by scripts/web-analytics.mjs on every build; any failure aborts the deployment. No network, database or Stripe.
import fs from 'node:fs';
const ok = (c, m) => { if (!c) throw new Error('web-analytics test FAILED: ' + m); };
const V = '11111111-1111-4111-8111-111111111111', S = '22222222-2222-4222-8222-222222222222';
const UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1';

export async function runWebAnalyticsTests(root = '.') {
  const out = [], lib = await import(new URL('file://' + fs.realpathSync(root + '/api/_lib/web-analytics.js')));
  const src = (o) => lib.classifySource({ ua: UA, ...o });
  for (const [o, want] of [
    [{ host: 'l.facebook.com' }, 'Facebook'], [{ host: 'm.facebook.com' }, 'Facebook'], [{ click: 'facebook' }, 'Facebook'], [{ ua: UA + ' [FBAN/FBIOS;FBAV/500]' }, 'Facebook'],
    [{ host: 'l.instagram.com' }, 'Instagram'], [{ ua: UA + ' Instagram 350.0' }, 'Instagram'], [{ click: 'facebook', host: 'l.instagram.com' }, 'Instagram'],
    [{ host: 'tiktok.com' }, 'TikTok'], [{ click: 'tiktok' }, 'TikTok'], [{ ua: UA + ' musical_ly_40' }, 'TikTok'], [{ host: 'google.com' }, 'Google'], [{ host: 'google.co.uk' }, 'Google'], [{ click: 'google' }, 'Google'],
    [{ utmSource: 'FB', host: 'google.com' }, 'Facebook'], [{ utmSource: 'tiktok' }, 'TikTok'], [{ utmSource: 'shop-newsletter' }, 'shop-newsletter'], [{ host: 'someforum.com' }, 'someforum.com'], [{ host: 'notfacebook.com' }, 'notfacebook.com'], [{}, 'Direct'],
  ]) ok(src(o) === want, `source ${JSON.stringify(o).slice(0, 90)} = ${src(o)}, expected ${want}`);
  out.push('19 referral-source rules (Facebook, Instagram, TikTok, Google, campaign tags, direct)');

  for (const u of ['', 'curl/8.0', 'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)', 'facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)', UA.replace('Safari', 'HeadlessChrome'), 'vercel-screenshot/1.0 Mozilla/5.0', 'Better Uptime Bot Mozilla/5.0 (Windows)']) ok(lib.isBot(u, false), 'bot not detected: ' + u);
  ok(lib.isBot(UA, true) && !lib.isBot(UA, false) && !lib.isBot(UA + ' [FBAN/FBIOS;FBAV/500]', false), 'automation flag or real browsers misread');
  out.push('bots, link previews, uptime checks and automated browsers are ignored; real and in-app browsers are kept');

  ok(lib.cleanTag('joe@shop.com') === null && lib.cleanTag('817-555-0100') === null && lib.cleanTag('fall_sale') === 'fall_sale' && lib.cleanTag('120210000000000001') === '120210000000000001' && lib.cleanTag('<b>x') === 'bx' && lib.cleanTag('x'.repeat(200)).length === 80, 'campaign tag cleaning');
  out.push('emails and phone numbers in campaign links are never stored');

  const real = globalThis.fetch, env = { ...process.env }; let calls = [];
  process.env.SUPABASE_URL = 'https://db.test'; process.env.SUPABASE_SERVICE_ROLE_KEY = 'secret-key-for-test';
  globalThis.fetch = async (u, o) => { calls.push({ u: String(u), p: JSON.parse(o.body).p }); return { ok: true, status: 200, json: async () => ({ ok: true, secret: 'x' }) }; };
  const run = async (body, headers = {}, method = 'POST') => { calls = []; const r = { h: {}, setHeader(k, v) { this.h[k] = v; }, status(c) { this.code = c; return this; }, json(b) { this.body = b; return this; }, end() { return this; } };
    await lib.handlePulse({ method, body, query: { view: 'pulse' }, headers: { host: 'www.drivemetrik.com', origin: 'https://www.drivemetrik.com', 'user-agent': UA, 'x-real-ip': '203.0.113.77', 'x-vercel-ip-country': 'US', 'x-vercel-ip-country-region': 'TX', 'x-vercel-ip-city': 'Fort%20Worth', ...headers } }, r); return r; };
  try {
    const view = { kind: 'view', visitor: V, session: S, page: 'home', device: 'mobile', referrer: 'l.facebook.com', utm_campaign: 'fall', name: 'Joe', email: 'joe@shop.com' };
    let r = await run(view), p = calls[0]?.p;
    ok(r.code === 200 && JSON.stringify(r.body) === '{}', 'a view is accepted and returns nothing');
    ok(p.city === 'Fort Worth' && p.region === 'TX' && p.country === 'US' && p.source === 'Facebook' && p.utm_campaign === 'fall', 'location and source');
    ok(!JSON.stringify(calls).includes('203.0.113.77') && !JSON.stringify(calls).includes('joe') && !JSON.stringify(calls).includes('Joe'), 'IP address or personal data reached the database');
    r = await run({ ...view, persistent: false }); ok(calls[0].p.city === null && calls[0].p.persistent === false, 'privacy mode keeps no city');
    r = await run({ ...view, referrer: 'www.drivemetrik.com' }); ok(calls[0].p.source === 'Direct' && calls[0].p.referrer === null, 'own pages are not a referral');
    r = await run({ ...view, referrer: 'checkout.stripe.com' }); ok(calls[0].p.referrer === null, 'coming back from checkout is not a referral');
    out.push('no IP address, name or email is ever sent to the database; location is city, state and country only');
    ok((await run(view, { origin: 'https://evil.test' })).code === 403 && !calls.length, 'other websites refused');
    ok((await run(view, { origin: undefined })).code === 403 && !calls.length, 'missing origin refused');
    ok((await run(view, { 'sec-fetch-site': 'cross-site' })).code === 403 && !calls.length, 'cross-site refused');
    ok((await run(view, { 'content-length': '9999' })).code === 413 && !calls.length, 'oversized refused');
    ok((await run({ ...view, visitor: "x'; drop table" })).code === 400 && !calls.length, 'bad id refused');
    ok((await run({ ...view, kind: 'paying' })).code === 400 && !calls.length, 'unknown kind refused');
    ok((await run(view, {}, 'GET')).code === 405 && !calls.length, 'reading through the collector refused');
    ok((await run({ kind: 'link', visitor: V, session: S, user: 'someone', owner: true })).body.retry && !calls.length, 'sign-in link without a valid login refused');
    r = await run(view, { 'user-agent': 'Googlebot/2.1 (+http://www.google.com/bot.html)' }); ok(r.body.off && calls[0].p.kind === 'bot', 'bot counted but not tracked');
    out.push('collector refuses other websites, oversized or malformed requests, reads, and unverified sign-in links');
    globalThis.fetch = async () => ({ ok: false, status: 404 }); ok((await run(view)).body.off, 'missing database update switches tracking off quietly');
    globalThis.fetch = async () => { throw new Error('down'); }; const ce = console.error; console.error = () => {}; try { ok((await run(view)).code === 200, 'an outage never reaches the page'); } finally { console.error = ce; }
    out.push('a database outage or missing update never breaks the website');
  } finally { globalThis.fetch = real; for (const k of ['SUPABASE_URL', 'SUPABASE_SERVICE_ROLE_KEY']) if (env[k] === undefined) delete process.env[k]; else process.env[k] = env[k]; }

  const db = (error, data) => ({ rpc: async () => ({ error, data }) }); let code = 0;
  try { await lib.trafficReport(db({ code: '42501' }), {}); } catch (e) { code = e.status; } ok(code === 403, 'database refusal becomes 403');
  ok((await lib.trafficReport(db({ code: 'PGRST202' }), {})).available === false, 'report before the update');
  const ow = fs.readFileSync(root + '/api/_lib/owner.js', 'utf8'), wt = fs.readFileSync(root + '/api/watchtower.js', 'utf8');
  ok(/is_platform_owner/.test(ow + wt) , 'owner check present'); 
  const gate = Math.max(ow.indexOf('is_platform_owner'), 0), at = ow.indexOf("part === 'traffic'"); ok(at > gate, 'traffic report must come after the owner check');
  out.push('reports are only reachable after the platform-owner check');

  const page = fs.readFileSync(root + '/public/index.html', 'utf8');
  for (const id of ['dm-pulse-js', 'dm-wt-js', 'dm-cc-js', 'dm-owner-js', 'dm-presence-js']) ok(page.split(`id="${id}"`).length === 2, id + ' appears once');
  for (const m of page.matchAll(/<script id="(dm-pulse-js|dm-wt-js)">([\s\S]*?)<\/script>/g)) new Function(m[2]);
  ok(!/service_role|sb_secret_|sk_live_|sk_test_/.test(page.slice(page.indexOf('id="dm-wt-css"'))), 'no keys in the page');
  for (const f of ['contact', 'terms', 'privacy', 'refund']) ok(fs.readFileSync(`${root}/public/${f}.html`, 'utf8').includes('dm-pulse-js'), f + ' counts visits');
  ok(fs.readFileSync(root + '/public/privacy.html', 'utf8').includes('Website statistics.'), 'privacy policy describes this');
  out.push('page scripts are valid, present once, contain no keys, and the privacy policy describes the tracking');
  return out;
}
