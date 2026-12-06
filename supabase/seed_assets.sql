-- Sales Phase C seed: real details copied from the official website (studio25salons.com/contact-us, 6 Dec 2026).
-- Nothing invented: no offers, no prices, no portfolio links that are not on the site.
-- Branch details stay "not confirmed" until the owner presses Confirm in the app.
-- Re-runnable.
do $$
declare v_org uuid := '00000000-0000-0000-0000-000000000025'; v_src text := 'studio25salons.com/contact-us (6 Dec 2026)';
begin
  insert into public.branch_profiles (branch_id, org_id, address, landmark, maps_url, phone, email, hours_note, source)
  select b.id, v_org, x.address, x.landmark, x.maps, '9871378037', 'anshu.studio25mathur@gmail.com', 'Mon–Sat 9:30 AM – 9 PM (as on the website)', v_src
    from (values
      ('S25-001', 'Next to Wedding Villa, opposite Kendriya Vihar, Hoshiarpur Village, Sector 51, Noida, Uttar Pradesh 201301',
                  'Next to Wedding Villa, opposite Kendriya Vihar',
                  'https://www.google.com/search?q=Next+to+Wedding+Villa%2C+opposite+Kendriya+Vihar%2C+Hoshiarpur+Village%2C+Sector+51%2C+Noida%2C+Uttar+Pradesh+201301'),
      ('S25-002', 'Shop No-4, G-1 Block, Ground Floor, Gaur Grandeur, Sector 119, Noida, Uttar Pradesh 201304',
                  'Gaur Grandeur, G-1 Block, ground floor',
                  'https://share.google/stm6ip0scayaEomDL'),
      ('S25-003', 'Shop No. FF 103-104, Ace City, Noida Extension, Sector 1, Greater Noida, Uttar Pradesh 201305',
                  'Ace City, first floor',
                  'https://www.google.com/search?q=Shop.No+FF+103+104%2C+Ace+City+Noida+Extension%2C+Sector+1%2C+Greater+Noida%2C+Uttar+Pradesh+201305')
    ) as x(code, address, landmark, maps)
    join public.branches b on b.code = x.code and b.org_id = v_org
  on conflict (branch_id) do nothing;

  insert into public.marketing_assets (org_id, branch_id, kind, title, url, service_category, share_text, status, source, approved_at)
  select v_org, null, x.kind, x.title, x.url, x.cat, x.txt, 'approved', 'Official website (6 Dec 2026)', now()
    from (values
      ('social',  'Instagram — @studio25salons', 'https://www.instagram.com/studio25salons/', null, 'you can see our latest looks and reels on Instagram'),
      ('social',  'Facebook — Studio25noida',    'https://www.facebook.com/Studio25noida/',   null, 'here is our Facebook page'),
      ('website', 'Website — home',              'https://studio25salons.com/',               null, 'here is our website'),
      ('portfolio','Gallery',                    'https://studio25salons.com/gallery/',       null, 'have a look at our work'),
      ('website', 'Bridal services',             'https://studio25salons.com/bridal-services/', 'MAKEUP', 'here are our bridal services'),
      ('website', 'Women''s hair care',          'https://studio25salons.com/women-hair-care/', 'COLOUR', 'here are our hair colour and care services'),
      ('website', 'Hair smoothing',              'https://studio25salons.com/hair-smoothing/', 'TREAT', 'here are the details of our hair smoothing'),
      ('website', 'Men''s hair care',            'https://studio25salons.com/men-hair-care/', 'HAIR', 'here are our men''s grooming services'),
      ('website', 'Salon & spa',                 'https://studio25salons.com/salon-and-spa/', 'SKIN', 'here are our skin and spa services'),
      ('website', 'Lash, nail and hair extensions', 'https://studio25salons.com/extensions/', 'LASH', 'here are our extension services'),
      ('website', 'Memberships',                 'https://studio25salons.com/memberships/',   null, 'here are our membership plans'),
      ('website', 'Loyalty programme',           'https://studio25salons.com/loyalty-program/', null, 'here is how our loyalty programme works')
    ) as x(kind, title, url, cat, txt)
   where not exists (select 1 from public.marketing_assets m where m.org_id = v_org and m.url = x.url and m.status <> 'retired');
end $$;
