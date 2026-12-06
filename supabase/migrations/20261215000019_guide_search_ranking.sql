-- Better matching for MIRA's treatment questions: whole phrases callers use count most, the topic counts
-- more than a passing mention, and filler words ("colour", "hair", "kya", "hai"…) do not count.
create or replace function private.guide_search(p_org uuid, p_query text) returns jsonb
language sql stable security definer set search_path = public as $$
  with q as (select lower(regexp_replace(trim(coalesce(p_query, '')), '\s+', ' ', 'g')) as s),
  words as (
    select distinct w from q, regexp_split_to_table(q.s, '[^a-z0-9-]+') w
     where length(w) >= 3 and w not in ('hair', 'colour', 'color', 'treatment', 'what', 'which', 'the', 'and', 'for', 'with', 'does', 'how',
       'kya', 'hai', 'hain', 'liye', 'ke', 'kab', 'karna', 'chahiye', 'mein', 'mai', 'sakta', 'sakti', 'kaise', 'kitne', 'kitna', 'hota',
       'hoti', 'lagayi', 'lagaya', 'baal', 'mere', 'mera', 'meri', 'aap', 'your', 'can', 'get', 'done', 'kar', 'karo', 'wala', 'wali')),
  scored as (
    select g.*,
           (case when lower(g.topic) = q.s then 100 else 0 end)
         + (case when q.s <> '' and lower(g.topic) like '%' || q.s || '%' then 40 else 0 end)
         + (case when q.s = any (g.aliases) then 60 else 0 end)
         + 30 * (select count(*) from unnest(g.aliases) a where length(a) >= 4 and position(a in q.s) > 0)
         + 20 * (select count(*) from words where lower(g.topic) like '%' || w || '%')
         + 10 * (select count(*) from words where exists (select 1 from unnest(g.aliases) a where a like '%' || w || '%'))
         +  4 * (select count(*) from words where exists (select 1 from unnest(g.related_services) r where lower(r) like '%' || w || '%'))
           as score
      from public.treatment_guides g, q
     where g.org_id = p_org and g.status = 'approved')
  select coalesce(jsonb_agg(jsonb_build_object('topic', topic, 'what_it_is', what_it_is, 'good_for', good_for, 'not_for', not_for,
           'session', session, 'lasts', lasts, 'aftercare', aftercare, 'compare', compare, 'services_here', related_services) order by score desc), '[]'::jsonb)
    from (select * from scored where score >= 10 order by score desc, topic limit 3) s
$$;
revoke all on function private.guide_search(uuid, text) from public, anon, authenticated;
