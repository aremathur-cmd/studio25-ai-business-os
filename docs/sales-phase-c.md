# Sales Phase C — asset library and branch information

**Asset library** (`/sales/assets`): portfolios, reels, brochures, price lists, offers, social, review and website links.
- Owner adds and approves. A manager adds drafts for their own branch only; editing the link or dates of an approved asset sends it back to draft.
- Only **approved assets inside their dates** can be shared. Offers must have an end date. Links must be `https://`. The same link can't be live twice.
- Retire instead of delete; history and share counts stay.

**Sharing** (lead page → "Share info"): staff pick an asset, the server checks it is live, the branch matches, and the person hasn't opted out, withdrawn WhatsApp consent or been blocked as spam. It returns the message, records it on the timeline, moves the lead to "Info shared". Staff send it from their own WhatsApp; nothing is sent automatically.

**Branch information** (`/sales/assets?tab=branches`): address, landmark, map and review links, phone, WhatsApp, email, hours note, parking, directions. Owner edits any branch and confirms; a manager edits their own and the owner re-confirms.

**Seed** (`supabase/seed_assets.sql`): only details copied from studio25salons.com on 6 Dec 2026 — three branch addresses, phone, email, hours, Instagram, Facebook and 10 website pages. No offers, prices or links invented. Sector 137 (demo) left empty.

Migration `20261211000015_assets_branch_info.sql`; tests `tests/integration/assets.test.sql` (43).

## Google Business Profile sync (6 Dec 2026)
Pulled via the Windsor.ai connector: addresses, Maps and review links, phone, coordinates and hours for Sector 51, Sector 119 and Ace City (`supabase/maintenance/2026-12-06_google_business_profile.sql`, migration `20261212000016`). Booking hours now match Google (Ace City: Tuesday closed, Sunday until 2:30 PM). Sector 77 (Civitech Sampriti) is permanently closed on Google and is not a branch. Each branch also got shareable "Location on Google Maps" and "Leave a Google review" links.
