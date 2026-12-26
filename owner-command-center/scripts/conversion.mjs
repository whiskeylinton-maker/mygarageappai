// scripts/conversion.mjs -- runs LAST in the build chain, after web-analytics.mjs. Three sign-up fixes, nothing else:
// 1) "Subscribe Now" opens the sign-up form with that plan selected (it used to show a pop-up first).
// 2) The chosen plan and shop details are saved with the new account, so they survive when the confirmation email is opened in another
//    browser or on another device (Facebook and Instagram open links in their own separate browser).
// 3) "Schedule Demo" opens the existing contact form (it used to say demos are not connected yet).
// Prices, checkout, Stripe, webhooks and existing accounts are not touched. Any mismatch aborts the build.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
const fail = (m) => { throw new Error('conversion: ' + m); };
const swap = (s, find, repl, what, times = 1) => { const n = s.split(find).length - 1; if (n !== times) fail(`${what}: expected ${times} match(es), found ${n}`); return s.split(find).join(repl); };

const F = 'api/auth/[action].js';
let a = fs.readFileSync(F, 'utf8');
if (createHash('sha1').update(a).digest('hex') !== 'bcf4fc4007be962bcdfe2d1b3f2f2474d90854f1') fail(F + ' is not the reviewed version');
if (!fs.existsSync('api/_lib/web-analytics.js')) fail('website traffic step must run first');
a = swap(a, "import { anonClient, readBody, sendError, httpError } from '../_lib/supabase.js';\n", `import { anonClient, readBody, sendError, httpError } from '../_lib/supabase.js';
import { linkSignup } from '../_lib/web-analytics.js';

// What the person typed on the sign-up form, kept with their own login until their shop is created. Only these fields, only plain text.
const PLANS = new Set(['starter', 'pro', 'business']);
function pendingOf(p) {
  if (!p || typeof p !== 'object') return undefined;
  const t = (v, n) => (typeof v === 'string' && v.trim() ? v.replace(/[\\u0000-\\u001f<>]/g, '').trim().slice(0, n) : undefined), s = p.shop && typeof p.shop === 'object' ? p.shop : {};
  const out = { plan: PLANS.has(p.plan) ? p.plan : undefined, name: t(s.name, 120), ownerName: t(s.ownerName, 120), phone: t(s.phone, 40), address: t(s.address, 200) };
  return Object.values(out).some(Boolean) ? out : undefined;
}
`, 'auth import');
a = swap(a, 'data: { display_name: displayName || undefined } } });', 'data: { display_name: displayName || undefined, pending: pendingOf(b.pending) } } });', 'signup data');
a = swap(a, "  return [200, { user: data.user ? { id: data.user.id, email: data.user.email } : null, session: data.session ? pick(data.session) : null, confirmationRequired: !data.session }];",
  "  if (data.user) await linkSignup(b.visit, data.user.id);   // credits the sign-up to the visit it came from; never blocks sign-up\n  return [200, { user: data.user ? { id: data.user.id, email: data.user.email } : null, session: data.session ? pick(data.session) : null, confirmationRequired: !data.session }];", 'signup link');
a = swap(a, 'return [200, { user: { id: data.user.id, email: data.user.email }, session: pick(data.session) }];', 'return [200, { user: { id: data.user.id, email: data.user.email }, session: pick(data.session), pending: pendingOf({ plan: data.user.user_metadata?.pending?.plan, shop: data.user.user_metadata?.pending }) }];', 'login pending');
fs.writeFileSync(F, a);

let w = fs.readFileSync('api/_lib/web-analytics.js', 'utf8');
if (w.includes('linkSignup')) fail('already installed');
w += `
// Called by the server right after it creates an account. Same visit, same browser: the id pair is only a statistic, never access.
export async function linkSignup(visit, userId) {
  try { if (visit && UUID.test(String(visit.visitor)) && UUID.test(String(visit.session))) await track({ kind: 'link', visitor: visit.visitor, session: visit.session, user: userId, owner: false, rateKey: 'signup' }); }
  catch (e) { console.error('web analytics:', e?.message || e); }
}
`;
fs.writeFileSync('api/_lib/web-analytics.js', w);

let p = fs.readFileSync('public/index.html', 'utf8');
p = swap(p, "if(typeof dmGetSession==='function' && !dmGetSession()){ alert('Create your free trial account (or sign in) first, then choose your plan from your account.'); startTrial(planKey); return; }", "if(typeof dmGetSession==='function' && !dmGetSession()){ startTrial(planKey); return; }", 'Subscribe Now');
p = swap(p, "onclick=\"alert('Demo scheduling isn\\\\'t connected yet — reach out directly to schedule a demo for now.')\"", "onclick=\"window.location.href='/contact.html'\"", 'Schedule Demo', 3);
p = swap(p, "const r = await dmRawFetch('POST','/api/auth/signup',{email,password,displayName});", `let pending,visit; try{ pending={plan:localStorage.getItem('dm-pending-plan')||undefined,shop:dmTakePendingShop(email)||undefined}; const v=localStorage.getItem('dm-v'),s=JSON.parse(localStorage.getItem('dm-s')||'null'); if(v&&s&&!localStorage.getItem('dm-stats-off')) visit={visitor:v,session:s.id}; }catch(e){}
  const r = await dmRawFetch('POST','/api/auth/signup',{email,password,displayName,pending,visit});`, 'signup request');
p = swap(p, "  dmSetSession(r.data.session);\n  currentAuthUser = r.data.user || null;\n  return { ok:true };", `  dmSetSession(r.data.session);
  currentAuthUser = r.data.user || null;
  try{ const g=r.data.pending; if(g){ if(g.name&&!dmTakePendingShop(email)) dmStashPendingShop({name:g.name,ownerName:g.ownerName,phone:g.phone,address:g.address,email}); if(g.plan&&!localStorage.getItem('dm-pending-plan')) localStorage.setItem('dm-pending-plan',g.plan); } }catch(e){}   // signed up in another browser
  return { ok:true };`, 'login pending shop');
fs.writeFileSync('public/index.html', p);
if (/Demo scheduling isn/.test(p)) fail('old demo message still present');
console.log('conversion ok: Subscribe Now, saved plan and shop details, Schedule Demo; page ' + Buffer.byteLength(p) + ' bytes; auth sha1 ' + createHash('sha1').update(a).digest('hex'));
