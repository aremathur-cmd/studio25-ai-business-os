-- Branch details and opening hours from Studio 25's Google Business Profile (via Windsor.ai, 6 Dec 2026).
-- Sector 77 (Civitech Sampriti) is marked permanently closed on Google and is not a branch in the app.
-- Booking hours follow Google. Existing appointments are left as they are.
do $$
declare v_org uuid := '00000000-0000-0000-0000-000000000025'; v_src text := 'Google Business Profile (6 Dec 2026)';
begin
  update public.branch_profiles p set
    address = x.address, maps_url = x.maps, review_url = x.review, phone = '9871378037', hours_note = x.hours,
    google_location_id = x.gid, latitude = x.lat, longitude = x.lng, source = v_src, verified_at = now(), updated_at = now()
  from (values
    ('S25-001', 'C3, Opposite Kendriya Vihar Gate No. 2, Near Wedding Villa, Sector 51, Noida 201301',
      'https://maps.google.com/maps?cid=14994510447580036059', 'https://search.google.com/local/writereview?placeid=ChIJMQcDQJDlDDkR2zvkyM4zF9A',
      'Every day 9:30 AM – 8:30 PM', 'locations/5711265117903272250', 28.5797, 77.3658),
    ('S25-002', 'Shop No-4, G-1 Block, Ground Floor, Gaur Grandeur, Sector 119, Noida 201304',
      'https://maps.google.com/maps?cid=2241996633057719024', 'https://search.google.com/local/writereview?placeid=ChIJw4wvKnPvDDkR8PIGJQ8sHR8',
      'Every day 9:30 AM – 9 PM', 'locations/7185284592874587811', 28.5865, 77.4017),
    ('S25-003', 'Shop No. FF 103-104, Ace City, Noida Extension, Sector 1, Bisrakh Jalalpur, Greater Noida 201305',
      'https://maps.google.com/maps?cid=17988159932589583847', 'https://search.google.com/local/writereview?placeid=ChIJ__0g53PvDDkR563qQCfIovk',
      'Mon, Wed–Sat 9:30 AM – 8:30 PM · Sun 9:30 AM – 2:30 PM · Tue closed', 'locations/17862575338964078366', 28.5626, 77.4512)
  ) as x(code, address, maps, review, hours, gid, lat, lng)
  join public.branches b on b.code = x.code and b.org_id = v_org
  where p.branch_id = b.id;

  update public.branch_hours h set opens = x.opens::time, closes = x.closes::time
  from (values
    ('S25-001',0,'09:30','20:30'),('S25-001',1,'09:30','20:30'),('S25-001',2,'09:30','20:30'),('S25-001',3,'09:30','20:30'),
    ('S25-001',4,'09:30','20:30'),('S25-001',5,'09:30','20:30'),('S25-001',6,'09:30','20:30'),
    ('S25-002',0,'09:30','21:00'),('S25-002',1,'09:30','21:00'),('S25-002',2,'09:30','21:00'),('S25-002',3,'09:30','21:00'),
    ('S25-002',4,'09:30','21:00'),('S25-002',5,'09:30','21:00'),('S25-002',6,'09:30','21:00'),
    ('S25-003',0,'09:30','14:30'),('S25-003',1,'09:30','20:30'),('S25-003',2,null,null),('S25-003',3,'09:30','20:30'),
    ('S25-003',4,'09:30','20:30'),('S25-003',5,'09:30','20:30'),('S25-003',6,'09:30','20:30')
  ) as x(code, dow, opens, closes)
  join public.branches b on b.code = x.code and b.org_id = v_org
  where h.branch_id = b.id and h.dow = x.dow;

  -- Map and review links per branch, shareable from a lead
  insert into public.marketing_assets (org_id, branch_id, kind, title, url, share_text, status, source, approved_at)
  select v_org, b.id, x.kind, x.title || ' — ' || b.name, x.url, x.txt, 'approved', v_src, now()
    from public.branch_profiles p join public.branches b on b.id = p.branch_id
    cross join lateral (values
      ('other',  'Location on Google Maps', p.maps_url,   'here is our location on Google Maps'),
      ('review', 'Leave a Google review',   p.review_url, 'thank you for visiting! We would love your review on Google')
    ) as x(kind, title, url, txt)
   where p.google_location_id is not null and x.url is not null
     and not exists (select 1 from public.marketing_assets m where m.org_id = v_org and m.branch_id = b.id and m.url = x.url and m.status <> 'retired');
end $$;
