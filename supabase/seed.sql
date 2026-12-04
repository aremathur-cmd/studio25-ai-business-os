-- =====================================================================
-- Studio 25 AI Business OS — demo seed data (SYNTHETIC)
-- 4 branches · 48 employees · 48 services · 2,500 customers
-- ~20,000 historical service entries over 6 months + today's pending queue
-- Prices, names, phones and volumes are illustrative, not real business data.
-- Branch details must be validated against studio25salons.com before production.
-- =====================================================================

select setseed(0.25);

-- ---------- Organisation ----------
insert into public.organisations (id, name)
values ('00000000-0000-0000-0000-000000000025', 'Studio 25 Salons');

-- ---------- Branches ----------
insert into public.branches (org_id, code, name, city, is_demo_location) values
  ('00000000-0000-0000-0000-000000000025', 'S25-001', 'Sector 51, Noida',            'Noida',         false),
  ('00000000-0000-0000-0000-000000000025', 'S25-002', 'Gaur Grandeur, Sector 119',   'Noida',         false),
  ('00000000-0000-0000-0000-000000000025', 'S25-003', 'Ace City, Greater Noida',     'Greater Noida', false),
  ('00000000-0000-0000-0000-000000000025', 'S25-004', 'Sector 137 (demo location)',  'Noida',         true);

-- ---------- Service categories ----------
insert into public.service_categories (org_id, code, name) values
  ('00000000-0000-0000-0000-000000000025', 'HAIR',   'Haircut & styling'),
  ('00000000-0000-0000-0000-000000000025', 'COLOUR', 'Hair colour'),
  ('00000000-0000-0000-0000-000000000025', 'TREAT',  'Hair treatments'),
  ('00000000-0000-0000-0000-000000000025', 'SKIN',   'Skin & facials'),
  ('00000000-0000-0000-0000-000000000025', 'WAX',    'Waxing & threading'),
  ('00000000-0000-0000-0000-000000000025', 'HAND',   'Hands & feet'),
  ('00000000-0000-0000-0000-000000000025', 'MAKEUP', 'Makeup'),
  ('00000000-0000-0000-0000-000000000025', 'NAILS',  'Nails'),
  ('00000000-0000-0000-0000-000000000025', 'LASH',   'Lashes');

-- ---------- Designations ----------
insert into public.designations (org_id, code, name, service_categories) values
  ('00000000-0000-0000-0000-000000000025', 'MGR', 'Salon manager',       '{}'),
  ('00000000-0000-0000-0000-000000000025', 'SHS', 'Senior hair stylist', '{HAIR,COLOUR,TREAT}'),
  ('00000000-0000-0000-0000-000000000025', 'HS',  'Hair stylist',        '{HAIR,COLOUR}'),
  ('00000000-0000-0000-0000-000000000025', 'JS',  'Junior stylist',      '{HAIR}'),
  ('00000000-0000-0000-0000-000000000025', 'BEA', 'Beautician',          '{SKIN,WAX,HAND}'),
  ('00000000-0000-0000-0000-000000000025', 'MUA', 'Makeup artist',       '{MAKEUP}'),
  ('00000000-0000-0000-0000-000000000025', 'NT',  'Nail technician',     '{NAILS,LASH}'),
  ('00000000-0000-0000-0000-000000000025', 'REC', 'Receptionist',        '{}'),
  ('00000000-0000-0000-0000-000000000025', 'SUP', 'Support staff',       '{}');

