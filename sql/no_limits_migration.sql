-- =====================================================================
-- NO-LIMITS migration: the dashboard must show ALL the data, for any period, with no hidden row cap.
-- Run AFTER multitenant_migration.sql and performance_migration.sql. Safe to re-run.
--
-- Why: Supabase's API silently returns at most 1,000 rows per request, and the old screens also had their own
-- .limit(200/300/150). With 50 reps that means wrong numbers and missing history. Now:
--   * totals / counts are computed INSIDE the database (always exact, any size)
--   * lists are loaded page by page ("تحميل المزيد"), with the filters applied in the database
-- All functions run as the logged-in user (security invoker) so the tenant isolation (RLS) still applies,
-- except rep_clients_page which is pinned to the rep himself.
-- =====================================================================
begin;

-- ---------- 0) faster read policies (same rules, ONE policy per table) ----------
-- Before: "manager policy OR rep policy". Postgres can not use an index through that OR, so every list scanned the whole table
-- (200 ms per 150k rows, seconds at 3 years of data). Now: "my company AND (I am a manager OR it is mine)": the company filter
-- is a plain AND, so the tenant index is used. The rules are exactly the same as before.
do $$
declare t text;
begin
  foreach t in array array['reps','clients','products','visits','visit_items','payments','collections','stock_issues','stock_issue_items'] loop
    execute format('drop policy if exists dash_read on public.%I', t);
    execute format('drop policy if exists rep_read on public.%I', t);
    execute format('drop policy if exists member_read on public.%I', t);
  end loop;
  drop policy if exists rep_self on public.reps;
end $$;

create policy member_read on public.reps for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user()) or auth_user_id = auth.uid()));
create policy member_read on public.products for select to authenticated
  using (tenant_id = (select public.current_tenant_id()));
create policy member_read on public.clients for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user())
         or rep_id = (select public.current_rep_id())
         or exists (select 1 from public.visits v where v.client_id = clients.id and v.rep_id = (select public.current_rep_id()))));
create policy member_read on public.visits for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user()) or rep_id = (select public.current_rep_id())));
create policy member_read on public.payments for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user()) or rep_id = (select public.current_rep_id())));
create policy member_read on public.collections for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user()) or rep_id = (select public.current_rep_id())));
create policy member_read on public.stock_issues for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user()) or rep_id = (select public.current_rep_id())));
create policy member_read on public.visit_items for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user())
         or exists (select 1 from public.visits v where v.id = visit_items.visit_id and v.rep_id = (select public.current_rep_id()))));
create policy member_read on public.stock_issue_items for select to authenticated
  using (tenant_id = (select public.current_tenant_id()) and ((select public.is_dashboard_user())
         or exists (select 1 from public.stock_issues s where s.id = stock_issue_items.issue_id and s.rep_id = (select public.current_rep_id()))));

-- ---------- clients: one page at a time, search + "debt only" done in SQL ----------
create or replace function public.clients_page(
  p_q text default null, p_only_debt boolean default false, p_limit integer default 50, p_offset integer default 0)
returns table (client_id uuid, name text, type text, phone text, lat double precision, lng double precision,
               total_sales numeric, total_paid numeric, balance numeric, total_count bigint, total_debt numeric)
language plpgsql stable security invoker set search_path = public
set plan_cache_mode = force_custom_plan   -- plan with the real arguments each time (the generic plan was 30x slower)
as $$
begin
  return query
  with mine as (
    select c.id, c.name, c.type, c.phone, c.lat, c.lng from public.clients c
    where coalesce(p_q, '') = '' or c.name ilike '%' || p_q || '%'
  ), s as (
    select v.client_id, sum(i.line_total) as total_sales
    from public.visits v join public.visit_items i on i.visit_id = v.id
    where v.status = 'confirmed' and v.client_id in (select id from mine) group by v.client_id
  ), p as (
    select pm.client_id, sum(pm.amount) as total_paid from public.payments pm
    where pm.client_id in (select id from mine) group by pm.client_id
  ), f as (
    select m.id as client_id, m.name, m.type, m.phone, m.lat, m.lng,
           coalesce(s.total_sales, 0) as total_sales, coalesce(p.total_paid, 0) as total_paid,
           coalesce(s.total_sales, 0) - coalesce(p.total_paid, 0) as balance
    from mine m left join s on s.client_id = m.id left join p on p.client_id = m.id
  )
  select f.*, count(*) over (), coalesce(sum(greatest(f.balance, 0)) over (), 0)
  from f where (not p_only_debt or f.balance > 0)
  order by f.balance desc, f.name
  limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0);
