# Spam and unwanted calls

- **Spam button (a person decides).** On a lead, a missed call, or by typing a number. Blocks the number, closes its open leads as "Spam: reason", cancels follow-ups. Later calls are logged as "Blocked as spam" with no callback; it can't be entered as a new lead. Separate from opt-out (customers who asked not to be contacted). Paying customers can't be blocked.
- **Automatic warnings (never automatic blocking):** 140-series telemarketing number; not an Indian mobile; 3+ rings in 10 minutes from an unknown number; two unanswered callbacks with nothing known about the caller. Shown as "Possible spam" on the lead, inbox, pipeline, follow-ups (sorted last) and missed calls. "Not spam" clears it.
- **Unblock:** owner or manager only, on Missed Calls. Old spam leads stay closed; a new call starts a fresh lead.
- **Figures:** spam leads are left out of enquiries, response time and conversion on the Command Centre.
- Migration `20261210000014_spam_calls.sql`; tests `tests/integration/spam.test.sql` (23).