-- ---------- Services (illustrative prices, INR) ----------
insert into public.services (org_id, category_id, code, name, base_price, duration_min)
select '00000000-0000-0000-0000-000000000025', c.id, v.code, v.name, v.price, v.mins
from (values
  ('HAIR',   'HC-M',   'Haircut – Men',                     400,  30),
  ('HAIR',   'HC-W',   'Haircut – Women',                   800,  45),
  ('HAIR',   'HC-K',   'Haircut – Kids',                    300,  30),
  ('HAIR',   'BRD',    'Beard trim & styling',              250,  20),
  ('HAIR',   'BLW',    'Blow-dry',                          600,  30),
  ('HAIR',   'IRN',    'Ironing / tonging',                 900,  45),
  ('HAIR',   'HWS',    'Hair wash & conditioning',          350,  20),
  ('HAIR',   'UPD',    'Party updo',                       1500,  60),
  ('COLOUR', 'GHC',    'Global hair colour',               3500, 120),
  ('COLOUR', 'RTC',    'Root touch-up',                    1500,  60),
  ('COLOUR', 'HLT',    'Highlights',                       4000, 150),
  ('COLOUR', 'BAL',    'Balayage',                         6500, 180),
  ('COLOUR', 'MCL',    'Men''s hair colour',               1200,  45),
  ('COLOUR', 'BCL',    'Beard colour',                      500,  20),
  ('TREAT',  'KER',    'Keratin treatment',                6000, 180),
  ('TREAT',  'SMT',    'Hair smoothening',                 5500, 180),
  ('TREAT',  'BTX',    'Hair botox',                       7000, 180),
  ('TREAT',  'SPA',    'Hair spa',                         1500,  60),
  ('TREAT',  'DND',    'Anti-dandruff treatment',          1800,  60),
  ('TREAT',  'SCP',    'Scalp treatment',                  2000,  60),
  ('SKIN',   'CLN',    'Clean-up',                         1000,  45),
  ('SKIN',   'FCL',    'Classic facial',                   2000,  60),
  ('SKIN',   'HYD',    'Hydra facial',                     4500,  75),
  ('SKIN',   'GLD',    'Gold facial',                      3000,  75),
  ('SKIN',   'DTN',    'De-tan face & neck',                800,  30),
  ('SKIN',   'BLC',    'Bleach',                            600,  30),
  ('WAX',    'WFA',    'Full arms wax',                     500,  30),
  ('WAX',    'WFL',    'Full legs wax',                     800,  40),
  ('WAX',    'WFB',    'Full body wax',                    2500,  90),
  ('WAX',    'THR',    'Eyebrow threading',                 100,  10),
  ('WAX',    'UPL',    'Upper lip threading',                60,   5),
  ('WAX',    'FWX',    'Face wax',                          400,  20),
  ('HAND',   'MAN',    'Manicure',                          800,  40),
  ('HAND',   'PED',    'Pedicure',                         1000,  50),
  ('HAND',   'SPM',    'Spa manicure',                     1200,  50),
  ('HAND',   'SPP',    'Spa pedicure',                     1500,  60),
  ('MAKEUP', 'PMU',    'Party makeup',                     3500,  75),
  ('MAKEUP', 'BMU',    'Bridal makeup',                   25000, 180),
  ('MAKEUP', 'EMU',    'Engagement makeup',               12000, 150),
  ('MAKEUP', 'SAR',    'Saree draping',                     800,  20),
  ('NAILS',  'GPL',    'Gel polish',                       1000,  45),
  ('NAILS',  'NEX',    'Nail extensions',                  2500,  90),
  ('NAILS',  'NAR',    'Nail art (per set)',                800,  45),
  ('NAILS',  'NRM',    'Extension removal',                 500,  30),
  ('LASH',   'LCL',    'Classic lash extensions',          3000,  90),
  ('LASH',   'LVL',    'Volume lash extensions',           4500, 120),
  ('LASH',   'LFL',    'Lash refill',                      1500,  60),
  ('LASH',   'LLF',    'Lash lift',                        2000,  60)
) as v(cat, code, name, price, mins)
join public.service_categories c
  on c.code = v.cat and c.org_id = '00000000-0000-0000-0000-000000000025';

-- ---------- Employees: 12 / 14 / 10 / 12 = 48 ----------
with cfg(code, n) as (
  values ('S25-001', 12), ('S25-002', 14), ('S25-003', 10), ('S25-004', 12)
),
slots as (
  select b.id as branch_id, b.code, gs as rn,
         row_number() over (order by b.code, gs) as g
    from public.branches b
    join cfg on cfg.code = b.code
   cross join lateral generate_series(1, cfg.n) as gs
   where b.org_id = '00000000-0000-0000-0000-000000000025'
)
insert into public.employees (org_id, branch_id, employee_code, first_name, last_name, designation_id, phone, joined_on)
select '00000000-0000-0000-0000-000000000025',
       s.branch_id,
       s.code || '-E' || lpad(s.rn::text, 2, '0'),
       (array['Aarav','Neha','Rohan','Pooja','Vikram','Simran','Karan','Anjali','Imran','Ritu',
              'Sahil','Meera','Deepak','Kavya','Farhan','Shreya','Manish','Nisha','Aman','Priya',
              'Rahul','Sonia','Tarun','Isha','Varun','Pallavi','Nikhil','Divya','Sameer','Tanvi'])[1 + (s.g * 7) % 30],
       (array['Sharma','Verma','Gupta','Singh','Khan','Mehta','Kapoor','Malhotra','Joshi','Chauhan',
              'Saxena','Arora','Bansal','Yadav','Qureshi','Rawat','Bhatia','Sethi','Tyagi','Ansari'])[1 + (s.g * 3) % 20],
       d.id,
       '98' || lpad((10000000 + s.g * 137)::text, 8, '0'),
       current_date - (90 + (s.g * 23) % 900)::int
  from slots s
  join public.designations d
    on d.org_id = '00000000-0000-0000-0000-000000000025'
   and d.code = (array['MGR','REC','SUP','SHS','SHS','HS','HS','JS','BEA','NT','MUA','BEA','HS','SUP'])[s.rn];

-- Demo persona used in the employee portal walkthrough
update public.employees set first_name = 'Arjun', last_name = 'Mehta'
 where employee_code = 'S25-002-E04';

