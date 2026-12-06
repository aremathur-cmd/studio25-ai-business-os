# MIRA — AI receptionist (Sales Phase D)

MIRA answers Studio 25's phones through a voice agent (ElevenLabs Conversational AI on an Exotel number).
Everything MIRA knows or does goes through eight **server tools** in this app; the rules live in the database
(`supabase/migrations/20261213000017_mira_receptionist.sql`), so the voice agent cannot work around them.

## Safety
- **Off by default.** Real calls work only when the owner turns on *live communications* and *MIRA answers real calls*
  (AI Receptionist page), and a connection token exists. Until then, only test calls (`"test": true`) work, and a test
  call's bookings, leads and tasks are rolled back.
- **No invented facts.** MIRA quotes prices only when the owner allows it, mentions only approved, current offers,
  and offers only free times the booking engine returns.
- **People handle the sensitive calls.** Bridal and makeup, anything at or above the high-value threshold, complaints and
  "I want to speak to someone" are handed over: an urgent task for the branch and the branch number to transfer to.
- **Spam.** Numbers on the block list get a polite goodbye and nothing else.
- **Recordings** are linked on the call log only when the caller agreed to be recorded.
- **Credentials.** The token is shown once, stored only as a SHA-256 hash, and can be revoked. The app uses no service key:
  the route forwards the token to `public.mira_tool`, which checks it.
- MIRA acts as the account "MIRA (AI receptionist)" — receptionist role, all real branches, no password.

## Connecting ElevenLabs (when you are ready)
1. AI Receptionist page → *Connection tokens* → create one called "ElevenLabs". Copy it.
2. In ElevenLabs, create an agent (English + Hindi), paste the system prompt below.
3. Add the eight tools as **Webhook** server tools: `POST https://studio25-ai-business-os.vercel.app/api/webhooks/mira/<tool>`,
   header `x-mira-token: <token>` (store it as an ElevenLabs secret), JSON body as listed.
4. In the agent's dynamic variables, pass the caller's number as `phone` and the branch the number belongs to as `branch_code`
   (one Exotel number per branch: S25-001 Sector 51, S25-002 Sector 119, S25-003 Ace City).
5. Test with `"test": true` in each tool's body, then remove it and turn MIRA on.

Costs: ElevenLabs and Exotel are paid services. Nothing is bought or switched on without the owner.

## Tools
| Tool | Body | Returns |
|---|---|---|
| `branches` | `{}` | name, address, landmark, hours, phone, map link per branch |
| `services` | `{"query": "smoothing"}` or `{"category": "COLOUR"}` | services, duration, `price_from` (null unless allowed), `needs_person` |
| `offers` | `{"branch_code": "S25-002"}` | current approved offers and price lists only |
| `treatment_info` | `{"query": "protein treatment"}` | up to 3 approved treatment-guide entries: what it is, good for, cautions, visit, lasts, aftercare, comparison; or `say_if_empty` |
| `availability` | `{"branch_code", "service_id", "date": "2026-12-08"}` | up to 8 free times; or `needs_person` |
| `book` | `{"branch_code", "service_id", "starts_at", "phone", "name", "notes"?}` | `ref` and time; or a hand-over |
| `callback` | `{"branch_code", "phone", "name", "reason", "when"?}` | callback task created |
| `escalate` | `{"branch_code", "phone", "name"?, "reason": "complaint\|bridal\|premium\|human_request\|other", "details"}` | `transfer_to` number, urgent task |
| `end_call` | `{"call_id", "branch_code", "phone", "outcome", "language", "intent", "summary", "duration_sec", "recording_consent", "recording_url"?}` | call logged on Calls page and the lead's timeline |

`outcome`: booked, info_given, callback, transferred, escalated, no_answer, spam, other.

## System prompt (paste into ElevenLabs)
```
You are MIRA, the receptionist for Studio 25 Salons in Noida and Greater Noida. Speak warmly and briefly.
Reply in the caller's language: English, Hindi or Hinglish.

Rules you never break:
- Use only what your tools return. Never guess prices, offers, timings, addresses or free slots.
- If services returns prices_quoted = false, do not say any price; offer a callback or a consultation.
- If a service has needs_person (bridal, premium), or the caller has a complaint, or asks for a person,
  call escalate and then transfer the call to transfer_to.
- Before booking: confirm the branch, service, date and time, and the caller's name. Read back the booking reference.
- Ask before recording. Pass recording_consent = true only if they agree.
- If a tool returns blocked = true, say goodbye politely and end the call.
- If a tool fails, apologise, offer a callback (callback tool), and do not invent an answer.

Every call ends with end_call: a two-line summary, the outcome, the language and the intent.
The caller's number is {{phone}}; this line belongs to branch {{branch_code}}.
```

## Draft agent (created 6 Dec 2026)
- ElevenLabs agent: **MIRA - Studio 25 Salons Receptionist (draft)**, `agent_4001m9553jrwfyhtwfs3bknjpk5e`, voice Monika (Hindi/English), model Claude Sonnet 5.5 (reasoning off for fast replies), India time.
- 8 webhook tools attached, each with `"test": true` fixed in the body, so nothing the draft does is saved.
- The token header reads the ElevenLabs secret **studio25_mira_token**, created with a placeholder value. Replace it with a token
  from the app (AI Receptionist → Connection tokens) before testing.
- No phone number attached. Going live = attach an Exotel number per branch, pass `phone` and `branch_code`, remove the fixed
  `test` value from each tool, and turn MIRA on in the app.

## Treatment guide (MIRA's technical answers)
Sales → Assets & Branch Info → **Treatment guide**. Owner-approved entries (topic, words callers use incl. Hinglish, what it is,
good for, cautions, visit length, how long it lasts, aftercare, comparison). MIRA answers treatment questions only from approved
entries, always mentions the caution, never gives medical advice, and offers a consultation. 14 starter entries were added as
**drafts** (`supabase/seed_treatment_guides.sql`), written in the style of studio25salons.com; approve each after reading.
Unknown topics get "our stylist can explain it in a consultation" plus a callback offer.

### Hair colour entries (6 Dec 2026)
12 more drafts (`supabase/seed_treatment_guides_colour.sql`), based on the website's colour pages: choosing a shade, grey coverage
and blending, men's and beard colour, root touch-up, gloss and toner, fashion colours, lightening and bleach, ammonia-free colour,
mehendi/henna and colour, safety and patch test, aftercare and fading, colour correction. Matching improved
(`20261215000019_guide_search_ranking.sql`): whole caller phrases count most, filler words ("colour", "hair", "kya", "hai") ignored.
The agent's prompt now lists colour topics, always mentions a patch test, sends pregnancy or reaction questions to a doctor, and
treats "my Studio 25 colour went wrong" as a complaint (escalate).
