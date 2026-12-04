# n8n workflows (blueprint section 19)

Workflows are added progressively. Exported workflow JSON files go in this folder, one per workflow,
named `WF-NN-short-name.json`. Workflows call the app's API or database functions; core accounting,
payroll and inventory calculations stay in the database.

| Group | Automations | Milestone | Status |
|---|---|---|---|
| WF-01 to 05 | Service approval, billing notifications, day-end submission, owner approval, daily report | 2–3 | App flows live; notifications next |
| WF-06 to 10 | Gmail payment parsing, transaction matching, duplicate detection, gateway events, bank reconciliation | 3 | Next |
| WF-11 to 15 | Stock alerts, purchase requests, supplier orders, transfers, expiry alerts | 3 | Planned |
| WF-16 to 20 | Attendance alerts, incentive reporting, payroll preparation, payroll approval, payslips | 4 | Planned |
| WF-21 to 25 | Website sync, enquiry capture, appointments, customer follow-up, memberships | 5 | Planned |
| WF-26 to 30 | Campaign generation, content approval, Meta publishing, Google Business Profile, Google Ads | 6 | Planned |
| WF-31 to 35 | Competitor research, training recommendations, AI analytics, ElevenLabs, cost monitoring | 6–7 | Planned |

Gmail flow (WF-06): Gmail trigger → validate sender and message → extract payment fields → validate values →
secure matching API → matched / duplicate / unmatched → record evidence or raise an exception → notify manager.
