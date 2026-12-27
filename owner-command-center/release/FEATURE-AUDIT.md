# Feature audit, 2026-12-26 (master directive)
Baseline = live deployment `dpl_5ZhxtDkZotaAQsZMSYKYckG5j3W2`, not GitHub `main`. `feature/multi-business-foundation` pointed at commit cbdbb45 with no work of its own: nothing to merge.

| Area | State |
|---|---|
| Sign-up, login, plans, Stripe checkout, webhook | Working (74 checks). Fixes for Subscribe Now, lost plan and Schedule Demo are in preview |
| Customers, vehicles, jobs, invoices, payments, coupons, appointments | Working and saved in the database |
| Owner Analytics, Command Center | Working, platform owner only. Website traffic is in preview |
| Quick Sale (old pop-up) | Broken live: sales were never saved. Replaced by Quick Sell (preview) |
| Open/Close Day drawer | Live version is not saved. Now saved (preview) |
| Inventory | Live version is per device. Now saved to the account (preview) |
| Vehicle form, VIN decode, own-record plate search, specs, filter brands | In preview |
| Employees, time clock, pay, fleet accounts, estimates, inspections, follow-ups, purchase orders, shop settings | Were lost on refresh or kept on one device. Now saved per shop (`shop_records`), preview only. Not built: emailing estimates |
| Tire & wheel, car wash memberships, detailing, purchase orders, transfers, online booking, accounts receivable aging | Missing |
| Multi-location | Missing: one login belongs to one shop. Now labelled "coming soon" (preview only) |
| Card processing for shops, SMS/email sending, QuickBooks | Need outside accounts. Not started |
| Specs, parts fitment, plate-to-VIN data | Need licensed data. Not started |
