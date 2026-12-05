-- =====================================================================
-- Studio 25 AI Business OS — data foundation for later milestones
-- Blueprint section 5 dataset: products (SKUs), suppliers, branch stock,
-- service bill of materials, membership plans and customer memberships,
-- training courses and resources, campaigns, competitors.
-- Read-only for now; the workflows on top arrive in Milestones 3–7.
-- =====================================================================

-- ---------- Supply chain (Milestone 3) ----------
create table public.suppliers (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organisations(id),
  code               text not null,
  name               text not null,
  contact_person     text,
  phone              text,
  city               text,
  categories         text[] not null default '{}',
  payment_terms_days int not null default 30,
  rating             numeric(2,1),
  active             boolean not null default true,
  unique (org_id, code)
);

create table public.products (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  sku            text not null,
  name           text not null,
  brand          text,
  category       text not null,
  unit           text not null,             -- g, ml, pc, set
  pack_size      numeric(10,2) not null,    -- units per pack
  unit_cost      numeric(12,4) not null,    -- cost per unit (₹ per g / ml / pc)
  retail_price   numeric(12,2),             -- per pack, if sold over the counter
  reorder_level  numeric(12,2) not null default 0,  -- in units
  supplier_id    uuid references public.suppliers(id),
  active         boolean not null default true,
  unique (org_id, sku)
);

create table public.branch_stock (
  branch_id    uuid not null references public.branches(id),
  product_id   uuid not null references public.products(id),
  quantity     numeric(12,2) not null default 0,   -- in units
  updated_at   timestamptz not null default now(),
  primary key (branch_id, product_id)
);

create table public.service_bom (
  service_id  uuid not null references public.services(id),
  product_id  uuid not null references public.products(id),
  quantity    numeric(10,2) not null check (quantity > 0),  -- standard consumption, in product units
  primary key (service_id, product_id)
);

-- ---------- Customer experience (Milestone 5) ----------
create table public.membership_plans (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references public.organisations(id),
  code                text not null,
  name                text not null,
  price               numeric(12,2) not null,
  entitlement         numeric(12,2) not null,
  validity_months     int not null default 12,
  unique (org_id, code)
);

create table public.customer_memberships (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  customer_id      uuid not null references public.customers(id),
  plan_id          uuid not null references public.membership_plans(id),
  sold_at_branch   uuid not null references public.branches(id),
  purchased_on     date not null,
  expires_on       date not null,
  amount_paid      numeric(12,2) not null,
  entitlement      numeric(12,2) not null,
  redeemed         numeric(12,2) not null default 0 check (redeemed >= 0),
  status           text not null default 'active' check (status in ('active', 'exhausted', 'expired')),
  constraint redeemed_within_entitlement check (redeemed <= entitlement)
);
create index customer_memberships_customer_idx on public.customer_memberships (customer_id);

-- ---------- Learning (Milestone 7) ----------
create table public.courses (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  code          text not null,
  department    text not null,
  title         text not null,
  level         text not null check (level in ('Foundation', 'Intermediate', 'Advanced')),
  roles         text[] not null default '{}',   -- designation codes it is meant for
  unique (org_id, code)
);

create table public.training_resources (
  id          uuid primary key default gen_random_uuid(),
  course_id   uuid not null references public.courses(id) on delete cascade,
  kind        text not null check (kind in ('video', 'quiz', 'assignment', 'reading', 'assessment')),
  title       text not null,
  minutes     int not null,
  sort_order  int not null
);

-- ---------- Growth & marketing (Milestone 6) ----------
create table public.campaigns (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references public.organisations(id),
  code                text not null,
  name                text not null,
  channel             text not null,
  branch_id           uuid references public.branches(id),   -- null = all branches
  objective           text not null,
  status              text not null check (status in ('draft', 'awaiting_approval', 'approved', 'live', 'completed')),
  start_date          date,
  end_date            date,
  budget              numeric(12,2) not null default 0,
  spend               numeric(12,2) not null default 0,
  leads               int not null default 0,
  bookings            int not null default 0,
  attributed_revenue  numeric(12,2) not null default 0,
  unique (org_id, code)
);

-- ---------- Market intelligence (Milestone 6) ----------
create table public.competitors (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  code           text not null,
  name           text not null,          -- fictional demo names
  nearest_branch uuid not null references public.branches(id),
  distance_km    numeric(4,1) not null,
  price_tier     text not null check (price_tier in ('Budget', 'Mid', 'Premium', 'Luxury')),
  rating         numeric(2,1),
  review_count   int,
  specialities   text[] not null default '{}',
  unique (org_id, code)
);

create table public.competitor_observations (
  id             uuid primary key default gen_random_uuid(),
  competitor_id  uuid not null references public.competitors(id) on delete cascade,
  observed_on    date not null,
  channel        text not null,
  observation    text not null,
  suggested_response text,
  source         text not null default 'Fictional demo observation'
);

-- ---------- Row-level security ----------
alter table public.suppliers               enable row level security;
alter table public.products                enable row level security;
alter table public.branch_stock            enable row level security;
alter table public.service_bom             enable row level security;
alter table public.membership_plans        enable row level security;
alter table public.customer_memberships    enable row level security;
alter table public.courses                 enable row level security;
alter table public.training_resources      enable row level security;
alter table public.campaigns               enable row level security;
alter table public.competitors             enable row level security;
alter table public.competitor_observations enable row level security;

-- All staff may see the product catalogue and BOM (they record consumption); stock per branch they can access
create policy product_read  on public.products     for select to authenticated using (org_id = private.current_org_id());
create policy bom_read      on public.service_bom  for select to authenticated
  using (exists (select 1 from public.services s where s.id = service_id and s.org_id = private.current_org_id()));
create policy stock_read    on public.branch_stock for select to authenticated using (private.has_branch_access(branch_id));
create policy supplier_read on public.suppliers    for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'manager', 'accountant'));

create policy plan_read on public.membership_plans for select to authenticated using (org_id = private.current_org_id());
create policy membership_read on public.customer_memberships for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'manager', 'accountant', 'receptionist'));

create policy course_read   on public.courses            for select to authenticated using (org_id = private.current_org_id());
create policy resource_read on public.training_resources for select to authenticated
  using (exists (select 1 from public.courses c where c.id = course_id));

create policy campaign_read on public.campaigns for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() = 'owner');
create policy competitor_read on public.competitors for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() = 'owner');
create policy observation_read on public.competitor_observations for select to authenticated
  using (exists (select 1 from public.competitors c where c.id = competitor_id));

-- ---------- Grants: read-only ----------
revoke all on public.suppliers, public.products, public.branch_stock, public.service_bom,
  public.membership_plans, public.customer_memberships, public.courses, public.training_resources,
  public.campaigns, public.competitors, public.competitor_observations from anon;
revoke insert, update, delete, truncate on public.suppliers, public.products, public.branch_stock, public.service_bom,
  public.membership_plans, public.customer_memberships, public.courses, public.training_resources,
  public.campaigns, public.competitors, public.competitor_observations from authenticated;
grant select on public.suppliers, public.products, public.branch_stock, public.service_bom,
  public.membership_plans, public.customer_memberships, public.courses, public.training_resources,
  public.campaigns, public.competitors, public.competitor_observations to authenticated;
