-- =====================================================================
-- WackySmart 11: driver remittance module, direct deliveries, offline
-- walk-ins, driver notifications.
-- Run once in the Supabase SQL Editor, AFTER 02 and 10. Safe to run again.
--
--  1. Direct deliveries (delivered without an app order) are saved in
--     walk_in_sales with sale_type = 'direct_delivery'. The server sets the
--     price: gallons x (water price + the town's delivery fee per gallon).
--     They are confirmed and remitted exactly like walk-in sales, and count
--     as 'delivery' in daily_sales (charts, forecast, delivery schedule).
--  2. client_id: a random id made by the phone, so a sale saved offline and
--     sent twice (weak signal) is stored only once.
--  3. Sales may be sent up to 7 days late (offline phones); before: 2 days.
--  4. driver_notifications: the database tells the driver when the admin
--     confirms a QR remittance (the app shows a phone notification).
--  5. start_remittance / lookup_remittance also report direct deliveries
--     separately from walk-ins.
-- =====================================================================

do $$
begin
  if to_regclass('public.remittance_requests') is null then
    raise exception 'Run supabase/10_qr_remittance.sql first, then run this file again.';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1-3. walk_in_sales: sale type, delivery fee, phone id
-- ---------------------------------------------------------------------
alter table public.walk_in_sales add column if not exists sale_type text not null default 'walk_in';
alter table public.walk_in_sales add column if not exists delivery_fee numeric not null default 0;
alter table public.walk_in_sales add column if not exists client_id uuid;
alter table public.walk_in_sales drop constraint if exists walk_in_sales_sale_type_chk;
alter table public.walk_in_sales add constraint walk_in_sales_sale_type_chk
  check (sale_type in ('walk_in', 'direct_delivery'));
create unique index if not exists walk_in_sales_client_id_key on public.walk_in_sales (client_id);

create or replace function public.walk_in_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_fee numeric := 0;
begin
  if auth.uid() is not null then new.created_by := auth.uid(); end if;
  if new.sold_at is null then new.sold_at := now(); end if;
  if new.sold_at > now() + interval '5 minutes' then
    raise exception 'A sale cannot be dated in the future.';
  end if;
  if new.sold_at < now() - interval '7 days' and auth.uid() is not null then
    raise exception 'Sales older than 7 days cannot be recorded. Tell the admin.';
  end if;
  if new.collected_amount is not null and new.collected_amount < 0 then
    raise exception 'Collected amount cannot be negative.';
  end if;
  new.sale_type := coalesce(nullif(trim(new.sale_type), ''), 'walk_in');
  new.area := coalesce(nullif(trim(new.area), ''), 'Libertad (Poblacion), Tungawan');
  if new.sale_type = 'direct_delivery' then
    v_fee := new.gallons * public.area_fee_per_gallon(new.area);
  end if;
  new.delivery_fee := v_fee;
  new.amount := new.gallons * public.setting_num('price_per_gallon', 20) + v_fee;   -- expected
  new.collected_amount := coalesce(new.collected_amount, new.amount);
  new.remitted_amount := null;
  new.confirmed_at := null;
  new.confirmed_by := null;
  new.confirm_note := null;
  return new;
end $$;

-- Charts / forecast: a direct delivery is a delivery to that barangay.
create or replace view public.daily_sales with (security_invoker = true) as
  select ct.transaction_date::date as sale_date,
         coalesce(ct.area, ct.location) as area,
         ct.gallons::numeric as gallons,
         case when ct.source_type = 'walk_in' then 'walk_in' else 'delivery' end as channel
    from public.customer_transactions ct
   where ct.gallons is not null
  union all
  select (w.sold_at at time zone 'Asia/Manila')::date, w.area, w.gallons,
         case when w.sale_type = 'direct_delivery' then 'delivery' else 'walk_in' end
    from public.walk_in_sales w
  union all
  select g.log_date::date, g.area, g.gallons::numeric, 'manual_log'
    from public.gallon_logs g
   where g.gallons is not null;

-- Ledger: show direct deliveries with their own type.
create or replace view public.transactions_ledger with (security_invoker = true) as
  select case when sale_type = 'direct_delivery' then 'direct_delivery' else 'walk_in' end::text as txn_type,
         id::text as txn_id, sold_at as occurred_at,
         coalesce(customer_name, case when sale_type = 'direct_delivery' then 'Direct delivery'
                                      else 'Walk-in customer' end) as customer_name,
         gallons, amount as expected_amount, collected_amount
    from public.walk_in_sales
  union all
  select 'delivery'::text, order_id::text, collected_at, customer_name,
         gallons, expected_amount, collected_amount
    from public.payments;

-- Admin alert text says which kind of sale it was.
create or replace function public.trg_notify_walk_in() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_admin('walk_in',
    public.person_name(new.created_by, 'Driver') ||
      case when new.sale_type = 'direct_delivery' then ' recorded a direct delivery'
           else ' recorded a walk-in sale' end,
    new.gallons || ' gal · collected ₱' ||
      to_char(coalesce(new.collected_amount, new.amount, 0), 'FM999,990.00') ||
      ' · ' || coalesce(new.area, '') || ' · waiting for your confirmation',
    new.area, 'walk_in_sales', new.id::text);
  return null;
end $$;

-- ---------------------------------------------------------------------
-- 4. Driver notifications
-- ---------------------------------------------------------------------
create table if not exists public.driver_notifications (
  id         bigint generated always as identity primary key,
  driver_id  uuid not null references public.profiles(id),
  kind       text not null,
  title      text not null,
  body       text,
  ref_id     text,
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists driver_notifications_driver_idx
  on public.driver_notifications (driver_id, created_at desc);

alter table public.driver_notifications enable row level security;
drop policy if exists "driver reads own notifications" on public.driver_notifications;
drop policy if exists "driver marks own notifications read" on public.driver_notifications;
create policy "driver reads own notifications" on public.driver_notifications
  for select to authenticated using (driver_id = auth.uid());
create policy "driver marks own notifications read" on public.driver_notifications
  for update to authenticated using (driver_id = auth.uid()) with check (driver_id = auth.uid());

do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime' and schemaname = 'public'
                    and tablename = 'driver_notifications') then
    alter publication supabase_realtime add table public.driver_notifications;
  end if;
exception when undefined_object then
  raise notice 'supabase_realtime publication not found; drivers will see confirmations on refresh.';
end $$;

create or replace function public.trg_notify_driver_remittance() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_expected numeric := coalesce(new.delivery_amount, 0) + coalesce(new.walk_in_amount, 0);
begin
  if new.status = 'confirmed' and old.status is distinct from 'confirmed' then
    insert into public.driver_notifications(driver_id, kind, title, body, ref_id)
    values (new.driver_id, 'remittance_confirmed',
            'Remittance confirmed',
            'The admin received ₱' || to_char(coalesce(new.received_amount, 0), 'FM999,990.00') ||
              case when coalesce(new.received_amount, 0) + 0.005 < v_expected
                   then ' (short ₱' || to_char(v_expected - new.received_amount, 'FM999,990.00') || ')'
                   else '' end ||
              coalesce(' · ' || new.note, ''),
            new.id::text);
  end if;
  return null;
end $$;
drop trigger if exists notify_driver_remittance on public.remittance_requests;
create trigger notify_driver_remittance after update on public.remittance_requests
  for each row execute function public.trg_notify_driver_remittance();

-- ---------------------------------------------------------------------
-- 5. Remittance functions: same as 10, plus direct deliveries separately
-- ---------------------------------------------------------------------
create or replace function public.start_remittance()
returns json language plpgsql security definer set search_path = public as $$
declare
  v_uid       uuid := auth.uid();
  v_name      text;
  v_collected numeric;
  v_remitted  numeric;
  v_delivery  numeric;
  v_ids       bigint[];
  v_walk      numeric;
  v_direct    numeric;
  v_direct_n  integer;
  v_code      text;
  r           public.remittance_requests;
begin
  if v_uid is null or not public.is_driver() then
    raise exception 'Only drivers can remit cash.';
  end if;
  select full_name into v_name from public.profiles where id = v_uid;

  select coalesce(sum(collected_amount), 0) into v_collected
    from public.payments where driver_id = v_uid;
  select coalesce(sum(amount), 0) into v_remitted
    from public.remittances where driver_id = v_uid;
  v_delivery := greatest(round(v_collected - v_remitted, 2), 0);

  select coalesce(array_agg(id order by id), '{}'),
         coalesce(sum(coalesce(collected_amount, amount)), 0)
    into v_ids, v_walk
    from public.walk_in_sales
   where created_by = v_uid and confirmed_at is null;

  if v_delivery + v_walk <= 0 then
    raise exception 'You have no cash to remit right now.';
  end if;

  select * into r from public.remittance_requests
   where driver_id = v_uid and status = 'pending' and expires_at > now()
     and delivery_amount = v_delivery and walk_in_ids = v_ids
   order by created_at desc limit 1;

  if not found then
    update public.remittance_requests set status = 'cancelled'
     where driver_id = v_uid and status = 'pending';
    loop
      v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
      exit when not exists (select 1 from public.remittance_requests
                             where code = v_code and status = 'pending');
    end loop;
    insert into public.remittance_requests(code, driver_id, driver_name, delivery_amount,
                                           walk_in_ids, walk_in_amount, expires_at)
    values (v_code, v_uid, v_name, v_delivery, v_ids, v_walk, now() + interval '15 minutes')
    returning * into r;
  end if;

  select coalesce(sum(coalesce(collected_amount, amount)), 0), count(*)
    into v_direct, v_direct_n
    from public.walk_in_sales
   where id = any(r.walk_in_ids) and sale_type = 'direct_delivery';

  return json_build_object(
    'id', r.id, 'code', r.code, 'driver_name', r.driver_name,
    'delivery_amount', r.delivery_amount,
    'walk_in_amount', r.walk_in_amount - v_direct,
    'walk_in_count', cardinality(r.walk_in_ids) - v_direct_n,
    'direct_amount', v_direct, 'direct_count', v_direct_n,
    'total', r.delivery_amount + r.walk_in_amount, 'expires_at', r.expires_at,
    'seconds_left', greatest(0, floor(extract(epoch from r.expires_at - now())))::int);
end $$;

create or replace function public.lookup_remittance(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_code     text := public.normalize_remit_code(p_code);
  r          public.remittance_requests;
  v_walks    json;
  v_walk     numeric;
  v_n        integer;
  v_direct   numeric;
  v_direct_n integer;
  v_owed     numeric;
  v_deliv    numeric;
begin
  if not public.is_admin() then
    raise exception 'Only the admin can receive remittances.';
  end if;
  select * into r from public.remittance_requests
   where code = v_code order by (status = 'pending') desc, created_at desc limit 1;
  if not found then
    raise exception 'QR code not found. Ask the driver to show the code again.';
  end if;

  select coalesce((select sum(collected_amount) from public.payments where driver_id = r.driver_id), 0)
       - coalesce((select sum(amount) from public.remittances where driver_id = r.driver_id), 0)
    into v_owed;
  v_deliv := case when r.status = 'pending'
                  then least(r.delivery_amount, greatest(round(v_owed, 2), 0))
                  else r.delivery_amount end;

  select coalesce(json_agg(json_build_object(
           'id', w.id,
           'customer_name', coalesce(w.customer_name, case when w.sale_type = 'direct_delivery'
                                                           then 'Direct delivery' else 'Walk-in customer' end),
           'sale_type', w.sale_type,
           'gallons', w.gallons, 'collected', coalesce(w.collected_amount, w.amount),
           'sold_at', w.sold_at, 'area', w.area) order by w.sold_at), '[]'::json),
         coalesce(sum(coalesce(w.collected_amount, w.amount)) filter (where w.sale_type <> 'direct_delivery'), 0),
         count(*) filter (where w.sale_type <> 'direct_delivery'),
         coalesce(sum(coalesce(w.collected_amount, w.amount)) filter (where w.sale_type = 'direct_delivery'), 0),
         count(*) filter (where w.sale_type = 'direct_delivery')
    into v_walks, v_walk, v_n, v_direct, v_direct_n
    from public.walk_in_sales w
   where w.id = any(r.walk_in_ids) and w.confirmed_at is null;

  return json_build_object(
    'id', r.id, 'code', r.code, 'driver_id', r.driver_id, 'driver_name', r.driver_name,
    'status', case when r.status = 'pending' and r.expires_at <= now() then 'expired' else r.status end,
    'created_at', r.created_at, 'expires_at', r.expires_at,
    'delivery_amount', v_deliv, 'walk_in_amount', v_walk, 'walk_in_count', v_n,
    'direct_amount', v_direct, 'direct_count', v_direct_n,
    'walk_ins', v_walks, 'total', v_deliv + v_walk + v_direct,
    'received_amount', r.received_amount, 'confirmed_at', r.confirmed_at);
end $$;

revoke all on function public.start_remittance() from public, anon;
revoke all on function public.lookup_remittance(text) from public, anon;
grant execute on function public.start_remittance() to authenticated;
grant execute on function public.lookup_remittance(text) to authenticated;
