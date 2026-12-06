-- =====================================================================
-- SUBSCRIPTIONS: every company (or a single rep = a company with limit 1) has an end date.
--   * 5 days before the end the managers get a Telegram message (and the dashboard shows a banner)
--   * when the date passes, EVERYTHING stops by itself: the bot does not answer, the dashboard is closed, nothing is read or written
--   * renewing = one click in the founder panel (+30 days), the company is back immediately
-- Run AFTER multitenant_migration.sql, performance_migration.sql and no_limits_migration.sql. Safe to re-run.
-- !! Do NOT run performance_migration.sql / hotfix_my_app_context.sql again after this file:
--    they define the old versions of my_app_context() without the subscription check.
-- =====================================================================
begin;

-- ---------- 1) columns (null end date = no expiry, so everything that exists today keeps working) ----------
alter table public.tenants add column if not exists subscription_ends_at timestamptz;
alter table public.tenants add column if not exists grace_days integer not null default 0 check (grace_days >= 0);
alter table public.tenants add column if not exists is_trial boolean not null default false;
alter table public.tenants add column if not exists plan_note text;

-- the one rule that decides if a company is allowed to work right now
create or replace function public.tenant_live(p_active boolean, p_is_owner boolean, p_ends timestamptz, p_grace integer)
returns boolean language sql stable as $$
  select p_active and (p_is_owner or p_ends is null or p_ends + make_interval(days => coalesce(p_grace, 0)) > now());
$$;

-- ---------- 2) every access function now uses that rule ----------
create or replace function public.is_founder()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from dashboard_users d join tenants t on t.id = d.tenant_id
    where d.role = 'founder' and public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days)
      and lower(d.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

create or replace function public.is_dashboard_user()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from dashboard_users d join tenants t on t.id = d.tenant_id
    where public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days)
      and lower(d.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

create or replace function public.current_tenant_id()
returns uuid language sql stable security definer set search_path = public as $$
  select t.id from tenants t
  where public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days) and t.id = coalesce(
    (select d.tenant_id from dashboard_users d where lower(d.email) = lower(coalesce(auth.jwt() ->> 'email', ''))),
    (select r.tenant_id from reps r where r.auth_user_id = auth.uid() and r.active)
  );
$$;

create or replace function public.current_rep_id()
returns uuid language sql stable security definer set search_path = public as $$
  select r.id from reps r join tenants t on t.id = r.tenant_id
  where r.auth_user_id = auth.uid() and r.active
    and public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days);
$$;

drop function if exists public.my_context();
create function public.my_context()
returns table (role text, tenant_id uuid, tenant_name text, rep_limit integer, invite_code text, is_owner boolean,
               subscription_ends_at timestamptz, is_trial boolean, days_left integer)
language sql stable security definer set search_path = public as $$
  select d.role, t.id, t.name, t.rep_limit, t.invite_code, t.is_owner, t.subscription_ends_at, t.is_trial,
         case when t.subscription_ends_at is null or t.is_owner then null else ceil(extract(epoch from (t.subscription_ends_at - now())) / 86400)::integer end
  from dashboard_users d join tenants t on t.id = d.tenant_id
  where public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days)
    and lower(d.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  limit 1;
$$;
revoke all on function public.my_context() from public, anon;
grant execute on function public.my_context() to authenticated;

-- the login context the dashboard reads first. New: kind = 'expired' (subscription finished or company suspended) + banner data
create or replace function public.my_app_context()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  d record; r record; tt record;
  has_overlap boolean := false;
  dl integer;
begin
  select t.* into tt from public.tenants t
   where t.id = coalesce(
     (select du.tenant_id from public.dashboard_users du where lower(du.email) = lower(coalesce(auth.jwt() ->> 'email', ''))),
     (select x.tenant_id from public.reps x where x.auth_user_id = auth.uid()));
  if found and not public.tenant_live(tt.active, tt.is_owner, tt.subscription_ends_at, tt.grace_days) then
    return jsonb_build_object('kind', 'expired', 'tenant_name', tt.name, 'ends_at', tt.subscription_ends_at,
                              'suspended', not tt.active, 'is_trial', tt.is_trial);
  end if;

  if public.is_dashboard_user() then
    select du.role, t.id as tenant_id, t.name as tenant_name, t.rep_limit, t.invite_code, t.is_owner,
           t.subscription_ends_at, t.is_trial
      into d
      from public.dashboard_users du join public.tenants t on t.id = du.tenant_id
     where public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days)
       and lower(du.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
     limit 1;
    select exists (select 1 from public.reps x where x.auth_user_id = auth.uid()) into has_overlap;
    dl := case when d.subscription_ends_at is null or d.is_owner then null
               else ceil(extract(epoch from (d.subscription_ends_at - now())) / 86400)::integer end;
    return jsonb_build_object('kind', 'manager', 'role', d.role, 'tenant_id', d.tenant_id, 'tenant_name', d.tenant_name,
      'rep_limit', d.rep_limit, 'invite_code', d.invite_code, 'is_owner', d.is_owner, 'overlap', has_overlap,
      'subscription_ends_at', d.subscription_ends_at, 'is_trial', d.is_trial, 'days_left', dl);
  end if;

  select x.id, x.name, x.active into r
    from public.reps x join public.tenants t on t.id = x.tenant_id
   where x.auth_user_id = auth.uid() and x.active
     and public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days)
   limit 1;
  if found then
    return jsonb_build_object('kind', 'rep', 'rep', jsonb_build_object('id', r.id, 'name', r.name, 'active', r.active));
  end if;
  return jsonb_build_object('kind', 'none');
