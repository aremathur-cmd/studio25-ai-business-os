select e.id as entry_id, e.branch_id, e.performed_at, private.ist_date(e.performed_at) as d, e.service_id, e.performed_by,
       v.variant,
       coalesce(sub.id, b.product_id) as product_id,
       case when p.unit in ('pc', 'set') and b.quantity >= 1
            then b.quantity + case when h.h3 < 0.03 then 1 else 0 end
            else round(b.quantity * case when h.h3 < 0.05 then 1.25 + h.h2 * 0.25 else 0.94 + h.h2 * 0.12 end
                                  * case when h.heavy < 0.1 then 1.12 else 1 end, 2) end as qty
  from public.service_entries e
  cross join lateral (
    select ('x' || substr(md5(e.id::text || 'v'), 1, 8))::bit(32)::bigint / 4294967296.0 as h1,
           ('x' || substr(md5(e.id::text || 'f'), 1, 8))::bit(32)::bigint / 4294967296.0 as h2,
           ('x' || substr(md5(e.id::text || 'o'), 1, 8))::bit(32)::bigint / 4294967296.0 as h3,
           ('x' || substr(md5(e.id::text || 's'), 1, 8))::bit(32)::bigint / 4294967296.0 as h4,
           ('x' || substr(md5(e.performed_by::text || 'heavy'), 1, 8))::bit(32)::bigint / 4294967296.0 as heavy
  ) h
  cross join lateral (
    select case
      when exists (select 1 from public.service_bom x where x.service_id = e.service_id and x.variant = 'complex')
        then case when h.h1 > 0.7 then 'complex' else 'standard' end
      else coalesce((select x.variant from public.service_bom x
                      where x.service_id = e.service_id
                        and x.variant = case when h.h1 < 0.2 then 'short' when h.h1 < 0.65 then 'standard'
                                             when h.h1 < 0.9 then 'long' else 'extra_long' end
                      limit 1), 'standard') end as variant
  ) v
  join public.service_bom b on b.service_id = e.service_id and b.variant = v.variant
  join public.products p on p.id = b.product_id
  left join lateral (
    select p2.id from public.products p2
     where p2.org_id = p.org_id
       and p2.sku like (case when p.sku like 'COL-_-%' then left(p.sku, 6) when p.sku like 'GEL-%' then 'GEL-' else 'MUP-FD' end) || '%'
     order by p2.sku
    offset floor(h.h4 * (select count(*) from public.products p3 where p3.org_id = p.org_id
                           and p3.sku like (case when p.sku like 'COL-_-%' then left(p.sku, 6) when p.sku like 'GEL-%' then 'GEL-' else 'MUP-FD' end) || '%'))
     limit 1
  ) sub on (p.sku like 'COL-_-%' or p.sku like 'GEL-%' or p.sku like 'MUP-FD%')
 where e.org_id = '00000000-0000-0000-0000-000000000025'
   and e.performed_at >= ((@@FROM@@)::timestamp at time zone 'Asia/Kolkata')
   and e.performed_at <  ((@@TO@@)::timestamp at time zone 'Asia/Kolkata')
   and e.performed_at < now()
