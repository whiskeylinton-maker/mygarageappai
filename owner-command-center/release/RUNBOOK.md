# DriveMetrik release & rollback runbook

**Production:** Vercel project `mygarageappai-deploy-13` (`prj_BIwkwPALPyDIMy2DEjzLUJMluZyN`), domain `www.drivemetrik.com` (the apex redirects to www).
**Source of truth for what is live:** `production-manifest.json`, which lists every source file of the live deployment by SHA1. GitHub `main` is an older snapshot and is NOT what production runs.

## Redeploy the recorded release (e.g. after changing an environment variable)
Environment variables only take effect on a new build.
1. `node owner-command-center/tools/deploy-request.mjs preview > req.json` builds the request; it checks the inline files' SHA1s first.
2. Create the deployment with that body (Vercel connector `create_deployment`, or `POST /v13/deployments`). Build logs must show `build ok`, `owner ok`, `command-center ok` and the command-center tests.
3. Check the preview, then repeat with `production`.

## Roll back
In Vercel → Deployments, **Promote** the previous production deployment. This is instant and doesn't rebuild.
- Before the Command Center: `dpl_7iiDpuTrUswM2dJBPAH2RWGQGFyE`
- Same code, without `SUPABASE_SERVICE_ROLE_KEY`: `dpl_HEozbGrfqd7zpK3212SarRXRXWTj`
- Built 2026-12-20, never served on the domain: `dpl_37LkCvjZkna1d2zNba75ZuJfkTYz`. This is an exact redeploy of `dpl_HEozbGrfqd7zpK3212SarRXRXWTj` (same 122 files, every build step and test passed) after `SUPABASE_SERVICE_ROLE_KEY` was added (Production only, Sensitive) so the Stripe webhook can activate paid shops.
- Current (2026-12-20, promoted): `dpl_BCrw6iKwVNmrFjRxWvSBHShiwdtV`. Same 122 files plus the full-screen layout step (`scripts/fetch-layout.mjs` pins `scripts/layout.mjs` + `scripts/layout-ui.html` at commit `1f2e967`). Every build step and test passed; the live page is byte-identical to the page tested at 6 screen sizes.
- Note: production domain auto-assignment was off (the domain was still on `dpl_HEoz…`), so `dpl_BCrw…` was promoted explicitly. To undo only the layout: promote `dpl_HEozbGrfqd7zpK3212SarRXRXWTj` (same code before the layout). It also runs without `SUPABASE_SERVICE_ROLE_KEY`, because it was built before that key was added.

Database objects added by `20261122_owner_live_presence` can stay when rolling back the site; the rollback SQL is in `supabase/`.

## Make a change safely
Every build step verifies the files it edits by hash and aborts on any mismatch. Add a new `scripts/*.mjs` step (see `scripts/command-center.mjs`), never hand-edit `public/index.html`, then update this manifest from the new deployment's file list.

## Required production environment variables
`SUPABASE_URL`, `SUPABASE_ANON_KEY`, **`SUPABASE_SERVICE_ROLE_KEY`** (webhook → database; without it no paid shop is ever activated), `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET` (for `we_1UUQXlEPcevq976K13sC8RTI` → `https://www.drivemetrik.com/api/stripe-webhook`), `STRIPE_PRICE_STARTER/PRO/BUSINESS`, `STRIPE_COUPON_FIRST_MONTH_50`.

## 2026-12-21 — Contact email fix (live)
- Live: `dpl_81fne8jtmFfKc4cof7KWT9NNBWPM` (owner approved "Put email fix live"). Same files as `dpl_BPSGu19qLFVGyWj3pGNu5Dg3osSu`
  plus `scripts/contact-email.mjs` as the last build step: 5 contact links -> drivemetrik@gmail.com, old brand text removed.
  Verified: served page == previous live page with only those text swaps.
- Rollback: promote `dpl_BPSGu19qLFVGyWj3pGNu5Dg3osSu` (previous live).

## 2026-12-22 — Legal pages + contact form (PREVIEW ONLY, not live)
- Preview: `dpl_E7mu5ick53Tnc9ougM2FPb8n59c5` = live `dpl_81fne8…` files + `scripts/fetch-legal.mjs` (pins commit 98a85fc) + `scripts/legal-contact.mjs` as the last build steps.
  Adds /terms.html, /privacy.html, /refund.html (with a "Draft" banner), /contact.html; Contact/Contact Sales open /contact.html;
  checkout agreement links the three policies; small legal footer on marketing pages. Verified: preview page == live page + only these edits.
- Contact form posts to the Supabase Edge Function `contact` of the deployment's own database (`SUPABASE_URL` at build time).
  Not a Vercel function: the Hobby plan allows max 12 and all 12 are used (a 13th failed the build).