-- ---------- Customers: 2,500 ----------
insert into public.customers (org_id, customer_code, full_name, phone, preferred_branch_id, lead_source, created_at)
select '00000000-0000-0000-0000-000000000025',
       'C' || lpad(g::text, 5, '0'),
       (array['Aditi','Rhea','Ananya','Sneha','Kritika','Mansi','Ishita','Tanya','Nandini','Sakshi',
              'Aisha','Zoya','Payal','Ruchi','Swati','Jyoti','Komal','Bhavna','Rashmi','Shikha',
              'Arjun','Kabir','Ayaan','Dev','Yash','Harsh','Mohit','Gaurav','Ankit','Saurabh',
              'Kunal','Siddharth','Abhishek','Raghav','Vivek','Akash','Prateek','Rajat','Naveen','Ishaan'])[1 + (g * 7) % 40]
       || ' ' ||
       (array['Sharma','Verma','Gupta','Singh','Agarwal','Jain','Kapoor','Malhotra','Chopra','Bhatt',
              'Nair','Iyer','Reddy','Das','Mishra','Pandey','Tiwari','Srivastava','Khanna','Sood',
              'Grover','Ahuja','Sinha','Rastogi'])[1 + (g * 11) % 24],
       '7' || lpad((100000000 + g * 3571)::text, 9, '0'),
       (select id from public.branches
         where org_id = '00000000-0000-0000-0000-000000000025'
           and code = (array['S25-001','S25-002','S25-003','S25-004'])[1 + g % 4]),
       (array['Google','Instagram','Referral','Walk-in','Website'])[1 + g % 5],
       now() - make_interval(days => 180 + g % 400)
  from generate_series(1, 2500) as g;

-- ---------- Historical service entries: 20,000 over the last 180 days ----------
with performers as (
  select e.id, e.branch_id, d.service_categories as cats,
         row_number() over (order by e.employee_code) as rn
    from public.employees e
    join public.designations d on d.id = e.designation_id
   where e.org_id = '00000000-0000-0000-0000-000000000025'
     and cardinality(d.service_categories) > 0
),
pc as (select count(*)::int as c from performers),
base as (
  select gs,
         1 + floor(random() * (select c from pc))::int     as pick,
         1 + floor(random() * 2500)::int                   as cust,
         current_date - 1 - floor(random() * 180)::int     as d,
         random() as r_status, random() as r_disc, random() as r_time
    from generate_series(1, 20000) as gs
)
insert into public.service_entries
  (org_id, branch_id, customer_id, service_id, performed_by,
   proposed_amount, approved_amount, status, performed_at, reviewed_at, created_at)
select '00000000-0000-0000-0000-000000000025',
       p.branch_id, c.id, s.id, p.id,
       s.base_price,
       case when b.r_status < 0.04 then null
            else round(s.base_price * case when b.r_disc < 0.15 then 0.90 else 1 end, 2) end,
       (case when b.r_status < 0.04 then 'rejected' else 'approved' end)::public.entry_status,
       t.performed_at,
       t.performed_at + interval '3 hours',
       t.performed_at
  from base b
  join performers p on p.rn = b.pick
  join public.customers c
    on c.org_id = '00000000-0000-0000-0000-000000000025'
   and c.customer_code = 'C' || lpad(b.cust::text, 5, '0')
 cross join lateral (
   select sv.id, sv.base_price
     from public.services sv
     join public.service_categories sc on sc.id = sv.category_id
    where sv.org_id = '00000000-0000-0000-0000-000000000025'
      and sc.code = any (p.cats)
      and b.gs is not null              -- correlate so each row draws its own service
    order by random()
    limit 1
 ) s
 cross join lateral (
   select (b.d + time '10:00' + b.r_time * interval '10 hours') at time zone 'Asia/Kolkata' as performed_at
 ) t;

-- ---------- Today's pending approval queue (~6 per branch) ----------
with performers as (
  select e.id, e.branch_id, d.service_categories as cats,
         row_number() over (order by e.employee_code) as rn
    from public.employees e
    join public.designations d on d.id = e.designation_id
   where e.org_id = '00000000-0000-0000-0000-000000000025'
     and cardinality(d.service_categories) > 0
),
pc as (select count(*)::int as c from performers),
base as (
  select gs,
         1 + floor(random() * (select c from pc))::int as pick,
         1 + floor(random() * 2500)::int               as cust,
         random() as r_time
    from generate_series(1, 24) as gs
)
insert into public.service_entries
  (org_id, branch_id, customer_id, service_id, performed_by, proposed_amount, status, performed_at)
select '00000000-0000-0000-0000-000000000025',
       p.branch_id, c.id, s.id, p.id, s.base_price, 'pending',
       now() - b.r_time * interval '5 hours'
  from base b
  join performers p on p.rn = b.pick
  join public.customers c
    on c.org_id = '00000000-0000-0000-0000-000000000025'
   and c.customer_code = 'C' || lpad(b.cust::text, 5, '0')
 cross join lateral (
   select sv.id, sv.base_price
     from public.services sv
     join public.service_categories sc on sc.id = sv.category_id
    where sv.org_id = '00000000-0000-0000-0000-000000000025'
      and sc.code = any (p.cats)
      and b.gs is not null
    order by random()
    limit 1
 ) s;
