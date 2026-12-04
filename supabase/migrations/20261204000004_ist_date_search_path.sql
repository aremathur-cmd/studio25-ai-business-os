-- Pin search_path on the date helper (Supabase security advisor)
alter function private.ist_date(timestamptz) set search_path = pg_catalog;