- Test DB (rtzl…): table `contact_requests` + function `contact` deployed. Production DB: NOT yet — needs owner approval:
  1) apply `supabase/20261222_contact_requests.sql`, 2) deploy `supabase/functions/contact` (verify_jwt off), 3) production build + promote.
- To remove the draft banner: build with env `DM_LEGAL_DRAFT_BANNER=off`.

## 2026-12-23 — Legal pages + contact form LIVE
- Owner approved ("Put pages live", "Finish going live"). Production DB: `contact_requests` table applied, Edge Function `contact` deployed (verify_jwt off).
- Live: `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2` (same files as preview `dpl_E7mu…`). Verified before promote: served page == previous live page + only the intended edits; contact form posts to the production database's function.
- Rollback: promote `dpl_81fne8jtmFfKc4cof7KWT9NNBWPM` (previous live). The table and function can stay.
- Contact messages: Supabase (DriveMetrik project) → Table Editor → `contact_requests`.

## 2026-12-23 — Removed 2 extra internal test accounts (owner approved)
- Deleted the "THE GARAGE" test shop and the duplicate "DRIVEMETRIK OWNER" shop (Oct 15), plus their two sign-in accounts. Neither had Stripe data.
- Kept: the single platform-owner account and its DRIVEMETRIK OWNER shop (complimentary, Owner Analytics).
- Private backup of every deleted row: `private_backup.deleted_accounts_20261223` (not exposed to the API). Drop it once no longer needed.

## 2026-12-26 — Website traffic analytics (PREVIEW ONLY, not live)
- Preview: `dpl_CQc3jHji9SEMSXcc1Xo4XVBtHmri` = live `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2` files + `scripts/fetch-wa.mjs` (pins commit 0e0ba85) + the last two lines of `scripts/build-chain.sh`.
  Adds the visitor counter to the public pages, a Website Traffic section in Owner Analytics, and a "Website statistics" paragraph (with opt-out) in the privacy policy.
  No new Vercel function: `api/watchtower.js?view=pulse` (collector) and `?view=owner&part=traffic` (owner report). Stripe, checkout, signup and shop code are unchanged.
- Test database (rtzl…): migration `web_analytics` applied. Production database: NOT yet, needs owner approval.
- Go live: 1) apply `supabase/20261226_web_analytics.sql` to production, 2) redeploy the preview's files with target production, 3) check the build log, 4) promote.
- Rollback: promote `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2` (instant; tables can stay). To stop collecting without a deploy: `revoke execute on function public.web_track(jsonb) from service_role;`.
  To remove everything, including collected data: `supabase/rollback_20261226_web_analytics.sql`.
- Tests: `testing/web-analytics/` (22 database checks, 21 browser checks) and `scripts/wa-tests.mjs` (8 groups, run on every build).
- Known limits: registration submit and the signed-in owner screen were tested locally against the live page, not on the preview (no test login exists there).

## 2026-12-26 — Website traffic migration made purely additive (production still NOT changed)
- Production migration was declined at the confirmation. The file was rewritten: no DELETE/DROP/TRUNCATE, no scheduled job, no "on delete" rules, no link to any existing table.
- Verified on a full local restore of production (39/39 tables identical), before and after, plus full rollback. Applied to drivemetrik-test as `web_analytics_additive` (the first version was moved to schema `web_analytics_v1`).
- Backup: 39 tables copied to `private_backup.b20261226_*` in production (not reachable from the website), plus an export kept by the owner. The export is private: never commit it.
- Cleaning up records older than 25 months is a separate future change (due before January 2029).

## 2026-12-26 — Release candidate: traffic + sign-up fixes (PREVIEW ONLY, production NOT changed)
- Preview: `dpl_9tniZ5ZToR4hby3zoquQrNoESLyg` = live `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2` files + `scripts/fetch-wa.mjs` (pins f618414) + `scripts/fetch-conversion.mjs` (pins 2a01111). Supersedes the earlier traffic preview.
- Sign-up fixes: Subscribe Now opens sign-up with the plan selected; plan and shop details are kept when the confirmation email is opened on another device; Schedule Demo opens the contact form.
- Tests: customer journey 74/74 (live code: 69 pass, 5 fail, all fixed here). Run locally with the real server code and database rules; the login service and Stripe were stand-ins. Hosted preview: 7/7 browser checks and correct rows in the test database.
- Email: Supabase's built-in sender (measured on drivemetrik-test) allows 2 emails an hour for the whole site; further sign-ups get HTTP 429 and no account. Production's sender setting must be checked in the dashboard. Fix: custom SMTP, then raise the email rate limit.
- Go live (owner approval needed for each): 1) apply `supabase/20261226_web_analytics.sql`, 2) production build of the same files, 3) check log for `web-analytics ok` and `conversion ok`, 4) promote.
- Rollback: promote `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2`. The new tables can stay.
- Recovery: the export restores all 39 tables, but not passwords or sign-in accounts. After a total loss, recreate the owner sign-in with the same user ID (the owner lock depends on it) and have users reset passwords.