end $$;

-- the rep's own clients (balances are the REAL debt, computed over all reps' data, but only for HIS clients)
create or replace function public.rep_clients_page(
  p_q text default null, p_only_debt boolean default false, p_limit integer default 50, p_offset integer default 0)
returns table (client_id uuid, name text, type text, phone text, lat double precision, lng double precision,
               total_sales numeric, total_paid numeric, balance numeric, total_count bigint, total_debt numeric)
language plpgsql stable security definer set search_path = public
set plan_cache_mode = force_custom_plan   -- plan with the real arguments each time (the generic plan was 30x slower)
as $$
begin
  return query
  with mine as (
    select c.id, c.name, c.type, c.phone, c.lat, c.lng from public.clients c
    where (select public.current_rep_id()) is not null
      and c.tenant_id = (select public.current_tenant_id())
      and (c.rep_id = (select public.current_rep_id())
           or c.id in (select v.client_id from public.visits v where v.rep_id = (select public.current_rep_id()) and v.client_id is not null))
      and (coalesce(p_q, '') = '' or c.name ilike '%' || p_q || '%')
  ), s as (
    select v.client_id, sum(i.line_total) as total_sales
    from public.visits v join public.visit_items i on i.visit_id = v.id
    where v.tenant_id = (select public.current_tenant_id()) and v.status = 'confirmed' and v.client_id in (select id from mine) group by v.client_id
  ), p as (
    select pm.client_id, sum(pm.amount) as total_paid from public.payments pm
    where pm.tenant_id = (select public.current_tenant_id()) and pm.client_id in (select id from mine) group by pm.client_id
  ), f as (
    select m.id as client_id, m.name, m.type, m.phone, m.lat, m.lng,
           coalesce(s.total_sales, 0) as total_sales, coalesce(p.total_paid, 0) as total_paid,
           coalesce(s.total_sales, 0) - coalesce(p.total_paid, 0) as balance
    from mine m left join s on s.client_id = m.id left join p on p.client_id = m.id
  )
  select f.*, count(*) over (), coalesce(sum(greatest(f.balance, 0)) over (), 0)
  from f where (not p_only_debt or f.balance > 0)
  order by f.balance desc, f.name
  limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0);
end $$;

-- ---------- collections: exact totals + paged list per group ----------
create or replace function public.collections_summary(p_timezone text default 'Africa/Cairo')
returns jsonb language plpgsql stable security invoker set search_path = public as $$
declare d date := (now() at time zone p_timezone)::date; t0 timestamptz; t1 timestamptz; r jsonb;
begin
  t0 := d::timestamp at time zone p_timezone; t1 := (d + 1)::timestamp at time zone p_timezone;
  select jsonb_build_object(
    'overdue',  jsonb_build_object('n', count(*) filter (where due_at < t0),                     'sum', coalesce(sum(amount_due) filter (where due_at < t0), 0)),
    'today',    jsonb_build_object('n', count(*) filter (where due_at >= t0 and due_at < t1),    'sum', coalesce(sum(amount_due) filter (where due_at >= t0 and due_at < t1), 0)),
    'upcoming', jsonb_build_object('n', count(*) filter (where due_at >= t1),                    'sum', coalesce(sum(amount_due) filter (where due_at >= t1), 0)),
    'all',      jsonb_build_object('n', count(*),                                                'sum', coalesce(sum(amount_due), 0)))
  into r from public.collections where status = 'pending';
  return r;
end $$;

create or replace function public.collections_page(
  p_group text default 'all', p_timezone text default 'Africa/Cairo', p_limit integer default 50, p_offset integer default 0)
returns table (id uuid, due_at timestamptz, amount_due numeric, client_name text, phone text,
               lat double precision, lng double precision, rep_name text)