end $$;
revoke all on function public.my_app_context() from public, anon;
grant execute on function public.my_app_context() to authenticated;

-- ---------- 3) rep limit message: a client must not be told to call "the founder" ----------
create or replace function public.enforce_rep_limit()
returns trigger language plpgsql security definer set search_path = public as $$
declare lim int; used int;
begin
  if new.active is not true then return new; end if;
  if tg_op = 'UPDATE' and old.active is true and old.tenant_id = new.tenant_id then return new; end if;
  select rep_limit into lim from tenants where id = new.tenant_id for update;
  if lim is null then return new; end if;
  select count(*) into used from reps where tenant_id = new.tenant_id and active and id is distinct from new.id;
  if used >= lim then
    raise exception 'REP_LIMIT: وصلت للحد الأقصى من المناديب (%). كلّم المسؤول عن النظام لزيادة الحد.', lim;
  end if;
  return new;
end $$;

-- ---------- 4) payments log + "already notified" log ----------
create table if not exists public.subscription_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id),
  amount numeric,
  days integer not null,
  note text,
  paid_at timestamptz not null default now()
);
alter table public.subscription_payments enable row level security;
drop policy if exists founder_read on public.subscription_payments;
create policy founder_read on public.subscription_payments for select to authenticated using ((select public.is_founder()));
create index if not exists subscription_payments_tenant_idx on public.subscription_payments (tenant_id, paid_at desc);

-- one row per (company, kind of notice, subscription period): the bot sends each notice once per period
create table if not exists public.subscription_notices (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null,
  period_end timestamptz not null,
  sent_at timestamptz not null default now(),
  primary key (tenant_id, kind, period_end)
);
alter table public.subscription_notices enable row level security;   -- no policy: only the bot (secret key) touches it

-- ---------- 5) founder actions ----------
-- renew: +N days counted from the later of (now, current end), unlocks the company, records the payment
create or replace function public.renew_tenant(p_tenant uuid, p_days integer default 30, p_amount numeric default null, p_note text default null)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare new_end timestamptz;
begin
  if not public.is_founder() then raise exception 'not allowed'; end if;
  if p_days is null or p_days <= 0 then raise exception 'days must be positive'; end if;
  update public.tenants
     set subscription_ends_at = greatest(now(), coalesce(subscription_ends_at, now())) + make_interval(days => p_days),
         is_trial = false, active = true
   where id = p_tenant and not is_owner
   returning subscription_ends_at into new_end;
  if new_end is null then raise exception 'company not found'; end if;
  insert into public.subscription_payments (tenant_id, amount, days, note) values (p_tenant, p_amount, p_days, p_note);
  return new_end;
end $$;

-- set an exact end date (a trial, a custom date) ; p_ends null = no expiry
create or replace function public.set_subscription_end(p_tenant uuid, p_ends timestamptz, p_trial boolean default false)
returns timestamptz language plpgsql security definer set search_path = public as $$
begin
  if not public.is_founder() then raise exception 'not allowed'; end if;
  update public.tenants set subscription_ends_at = p_ends, is_trial = coalesce(p_trial, false), active = true
   where id = p_tenant and not is_owner;
  if not found then raise exception 'company not found'; end if;
  return p_ends;
end $$;

revoke all on function public.renew_tenant(uuid, integer, numeric, text), public.set_subscription_end(uuid, timestamptz, boolean) from public, anon;
grant execute on function public.renew_tenant(uuid, integer, numeric, text), public.set_subscription_end(uuid, timestamptz, boolean) to authenticated;

-- ---------- 6) founder overview with the subscription columns ----------
drop function if exists public.founder_overview();
create function public.founder_overview()
returns table (
  tenant_id uuid, name text, is_owner boolean, active boolean, rep_limit integer, invite_code text,
  reps_active bigint, managers jsonb, visits_30d bigint, last_visit timestamptz, created_at timestamptz,
  subscription_ends_at timestamptz, is_trial boolean, grace_days integer, days_left integer, status text,
  paid_total numeric, last_paid_at timestamptz
)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_founder() then raise exception 'not allowed'; end if;
  return query
  select t.id, t.name, t.is_owner, t.active, t.rep_limit, t.invite_code,
         (select count(*) from reps r where r.tenant_id = t.id and r.active),
         coalesce((select jsonb_agg(d.email order by d.email) from dashboard_users d where d.tenant_id = t.id and d.role = 'manager'), '[]'::jsonb),
         (select count(*) from visits v where v.tenant_id = t.id and v.status = 'confirmed' and v.created_at > now() - interval '30 days'),
         (select max(v.created_at) from visits v where v.tenant_id = t.id),
         t.created_at,
         t.subscription_ends_at, t.is_trial, t.grace_days,
         case when t.subscription_ends_at is null or t.is_owner then null else ceil(extract(epoch from (t.subscription_ends_at - now())) / 86400)::integer end,
         case when t.is_owner then 'owner'
              when not t.active then 'suspended'
              when t.subscription_ends_at is null then 'active'
              when not public.tenant_live(t.active, t.is_owner, t.subscription_ends_at, t.grace_days) then 'expired'
              when t.subscription_ends_at < now() + interval '5 days' then 'expiring'
              when t.is_trial then 'trial'
              else 'active' end,
         (select coalesce(sum(p.amount), 0) from subscription_payments p where p.tenant_id = t.id),
         (select max(p.paid_at) from subscription_payments p where p.tenant_id = t.id)
  from tenants t
  order by t.is_owner desc, t.created_at;
end $$;
revoke all on function public.founder_overview() from public, anon;
grant execute on function public.founder_overview() to authenticated;

commit;
