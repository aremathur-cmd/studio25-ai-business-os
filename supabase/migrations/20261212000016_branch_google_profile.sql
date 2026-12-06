-- Link each branch to its Google Business Profile location, for later sync of reviews and insights.
alter table public.branch_profiles add column if not exists google_location_id text unique;
alter table public.branch_profiles add column if not exists latitude numeric(9,6);
alter table public.branch_profiles add column if not exists longitude numeric(9,6);