language plpgsql stable security invoker set search_path = public as $$
declare d date := (now() at time zone p_timezone)::date; t0 timestamptz; t1 timestamptz;
begin
  t0 := d::timestamp at time zone p_timezone; t1 := (d + 1)::timestamp at time zone p_timezone;
  return query
  select c.id, c.due_at, c.amount_due, cl.name, cl.phone, cl.lat, cl.lng, r.name
  from public.collections c
  left join public.clients cl on cl.id = c.client_id
  left join public.reps r on r.id = c.rep_id
  where c.status = 'pending'
    and (p_group = 'all'
         or (p_group = 'overdue'  and c.due_at <  t0)
         or (p_group = 'today'    and c.due_at >= t0 and c.due_at < t1)
         or (p_group = 'upcoming' and c.due_at >= t1))
  order by c.due_at
  limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0);
end $$;

-- ---------- stock: one row per rep (exact), details loaded per rep ----------
create or replace function public.custody_by_rep()
returns table (rep_id uuid, rep_name text, value numeric, negative_items bigint, items bigint)
language plpgsql stable security invoker set search_path = public set plan_cache_mode = force_custom_plan as $$
begin
  return query
  select s.rep_id, coalesce(r.name, '—'), coalesce(sum(s.on_hand_value), 0),
         count(*) filter (where s.on_hand < 0), count(*)
  from public.rep_stock s left join public.reps r on r.id = s.rep_id
  where s.received <> 0 or s.sold <> 0
  group by s.rep_id, r.name
  order by 2;
end $$;

-- ---------- reps screen: today's counts per rep (exact) ----------
create or replace function public.reps_today_counts(p_timezone text default 'Africa/Cairo')
returns table (rep_id uuid, confirmed bigint, drafts bigint)
language plpgsql stable security invoker set search_path = public set plan_cache_mode = force_custom_plan as $$
begin
  return query
  select v.rep_id, count(*) filter (where v.status = 'confirmed'), count(*) filter (where v.status = 'draft')
  from public.visits v
  where v.status <> 'cancelled'
    and v.created_at >= ((now() at time zone p_timezone)::date)::timestamp at time zone p_timezone
  group by v.rep_id;
end $$;

-- ---------- overview for ANY period: today / week / month / year / all time / custom dates ----------
create or replace function public.dashboard_overview_v2(
  p_range text default 'today',
  p_timezone text default 'Africa/Cairo',
  p_from date default null,
  p_to date default null
)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  t uuid;
  today_date date;
  range_start_date date;
  range_start_at timestamptz;
  range_end_at timestamptz;
  last_14_start_at timestamptz;
  v_visits bigint := 0;
  v_sales numeric := 0;
  v_collected numeric := 0;
  v_outstanding numeric := 0;
  v_pending bigint := 0;
  v_overdue bigint := 0;
  v_drafts bigint := 0;
  v_by_rep jsonb := '[]'::jsonb;
  v_days jsonb := '[]'::jsonb;
