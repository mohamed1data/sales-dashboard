-- =====================================================================
-- Sales chart for ANY period: last 7 / 10 / 14 / 30 days, 13 weeks, 6 / 12 months ...
-- p_range = 'd<N>' N days (one bar per day) | 'w<N>' N weeks (one bar per week, weeks start on Saturday) | 'm<N>' N months
-- Zero-sales buckets are included (so the chart has no holes). Runs as the logged-in user: the tenant isolation (RLS) still applies.
-- Safe to re-run. Run it in Supabase -> SQL Editor.
-- =====================================================================
create or replace function public.sales_series(p_range text default 'd14', p_timezone text default 'Africa/Cairo')
returns table (k date, val numeric, visits bigint)
language plpgsql stable security invoker set search_path = public set plan_cache_mode = force_custom_plan as $$
declare
  unit text := left(coalesce(p_range, 'd14'), 1);
  n integer := nullif(substring(coalesce(p_range, 'd14') from 2), '')::integer;
  today date := (now() at time zone p_timezone)::date;
  first_bucket date;
begin
  if unit not in ('d', 'w', 'm') or n is null or n < 1 or n > 400 then raise exception 'invalid range'; end if;
  if unit = 'd' then first_bucket := today - (n - 1);
  elsif unit = 'w' then first_bucket := (today - ((extract(isodow from today)::int + 1) % 7)) - 7 * (n - 1);   -- Saturday = week start
  else first_bucket := (date_trunc('month', today::timestamp) - make_interval(months => n - 1))::date;
  end if;

  return query
  with b as (
    select g::date as bk
    from generate_series(first_bucket::timestamp, today::timestamp,
                         case unit when 'd' then interval '1 day' when 'w' then interval '7 days' else interval '1 month' end) g
  ), s as (
    select case unit
             when 'd' then (v.created_at at time zone p_timezone)::date
             when 'w' then (v.created_at at time zone p_timezone)::date
                           - ((extract(isodow from (v.created_at at time zone p_timezone)::date)::int + 1) % 7)
             else date_trunc('month', v.created_at at time zone p_timezone)::date
           end as bk,
           sum(coalesce(i.line_total, 0)) as total, count(distinct v.id) as nvisits
    from public.visits v left join public.visit_items i on i.visit_id = v.id
    where v.status = 'confirmed' and v.created_at >= (first_bucket::timestamp at time zone p_timezone)
    group by 1
  )
  select b.bk, coalesce(s.total, 0), coalesce(s.nvisits, 0) from b left join s on s.bk = b.bk order by b.bk;
end $$;

revoke all on function public.sales_series(text, text) from public, anon;
grant execute on function public.sales_series(text, text) to authenticated;