## 2026-12-26 — Vehicle intelligence (PREVIEW ONLY, production NOT changed)
- Branch `feature/vehicle-intelligence`. Preview: `dpl_2RxBGNgQcXnGF1YQQGL21iCPut5y` = the traffic + sign-up release candidate plus `scripts/fetch-vi.mjs` (pins 8e0c929) and `scripts/vehicle-intel.mjs`. Uses the testing database.
- Adds 12 new tables, no change to existing ones: `supabase/20261227_vehicle_intelligence.sql`. No new Vercel function (`/api/vehicles?resource=...`), no paid service, no new keys.
- Removes from the live code: random "plate lookup" vehicles in Bay Station, made-up VINs, unsourced sample specifications, partial part-number matching when stock is reduced.
- Tests: 83/83 vehicle journey and 74/74 sign-up, billing and invoice regression, both local with the real server code and database rules (login and Stripe simulated). Restored production copy: existing data and structure identical after the migration and after the rollback.
- Data in testing: NHTSA makes, models and 1996-2027 year lists. EPA engine lists NOT loaded: fueleconomy.gov was down for maintenance. No oil, fluid or filter data is included.
- Go live (owner approval needed for each): 1) the web analytics migration, 2) `20261227_vehicle_intelligence.sql`, 3) load NHTSA and EPA data, 4) production build, 5) promote.
- Rollback: promote `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2`; tables can stay. Full removal: `supabase/rollback_20261227_vehicle_intelligence.sql`.

## 2026-12-26 — Release 1: business types + Quick Sell (PREVIEW ONLY, production NOT changed)
- Branch `feature/release-1-quick-sell` (on top of vehicle intelligence, sign-up fixes and traffic). Preview `dpl_9KohBjuuF8HgFYeLt56BWbAfA9LP`, testing database.
- Database: `supabase/20261228_quick_sell.sql`. 7 new tables, 13 new functions, optional columns on `inventory_items` (empty in production). Reuses cash_transactions, coupons, payments, shops. No other existing table changes. Restored production copy: data and structure unchanged except those columns; rollback exact.
- Retail sales have their own records, so invoices keep requiring a real customer and vehicle. No new Vercel function: `/api/customers?resource=register`.
- Order for go-live (approval needed for each): web analytics, vehicle intelligence, quick sell migrations; NHTSA/EPA data; production build; promote. Rollback: promote `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2`; tables can stay. After real sales exist, do NOT run the removal file without exporting them.
- Tests: 74 sign-up/billing/invoice, 83 vehicle, 72 Quick Sell, all local with real server code and database rules; same results on the hosted testing database for a sale, repeat, void and report (rolled back).

## 2026-12-27 — Release 1: saved records, tax rate, email links (PREVIEW ONLY, production NOT changed)
- Preview `dpl_2o9A535V9xCbEoDVjX3AnGnnt8xQ` (testing database) = the previous Release 1 preview plus `scripts/fetch-rec.mjs` (pins f3d1b32) and `scripts/records.mjs`. Supersedes `dpl_9KohBjuuF8HgFYeLt56BWbAfA9LP`.
  `dpl_2GSpF736beZMauXDgSXc8wkawTd8` failed: the pinned base page did not match during that build. The file itself was intact and the same files built on retry; `build.mjs` does not check the download status.
- Database: `supabase/20261229_saved_records.sql` (one new table, one new function, no change to existing tables). Applied to drivemetrik-test only. Goes live after the quick sell migration, with separate approval.
- Fixes: team, time clock, estimates, inspections and photos, follow-ups, fleet, purchase orders and settings are saved; New Estimate works; sales tax rate is saved and a shop with 0% is asked to set it; fleet bill numbers are unique; emailed links from a preview return to that preview.
- Tests (`testing/saved-records/`, local server against drivemetrik-test, 5 fixture logins created by SQL): 18 server rules, 28 screens, 4 smoke, 21 email link addresses. NOT re-run on this build: the 74 sign-up/billing, 83 vehicle and 72 Quick Sell suites. NOT tested: signed-in use of the hosted preview; any real email delivery.
- Fixtures still in drivemetrik-test: shops "REC Test Shop A/B" and logins rec-*@example.com. Delete when finished.
- Email: custom SMTP is off in production, so only project team members receive sign-up and reset emails. Plan: Resend free plan, domain mail.drivemetrik.com, separate sending-only keys for test and production, typed only into Supabase.
