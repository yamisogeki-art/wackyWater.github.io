-- =====================================================================
-- WackySmart: admin notifications + cancel fix.
-- Run once in the Supabase SQL Editor, after 01 and 02. Safe to run again.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. FIX: "violates check constraint delivery_requests_status_check"
--    Your original status rule did not allow 'cancelled'. Remove every old
--    status rule and keep only the one that lists the 5 real statuses.
-- ---------------------------------------------------------------------
do $$
declare c record;
begin
  for c in
    select conname from pg_constraint
     where conrelid = 'public.delivery_requests'::regclass
       and contype = 'c'
       and conname <> 'delivery_requests_status_chk'
       and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table public.delivery_requests drop constraint %I', c.conname);
    raise notice 'dropped old constraint %', c.conname;
  end loop;
end $$;

alter table public.delivery_requests drop constraint if exists delivery_requests_status_chk;
alter table public.delivery_requests add constraint delivery_requests_status_chk
  check (status in ('pending', 'assigned', 'in_transit', 'delivered', 'cancelled'));

-- ---------------------------------------------------------------------
-- 2. Admin notifications. Written by the database itself (triggers), so
--    they appear even if the phone that caused them goes offline.
--    kind: new_order | order_cancelled | delivered | driver_records |
--          walk_in | emergency | damaged
-- ---------------------------------------------------------------------
create table if not exists public.admin_notifications (
  id          bigint generated always as identity primary key,
  kind        text not null,
  title       text not null,
  body        text,
  area        text,
  ref_table   text,
  ref_id      text,
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);
create index if not exists admin_notifications_created_idx on public.admin_notifications (created_at desc);

alter table public.admin_notifications enable row level security;
drop policy if exists "admin reads notifications" on public.admin_notifications;
drop policy if exists "admin marks notifications read" on public.admin_notifications;
create policy "admin reads notifications" on public.admin_notifications
  for select to authenticated using (public.is_admin());
create policy "admin marks notifications read" on public.admin_notifications
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- Live updates in the app (Supabase Realtime).
do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime' and schemaname = 'public'
                    and tablename = 'admin_notifications') then
    alter publication supabase_realtime add table public.admin_notifications;
  end if;
exception when undefined_object then
  raise notice 'supabase_realtime publication not found; the app will refresh on open instead.';
end $$;

create or replace function public.notify_admin(
  p_kind text, p_title text, p_body text, p_area text, p_table text, p_id text)
returns void language sql security definer set search_path = public as $$
  insert into public.admin_notifications(kind, title, body, area, ref_table, ref_id)
  values (p_kind, p_title, p_body, p_area, p_table, p_id);
$$;
revoke all on function public.notify_admin(text, text, text, text, text, text) from public, anon, authenticated;

create or replace function public.person_name(p_id uuid, p_fallback text)
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(trim((select full_name from public.profiles where id = p_id)), ''), p_fallback);
$$;

-- 2a. Customer orders: new, cancelled, delivered.
create or replace function public.trg_notify_orders() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text;
begin
  if tg_op = 'INSERT' then
    perform public.notify_admin('new_order',
      'New order: ' || new.gallons_requested || ' gal',
      coalesce(new.customer_name, public.person_name(new.customer_id, 'Customer')) || ' · ' ||
        coalesce(new.area, 'no area') || ' · ₱' || to_char(coalesce(new.total_amount, 0), 'FM999,990.00'),
      new.area, 'delivery_requests', new.id::text);
  elsif new.status is distinct from old.status then
    if new.status = 'cancelled' then
      perform public.notify_admin('order_cancelled',
        'Order cancelled: ' || new.gallons_requested || ' gal',
        coalesce(new.customer_name, 'Customer') || ' · ' || coalesce(new.area, '') ||
          coalesce(' · ' || nullif(new.cancel_reason, ''), ''),
        new.area, 'delivery_requests', new.id::text);
    elsif new.status = 'delivered' then
      who := public.person_name(new.driver_id, 'Driver');
      perform public.notify_admin('delivered',
        who || ' delivered ' || new.gallons_requested || ' gal',
        coalesce(new.customer_name, 'Customer') || ' · ' || coalesce(new.area, '') ||
          ' · ₱' || to_char(coalesce(new.total_amount, 0), 'FM999,990.00'),
        new.area, 'delivery_requests', new.id::text);
    end if;
  end if;
  return null;
end $$;
drop trigger if exists notify_orders on public.delivery_requests;
create trigger notify_orders after insert or update of status on public.delivery_requests
  for each row execute function public.trg_notify_orders();

-- 2b. Driver submits the day's sales records (one notice per driver per submit).
create or replace function public.trg_notify_submitted() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select n.driver_id, count(*) as cnt, sum(coalesce(n.gallons, 0)) as gal,
           sum(coalesce(n.total_amount, 0)) as amt, max(n.driver_name) as dname
      from new_rows n join old_rows o on o.id = n.id
     where n.batch_status = 'submitted' and o.batch_status is distinct from 'submitted'
     group by n.driver_id
  loop
    perform public.notify_admin('driver_records',
      coalesce(r.dname, public.person_name(r.driver_id, 'Driver')) || ' submitted ' || r.cnt || ' sales record(s)',
      r.gal || ' gal · ₱' || to_char(r.amt, 'FM999,990.00'),
      null, 'customer_transactions', r.driver_id::text);
  end loop;
  return null;
end $$;
drop trigger if exists notify_submitted on public.customer_transactions;
create trigger notify_submitted after update on public.customer_transactions
  referencing old table as old_rows new table as new_rows
  for each statement execute function public.trg_notify_submitted();

-- 2c. Walk-in sale recorded by a driver.
create or replace function public.trg_notify_walk_in() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_admin('walk_in',
    public.person_name(new.created_by, 'Driver') || ' recorded a walk-in sale',
    new.gallons || ' gal · collected ₱' || to_char(coalesce((to_jsonb(new) ->> 'collected_amount')::numeric, new.amount, 0), 'FM999,990.00') ||
      ' · ' || coalesce(new.area, '') || ' · waiting for your confirmation',
    new.area, 'walk_in_sales', new.id::text);
  return null;
end $$;
drop trigger if exists notify_walk_in on public.walk_in_sales;
create trigger notify_walk_in after insert on public.walk_in_sales
  for each row execute function public.trg_notify_walk_in();

-- 2d. Emergency report from a driver.
create or replace function public.trg_notify_emergency() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_admin('emergency',
    'Emergency report from ' || public.person_name(new.driver_id, 'a driver'),
    initcap(replace(coalesce(new.category, 'other'), '_', ' ')) || coalesce(': ' || nullif(new.message, ''), ''),
    null, 'emergency_reports', new.id::text);
  return null;
end $$;
drop trigger if exists notify_emergency on public.emergency_reports;
create trigger notify_emergency after insert on public.emergency_reports
  for each row execute function public.trg_notify_emergency();

-- 2e. Damaged gallons recorded.
create or replace function public.trg_notify_damaged() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_admin('damaged',
    new.quantity || ' damaged gallon(s) recorded',
    coalesce(new.customer_name, 'Customer') || ' · ' || new.reason ||
      ' · by ' || public.person_name(new.reported_by, 'staff'),
    null, 'damaged_gallons', new.id::text);
  return null;
end $$;
drop trigger if exists notify_damaged on public.damaged_gallons;
create trigger notify_damaged after insert on public.damaged_gallons
  for each row execute function public.trg_notify_damaged();
