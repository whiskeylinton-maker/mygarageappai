#!/bin/sh
# Production build chain + Owner Command Center + full-screen layout + checkout, contact email, then legal pages & contact form (last). Any failing step aborts the build.
set -e
node scripts/build.mjs
node scripts/tablet.mjs
node scripts/jobs.mjs
node scripts/aigate.mjs
node scripts/offers.mjs
node scripts/security.mjs
node scripts/owner.mjs
node scripts/coupons.mjs
node scripts/feedback.mjs
node scripts/fetch-cc.mjs
node scripts/command-center.mjs
node scripts/fetch-layout.mjs
node scripts/layout.mjs

node scripts/checkout.mjs
node scripts/contact-email.mjs
node scripts/fetch-legal.mjs
node scripts/legal-contact.mjs
node scripts/fetch-wa.mjs
node scripts/web-analytics.mjs
node scripts/fetch-conversion.mjs
node scripts/conversion.mjs
node scripts/fetch-vi.mjs
node scripts/vehicle-intel.mjs
node scripts/quick-sell.mjs
node scripts/fetch-rec.mjs
node scripts/records.mjs
node scripts/fetch-pr.mjs
node scripts/pricing.mjs
