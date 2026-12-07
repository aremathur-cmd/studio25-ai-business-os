-- Starter WhatsApp templates, as DRAFTS: the owner reads and approves each one in Sales → WhatsApp inbox → Templates.
-- No prices, offers or results are promised. Placeholders are filled from the appointment and the branch details.
insert into public.wa_templates (org_id, key, name, category, purpose, body)
select o.id, x.key, x.name, x.category, x.purpose, x.body from public.organisations o cross join (values
  ('appointment_confirmation', 'Appointment confirmation', 'utility', 'confirmation',
   'Hi {{name}}, your {{service}} appointment at {{branch}} is booked for {{date}} at {{time}} (ref {{ref}}).' || chr(10) ||
   'Address: {{address}}' || chr(10) || 'Map: {{map}}' || chr(10) ||
   'Need to change it? Just reply here. Reply STOP to stop WhatsApp messages.'),
  ('appointment_reminder', 'Reminder for tomorrow', 'utility', 'reminder',
   'Hi {{name}}, a reminder of your {{service}} appointment tomorrow, {{date}} at {{time}}, at {{branch}}.' || chr(10) ||
   'Map: {{map}}' || chr(10) || 'Need to reschedule? Reply here and we will find you another time.'),
  ('missed_appointment', 'Missed appointment', 'utility', 'no_show',
   'Hi {{name}}, we missed you at {{branch}} for your {{service}} appointment. Would you like a new time? Reply here and we will set it up.'),
  ('enquiry_followup', 'Enquiry follow-up', 'utility', 'general',
   'Hi {{name}}, this is Studio 25 Salons, {{branch}}. Thank you for your enquiry. When is a good time to talk, or shall we suggest a few appointment times?'),
  ('branch_location', 'Branch location', 'utility', 'info',
   'Hi {{name}}, here is how to reach {{branch}}:' || chr(10) || '{{address}}' || chr(10) || 'Map: {{map}}' || chr(10) || 'Phone: {{branch_phone}}'),
  ('review_request', 'Google review request', 'utility', 'review',
   'Hi {{name}}, thank you for visiting {{branch}}. If you enjoyed your visit, a short Google review would mean a lot to the team: {{review}}'),
  ('seasonal_offer', 'Seasonal offer (marketing)', 'marketing', 'campaign',
   'Hi {{name}}, {{branch}} has a seasonal offer this month. Reply OFFER and we will send you the details. Reply STOP to opt out.')
) x(key, name, category, purpose, body)
on conflict (org_id, key) do nothing;