begin
  if not public.is_dashboard_user() then
    raise exception 'not allowed';
  end if;
  t := public.current_tenant_id();
  if t is null then
    raise exception 'inactive or missing tenant';
  end if;

  today_date := (now() at time zone p_timezone)::date;
  if p_range = 'today' then
    range_start_date := today_date;
  elsif p_range = 'week' then
    range_start_date := today_date - 6;
  elsif p_range = 'month' then
    range_start_date := date_trunc('month', today_date)::date;
  elsif p_range = 'year' then
    range_start_date := date_trunc('year', today_date)::date;
  elsif p_range = 'all' then
    range_start_date := date '2000-01-01';
  elsif p_range = 'custom' and p_from is not null and p_to is not null and p_to >= p_from then
    range_start_date := p_from;
  else
    raise exception 'invalid range';
  end if;
  range_start_at := range_start_date::timestamp at time zone p_timezone;
  range_end_at := (case when p_range = 'custom' then p_to + 1 else today_date + 1 end)::timestamp at time zone p_timezone;
  last_14_start_at := (today_date - 13)::timestamp at time zone p_timezone;

  with scoped_visits as (
    select v.id
      from public.visits v
     where v.tenant_id = t
       and v.status = 'confirmed'
       and v.created_at >= range_start_at
       and v.created_at < range_end_at
  ), totals as (
    select sv.id, coalesce(sum(vi.line_total), 0) as sales
      from scoped_visits sv
      left join public.visit_items vi on vi.visit_id = sv.id
     group by sv.id
  )
  select count(*), coalesce(sum(sales), 0)
    into v_visits, v_sales
    from totals;

  select coalesce(sum(p.amount), 0)
    into v_collected
    from public.payments p
   where p.tenant_id = t
     and p.created_at >= range_start_at
     and p.created_at < range_end_at;

  with sales as (
    select v.client_id, coalesce(sum(vi.line_total), 0) as total_sales
      from public.visits v
      join public.visit_items vi on vi.visit_id = v.id
     where v.tenant_id = t and v.status = 'confirmed' and v.client_id is not null
     group by v.client_id
  ), paid as (
    select p.client_id, coalesce(sum(p.amount), 0) as total_paid
      from public.payments p
     where p.tenant_id = t
     group by p.client_id
  )
  select coalesce(sum(greatest(coalesce(s.total_sales, 0) - coalesce(p.total_paid, 0), 0)), 0)
    into v_outstanding
    from public.clients c
    left join sales s on s.client_id = c.id
    left join paid p on p.client_id = c.id
   where c.tenant_id = t;

  select count(*), count(*) filter (where c.due_at < now())
    into v_pending, v_overdue
    from public.collections c
   where c.tenant_id = t and c.status = 'pending';

  select count(*) into v_drafts
    from public.visits v
   where v.tenant_id = t and v.status = 'draft';

  with rep_totals as (
    select v.rep_id, count(distinct v.id) as visits, coalesce(sum(vi.line_total), 0) as sales
      from public.visits v
      left join public.visit_items vi on vi.visit_id = v.id
     where v.tenant_id = t
       and v.status = 'confirmed'
       and v.created_at >= range_start_at
       and v.created_at < range_end_at
     group by v.rep_id
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('name', r.name, 'visits', x.visits, 'sales', x.sales)
    order by x.sales desc, r.name
  ), '[]'::jsonb)
    into v_by_rep
    from rep_totals x
    left join public.reps r on r.id = x.rep_id;

  with calendar as (
    select d::date as day
      from generate_series(today_date - 13, today_date, interval '1 day') as d
  ), day_sales as (
    select (v.created_at at time zone p_timezone)::date as day,
           coalesce(sum(vi.line_total), 0) as sales
      from public.visits v
      join public.visit_items vi on vi.visit_id = v.id
     where v.tenant_id = t
       and v.status = 'confirmed'
       and v.created_at >= last_14_start_at
       and v.created_at < ((today_date + 1)::timestamp at time zone p_timezone)
     group by (v.created_at at time zone p_timezone)::date
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('k', to_char(c.day, 'YYYY-MM-DD'), 'val', coalesce(s.sales, 0))
    order by c.day
  ), '[]'::jsonb)
    into v_days
    from calendar c
    left join day_sales s on s.day = c.day;

  return jsonb_build_object(
    'visits', v_visits,
    'sales', v_sales,
    'collected', v_collected,
    'outstanding', v_outstanding,
    'overdue', v_overdue,
    'pending', v_pending,
    'drafts', v_drafts,
    'byRep', v_by_rep,
    'days', v_days
  );
end;
$$;
revoke all on function public.dashboard_overview_v2(text, text, date, date) from public, anon;
grant execute on function public.dashboard_overview_v2(text, text, date, date) to authenticated;

revoke all on function public.clients_page(text, boolean, integer, integer), public.rep_clients_page(text, boolean, integer, integer),
  public.collections_summary(text), public.collections_page(text, text, integer, integer),
  public.custody_by_rep(), public.reps_today_counts(text) from public, anon;
grant execute on function public.clients_page(text, boolean, integer, integer), public.rep_clients_page(text, boolean, integer, integer),
  public.collections_summary(text), public.collections_page(text, text, integer, integer),
  public.custody_by_rep(), public.reps_today_counts(text) to authenticated;

-- the lists above filter/sort on these
create index if not exists clients_tenant_name_idx on public.clients (tenant_id, name);
create index if not exists payments_client_idx      on public.payments (client_id);
create index if not exists visits_client_status_idx on public.visits (client_id, status);

commit;
