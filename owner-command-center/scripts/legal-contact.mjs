// scripts/legal-contact.mjs -- runs LAST in the build chain (after contact-email.mjs).
// 1) Writes /terms.html, /privacy.html, /refund.html and /contact.html from scripts/legal/*.body.html.
// 2) On the main page: "Contact" / "Contact Sales" open /contact.html instead of a mailto link, the checkout
//    agreement links the Terms, Refund & Cancellation Policy and Privacy Policy, and a small legal footer is added
//    to the marketing pages. Text/links only: no billing, price, database or permission code changes.
// Aborts the build if the page is not exactly what this step expects.
import fs from 'node:fs';
const fail = (m) => { throw new Error('legal-contact: ' + m); };
const DRAFT = process.env.DM_LEGAL_DRAFT_BANNER !== 'off'; // banner stays until the owner approves the wording
const css = fs.readFileSync('scripts/legal/_style.css', 'utf8');
// The contact form posts to the Supabase Edge Function "contact" of the SAME database this deployment uses
// (test database on previews, production database on production). Only the public project URL is used; no keys.
const SB = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
if (!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(SB)) fail('SUPABASE_URL is missing or unexpected');
const CONTACT_ENDPOINT = SB + '/functions/v1/contact';
const pages = { terms: 'Terms of Service', privacy: 'Privacy Policy', refund: 'Refund & Cancellation Policy', contact: 'Contact Us' };
const footer = '<footer><a href="/">Home</a><a href="/contact.html">Contact</a><a href="/terms.html">Terms</a><a href="/privacy.html">Privacy</a><a href="/refund.html">Refunds &amp; Cancellation</a><div style="margin-top:8px">© 2026 DriveMetrik · drivemetrik@gmail.com</div></footer>';
for (const [k, title] of Object.entries(pages)) {
  const body = fs.readFileSync(`scripts/legal/${k}.body.html`, 'utf8').split('__DM_CONTACT_ENDPOINT__').join(CONTACT_ENDPOINT);
  if (body.includes('__DM_')) fail(k + ' has an unfilled placeholder');
  if (body.length < 1500) fail(k + ' body too short');
  if (/linton|william|billy|mimosa|2025647|\bLLC\b|mygarageapp/i.test(body)) fail(k + ' contains private or outdated text');
  const draft = DRAFT && k !== 'contact' ? '<div class="draft">Draft — this page is being reviewed and may change before it is final.</div>' : '';
  const html = `<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${title.replace('&', '&amp;')} — DriveMetrik</title><meta name="description" content="DriveMetrik ${title.replace('&', 'and')}"><style>${css}</style></head><body><header><a class="logo" href="/">Drive<span>Metrik</span></a><nav><a href="/">Home</a><a href="/contact.html">Contact</a></nav></header><main>${draft}${body}</main>${footer}</body></html>`;
  fs.writeFileSync(`public/${k}.html`, html);
}

const f = 'public/index.html';
const before = fs.readFileSync(f, 'utf8');
let s = before;
const swap = (from, to, label) => { const n = s.split(from).length - 1; if (n !== 1) fail(`${label}: expected 1 match, found ${n}`); s = s.replace(from, to); };
swap("if(page==='support'){ window.location.href='mailto:drivemetrik@gmail.com'; return; }",
     "if(page==='support'){ window.location.href='/contact.html'; return; }", 'contact link');
swap('and to the billing and cancellation terms above.</span>',
     'and to the billing and cancellation terms above, the <a href="/terms.html" target="_blank" rel="noopener">Terms of Service</a>, the <a href="/refund.html" target="_blank" rel="noopener">Refund &amp; Cancellation Policy</a> and the <a href="/privacy.html" target="_blank" rel="noopener">Privacy Policy</a>.</span>', 'checkout agreement');
const FOOT = `
<script id="dm-legal-footer-20261222">
(function(){
  if(typeof renderLandingPage!=='function') return;
  var orig=renderLandingPage;
  renderLandingPage=function(){
    return orig.apply(this,arguments)+'<div style="text-align:center;padding:22px 12px 30px;font-size:12.5px;color:var(--text-low);border-top:1px solid var(--border-subtle);margin-top:24px;"><a href="/contact.html" style="color:var(--text-mid);margin:0 9px;">Contact</a><a href="/terms.html" style="color:var(--text-mid);margin:0 9px;">Terms</a><a href="/privacy.html" style="color:var(--text-mid);margin:0 9px;">Privacy</a><a href="/refund.html" style="color:var(--text-mid);margin:0 9px;">Refunds &amp; Cancellation</a><div style="margin-top:6px;">© 2026 DriveMetrik · drivemetrik@gmail.com</div></div>';
  };
})();
</script>
`;
const end = s.lastIndexOf('</body>');
if (end < 0) fail('no </body>');
s = s.slice(0, end) + FOOT + s.slice(end);
if (!s.includes("renderLandingPage(){")) fail('renderLandingPage not found');
if (s.length < before.length) fail('page shrank');
fs.writeFileSync(f, s);
console.log('legal-contact ok: 4 pages written' + (DRAFT ? ' (draft banner on)' : '') + ', contact link, checkout agreement and footer updated');
